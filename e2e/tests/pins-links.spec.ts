// Pinned messages and clickable links in a chat: the message menu pins a message, the bar and
// sheet jump to pins, pins survive a reload and unpinning removes the bar. A link in message text
// opens the confirmation dialog on a real click. Screenshots with E2E_SCREENSHOTS=1 go to
// e2e/screenshots/.
import { test, expect, type Browser, type Page, type Locator } from '@playwright/test';
import { mkdirSync } from 'node:fs';
import { join } from 'node:path';
import { addPerson, button, fill, openNewChat, signup } from './helpers';

const SHOTS = process.env.E2E_SCREENSHOTS === '1';
const SHOT_DIR = join(__dirname, '..', 'screenshots');

async function shot(page: Page, name: string) {
  if (!SHOTS) return;
  mkdirSync(SHOT_DIR, { recursive: true });
  await page.waitForTimeout(400);
  await page.screenshot({ path: join(SHOT_DIR, name) });
}

async function person(browser: Browser, label: string) {
  const ctx = await browser.newContext({ viewport: { width: 390, height: 844 } });
  const page = await ctx.newPage();
  const name = `e2e${label}${Math.random().toString(36).slice(2, 8)}`;
  await signup(page, name);
  return { ctx, page, name };
}

/** A long press on the centre of [loc]: held for one second for Flutter web's pointer debounce. */
async function longPress(page: Page, loc: Locator) {
  await expect(loc).toBeVisible();
  const box = await loc.boundingBox();
  if (!box) throw new Error('missing bounding box');
  await page.mouse.move(box.x + box.width / 2, box.y + box.height / 2);
  await page.mouse.down();
  await page.waitForTimeout(1000);
  await page.mouse.up();
}

async function openActions(page: Page, label: string) {
  await longPress(page, page.getByLabel(label));
  await expect(button(page, 'Delete for me')).toBeVisible();
}

async function inViewport(page: Page, loc: Locator) {
  const box = await loc.boundingBox();
  const vp = page.viewportSize();
  if (!box || !vp) return false;
  return box.y + box.height > 0 && box.y < vp.height && box.x + box.width > 0 && box.x < vp.width;
}

const snippet = 'look at https://example.com/path';
const link = 'https://example.com/path';
const second = 'second pinned message';

test('pins add a bar and sheet, survive reload, unpin removes the bar, and links open on click', async ({ browser }) => {
  test.setTimeout(300_000);
  const alice = await person(browser, 'pinsa');
  const bob = await person(browser, 'pinsb');
  try {
    const a = alice.page;
    const b = bob.page;
    await openNewChat(a);
    await addPerson(a, bob.name);
    await fill(a, `Message ${bob.name}`, snippet);
    await a.keyboard.press('Enter');
    await expect(a.getByLabel(`You said: ${snippet}`)).toBeVisible();
    await b.getByRole('button', { name: /look at https/ }).first().click();
    await button(b, 'Accept').click();
    await expect(b.getByLabel(`They said: ${snippet}`)).toBeVisible();

    // Pin Alice's message through the long-press menu. The bar and the pin mark appear.
    await openActions(b, `They said: ${snippet}`);
    await button(b, 'Pin message').click();
    const bar = button(b, new RegExp(`Pinned message from ${alice.name}: look at https://example\\.com/path`));
    await expect(bar).toBeVisible();
    await expect(b.getByText(/^Pinned\b/).first()).toBeVisible();
    await shot(b, 'pins-phone-light.png');

    // Some later messages push the pinned message off the screen.
    for (let i = 0; i < 8; i++) {
      await fill(
        a,
        `Message ${bob.name}`,
        `filler ${i}: this message is long enough to wrap over a few lines on a phone so the pinned one scrolls away`,
      );
      await a.keyboard.press('Enter');
    }

    // Reload: the pin is still there from the saved conversation, and the bar jumps back to it.
    await b.reload();
    const row = b.getByRole('button', { name: new RegExp(alice.name) }).first();
    await expect(row).toBeVisible();
    await row.click();
    await expect(bar).toBeVisible();
    await bar.click();
    await expect
      .poll(() => inViewport(b, b.getByLabel(`They said: ${snippet}`)), { timeout: 10_000 })
      .toBe(true);
    await b.waitForTimeout(500);

    // Dark and desktop screenshots of the bar with a pin.
    await b.emulateMedia({ colorScheme: 'dark' });
    await shot(b, 'pins-phone-dark.png');
    await b.emulateMedia({ colorScheme: 'light' });
    await b.setViewportSize({ width: 1280, height: 800 });
    await shot(b, 'pins-desktop-light.png');
    await b.emulateMedia({ colorScheme: 'dark' });
    await shot(b, 'pins-desktop-dark.png');
    await b.emulateMedia({ colorScheme: 'light' });
    await b.setViewportSize({ width: 390, height: 844 });
    await b.waitForTimeout(500);

    // Alice sends a second message; Bob scrolls down to it and pins it too.
    await fill(a, `Message ${bob.name}`, second);
    await a.keyboard.press('Enter');
    await expect(a.getByLabel(`You said: ${second}`)).toBeVisible();
    await b.mouse.move(195, 420);
    await b.mouse.wheel(0, 5000);
    await expect(b.getByLabel(`They said: ${second}`)).toBeVisible({ timeout: 15_000 });
    await openActions(b, `They said: ${second}`);
    await button(b, 'Pin message').click();
    await expect(button(b, /2 pinned/)).toBeVisible();
    await expect(button(b, new RegExp(`Pinned message from ${alice.name}: ${second}`))).toBeVisible();
    await expect(b.getByText(/^Pinned\b/).first()).toBeVisible();
    await shot(b, 'pins-two-phone-light.png');

    // The count button opens the sheet; tapping the row for the older pin jumps to it.
    await button(b, /2 pinned/).click();
    await expect(b.getByText('Pinned messages', { exact: true })).toBeVisible();
    const firstRow = button(b, new RegExp(`${alice.name}, look at https://example\\.com/path`));
    await expect(firstRow).toBeVisible();
    await expect(button(b, new RegExp(`${alice.name}, ${second}`))).toBeVisible();
    await shot(b, 'pins-sheet-phone-light.png');
    await firstRow.click();
    await expect(b.getByText('Pinned messages', { exact: true })).toHaveCount(0);
    await expect
      .poll(() => inViewport(b, b.getByLabel(`They said: ${snippet}`)), { timeout: 10_000 })
      .toBe(true);
    await b.waitForTimeout(500);

    // The bar shows the newest pin; tapping it jumps to the second message.
    const barSecond = button(b, new RegExp(`Pinned message from ${alice.name}: ${second}`));
    await expect(barSecond).toBeVisible();
    await barSecond.click();
    await expect
      .poll(() => inViewport(b, b.getByLabel(`They said: ${second}`)), { timeout: 10_000 })
      .toBe(true);
    await b.waitForTimeout(500);

    // Unpin the second message from its menu: the bar falls back to the first pin, no count.
    await openActions(b, `They said: ${second}`);
    await button(b, 'Unpin message').click();
    await expect(button(b, /2 pinned/)).toHaveCount(0);
    await expect(button(b, new RegExp(`Pinned message from ${alice.name}: look at https`))).toBeVisible();

    // Jump to the remaining pin and unpin it: the bar disappears.
    await button(b, new RegExp(`Pinned message from ${alice.name}: look at https`)).click();
    await expect
      .poll(() => inViewport(b, b.getByLabel(`They said: ${snippet}`)), { timeout: 10_000 })
      .toBe(true);
    await b.waitForTimeout(500);
    await openActions(b, `They said: ${snippet}`);
    await button(b, 'Unpin message').click();
    await expect(button(b, /Pinned message from/)).toHaveCount(0);
    await expect(b.getByText(/^Pinned\b/)).toHaveCount(0);

    // A real click on the link text in the message opens the confirmation dialog with the host.
    const linkNode = b.locator('a', { hasText: link });
    await expect(linkNode).toBeVisible();
    await linkNode.click();
    await expect(b.getByText('Open example.com?', { exact: true })).toBeVisible();
    await expect(b.getByText('This link goes to:', { exact: true })).toBeVisible();
    await shot(b, 'link-confirm-phone-light.png');
    await button(b, 'Cancel').click();
    await expect(b.getByText('Open example.com?', { exact: true })).toHaveCount(0);
  } finally {
    await alice.ctx.close();
    await bob.ctx.close();
  }
});
