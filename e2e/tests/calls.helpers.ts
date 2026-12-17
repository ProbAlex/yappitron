// Helpers for the call specs. Copied from chat.spec.ts on purpose (the chat spec is shared with
// other work); the two must stay in step if the sign-up flow changes.
import { expect, Browser, BrowserContext, Page } from '@playwright/test';
import { readFileSync, existsSync } from 'node:fs';
import { openNewChat } from './helpers';

const MAIL_FILE = process.env.E2E_MAIL_FILE;
const RESEND_KEY = process.env.E2E_RESEND_KEY;
export const PASSWORD = 'correct horse battery staple';

const emailFor = (username: string) => (RESEND_KEY ? `delivered+${username}@resend.dev` : `${username}@example.test`);

async function codeFromFile(to: string): Promise<string | undefined> {
  if (!MAIL_FILE || !existsSync(MAIL_FILE)) return undefined;
  const mails = readFileSync(MAIL_FILE, 'utf8').trim().split('\n').filter(Boolean)
    .map((l) => JSON.parse(l)).filter((m) => m.to === to);
  return mails.length ? /(\d{6})/.exec(mails[mails.length - 1].subject)![1] : undefined;
}

async function codeFor(to: string): Promise<string> {
  for (let i = 0; i < 80; i++) {
    const code = await codeFromFile(to);
    if (code) return code;
    await new Promise((r) => setTimeout(r, 100));
  }
  throw new Error(`no email for ${to}`);
}

/** Types into a Flutter text field found by its accessible name (see chat.spec.ts). */
export async function fill(page: Page, name: string | RegExp, text: string) {
  const field = page.getByRole('textbox', { name, exact: typeof name === 'string' });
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
    if ((await field.inputValue().catch(() => text)) === text) return;
    await field.click();
    await page.waitForTimeout(400);
  }
  throw new Error(`could not type into "${name}"`);
}

export const button = (page: Page, name: string | RegExp) =>
  page.getByRole('button', { name, exact: typeof name === 'string' });

/** A control that can be a toggle (Flutter exposes toggled buttons as switches). */
export const control = (page: Page, name: string | RegExp) =>
  page.getByRole('switch', { name, exact: typeof name === 'string' }).or(button(page, name));

/**
 * Whether [text] is on screen. Flutter merges a text into its parent's accessible name, so
 * getByText cannot find it: read the accessibility tree instead.
 */
export async function expectSeen(page: Page, text: string, timeout = 30_000) {
  await expect
    .poll(async () => (await page.locator('body').ariaSnapshot()).includes(text), { timeout, message: `"${text}" on screen` })
    .toBe(true);
}

/**
 * A call tile with this name and state, e.g. "bob, camera on, microphone off" (see participant_tile.dart).
 * Flutter merges all the tiles into one accessibility line ("bob, microphone off alice You, camera on,
 * microphone on"), so the states are matched only when they follow this name directly, in the tile's
 * own vocabulary. That keeps another tile's "microphone on" from satisfying this one.
 */
export async function expectTile(page: Page, name: string, state: string, timeout = 30_000) {
  const tile = new RegExp(`${name}(?:, (?:shared screen|sharing screen|camera on|microphone on|microphone off|speaking))*?, ${state}`);
  await expect
    .poll(async () => tile.test(await page.locator('body').ariaSnapshot()), { timeout, message: `tile "${name}" with "${state}"` })
    .toBe(true);
}

export async function expectGone(page: Page, text: string, timeout = 20_000) {
  await expect
    .poll(async () => (await page.locator('body').ariaSnapshot()).includes(text), { timeout, message: `"${text}" gone` })
    .toBe(false);
}

async function signup(page: Page, username: string) {
  const email = emailFor(username);
  await page.goto('/');
  await button(page, 'Create an account').click();
  await fill(page, 'Email address', email);
  await button(page, 'Send me a code').click();
  await fill(page, 'Verification code', await codeFor(email));
  await button(page, 'Verify').click();
  await fill(page, 'Username', username);
  await fill(page, 'Password', PASSWORD);
  await fill(page, 'Repeat password', PASSWORD);
  await button(page, 'Create account').click();
  await expect(page.getByText('Save your recovery key').first()).toBeVisible();
  await page.getByRole('checkbox', { name: 'I have saved my recovery key' }).click();
  await button(page, 'Continue').click();
  await expect(page.getByText('No conversations yet').first()).toBeVisible();
}

/** Media is granted up front and a page-side recorder sees every peer connection and E2EE worker. */
const RECORDER = `(() => {
  window.__pcs = [];
  window.__workers = [];
  const RTC = window.RTCPeerConnection;
  if (RTC) {
    window.RTCPeerConnection = class extends RTC {
      constructor(...a) { super(...a); window.__pcs.push(this); }
    };
  }
  const W = window.Worker;
  window.Worker = class extends W {
    constructor(url, opts) { super(url, opts); window.__workers.push(String(url)); }
  };
})();`;

export type Person = { ctx: BrowserContext; page: Page; name: string };

export async function person(browser: Browser, label: string, origin: string): Promise<Person> {
  const name = `e2e${label}${Math.random().toString(36).slice(2, 8)}`;
  const ctx = await browser.newContext({ viewport: { width: 1280, height: 800 } });
  await ctx.grantPermissions(['camera', 'microphone'], { origin });
  await ctx.addInitScript(RECORDER);
  const page = await ctx.newPage();
  page.on('pageerror', (e) => console.log(`[${label}] PAGE ERROR: ${e.message}`));
  page.on('console', (m) => { if (m.type() === 'error' || m.type() === 'warning') console.log(`[${label}] console ${m.type()}: ${m.text().slice(0, 300)}`); });
  await signup(page, name);
  return { ctx, page, name };
}

/** Accepts a chat request from [from]: [from] writes first, then [to] opens the request and accepts. */
export async function acceptChat(from: Person, to: Person, firstLine: string) {
  await openNewChat(from.page);
  await fill(from.page, 'Their username', to.name);
  await button(from.page, 'Start chat').click();
  await fill(from.page, `Message ${to.name}`, firstLine);
  await from.page.keyboard.press('Enter');
  await expect(to.page.getByRole('button', { name: new RegExp(firstLine) }).first()).toBeVisible({ timeout: 30_000 });
  await to.page.getByRole('button', { name: new RegExp(firstLine) }).first().click();
  await button(to.page, 'Accept').click();
  await expect(to.page.getByRole('textbox', { name: `Message ${from.name}` })).toBeEnabled();
}

/** Opens the chat with [other] from the home list. */
export async function openChat(p: Person, other: string) {
  await p.page.getByRole('button', { name: new RegExp(other) }).first().click();
  await expect(p.page.getByRole('textbox', { name: `Message ${other}` })).toBeVisible();
}

/** The call's media as the page sees it: every <video> with its size, and the peer connections' inbound video/audio. */
export async function mediaReport(page: Page) {
  return page.evaluate(async () => {
    const videos = Array.from(document.querySelectorAll('video')).map((v) => ({
      w: v.videoWidth,
      h: v.videoHeight,
      paused: v.paused,
      ready: v.readyState,
    }));
    const inbound: { kind: string; framesDecoded: number; bytesReceived: number }[] = [];
    for (const pc of (window as any).__pcs as RTCPeerConnection[]) {
      const stats = await pc.getStats();
      stats.forEach((s: any) => {
        if (s.type === 'inbound-rtp') {
          inbound.push({ kind: s.kind, framesDecoded: s.framesDecoded ?? 0, bytesReceived: s.bytesReceived ?? 0 });
        }
      });
    }
    return { videos, inbound, workers: ((window as any).__workers as string[]).filter((u) => u.includes('e2ee')).length };
  });
}
