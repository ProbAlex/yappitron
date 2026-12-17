// Screenshots of the auth, link and device screens at phone and desktop sizes, for visual review.
// Skipped unless E2E_SCREENSHOTS=1. Writes e2e/screenshots/ (git-ignored).
import { test, expect, Browser, Page } from '@playwright/test';
import { readFileSync, existsSync, mkdirSync } from 'node:fs';
import { join } from 'node:path';

test.skip(!process.env.E2E_SCREENSHOTS, 'set E2E_SCREENSHOTS=1 to take the screen screenshots');

const MAIL_FILE = process.env.E2E_MAIL_FILE;
const PASSWORD = 'correct horse battery staple';
const OUT = join(__dirname, '..', 'screenshots');
mkdirSync(OUT, { recursive: true });

const sizes = [
  { label: 'phone', viewport: { width: 390, height: 844 } },
  { label: 'desktop', viewport: { width: 1280, height: 800 } },
];

/** The verification code emailed to `to`, read from the dev mail file. */
async function codeFor(to: string): Promise<string> {
  for (let i = 0; i < 80; i++) {
    if (MAIL_FILE && existsSync(MAIL_FILE)) {
      const mails = readFileSync(MAIL_FILE, 'utf8').trim().split('\n').filter(Boolean)
        .map((l) => JSON.parse(l)).filter((m) => m.to === to);
      if (mails.length) return /(\d{6})/.exec(mails[0].subject)![1];
    }
    await new Promise((r) => setTimeout(r, 100));
  }
  throw new Error(`no email for ${to}`);
}

/** Type into a Flutter text field found by its accessible name (see chat.spec.ts for why). */
async function fill(page: Page, name: string, text: string) {
  const field = page.getByRole('textbox', { name, exact: true });
  await field.waitFor();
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
    if ((await field.inputValue()) === text) return;
    await field.click();
    await page.waitForTimeout(400);
  }
  throw new Error(`could not type into "${name}"`);
}

const button = (page: Page, name: string | RegExp) =>
  page.getByRole('button', { name, exact: typeof name === 'string' });

async function shot(page: Page, label: string, name: string) {
  await page.waitForTimeout(500);
  await page.screenshot({ path: join(OUT, `${label}-${name}.png`) });
}

for (const size of sizes) {
  test.describe(`${size.label} ${size.viewport.width}x${size.viewport.height}`, () => {
    test.use({ viewport: size.viewport });
    // The whole flow (sign-up, a second device, approval) takes several minutes.
    test.setTimeout(300_000);

    test('auth, recovery key, link waiting and devices', async ({ browser }: { browser: Browser }) => {
      const origin = process.env.E2E_URL ?? 'http://127.0.0.1:18165';
      const name = `e2e${size.label}${Math.random().toString(36).slice(2, 8)}`;
      const email = `${name}@example.test`;

      const ctx = await browser.newContext({ viewport: size.viewport });
      const page = await ctx.newPage();
      await page.goto(origin + '/');
      await button(page, 'Log in').waitFor();
      await shot(page, size.label, 'sign-in');

      await button(page, 'Create an account').click();
      await fill(page, 'Email address', email);
      await shot(page, size.label, 'sign-up-email');
      await button(page, 'Send me a code').click();
      await fill(page, 'Verification code', await codeFor(email));
      await shot(page, size.label, 'code');
      await button(page, 'Verify').click();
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

      // A second device of the same account waits for approval.
      const ctx2 = await browser.newContext({ viewport: size.viewport });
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
      await expect(page.getByText('wants to join').first()).toBeVisible();
      await shot(page, size.label, 'devices');
      await page.getByRole('button', { name: 'Review' }).first().click();
      await expect(page.getByText('Codes match: approve').first()).toBeVisible();
      await shot(page, size.label, 'approval');

      await ctx.close();
      await ctx2.close();
    });
  });
}
