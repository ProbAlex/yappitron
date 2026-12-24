import { test, expect, Browser, BrowserContext, Page, FileChooser } from '@playwright/test';
import { readFileSync, existsSync, mkdirSync } from 'node:fs';
import { createServer } from 'node:http';
import type { AddressInfo } from 'node:net';
import { join } from 'node:path';
import { fill, button, openNewChat, addPerson, signup } from './helpers';

// Media in a chat: a photo, a video, a Markdown file, a text file and a link card, sent by one
// person and checked on the other side through the accessibility tree. Screenshots at phone and
// desktop widths go to e2e/screenshots/ (git-ignored) for a visual check.

// A sign-up that fails once in a while (the verification mail is slow): retry rather than weaken.
test.describe.configure({ retries: 2 });
// Two people sign up and send six things, with screenshots: more than the default 90 s.
test.setTimeout(120_000);

const FIXTURES = join(__dirname, '..', 'fixtures');
const SHOTS = join(__dirname, '..', 'screenshots');
const photo = readFileSync(join(FIXTURES, 'photo.png'));
const clip = readFileSync(join(FIXTURES, 'tiny-clip.webm'));
const PHONE = { width: 390, height: 844 };
const DESKTOP = { width: 1280, height: 800 };

const MARKDOWN = [
  '# Field guide',
  '',
  'Notes for the trip. See [the trail map](https://example.com/map).',
  '',
  '## Packing',
  '',
  '- [x] tent',
  '- [ ] stove',
  '',
  '```dart',
  "void main() => print('hi');",
  '```',
  '',
  '| Item | Count |',
  '|------|-------|',
  '| Socks | 4 |',
  '| Maps | 2 |',
  '',
  '> Check the weather first.',
  '',
  '![a picture](https://tracker.example.org/pixel.png)',
  '',
].join('\n');

const NOTE = 'meet at noon, bring the plans\nthe bridge is closed on sunday\n';

/** Any request to a host other than the app's own: there must never be one. */
const foreignRequests: string[] = [];

/** Every page a test opened, so a failure can show what each one was displaying. */
const openPages: { who: string; page: Page }[] = [];

test.afterEach(async ({}, info) => {
  if (info.status !== info.expectedStatus) {
    for (const { who, page } of openPages) {
      const tree = await page.locator('body').ariaSnapshot().catch(() => '(page closed)');
      console.log(`--- ${who}'s page at failure ---\n` + tree.split('\n').filter((l) => !/^\s*- (generic:?|textbox)$|button "Submit"/.test(l)).slice(0, 20).join('\n'));
    }
  }
  openPages.length = 0;
});

async function newUser(browser: Browser, label: string, viewport?: { width: number; height: number }): Promise<{ ctx: BrowserContext; page: Page; name: string }> {
  const name = `e2e${label}${Math.random().toString(36).slice(2, 8)}`;
  const ctx = await browser.newContext(viewport ? { viewport } : {});
  const page = await ctx.newPage();
  openPages.push({ who: label, page });
  page.on('pageerror', (e) => console.log(`[${label}] PAGE ERROR: ${e.message}`));
  const origin = new URL(process.env.E2E_URL ?? 'http://127.0.0.1:18090').host;
  page.on('request', (r) => {
    const u = new URL(r.url());
    if (u.protocol.startsWith('http') && u.host !== origin) foreignRequests.push(`${label}: ${u.host}`);
  });
  if (process.env.E2E_DEBUG) {
    // Frame TYPES only, never contents.
    const kind = (d: string | Buffer) => { try { return JSON.parse(d.toString()).t; } catch { return '?'; } };
    page.on('websocket', (ws) => {
      ws.on('framesent', (f) => console.log(`[${label}] ws ->`, kind(f.payload)));
      ws.on('framereceived', (f) => console.log(`[${label}] ws <-`, kind(f.payload)));
    });
    page.on('console', (m) => { if (m.type() === 'error') console.log(`[${label}] console error: ${m.text()}`); });
  }
  await signup(page, name);
  return { ctx, page, name };
}


/** A tiny web page with a preview (title, description, picture), served on loopback. */
function startArticleServer(): Promise<{ base: string; close: () => void }> {
  return new Promise((resolve) => {
    const server = createServer((req, res) => {
      if (req.url === '/cover.png') {
        res.writeHead(200, { 'content-type': 'image/png' });
        res.end(photo);
        return;
      }
      if (req.url?.startsWith('/article')) {
        const base = `http://127.0.0.1:${(server.address() as AddressInfo).port}`;
        res.writeHead(200, { 'content-type': 'text/html; charset=utf-8' });
        res.end(`<!doctype html><html><head><meta charset="utf-8">
<title>A short note about the sea</title>
<meta property="og:title" content="A short note about the sea">
<meta property="og:description" content="Tides, boats and a very long description that goes on past the single line the card shows">
<meta property="og:site_name" content="Seaside Notes">
<meta property="og:image" content="${base}/cover.png">
</head><body><h1>A short note about the sea</h1></body></html>`);
        return;
      }
      res.writeHead(404).end();
    });
    server.listen(0, '127.0.0.1', () => {
      const port = (server.address() as AddressInfo).port;
      resolve({ base: `http://127.0.0.1:${port}`, close: () => server.close() });
    });
  });
}

/** The attach menu: pictures and videos go through "Photo or video", anything else through "File". */
async function chooseKind(page: Page, mimeType: string): Promise<FileChooser> {
  await button(page, 'Attach a photo, video or file').click();
  const chooser = page.waitForEvent('filechooser');
  await page.getByRole('menuitem', { name: /^(image|video)\//.test(mimeType) ? 'Photo or video' : 'File' }).click();
  return chooser;
}

async function attach(page: Page, peer: string, name: string, mimeType: string, buffer: Buffer, caption: string) {
  const chooser = await chooseKind(page, mimeType);
  await chooser.setFiles({ name, mimeType, buffer });
  // The chosen file stages on the message bar; the caption goes in the main message field.
  const chip = page.getByRole('button', { name: `Remove ${name}` });
  await expect(chip).toBeVisible();
  await expect(page.getByText('Send to')).toHaveCount(0);
  await fill(page, `Message ${peer}`, caption);
  await button(page, 'Send').click();
  // A failed send keeps the chip staged (and fails here); a sent file takes it away.
  await expect(chip).toHaveCount(0, { timeout: 30_000 });
}

test('photo, video, Markdown, text and a link card arrive and look right on a phone and a desktop', async ({ browser }) => {
  const article = await startArticleServer();
  try {
    const alice = await newUser(browser, 'alice');
    const bob = await newUser(browser, 'bob', PHONE);
    const cspErrors: string[] = [];
    bob.page.on('console', (m) => {
      if (/Content Security Policy|violates/.test(m.text())) cspErrors.push(m.text().slice(0, 160));
    });

    // An accepted conversation (same steps as the chat test).
    await openNewChat(alice.page);
    await addPerson(alice.page, bob.name);
    await fill(alice.page, `Message ${bob.name}`, 'hi');
    await alice.page.keyboard.press('Enter');
    await bob.page.getByRole('button', { name: /hi/ }).first().click();
    await button(bob.page, 'Accept').click();
    await expect(bob.page.getByRole('textbox', { name: `Message ${alice.name}` })).toBeEnabled();

    // Alice turns on link previews (asks first, as the app does).
    await alice.page.getByRole('button', { name: 'Account' }).click();
    await alice.page.getByRole('menuitem', { name: 'Link previews: off' }).click();
    await button(alice.page, 'Turn on').click();
    await expect(button(alice.page, 'Turn on')).toHaveCount(0);

    // Photo.
    await attach(alice.page, bob.name, 'photo.png', 'image/png', photo, 'from the trail');
    await expect(bob.page.getByLabel('They said: from the trail')).toBeVisible();
    // Opaque PNGs are sent as JPEG (see photo_plan.dart), so the name changes with them.
    await expect(bob.page.getByLabel('Photo photo.jpg')).toBeVisible();

    // Several photos in one message: a grid.
    const grid = ['grid-1.png', 'grid-2.png', 'grid-3.png'];
    const chooser = await chooseKind(alice.page, 'image/png');
    await chooser.setFiles(grid.map((name) => ({ name, mimeType: 'image/png', buffer: photo })));
    for (const name of grid) await expect(alice.page.getByRole('button', { name: `Remove ${name}` })).toBeVisible();
    await expect(alice.page.getByText('Send to')).toHaveCount(0);
    await fill(alice.page, `Message ${bob.name}`, 'three from the walk');
    await button(alice.page, 'Send').click();
    for (const name of grid) await expect(alice.page.getByRole('button', { name: `Remove ${name}` })).toHaveCount(0, { timeout: 30_000 });
    for (const name of grid) await expect(bob.page.getByLabel(`Photo ${name.replace(/\.png$/, '.jpg')}`)).toBeVisible();

    // The viewer on the grid's first picture, while the grid is on screen: light, then dark (the
    // app follows the system setting, which emulateMedia changes).
    mkdirSync(SHOTS, { recursive: true });
    const viewerShot = async (suffix: string) => {
      await bob.page.getByLabel('Photo grid-1.jpg').first().click();
      // The viewer is a dialog with its own Close button (its page counter is not in the accessibility tree).
      await expect(bob.page.getByRole('dialog').getByRole('button', { name: 'Close' })).toBeVisible();
      await bob.page.waitForTimeout(400);
      await bob.page.screenshot({ path: join(SHOTS, `bob-390x844-${suffix}.png`) });
      await bob.page.keyboard.press('Escape');
      await expect(bob.page.getByRole('dialog')).toHaveCount(0);
    };
    await viewerShot('viewer-light');
    await bob.page.emulateMedia({ colorScheme: 'dark' });
    await bob.page.waitForTimeout(600);
    await viewerShot('viewer-dark');
    await bob.page.emulateMedia({ colorScheme: 'light' });
    await expect(bob.page.getByLabel('They said: three from the walk')).toBeVisible();

    // Video: by default it waits for a tap to download (the device rule is off), nothing plays by
    // itself, and once downloaded it plays when asked.
    await attach(alice.page, bob.name, 'clip.webm', 'video/webm', clip, 'a short clip');
    await expect(bob.page.getByLabel('Video clip.webm')).toBeVisible();
    await expect(bob.page.getByRole('button', { name: 'Pause' })).toHaveCount(0);
    await bob.page.getByRole('button', { name: /^Tap to download/ }).click();
    await expect(bob.page.getByRole('button', { name: 'Play' }).last()).toBeVisible({ timeout: 20_000 });
    await bob.page.getByRole('button', { name: 'Play' }).last().click();
    await expect(bob.page.getByRole('button', { name: 'Pause' }).first()).toBeVisible({ timeout: 20_000 });

    // Markdown: rendered, with its code, table and task list; the picture is not fetched.
    await attach(alice.page, bob.name, 'field-guide.md', 'text/markdown', Buffer.from(MARKDOWN), 'the guide');
    await expect(bob.page.getByLabel('Markdown document field-guide.md')).toBeVisible();
    await expect(bob.page.getByText('Field guide', { exact: true })).toBeVisible();
    await expect(bob.page.getByText('Packing', { exact: true })).toBeVisible();
    await expect(bob.page.getByText("void main() => print('hi');")).toBeVisible();
    await expect(bob.page.getByText('Socks')).toBeVisible();
    await expect(bob.page.getByText('Picture from tracker.example.org')).toBeVisible();

    // Text file: a monospace preview with the file's own text.
    await attach(alice.page, bob.name, 'notes.txt', 'text/plain', Buffer.from(NOTE), 'and the notes');
    await expect(bob.page.getByLabel('Text file notes.txt')).toBeVisible();
    await expect(bob.page.getByText('the bridge is closed on sunday')).toBeVisible();

    // A file that is neither a picture, a video nor text: its own card, with its kind's icon.
    await attach(alice.page, bob.name, 'report.pdf', 'application/pdf', Buffer.from('%PDF-1.4\n% fixture\n'), 'the report');
    await expect(bob.page.getByRole('button', { name: /^File report\.pdf,/ })).toBeVisible();

    // A message with a link: its text, then a card with the preview the sender built.
    const link = `${article.base}/article`;
    await fill(alice.page, `Message ${bob.name}`, `read this ${link}`);
    await alice.page.keyboard.press('Enter');
    await expect(bob.page.getByText('Link preview: A short note about the sea').first()).toBeVisible({ timeout: 20_000 });
    await expect(bob.page.getByText('Seaside Notes')).toBeVisible();
    await expect(bob.page.getByLabel(`They said: read this ${link}`)).toBeVisible();

    // Screenshots: the bottom of the chat, then older messages, at phone and desktop widths.
    // Bob receives; Alice sent (her own messages line up on the right).
    for (const [who, page] of [['bob', bob.page], ['alice', alice.page]] as const) {
      for (const [label, size] of [['390x844', PHONE], ['1280x800', DESKTOP]] as const) {
        await page.setViewportSize(size);
        await page.waitForTimeout(800);
        // A narrow window shows the list first: open the chat (a no-op when it is already open).
        const row = page.getByRole('button', { name: new RegExp(who === 'bob' ? alice.name : bob.name) }).first();
        if (await row.isVisible().catch(() => false)) await row.click();
        await page.waitForTimeout(400);
        await page.screenshot({ path: join(SHOTS, `${who}-${label}-1-bottom.png`) });
        await page.mouse.move(size.width / 2, size.height / 2);
        await page.mouse.wheel(0, -650);
        await page.waitForTimeout(600);
        await page.screenshot({ path: join(SHOTS, `${who}-${label}-2-middle.png`) });
        await page.mouse.wheel(0, -650);
        await page.waitForTimeout(600);
        await page.screenshot({ path: join(SHOTS, `${who}-${label}-3-top.png`) });
      }
    }

    // The same chat in dark mode (the app follows the system setting): bob at phone width.
    await bob.page.emulateMedia({ colorScheme: 'dark' });
    await bob.page.setViewportSize(PHONE);
    await bob.page.waitForTimeout(1200);
    await bob.page.screenshot({ path: join(SHOTS, 'bob-390x844-dark-1-bottom.png') });
    await bob.page.mouse.move(PHONE.width / 2, PHONE.height / 2);
    await bob.page.mouse.wheel(0, -650);
    await bob.page.waitForTimeout(600);
    await bob.page.screenshot({ path: join(SHOTS, 'bob-390x844-dark-2-middle.png') });
    await bob.page.emulateMedia({ colorScheme: 'light' });

    expect(cspErrors).toEqual([]);
    expect(foreignRequests, 'the app must never contact a third party').toEqual([]);
    await alice.ctx.close();
    await bob.ctx.close();
  } finally {
    article.close();
  }
});
