import { expect, Page, Browser } from '@playwright/test';
import { readFileSync, existsSync } from 'node:fs';

export const MAIL_FILE = process.env.E2E_MAIL_FILE;
/** Deployed runs: read codes back from Resend (recipients are Resend's own test inboxes). */
export const RESEND_KEY = process.env.E2E_RESEND_KEY;
export const PASSWORD = 'correct horse battery staple';

/** The address a test account signs up with. */
export const emailFor = (username: string) =>
  RESEND_KEY ? `delivered+${username}@resend.dev` : `${username}@example.test`;

async function codeFromFile(to: string): Promise<string | undefined> {
  if (!MAIL_FILE || !existsSync(MAIL_FILE)) return undefined;
  const mails = readFileSync(MAIL_FILE, 'utf8').trim().split('\n').filter(Boolean)
    .map((l) => JSON.parse(l)).filter((m) => m.to === to);
  return mails.length ? /(\d{6})/.exec(mails[mails.length - 1].subject)![1] : undefined;
}

async function codeFromResend(to: string): Promise<string | undefined> {
  const res = await fetch('https://api.resend.com/emails?limit=40', { headers: { authorization: `Bearer ${RESEND_KEY}` } });
  if (!res.ok) return undefined; // Resend allows 2 requests/second; the caller retries
  const { data } = (await res.json()) as { data: { to: string[]; subject: string }[] };
  const mail = data.find((m) => m.to.includes(to));
  return mail ? /code: (\d{6})/.exec(mail.subject)?.[1] : undefined;
}

/** The verification code emailed to `to`. */
export async function codeFor(to: string): Promise<string> {
  for (let i = 0; i < 80; i++) {
    const code = RESEND_KEY ? await codeFromResend(to) : await codeFromFile(to);
    if (code) return code;
    await new Promise((r) => setTimeout(r, RESEND_KEY ? 1500 : 100));
  }
  throw new Error(`no email for ${to}`);
}

/**
 * Type into a Flutter text field found by its accessible name. Flutter focuses (and with
 * `autofocus`, re-creates) its hidden <input> asynchronously, so typed characters can be lost;
 * check the field's value and retry.
 */
export async function fill(page: Page, name: string | RegExp, text: string) {
  const field = page.getByRole('textbox', { name, exact: typeof name === 'string' });
  await field.waitFor();
  // A field that appears with `autofocus` takes focus by itself, and Flutter then attaches its
  // text-input connection a moment later, resetting the DOM input to its own (empty) state.
  // Typing during that window is lost. So: let autofocus finish, otherwise focus it ourselves,
  // then give Flutter a beat to attach before typing.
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
    if ((await field.inputValue().catch(() => text)) === text) return;
    await field.click();
    await page.waitForTimeout(400);
  }
  throw new Error(`could not type into "${name}"`);
}

export const button = (page: Page, name: string | RegExp) =>
  page.getByRole('button', { name, exact: typeof name === 'string' });

/**
 * Opens the "New message" sheet from the compose button in the Chats header. Nothing is created
 * until the first message is sent from the sheet.
 */
export async function openNewChat(page: Page) {
  await button(page, 'New message').click();
  await expect(page.getByRole('textbox', { name: 'Their username', exact: true })).toBeVisible();
}

/** The same sheet, for a group: add two or more people, a name if wanted, then send the first message. */
export async function openNewGroup(page: Page) {
  await openNewChat(page);
}

/** Adds one person to the open sheet with Enter. The composer then reads "Message <name>". */
export async function addPerson(page: Page, name: string) {
  await fill(page, 'Their username', name);
  await page.keyboard.press('Enter');
  await expect(page.getByRole('textbox', { name: `Message ${name}`, exact: true })).toBeVisible();
}

/**
 * Type the emailed code and press Verify, until the sign-up form appears. `beforeVerify` runs
 * with the code typed in (screenshots use it).
 */
export async function enterCode(page: Page, email: string, beforeVerify: () => Promise<void>) {
  const code = await codeFor(email);
  // Flutter web re-attaches a freshly shown field to its own (empty) state a moment after the
  // field gets focus. A code typed in that window reads back correctly from the DOM and is then
  // wiped, so the server sees an empty code. The page shows the refusal: type the code again
  // (a code survives 5 attempts).
  const username = page.getByRole('textbox', { name: 'Username', exact: true });
  for (let attempt = 0; attempt < 3; attempt++) {
    await fill(page, 'Verification code', code);
    if (attempt === 0) await beforeVerify();
    await button(page, 'Verify').click();
    try {
      await username.waitFor({ timeout: 6000 });
      return;
    } catch {
      // refused: try again
    }
  }
}

export async function acceptTerms(page: Page) {
  const box = page.getByRole('checkbox', { name: /Terms of Use/i });
  if (await box.isVisible().catch(() => false)) {
    if (!(await box.isChecked().catch(() => false))) {
      await box.click();
    }
    await expect(box).toBeChecked();
  }
}

export async function signup(page: Page, username_: string) {
  const email = emailFor(username_);
  await page.goto('/');
  await button(page, 'Create an account').click();
  await fill(page, 'Email address', email);
  await acceptTerms(page);
  await button(page, 'Send me a code').click();
  await enterCode(page, email, async () => {});
  await fill(page, 'Username', username_);
  await fill(page, 'Password', PASSWORD);
  await fill(page, 'Repeat password', PASSWORD);
  await acceptTerms(page);
  await button(page, 'Create account').click();
  // The first device of a new account is shown its recovery key exactly once and must confirm it
  // was saved before going on.
  await expect(page.getByText('Save your recovery key').first()).toBeVisible();
  await page.getByRole('checkbox', { name: 'I have saved my recovery key' }).click();
  await button(page, 'Continue').click();
  // Signed in: the home screen shows the empty state.
  await expect(page.getByText('No conversations yet').first()).toBeVisible();
}

