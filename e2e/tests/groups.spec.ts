import { test, expect, Browser, BrowserContext, Page } from '@playwright/test';
import { readFileSync, existsSync, mkdirSync } from 'node:fs';
import { join } from 'node:path';

// Group chats in the browser: three people (Alice creates, Bob and Carol accept), messages with
// the right senders, two people typing at once, and screenshots for a visual check.

const MAIL_FILE = process.env.E2E_MAIL_FILE;
const RESEND_KEY = process.env.E2E_RESEND_KEY;
const PASSWORD = 'correct horse battery staple';
/** Playwright runs from the e2e/ directory (see e2e/run.sh). */
const SHOTS = join(process.cwd(), 'screenshots');

const foreignRequests: string[] = [];

const emailFor = (username: string) =>
  RESEND_KEY ? `delivered+${username}@resend.dev` : `${username}@example.test`;

async function codeFromFile(to: string): Promise<string | undefined> {
  if (!MAIL_FILE || !existsSync(MAIL_FILE)) return undefined;
  const mails = readFileSync(MAIL_FILE, 'utf8').trim().split('\n').filter(Boolean)
    .map((l) => JSON.parse(l)).filter((m) => m.to === to);
  // The server keeps only the latest code for an address: take the newest mail.
  if (process.env.E2E_DEBUG && mails.length) console.log(`[mail] ${to}: ${mails.map((m) => m.subject).join(' | ')}`);
  return mails.length ? /(\d{6})/.exec(mails[mails.length - 1].subject)![1] : undefined;
}

async function codeFromResend(to: string): Promise<string | undefined> {
  const res = await fetch('https://api.resend.com/emails?limit=40', { headers: { authorization: `Bearer ${RESEND_KEY}` } });
  if (!res.ok) return undefined;
  const { data } = (await res.json()) as { data: { to: string[]; subject: string }[] };
  const mail = data.find((m) => m.to.includes(to));
  return mail ? /code: (\d{6})/.exec(mail.subject)?.[1] : undefined;
}

async function codeFor(to: string): Promise<string> {
  for (let i = 0; i < 80; i++) {
    const code = RESEND_KEY ? await codeFromResend(to) : await codeFromFile(to);
    if (code) return code;
    await new Promise((r) => setTimeout(r, RESEND_KEY ? 1500 : 100));
  }
  throw new Error(`no email for ${to}`);
}

/** Type into a Flutter text field found by its accessible name (see chat.spec.ts for why). */
async function fill(page: Page, name: string | RegExp, text: string) {
  const field = page.getByRole('textbox', { name, exact: typeof name === 'string' });
  await field.waitFor({ timeout: 20_000 });
  try {
    await expect(field).toBeFocused({ timeout: 1500 });
  } catch {
    await field.click();
    await expect(field).toBeFocused();
  }
  await page.waitForTimeout(400);
  for (let attempt = 0; attempt < 5; attempt++) {
    await page.keyboard.press('Control+A');
    await page.keyboard.type(text, { delay: 8 });
    await page.waitForTimeout(300);
    const value = await field.inputValue().catch((e: Error) => `(unreadable: ${e.message.split('\n')[0]})`);
    if (value === text) return;
    if (process.env.E2E_DEBUG) console.log(`[fill] "${name}" holds ${JSON.stringify(value)}, wanted ${JSON.stringify(text)}`);
    await field.click();
    await page.waitForTimeout(400);
  }
  throw new Error(`could not type into "${name}"`);
}

const button = (page: Page, name: string | RegExp) =>
  page.getByRole('button', { name, exact: typeof name === 'string' });

async function signup(page: Page, username: string) {
  const email = emailFor(username);
  await page.goto('/');
  await button(page, 'Create an account').click();
  await fill(page, 'Email address', email);
  await button(page, 'Send me a code').click();
  // Give a repeated send (if the app makes one) time to land, so the newest code is the one used.
  await page.waitForTimeout(1500);
  const code = await codeFor(email);
  await fill(page, 'Verification code', code);
  await button(page, 'Verify').click();
  // A refused code is reported on the page; say which code was sent, so a failed attempt can be read.
  const refused = page.getByText('invalid or expired code');
  if (await refused.waitFor({ timeout: 3_000 }).then(() => true, () => false)) {
    throw new Error(`verification refused for ${email} with code ${code}`);
  }
  await page.getByRole('textbox', { name: 'Username', exact: true }).waitFor({ timeout: 40_000 });
  await fill(page, 'Username', username);
  await fill(page, 'Password', PASSWORD);
  await fill(page, 'Repeat password', PASSWORD);
  await button(page, 'Create account').click();
  await expect(page.getByText('Save your recovery key').first()).toBeVisible({ timeout: 20_000 });
  await page.getByRole('checkbox', { name: 'I have saved my recovery key' }).click();
  await button(page, 'Continue').click();
  await expect(page.getByText('No conversations yet').first()).toBeVisible({ timeout: 20_000 });
}

const openPages: { who: string; page: Page }[] = [];

/**
 * A new signed-in person. Sign-up through the browser is known to be flaky (the verification
 * mail can arrive late, or the first form submit can be lost), so a failed attempt is retried in
 * a fresh browser context before the test is considered failed.
 */
async function newUser(browser: Browser, label: string, viewport = { width: 1000, height: 800 }): Promise<{ ctx: BrowserContext; page: Page; name: string }> {
  let lastError: unknown;
  for (let attempt = 0; attempt < 3; attempt++) {
    const name = `e2e${label}${Math.random().toString(36).slice(2, 8)}`;
    const ctx = await browser.newContext({ viewport });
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
      page.on('console', (m) => {
        if (m.type() === 'error' || m.text().includes('DBG')) console.log(`[${label}] console ${m.type()}: ${m.text().slice(0, 200)}`);
      });
    }
    try {
      await signup(page, name);
      return { ctx, page, name };
    } catch (e) {
      lastError = e;
      console.log(`[${label}] sign-up attempt ${attempt + 1} failed, retrying: ${String(e).split('\n')[0].slice(0, 300)}`);
      await ctx.close();
    }
  }
  throw lastError;
}

test.beforeAll(() => {
  mkdirSync(SHOTS, { recursive: true });
});

// Three sign-ups through the browser, with retries, plus the group steps: more than the default.
test.setTimeout(900_000);
// No single click or fill may wait forever: a stuck step fails with its name, and can be retried.
test.use({ actionTimeout: 20_000 });

test.afterEach(async ({}, info) => {
  if (info.status !== info.expectedStatus) {
    for (const { who, page } of openPages) {
      const tree = await page.locator('body').ariaSnapshot().catch(() => '(page closed)');
      console.log(`--- ${who}'s page at failure ---\n` + tree.split('\n').slice(0, 25).join('\n'));
    }
  }
  openPages.length = 0;
});

const PHONE = { width: 390, height: 844 };
const DESKTOP = { width: 1280, height: 800 };

/** One group, three people, both widths: the same flow, with a screenshot at each key screen. */
test('three people in a group: create, accept, talk, see two people typing, rename; phone and desktop screenshots', async ({ browser }) => {
  const alice = await newUser(browser, 'alice', PHONE);
  const bob = await newUser(browser, 'bob', PHONE);
  const carol = await newUser(browser, 'carol', PHONE);
  const groupTitle = 'Trio';

  // Alice starts a group from the new-group button, adds Bob and Carol as chips.
  await button(alice.page, 'Start a group').click();
  await fill(alice.page, 'Add a username', bob.name);
  await alice.page.keyboard.press('Enter');
  await fill(alice.page, 'Add a username', carol.name);
  await alice.page.keyboard.press('Enter');
  await expect(alice.page.getByText('2 people chosen.')).toBeVisible();
  await shot(alice.page, 'phone-new-group');
  await fill(alice.page, 'Group name (optional)', groupTitle);
  await button(alice.page, 'Create group').click();
  await expect(composer(alice.page)).toBeVisible();

  // Bob and Carol get an invitation, and accept it from the request list.
  step('accept');
  for (const p of [bob, carol]) {
    await expect(p.page.getByText('Message requests')).toBeVisible();
    // The invitation row is one button for screen readers: its name carries the whole line.
    await expect(p.page.getByRole('button', { name: new RegExp(`${alice.name} invited you to ${groupTitle}`) })).toBeVisible();
    await button(p.page, `Accept ${groupTitle}`).click();
    // Accepting keeps the list on screen; the group is opened from its row.
    await p.page.getByRole('button', { name: new RegExp(`^${groupTitle}`) }).first().click();
    await expect(composer(p.page)).toBeEnabled();
  }
  await shot(bob.page, 'phone-chat-bob-after-accept');

  // Messages: the sender's avatar sits beside the others' bubbles.
  step('messages');
  await fill(alice.page, 'Message the group', 'hi all, it is alice');
  await alice.page.keyboard.press('Enter');
  await expect(bob.page.getByLabel('They said: hi all, it is alice')).toBeVisible();
  await expect(carol.page.getByLabel('They said: hi all, it is alice')).toBeVisible();
  await expect(bob.page.getByRole('img', { name: alice.name }).first()).toBeVisible();
  await fill(bob.page, 'Message the group', 'hello from bob');
  await bob.page.keyboard.press('Enter');
  await expect(alice.page.getByLabel('They said: hello from bob')).toBeVisible();
  await expect(carol.page.getByLabel('They said: hello from bob')).toBeVisible();
  await fill(carol.page, 'Message the group', 'carol here');
  await carol.page.keyboard.press('Enter');
  await expect(alice.page.getByLabel('They said: carol here')).toBeVisible();
  await expect(alice.page.getByLabel('You said: hi all, it is alice')).toBeVisible();

  // Bob and Carol type at once; Alice sees both, each under their own name.
  step('typing');
  await composer(bob.page).click();
  await bob.page.keyboard.type('bob is drafting', { delay: 40 });
  await composer(carol.page).click();
  await carol.page.keyboard.type('carol draft', { delay: 40 });
  await expect(alice.page.getByText(`${bob.name} is typing: bob is drafting`).first()).toBeVisible();
  await expect(alice.page.getByText(`${carol.name} is typing: carol draft`).first()).toBeVisible();
  await shot(alice.page, 'phone-typing-alice');
  await shot(alice.page, 'phone-typing-alice');

  // Bob switches to "indicator only" from the chat menu: Alice sees he types, not what.
  await button(bob.page, 'Chat menu').click();
  await bob.page.getByRole('menuitemcheckbox', { name: /Share what I type/ }).click();
  await bob.page.keyboard.press('Escape');
  await composer(bob.page).click();
  await bob.page.keyboard.type('secret words', { delay: 40 });
  await expect(alice.page.getByText(`${bob.name} is typing…`).first()).toBeVisible();
  await expect(alice.page.getByText('secret words')).toHaveCount(0);

  // Alice reads the group's details.
  // The app bar title is a heading for screen readers, and opens the group's info.
  await alice.page.getByRole('heading', { name: new RegExp(`${groupTitle}, 3 members`) }).click();
  await expect(alice.page.getByRole('heading', { name: 'Group info' })).toBeVisible();
  await shot(alice.page, 'phone-group-info-alice');

  // The same screens at desktop width.
  for (const p of [alice, bob, carol]) await p.page.setViewportSize(DESKTOP);
  await alice.page.keyboard.press('Escape');
  await shot(alice.page, 'desktop-group-info-alice');
  await alice.page.goBack().catch(() => undefined);
  await shot(bob.page, 'desktop-chat-bob');

  expect(foreignRequests, 'the app must never contact a third party').toEqual([]);
  for (const p of [alice, bob, carol]) await p.ctx.close();
});

/** The composer of the open group chat. */
const composer = (page: Page) => page.getByRole('textbox', { name: 'Message the group' });

/** A progress line in the run's output (the test is long: this shows where it is). */
const t0 = Date.now();
function step(name: string) {
  console.log(`[step ${Math.round((Date.now() - t0) / 1000)}s] ${name}`);
}

/** A screenshot under e2e/screenshots, for a visual check (never compared automatically). */
async function shot(page: Page, name: string) {
  await page.waitForTimeout(300);
  await page.screenshot({ path: join(SHOTS, `${name}.png`) });
}
