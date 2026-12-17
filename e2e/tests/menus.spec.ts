// The action menu on chat rows: a long-press (mouse held for half a second) and a right-click open it;
// Mute then a duration shows the muted glyph; Pin moves the chat to the top; Delete chat with Undo
// brings it back; Block and delete hides the chat and the person is in Settings > Privacy > blocked
// people. Also screenshots of the menu on a phone (light and dark) and at the desktop cursor. The
// screenshots are written to e2e/screenshots/ every run (no environment switch needed).
import { test, expect, type Browser, type Page, type Locator } from '@playwright/test';
import { mkdirSync } from 'node:fs';
import { join } from 'node:path';
import { button, fill, openNewChat } from './helpers';
import { person, type Person } from './calls.helpers';

const OUT = join(__dirname, '..', 'screenshots');
mkdirSync(OUT, { recursive: true });

const phone = { width: 390, height: 844 };
const desktop = { width: 1280, height: 800 };

/** The chat row for [name] in the list (the first match: the list comes before the open chat). */
const row = (page: Page, name: string): Locator => page.getByRole('button', { name: new RegExp(name) }).first();

async function centre(loc: Locator) {
  const box = await loc.boundingBox();
  if (!box) throw new Error('no box for the row');
  return { x: box.x + box.width / 2, y: box.y + box.height / 2 };
}

/** A long-press on the mouse: down, hold for half a second, up. */
async function longPress(page: Page, loc: Locator) {
  const { x, y } = await centre(loc);
  await page.mouse.move(x, y);
  await page.mouse.down();
  await page.waitForTimeout(500);
  await page.mouse.up();
}

/** A right-click at the centre of [loc] (desktop). */
async function rightClick(page: Page, loc: Locator) {
  const { x, y } = await centre(loc);
  await page.mouse.click(x, y, { button: 'right' });
}

/** Starts a chat from [from] to [to] with one line, then goes back to the list. */
async function chat(from: Person, to: Person, line: string) {
  await openNewChat(from.page);
  await fill(from.page, 'Their username', to.name);
  await button(from.page, 'Start chat').click();
  await fill(from.page, `Message ${to.name}`, line);
  await from.page.keyboard.press('Enter');
  await expect(from.page.getByLabel(`You said: ${line}`)).toBeVisible();
}

/** Each run gets its own usernames, so a row name is unique on the page. */
test.describe('menus on chat rows', () => {
  test.setTimeout(900_000);

  test('long-press and right-click, mute, pin, delete with undo, block', async ({ browser }: { browser: Browser }) => {
    const origin = process.env.E2E_URL ?? 'http://127.0.0.1:18090';
    const alice = await person(browser, 'ali', origin);
    const bob = await person(browser, 'bob', origin);
    const cy = await person(browser, 'cy', origin);
    try {
      const a = alice.page;
      await chat(alice, bob, 'hello bob');
      await chat(alice, cy, 'hello cy');
      await a.reload();
      await expect(row(a, bob.name)).toBeVisible();
      await expect(row(a, cy.name)).toBeVisible();

      // Long-press opens the menu; Pin moves bob's chat to the top.
      expect(
        (await centre(row(a, cy.name))).y,
        'cy is above bob before the pin',
      ).toBeLessThan((await centre(row(a, bob.name))).y);
      await longPress(a, row(a, bob.name));
      await expect(a.getByRole('button', { name: 'Pin', exact: true })).toBeVisible();
      await a.getByRole('button', { name: 'Pin', exact: true }).click();
      await expect(a.getByRole('button', { name: 'Pin', exact: true })).toHaveCount(0);
      await expect
        .poll(async () => (await centre(row(a, bob.name))).y)
        .toBeLessThan((await centre(row(a, cy.name))).y);

      // Right-click opens the same menu at the cursor. Mute for an hour shows the muted glyph.
      await rightClick(a, row(a, bob.name));
      await a.getByRole('button', { name: 'Mute', exact: true }).click();
      await a.getByText('1 hour', { exact: true }).click();
      await expect(a.getByLabel('Muted', { exact: true }).first()).toBeVisible();

      // Delete chat with Undo: the chat goes, and Undo brings it back.
      await rightClick(a, row(a, cy.name));
      await a.getByRole('button', { name: 'Delete chat', exact: true }).click();
      await a.getByRole('button', { name: 'Delete', exact: true }).click();
      await expect(a.getByText('Chat deleted.')).toBeVisible();
      await expect(row(a, cy.name)).toHaveCount(0);
      await a.getByRole('button', { name: 'Undo', exact: true }).click();
      await expect(row(a, cy.name)).toBeVisible();

      // Block and delete: the chat leaves the list, and the person is in the blocked list.
      await rightClick(a, row(a, cy.name));
      await a.getByRole('button', { name: 'Block', exact: true }).click();
      await a.getByRole('button', { name: 'Block and delete', exact: true }).click();
      await expect(row(a, cy.name)).toHaveCount(0);
      await a.getByRole('button', { name: 'Account' }).click();
      await a.getByRole('menuitem', { name: 'Settings' }).click();
      await a.getByRole('button', { name: /^Privacy\b/ }).click();
      await expect(a.getByRole('button', { name: new RegExp(`^Unblock ${cy.name}`) })).toBeVisible();
    } finally {
      for (const p of [alice, bob, cy]) await p.ctx.close();
    }
  });

  test('menu screenshots: phone light and dark, and the desktop context menu', async ({ browser }: { browser: Browser }) => {
    test.setTimeout(600_000);
    const origin = process.env.E2E_URL ?? 'http://127.0.0.1:18090';
    const alice = await person(browser, 'shot', origin);
    const bob = await person(browser, 'bobs', origin);
    try {
      const a = alice.page;
      await chat(alice, bob, 'lunch on friday?');
      await a.reload();
      await expect(row(a, bob.name)).toBeVisible();

      // Desktop: the context menu at the cursor.
      await rightClick(a, row(a, bob.name));
      await expect(a.getByRole('button', { name: 'Mute', exact: true })).toBeVisible();
      await a.waitForTimeout(300);
      await a.screenshot({ path: join(OUT, 'menu-desktop.png') });
      await a.keyboard.press('Escape');
      await expect(a.getByRole('button', { name: 'Mute', exact: true })).toHaveCount(0);

      // Phone: the lifted row over the dimmed backdrop, in light and then dark.
      await a.setViewportSize(phone);
      await a.reload();
      await expect(row(a, bob.name)).toBeVisible();
      await longPress(a, row(a, bob.name));
      await expect(a.getByRole('button', { name: 'Mute', exact: true })).toBeVisible();
      await a.waitForTimeout(400);
      await a.screenshot({ path: join(OUT, 'menu-phone-light.png') });
      await a.keyboard.press('Escape');
      await expect(a.getByRole('button', { name: 'Mute', exact: true })).toHaveCount(0);

      await a.emulateMedia({ colorScheme: 'dark' });
      await a.reload();
      await expect(row(a, bob.name)).toBeVisible();
      await longPress(a, row(a, bob.name));
      await expect(a.getByRole('button', { name: 'Mute', exact: true })).toBeVisible();
      await a.waitForTimeout(400);
      await a.screenshot({ path: join(OUT, 'menu-phone-dark.png') });
    } finally {
      for (const p of [alice, bob]) await p.ctx.close();
    }
  });
});
