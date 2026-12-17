// Screenshots of the auth, link and device screens at phone and desktop sizes, for visual review.
// Skipped unless E2E_SCREENSHOTS=1. Writes e2e/screenshots/ (git-ignored).
import { test, expect, Browser, Page } from '@playwright/test';
import { mkdirSync } from 'node:fs';
import { join } from 'node:path';
import { PASSWORD, emailFor, enterCode, fill, button, openNewChat } from './helpers';
import { person } from './calls.helpers';

test.skip(!process.env.E2E_SCREENSHOTS, 'set E2E_SCREENSHOTS=1 to take the screen screenshots');

const OUT = join(__dirname, '..', 'screenshots');
// E2E_SCHEME=dark takes the same shots in dark mode; the file names get a -dark suffix.
const SCHEME = (process.env.E2E_SCHEME === 'dark' ? 'dark' : 'light') as 'light' | 'dark';
const SUFFIX = SCHEME === 'dark' ? '-dark' : '';
mkdirSync(OUT, { recursive: true });

const sizes = [
  { label: 'phone', viewport: { width: 390, height: 844 } },
  { label: 'desktop', viewport: { width: 1280, height: 800 } },
];

async function shot(page: Page, label: string, name: string) {
  await page.waitForTimeout(500);
  await page.screenshot({ path: join(OUT, `${label}-${name}${SUFFIX}.png`) });
}

for (const size of sizes) {
  test.describe(`${size.label} ${size.viewport.width}x${size.viewport.height}`, () => {
    test.use({ viewport: size.viewport });
    // The whole flow (sign-up, a second device, approval) takes several minutes.
    test.setTimeout(300_000);

    test('auth, recovery key, link waiting and devices', async ({ browser }: { browser: Browser }) => {
      const origin = process.env.E2E_URL ?? 'http://127.0.0.1:18165';
      const name = `e2e${size.label}${Math.random().toString(36).slice(2, 8)}`;
      const email = emailFor(name);

      const ctx = await browser.newContext({ viewport: size.viewport, colorScheme: SCHEME });
      const page = await ctx.newPage();
      await page.goto(origin + '/');
      await button(page, 'Log in').waitFor();
      await shot(page, size.label, 'sign-in');

      await button(page, 'Create an account').click();
      await fill(page, 'Email address', email);
      await shot(page, size.label, 'sign-up-email');
      await button(page, 'Send me a code').click();
      await enterCode(page, email, () => shot(page, size.label, 'code'));
      await fill(page, 'Username', name);
      await fill(page, 'Password', 'short');
      await shot(page, size.label, 'password');
      await fill(page, 'Password', PASSWORD);
      await fill(page, 'Repeat password', PASSWORD);
      await button(page, 'Create account').click();

      await expect(page.getByText('Save your recovery key').first()).toBeVisible();
      await shot(page, size.label, 'recovery-key');
      await page.getByRole('checkbox', { name: 'I have saved my recovery key' }).click();
      await button(page, 'Continue').click();
      await expect(page.getByText('No conversations yet').first()).toBeVisible();
      await shot(page, size.label, 'chat-list');

      // A second device of the same account waits for approval.
      const ctx2 = await browser.newContext({ viewport: size.viewport, colorScheme: SCHEME });
      const second = await ctx2.newPage();
      await second.goto(origin + '/');
      await button(second, 'Log in').waitFor();
      await fill(second, 'Username', name);
      await fill(second, 'Password', PASSWORD);
      await button(second, 'Log in').click();
      await expect(second.getByText('Approve this device').first()).toBeVisible();
      await shot(second, size.label, 'link-waiting');

      // The first device sees the request in its devices screen and opens the approval review.
      await page.getByRole('button', { name: 'Account' }).click();
      await page.getByRole('menuitem', { name: /^Devices/ }).click();
      await expect(page.getByRole('group', { name: /wants to join/ })).toBeVisible();
      await shot(page, size.label, 'devices');
      await page.getByRole('button', { name: 'Review' }).first().click();
      await expect(page.getByRole('button', { name: /Codes match: approve/ })).toBeVisible();
      await shot(page, size.label, 'approval');

      // Settings, last so the flow above is never affected. Best effort: a missing screenshot is not a failure.
      try {
        await page.reload();
        await page.getByRole('button', { name: 'Account' }).click();
        await page.getByRole('menuitem', { name: 'Settings' }).click();
        await expect(page.getByText('Appearance').first()).toBeVisible({ timeout: 15_000 });
        await shot(page, size.label, 'settings');
        await page.getByRole('button', { name: /^Appearance\b/ }).click({ force: true });
        await expect(page.getByText('Accent colour').first()).toBeVisible({ timeout: 15_000 });
        await shot(page, size.label, 'appearance');
        if (size.label === 'phone') await button(page, 'Back').click({ force: true });
        await page.getByRole('button', { name: /^Media\b/ }).click({ force: true });
        await expect(page.getByText('Photo quality').first()).toBeVisible({ timeout: 15_000 });
        await shot(page, size.label, 'chats-media');
      } catch (err) {
        console.warn('settings screenshot skipped:', err);
      }

      await ctx.close();
      await ctx2.close();
    });
  });
}

// The chat list with chats in it: Alice starts three chats, and Eve writes first, so she has a
// message request. One page, resized from phone to desktop, so the people sign up only once.
test.describe('chat list with chats', () => {
  test.setTimeout(900_000);

  test('four or more chats, phone then desktop', async ({ browser }: { browser: Browser }) => {
    const origin = process.env.E2E_URL ?? 'http://127.0.0.1:18165';
    const alice = await person(browser, 'ali', origin);
    const bob = await person(browser, 'bob', origin);
    const cy = await person(browser, 'cy', origin);
    const dee = await person(browser, 'dee', origin);
    const eve = await person(browser, 'eve', origin);
    try {
      const a = alice.page;
      await a.emulateMedia({ colorScheme: SCHEME });
      for (const [who, line] of [
        [bob, 'dinner tonight?'],
        [cy, 'the photos are up'],
        [dee, 'running late, sorry'],
      ] as const) {
        await openNewChat(a);
        await fill(a, 'Their username', who.name);
        await button(a, 'Start chat').click();
        await fill(a, `Message ${who.name}`, line);
        await a.keyboard.press('Enter');
        await expect(a.getByLabel(`You said: ${line}`)).toBeVisible();
        await a.reload();
      }

      await openNewChat(eve.page);
      await fill(eve.page, 'Their username', alice.name);
      await button(eve.page, 'Start chat').click();
      await fill(eve.page, `Message ${alice.name}`, 'are you free this weekend?');
      await eve.page.keyboard.press('Enter');
      await a.reload();
      await expect(a.getByText('Message requests')).toBeVisible({ timeout: 60_000 });
      for (const who of [bob, cy, dee]) {
        await expect(a.getByRole('button', { name: new RegExp(who.name) }).first()).toBeVisible();
      }

      await a.setViewportSize(sizes[0].viewport);
      await a.reload();
      await expect(a.getByText('Message requests')).toBeVisible();
      await shot(a, 'phone', 'chats');

      await a.setViewportSize(sizes[1].viewport);
      await a.reload();
      await expect(a.getByText('Message requests')).toBeVisible();
      await shot(a, 'desktop', 'chats');

      // The same list in dark mode, at phone width (one run takes both schemes).
      await a.setViewportSize(sizes[0].viewport);
      await a.emulateMedia({ colorScheme: 'dark' });
      await a.reload();
      await expect(a.getByText('Message requests')).toBeVisible();
      await a.waitForTimeout(500);
      await a.screenshot({ path: join(OUT, 'phone-chats-dark.png') });
    } finally {
      for (const p of [alice, bob, cy, dee, eve]) await p.ctx.close();
    }
  });
});
