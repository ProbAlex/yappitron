import { test, expect, Browser, BrowserContext, Page } from '@playwright/test';
import { mkdirSync } from 'node:fs';
import path from 'node:path';
import { fill, button, signup } from './helpers';

// Read and delivered receipts in the browser: two people, each in their own browser context.
// Ticks are checked through their accessible labels ("Sent", "Delivered", "Read"). Screenshots of
// both sides go to e2e/screenshots/ (git-ignored) so the layout can be looked at after a run.

const SHOTS = path.resolve(__dirname, '..', 'screenshots');

const foreignRequests: string[] = [];

type Person = { ctx: BrowserContext; page: Page; name: string };

/**
 * Sign-up is the known-flaky step (email delivery and the first key setup), so a failed attempt
 * is retried with a fresh account name and a fresh browser context before the test fails.
 */
async function newUser(browser: Browser, label: string, viewport: { width: number; height: number }): Promise<Person> {
  let lastError: unknown;
  for (let attempt = 1; attempt <= 3; attempt++) {
    const name = `e2e${label}${Math.random().toString(36).slice(2, 8)}`;
    const ctx = await browser.newContext({ viewport });
    const page = await ctx.newPage();
    const origin = new URL(process.env.E2E_URL ?? 'http://127.0.0.1:18090').host;
    page.on('request', (r) => {
      const u = new URL(r.url());
      if (u.protocol.startsWith('http') && u.host !== origin) foreignRequests.push(`${label}: ${u.host}`);
    });
    try {
      await signup(page, name);
      return { ctx, page, name };
    } catch (e) {
      lastError = e;
      console.log(`[${label}] sign-up attempt ${attempt} failed (${String(e).split('\n')[0]}), retrying with a new account`);
      await ctx.close();
    }
  }
  throw lastError;
}

/**
 * The message bubble that holds `text`. Flutter labels it "You said: ..." (or "They said: ...") and
 * puts the time in front of it, so the label is matched as a substring.
 */
const bubble = (page: Page, text: string) => page.getByLabel(`You said: ${text}`);

/**
 * A receipt tick. The accessibility tree exposes each tick's label as text (not as an aria-label),
 * so it is found by its exact text.
 */
const tick = (page: Page, label: 'Sent' | 'Delivered' | 'Read') => page.getByText(label, { exact: true });

async function shot(page: Page, file: string) {
  mkdirSync(SHOTS, { recursive: true });
  await page.screenshot({ path: path.join(SHOTS, file), fullPage: false });
}

test.afterEach(() => {
  expect(foreignRequests, 'the app must never contact a third party').toEqual([]);
});

const phone = { width: 390, height: 844 };
const desktop = { width: 1280, height: 800 };

test.describe('phone width', () => {
  test.use({ viewport: phone });
  test.setTimeout(300_000);

  test('Sent, then Delivered when the chat is not open, then Read when it is', async ({ browser }) => {
    const alice = await newUser(browser, 'alice', phone);
    const bob = await newUser(browser, 'bob', phone);
    const text = 'hello bob, it is alice';

    // Alice starts a chat and sends while it is still a request: one tick, nothing back yet.
    await button(alice.page, /New chat/).click();
    await fill(alice.page, 'Their username', bob.name);
    await button(alice.page, 'Start chat').click();
    await fill(alice.page, `Message ${bob.name}`, text);
    await alice.page.keyboard.press('Enter');
    await expect(bubble(alice.page, text)).toBeVisible();
    await expect(tick(alice.page, 'Sent')).toBeVisible();
    await expect(tick(alice.page, 'Delivered')).toHaveCount(0);
    await expect(tick(alice.page, 'Read')).toHaveCount(0);

    // Bob opens the request and accepts. Its chat is open, so the message is also read.
    await bob.page.getByRole('button', { name: new RegExp(text) }).first().click();
    await button(bob.page, 'Accept').click();
    await expect(tick(alice.page, 'Read')).toBeVisible({ timeout: 20_000 });
    await shot(alice.page, 'phone-alice-read.png');

    // Bob goes back to his list (the chat is closed), then Alice sends again: delivered, not read.
    await bob.page.getByRole('button', { name: 'Back' }).first().click().catch(async () => {
      await bob.page.goBack();
    });
    await expect(bob.page.getByText('No conversations yet')).toHaveCount(0);
    await fill(alice.page, `Message ${bob.name}`, 'are you around?');
    await alice.page.keyboard.press('Enter');
    await expect(tick(alice.page, 'Delivered')).toBeVisible({ timeout: 20_000 });
    await shot(alice.page, 'phone-alice-delivered.png');
    await shot(bob.page, 'phone-bob-list.png');

    // Bob opens the chat: Alice's latest message turns Read.
    await bob.page.getByText(alice.name).first().click();
    await expect(bob.page.getByLabel('They said: are you around?')).toBeVisible();
    await expect(tick(alice.page, 'Read')).toBeVisible({ timeout: 20_000 });
    await shot(bob.page, 'phone-bob-chat.png');

    await alice.ctx.close();
    await bob.ctx.close();
  });
});

test.describe('desktop width', () => {
  test.use({ viewport: desktop });
  test.setTimeout(300_000);

  test('two panes: the read mark appears on the sender side with the chat open', async ({ browser }) => {
    const alice = await newUser(browser, 'alice', desktop);
    const bob = await newUser(browser, 'bob', desktop);
    const text = 'can you see this';

    await button(alice.page, /New chat/).click();
    await fill(alice.page, 'Their username', bob.name);
    await button(alice.page, 'Start chat').click();
    await fill(alice.page, `Message ${bob.name}`, text);
    await alice.page.keyboard.press('Enter');
    await expect(tick(alice.page, 'Sent')).toBeVisible();

    await bob.page.getByRole('button', { name: new RegExp(text) }).first().click();
    await button(bob.page, 'Accept').click();
    await expect(tick(alice.page, 'Read')).toBeVisible({ timeout: 20_000 });
    await shot(alice.page, 'desktop-alice.png');
    await shot(bob.page, 'desktop-bob.png');

    await alice.ctx.close();
    await bob.ctx.close();
  });
});
