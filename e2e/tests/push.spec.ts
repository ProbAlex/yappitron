// Desktop Web Push, end to end: the settings switch registers this browser with the server (the
// subscription body has the keys and show_sender), the show-sender switch sends it again, and a
// message from another person reaches the browser's push endpoint while its page is closed.
//
// The browser's PushManager is replaced by an init script that returns a subscription whose
// endpoint is a local HTTP server started here. The gateway runs with YAP_DEV_PUSH_ALLOW_HTTP=1
// (run.sh) so it accepts that endpoint. Nothing here contacts a real push service.

import { test, expect, Browser, BrowserContext, Page, Request } from '@playwright/test';
import { createServer, IncomingMessage, Server } from 'node:http';
import { generateKeyPairSync, randomBytes } from 'node:crypto';
import { AddressInfo } from 'node:net';

import { PASSWORD, emailFor, codeFor, fill, button, signup } from './helpers';

// The default headless shell reports Notification.permission as "denied" and ignores grants; the new
// headless mode (the "chromium" channel, as run.sh's host-map path uses) honours them.
test.use({ channel: 'chromium' });

const foreignRequests: string[] = [];
const openPages: { who: string; page: Page }[] = [];

test.afterEach(async ({}, info) => {
  if (info.status !== info.expectedStatus) {
    for (const { who, page } of openPages) {
      const tree = await page.locator('body').ariaSnapshot().catch(() => '(page closed)');
      console.log(`--- ${who}'s page at failure ---\n` + tree.split('\n').slice(0, 20).join('\n'));
    }
  }
  openPages.length = 0;
});

/** Runs before the first page loads, so the fake PushManager is in place from the start. */
type Prepare = (ctx: BrowserContext) => Promise<void>;

async function newUser(
  browser: Browser,
  label: string,
  prepare?: Prepare,
): Promise<{ ctx: BrowserContext; page: Page; name: string }> {
  const name = `e2e${label}${Math.random().toString(36).slice(2, 8)}`;
  const ctx = await browser.newContext();
  if (prepare) await prepare(ctx);
  const page = await ctx.newPage();
  openPages.push({ who: label, page });
  page.on('pageerror', (e) => console.log(`[${label}] PAGE ERROR: ${e.message}\n${e.stack ?? ''}`));
  page.on('console', (m) => { if (m.type() === 'error' || m.text().startsWith('push ')) console.log(`[${label}] ${m.type()}: ${m.text()}`); });
  const origin = new URL(process.env.E2E_URL ?? 'http://127.0.0.1:18090').host;
  page.on('request', (r) => {
    const u = new URL(r.url());
    if (u.protocol.startsWith('http') && u.host !== origin) foreignRequests.push(`${label}: ${u.host}`);
  });
  await signup(page, name);
  return { ctx, page, name };
}

/** The local stand-in for a browser push service: records every request it gets. */
async function fakePushService(): Promise<{ server: Server; url: string; received: { body: Buffer }[] }> {
  const received: { body: Buffer }[] = [];
  const server = createServer((req: IncomingMessage, res) => {
    const chunks: Buffer[] = [];
    req.on('data', (c) => chunks.push(c));
    req.on('end', () => {
      received.push({ body: Buffer.concat(chunks) });
      res.writeHead(201).end();
    });
  });
  await new Promise<void>((resolve) => server.listen(0, '127.0.0.1', () => resolve()));
  const { port } = server.address() as AddressInfo;
  return { server, url: `http://127.0.0.1:${port}`, received };
}

/** A real P-256 public key (65 bytes, uncompressed) and a 16-byte auth secret, as a browser has. */
function browserKeys() {
  const { publicKey } = generateKeyPairSync('ec', { namedCurve: 'prime256v1' });
  const der = publicKey.export({ type: 'spki', format: 'der' });
  return {
    p256dh: der.subarray(der.length - 65).toString('base64'),
    auth: randomBytes(16).toString('base64'),
  };
}

/** Replace PushManager.subscribe for this context so it returns the fake subscription. */
async function fakeSubscription(ctx: BrowserContext, endpoint: string, keys: { p256dh: string; auth: string }) {
  await ctx.addInitScript(
    ({ endpoint, p256dh, auth }) => {
      const bytes = (b64: string) => Uint8Array.from(atob(b64), (c) => c.charCodeAt(0)).buffer;
      const sub = {
        endpoint,
        getKey: (name: string) => bytes(name === 'p256dh' ? p256dh : auth),
        unsubscribe: async () => true,
        toJSON: () => ({ endpoint }),
      };
      PushManager.prototype.subscribe = async () => sub as unknown as PushSubscription;
      PushManager.prototype.getSubscription = async () => sub as unknown as PushSubscription;
    },
    { endpoint, ...keys },
  );
}

const isPut = (path: string) => (r: Request) => r.method() === 'PUT' && new URL(r.url()).pathname === path;

/** Open Settings from the home menu, then the Notifications section. */
async function openNotifications(page: Page) {
  await button(page, 'Account').click();
  await page.getByRole('menuitem', { name: 'Settings' }).click();
  await button(page, /^Notifications\b/).click();
  await expect(page.getByRole('switch', { name: /Notifications on this device/ })).toBeVisible();
}

test('desktop browser: subscribe, show sender, and a push while the page is closed', async ({ browser }) => {
  const push = await fakePushService();
  const keys = browserKeys();
  const origin = new URL(process.env.E2E_URL ?? 'http://127.0.0.1:18090').origin;
  const alice = await newUser(browser, 'alice', async (ctx) => {
    await ctx.grantPermissions(['notifications'], { origin });
    await fakeSubscription(ctx, push.url + '/push/alice-browser', keys);
  });
  const bob = await newUser(browser, 'bob');

  // A chat with Bob, so there is something to push about.
  await button(alice.page, /New chat/).click();
  await fill(alice.page, 'Their username', bob.name);
  await button(alice.page, 'Start chat').click();
  await fill(alice.page, `Message ${bob.name}`, 'hello bob, it is alice');
  await alice.page.keyboard.press('Enter');
  await expect(bob.page.getByRole('button', { name: /hello bob, it is alice/ })).toBeVisible();
  await bob.page.getByRole('button', { name: /hello bob, it is alice/ }).first().click();
  await button(bob.page, 'Accept').click();
  await expect(bob.page.getByRole('textbox', { name: `Message ${alice.name}` })).toBeEnabled();

  // Alice turns notifications on: the subscription carries the browser's keys, show_sender off.
  await openNotifications(alice.page);
  const first = alice.page.waitForRequest(isPut('/api/v1/push/subscription'));
  await alice.page.getByRole('switch', { name: /Notifications on this device/ }).click();
  const body = (await first).postDataJSON();
  expect(body).toMatchObject({
    kind: 'web',
    endpoint: push.url + '/push/alice-browser',
    p256dh: Buffer.from(keys.p256dh, 'base64').toString('base64url'),
    auth: Buffer.from(keys.auth, 'base64').toString('base64url'),
    show_sender: false,
  });
  // The switch's accessible name carries its status line: "Notifications on this device On".
  await expect(alice.page.getByRole('switch', { name: /Notifications on this device On$/ })).toBeVisible();

  // Show the sender: the subscription is sent again with show_sender true.
  const again = alice.page.waitForRequest(isPut('/api/v1/push/subscription'));
  await alice.page.getByRole('switch', { name: /Show who sent the message/ }).click();
  expect((await again).postDataJSON()).toMatchObject({ show_sender: true });

  // Alice's page closes, so her browser has no live connection. Bob writes; the push goes out.
  await alice.page.close();
  await fill(bob.page, `Message ${alice.name}`, 'ping from bob');
  await bob.page.keyboard.press('Enter');
  await expect.poll(() => push.received.length, { timeout: 20_000 }).toBeGreaterThan(0);
  // The push body is encrypted for the browser; the text never appears in clear.
  expect(push.received[0].body.toString('utf8')).not.toContain('ping from bob');

  expect(foreignRequests, 'the page only talks to its own server').toEqual([]);
  push.server.close();
  alice.ctx.close();
  bob.ctx.close();
});
