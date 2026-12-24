// Chat-row and message action menus in a real browser:
//  - on a touch phone, swipe left reveals Mute and Delete (Delete confirms, deletes and Undo
//    restores) and swipe right reveals Pin (which reorders the list);
//  - on desktop, mouse drags never reveal swipe panels, right-click opens the row menu at the
//    cursor at 1280 and at a narrow 780 window, and the hover "..." button opens the row menu;
//  - dismissing a lifted menu in light and dark by horizontal swipe, vertical swipe down, outside
//    tap and Escape leaves the page drawn and never black; screenshots during dismissal are
//    checked for luminance in Node.
import { test, expect, type Browser, type BrowserContext, type Page } from '@playwright/test';
import type { CDPSession } from '@playwright/test';
import { mkdirSync } from 'node:fs';
import { join } from 'node:path';
import { inflateSync } from 'node:zlib';
import { addPerson, button, fill, openNewChat, signup } from './helpers';

const OUT = join(__dirname, '..', 'screenshots');
const SHOTS = process.env.E2E_SCREENSHOTS === '1';
if (SHOTS) mkdirSync(OUT, { recursive: true });

type User = { ctx: BrowserContext; page: Page; name: string };

type PngStats = { mean: number; darkFraction: number; min: number; max: number };

/** Decode an 8-bit RGB/RGBA PNG and measure its luminance (sufficient for screenshots). */
function pngStats(buf: Buffer): PngStats {
  let pos = 8;
  let width = 0;
  let height = 0;
  let colorType = 0;
  const idats: Buffer[] = [];
  while (pos < buf.length) {
    const len = buf.readUInt32BE(pos);
    const type = buf.toString('ascii', pos + 4, pos + 8);
    const data = buf.subarray(pos + 8, pos + 8 + len);
    pos += 12 + len;
    if (type === 'IHDR') {
      width = data.readUInt32BE(0);
      height = data.readUInt32BE(4);
      const bitDepth = data[8];
      colorType = data[9];
      const interlace = data[12];
      if (bitDepth !== 8 || interlace !== 0 || (colorType !== 2 && colorType !== 6)) {
        throw new Error(`unsupported PNG: depth ${bitDepth} color ${colorType} interlace ${interlace}`);
      }
    } else if (type === 'IDAT') {
      idats.push(data);
    } else if (type === 'IEND') {
      break;
    }
  }
  const raw = inflateSync(Buffer.concat(idats));
  const bpp = colorType === 6 ? 4 : 3;
  const stride = width * bpp;
  let prev = Buffer.alloc(stride);
  let rp = 0;
  let sum = 0;
  let min = 255;
  let max = 0;
  let dark = 0;
  let count = 0;
  for (let y = 0; y < height; y++) {
    const filter = raw[rp++];
    const line = raw.subarray(rp, rp + stride);
    rp += stride;
    const cur = Buffer.alloc(stride);
    for (let i = 0; i < stride; i++) {
      const left = i >= bpp ? cur[i - bpp] : 0;
      const up = prev[i];
      const upLeft = i >= bpp ? prev[i - bpp] : 0;
      let val = line[i];
      switch (filter) {
        case 0:
          break;
        case 1:
          val = (val + left) & 255;
          break;
        case 2:
          val = (val + up) & 255;
          break;
        case 3:
          val = (val + ((left + up) >> 1)) & 255;
          break;
        case 4: {
          const p = left + up - upLeft;
          const pa = Math.abs(p - left);
          const pb = Math.abs(p - up);
          const pc = Math.abs(p - upLeft);
          const pr = pa <= pb && pa <= pc ? left : pb <= pc ? up : upLeft;
          val = (val + pr) & 255;
          break;
        }
        default:
          throw new Error(`bad PNG filter ${filter}`);
      }
      cur[i] = val;
    }
    for (let i = 0; i < stride; i += bpp) {
      const l = 0.2126 * cur[i] + 0.7152 * cur[i + 1] + 0.0722 * cur[i + 2];
      sum += l;
      if (l < min) min = l;
      if (l > max) max = l;
      if (l < 8) dark++;
      count++;
    }
    prev = cur;
  }
  return { mean: sum / count, darkFraction: dark / count, min, max };
}

async function shot(page: Page, name: string, check = true): Promise<PngStats> {
  const buf = SHOTS
    ? await page.screenshot({ path: join(OUT, `${name}.png`) })
    : await page.screenshot();
  const stats = pngStats(buf);
  console.log(`[shot] ${name}: mean=${stats.mean.toFixed(1)} dark=${(stats.darkFraction * 100).toFixed(1)}% min=${stats.min} max=${stats.max}`);
  if (check) {
    expect(stats.mean, `${name} is not a black frame`).toBeGreaterThan(6);
    expect(stats.darkFraction, `${name} has lit pixels`).toBeLessThan(0.99);
    expect(stats.max, `${name} has bright pixels`).toBeGreaterThan(40);
  }
  return stats;
}

const MOBILE = {
  userAgent:
    'Mozilla/5.0 (Linux; Android 14; Pixel 7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/159.0.0.0 Mobile Safari/537.36',
  viewport: { width: 390, height: 844 },
  deviceScaleFactor: 1,
  isMobile: true,
  hasTouch: true,
};

async function newUser(
  browser: Browser,
  label: string,
  opts: { mobile?: boolean; viewport?: { width: number; height: number } } = {},
): Promise<User> {
  let lastError: unknown;
  for (let attempt = 0; attempt < 3; attempt++) {
    const name = `e2e${label}${Math.random().toString(36).slice(2, 8)}`;
    const ctx = opts.mobile
      ? await browser.newContext(MOBILE)
      : await browser.newContext({ viewport: opts.viewport ?? { width: 1280, height: 800 } });
    const page = await ctx.newPage();
    page.on('pageerror', (e) => console.log(`[${label}] PAGE ERROR: ${e.message}`));
    page.on('console', (m) => {
      if (m.type() === 'error') console.log(`[${label}] console error: ${m.text().slice(0, 240)}`);
    });
    try {
      await signup(page, name);
      return { ctx, page, name };
    } catch (e) {
      lastError = e;
      console.log(`[${label}] sign-up attempt ${attempt + 1} failed: ${String(e).split('\n')[0].slice(0, 200)}`);
      await ctx.close();
    }
  }
  throw lastError;
}

const row = (page: Page, name: string) => page.getByRole('button', { name: new RegExp(name) }).first();

async function centre(page: Page, locator: ReturnType<typeof row>) {
  const box = await locator.boundingBox();
  if (!box) throw new Error('no box');
  return { x: box.x + box.width / 2, y: box.y + box.height / 2, box };
}

async function chat(from: User, to: User, line: string, { leave = false } = {}) {
  await openNewChat(from.page);
  await addPerson(from.page, to.name);
  await fill(from.page, `Message ${to.name}`, line);
  await from.page.keyboard.press('Enter');
  await expect(from.page.getByLabel(`You said: ${line}`)).toBeVisible();
  if (leave) {
    await button(from.page, 'Back').click();
    await expect(button(from.page, 'New message')).toBeVisible();
  }
}

async function mouseLongPress(page: Page, x: number, y: number, hold = 1000) {
  await page.mouse.move(x, y);
  await page.mouse.down();
  await page.waitForTimeout(hold);
  await page.mouse.up();
}

async function rightClick(page: Page, locator: ReturnType<typeof row>) {
  const { x, y } = await centre(page, locator);
  await page.mouse.click(x, y, { button: 'right' });
}

async function cdpFor(page: Page): Promise<CDPSession> {
  return page.context().newCDPSession(page);
}

async function touchSwipe(
  page: Page,
  cdp: CDPSession,
  from: { x: number; y: number },
  to: { x: number; y: number },
  { steps = 12, holdStart = 0, stepDelay = 14 } = {},
) {
  await cdp.send('Input.dispatchTouchEvent', {
    type: 'touchStart',
    touchPoints: [{ x: from.x, y: from.y, id: 1, radiusX: 2, radiusY: 2, force: 1 }],
  });
  if (holdStart) await page.waitForTimeout(holdStart);
  for (let i = 1; i <= steps; i++) {
    const t = i / steps;
    await cdp.send('Input.dispatchTouchEvent', {
      type: 'touchMove',
      touchPoints: [
        {
          x: from.x + (to.x - from.x) * t,
          y: from.y + (to.y - from.y) * t,
          id: 1,
          radiusX: 2,
          radiusY: 2,
          force: 1,
        },
      ],
    });
    await page.waitForTimeout(stepDelay);
  }
  await cdp.send('Input.dispatchTouchEvent', { type: 'touchEnd', touchPoints: [] });
}

/** Swipe the middle of a chat row left (end actions) from a phone-sized touch context. */
async function swipeRowLeft(page: Page, cdp: CDPSession, locator: ReturnType<typeof row>) {
  const { x, y, box } = await centre(page, locator);
  void x;
  await touchSwipe(
    page,
    cdp,
    { x: box.x + box.width * 0.86, y },
    { x: box.x + box.width * 0.12, y },
    { holdStart: 120 },
  );
  await page.waitForTimeout(320);
}

/** Swipe the middle of a chat row right (start actions). */
async function swipeRowRight(page: Page, cdp: CDPSession, locator: ReturnType<typeof row>) {
  const { y, box } = await centre(page, locator);
  await touchSwipe(
    page,
    cdp,
    { x: box.x + box.width * 0.14, y },
    { x: box.x + box.width * 0.88, y },
    { holdStart: 120 },
  );
  await page.waitForTimeout(320);
}

/** Drags [locator] with the mouse, ending outside it. A desktop row must stay put and show
 *  no swipe actions while the mouse is down; releasing outside avoids a DOM click on the row. */
async function mouseDragShowsNoSwipe(page: Page, locator: ReturnType<typeof row>, targetX: number) {
  const { x, y } = await centre(page, locator);
  await page.mouse.move(x, y);
  await page.mouse.down();
  for (let i = 1; i <= 8; i++) {
    await page.mouse.move(x + ((targetX - x) * i) / 8, y);
    await page.waitForTimeout(12);
  }
  await page.waitForTimeout(100);
  await expect(button(page, 'Delete')).toHaveCount(0);
  await expect(button(page, 'Mute')).toHaveCount(0);
  await page.mouse.up();
  await page.waitForTimeout(250);
  await expect(button(page, 'Back')).toHaveCount(0);
}

/** Runs [trigger] (which dismisses an open menu) and screenshots immediately and afterwards. */
async function dismissAndCheck(page: Page, name: string, trigger: () => Promise<void>) {
  await trigger();
  await shot(page, `${name}-during-0`);
  await page.waitForTimeout(50);
  await shot(page, `${name}-during-1`);
  await page.waitForTimeout(60);
  await shot(page, `${name}-during-2`);
  await page.waitForTimeout(350);
  await shot(page, `${name}-after`);
  await expect(button(page, 'Mute')).toHaveCount(0);
  await expect(button(page, 'Delete for me')).toHaveCount(0);
}

async function openRowMenu(page: Page, locator: ReturnType<typeof row>) {
  const { x, y } = await centre(page, locator);
  await mouseLongPress(page, x, y);
  await expect(button(page, 'Mute')).toBeVisible();
  await page.waitForTimeout(250);
}

test.describe('chat gestures, desktop menu and menu dismissal', () => {
  test('touch phone: swipe left deletes with Undo and mutes; swipe right pins', async ({ browser }) => {
    test.setTimeout(300_000);
    const alice = await newUser(browser, 'swipea', { mobile: true });
    const bob = await newUser(browser, 'swipeb');
    const cy = await newUser(browser, 'swipec');
    try {
      const a = alice.page;
      const cdp = await cdpFor(a);
      await chat(alice, bob, 'lunch on friday?', { leave: true });
      await chat(alice, cy, 'the photos are up', { leave: true });
      await a.reload();
      await expect(row(a, bob.name)).toBeVisible();
      await expect(row(a, cy.name)).toBeVisible();

      // Swipe left reveals Mute and Delete; Delete asks first, hides the row, and Undo restores it.
      await swipeRowLeft(a, cdp, row(a, bob.name));
      await expect(button(a, 'Delete')).toBeVisible();
      await expect(button(a, 'Mute')).toBeVisible();
      await shot(a, 'swipe-phone-panel-left');
      await button(a, 'Delete').tap();
      await expect(a.getByText(/Delete this chat\?/).first()).toBeVisible();
      await button(a, 'Delete').tap();
      await expect(a.getByText('Chat deleted.').first()).toBeVisible();
      await expect(row(a, bob.name)).toHaveCount(0);
      await shot(a, 'swipe-phone-deleted-toast');
      await button(a, 'Undo').tap();
      await expect(row(a, bob.name)).toBeVisible();

      // Swipe left again: Mute, choose one hour, and the row shows the muted glyph.
      await swipeRowLeft(a, cdp, row(a, bob.name));
      await button(a, 'Mute').tap();
      await a.getByText('1 hour', { exact: true }).tap();
      await expect(a.getByRole('button', { name: new RegExp(`${bob.name}.*Muted`) }).first()).toBeVisible();
      await shot(a, 'swipe-phone-muted');

      // Swipe right reveals Pin and Mark as unread; Pin moves the row above Cy.
      expect((await centre(a, row(a, cy.name))).y).toBeLessThan((await centre(a, row(a, bob.name))).y);
      await swipeRowRight(a, cdp, row(a, bob.name));
      await expect(button(a, 'Pin')).toBeVisible();
      await shot(a, 'swipe-phone-panel-right');
      await button(a, 'Pin').tap();
      await expect
        .poll(async () => {
          const bobY = (await centre(a, row(a, bob.name))).y;
          const cyY = (await centre(a, row(a, cy.name))).y;
          return bobY < cyY;
        })
        .toBe(true);
      await expect(a.getByRole('button', { name: new RegExp(`${bob.name}.*Pinned`) }).first()).toBeVisible();
      await shot(a, 'swipe-phone-pinned');
    } finally {
      await alice.ctx.close();
      await bob.ctx.close();
      await cy.ctx.close();
    }
  });

  test('desktop: right-click at 1280 and 780, hover more button, mouse drags never swipe', async ({ browser }) => {
    test.setTimeout(300_000);
    const alice = await newUser(browser, 'menud', { viewport: { width: 1280, height: 800 } });
    const bob = await newUser(browser, 'menue');
    const cy = await newUser(browser, 'menuf');
    try {
      const a = alice.page;
      await chat(alice, bob, 'lunch on friday?');
      await chat(alice, cy, 'the photos are up');
      await a.reload();
      await expect(row(a, bob.name)).toBeVisible();
      await expect(row(a, cy.name)).toBeVisible();

      // A mouse drag on a desktop row must not reveal swipe actions or open the chat.
      const bobBox = (await row(a, bob.name).boundingBox())!;
      await mouseDragShowsNoSwipe(a, row(a, bob.name), bobBox.x + bobBox.width + 60);

      // Hover the row: the "..." button appears and opens the row menu.
      await row(a, bob.name).hover();
      await a.waitForTimeout(250);
      const more = a.getByRole('button', { name: `More actions for ${bob.name}` });
      await expect(more).toBeVisible();
      await more.click();
      await expect(button(a, 'Mute')).toBeVisible();
      await shot(a, 'swipe-desktop-more-button');
      await a.keyboard.press('Escape');
      await expect(button(a, 'Mute')).toHaveCount(0);

      // Right-click opens the compact menu at the cursor; Pin moves Bob above Cy.
      expect((await centre(a, row(a, cy.name))).y).toBeLessThan((await centre(a, row(a, bob.name))).y);
      await rightClick(a, row(a, bob.name));
      await expect(button(a, 'Mute')).toBeVisible();
      await a.waitForTimeout(300);
      await shot(a, 'swipe-desktop-menu-1280');
      await button(a, 'Pin').click();
      await expect
        .poll(async () => {
          const bobY = (await centre(a, row(a, bob.name))).y;
          const cyY = (await centre(a, row(a, cy.name))).y;
          return bobY < cyY;
        })
        .toBe(true);

      // A narrow desktop window still has no swipe panel; right-click Delete works with Undo.
      await a.setViewportSize({ width: 780, height: 700 });
      await a.reload();
      await expect(row(a, cy.name)).toBeVisible();
      const narrowBox = (await row(a, cy.name).boundingBox())!;
      await mouseDragShowsNoSwipe(a, row(a, cy.name), Math.max(2, narrowBox.x - 6));

      await rightClick(a, row(a, cy.name));
      await expect(button(a, 'Mute')).toBeVisible();
      await a.waitForTimeout(300);
      await shot(a, 'swipe-desktop-menu-780');
      await button(a, 'Delete chat').click();
      await expect(a.getByText(/Delete this chat\?/).first()).toBeVisible();
      await button(a, 'Delete').click();
      await expect(a.getByText('Chat deleted.').first()).toBeVisible();
      await expect(row(a, cy.name)).toHaveCount(0);
      await button(a, 'Undo').click();
      await expect(row(a, cy.name)).toBeVisible();
    } finally {
      await alice.ctx.close();
      await bob.ctx.close();
      await cy.ctx.close();
    }
  });

  test('menu dismissal in light and dark never paints a black frame', async ({ browser }) => {
    test.setTimeout(420_000);
    const alice = await newUser(browser, 'disma', { mobile: true });
    const bob = await newUser(browser, 'dismb');
    try {
      const a = alice.page;
      const cdp = await cdpFor(a);
      await chat(alice, bob, 'lunch on friday?');
      await a.reload();
      await expect(row(a, bob.name)).toBeVisible();

      for (const scheme of ['light', 'dark'] as const) {
        await a.emulateMedia({ colorScheme: scheme });
        await a.reload();
        await expect(row(a, bob.name)).toBeVisible();

        // Horizontal swipe out of the row menu.
        await openRowMenu(a, row(a, bob.name));
        await shot(a, `menu-dismiss-${scheme}-open`);
        const panel = (await button(a, 'Mute').boundingBox())!;
        await dismissAndCheck(a, `menu-dismiss-${scheme}-horizontal`, () =>
          touchSwipe(
            a,
            cdp,
            { x: panel.x + panel.width * 0.7, y: panel.y + 20 },
            { x: panel.x - 140, y: panel.y + 120 },
            { holdStart: 0, steps: 8, stepDelay: 12 },
          ),
        );

        // Vertical swipe down on the panel.
        await openRowMenu(a, row(a, bob.name));
        const panelV = (await button(a, 'Mute').boundingBox())!;
        await dismissAndCheck(a, `menu-dismiss-${scheme}-vertical`, () =>
          touchSwipe(
            a,
            cdp,
            { x: panelV.x + panelV.width / 2, y: panelV.y + 10 },
            { x: panelV.x + panelV.width / 2, y: panelV.y + 330 },
            { steps: 10, stepDelay: 12 },
          ),
        );

        // Outside tap on the backdrop.
        await openRowMenu(a, row(a, bob.name));
        await dismissAndCheck(a, `menu-dismiss-${scheme}-outside`, () => a.touchscreen.tap(8, 8));

        // Escape closes it too.
        await openRowMenu(a, row(a, bob.name));
        await dismissAndCheck(a, `menu-dismiss-${scheme}-escape`, () => a.keyboard.press('Escape'));

        if (scheme === 'light') {
          // The message menu as well: open a chat, long-press the bubble, swipe out.
          await row(a, bob.name).tap();
          const bubble = a.getByLabel('You said: lunch on friday?');
          await expect(bubble).toBeVisible();
          const bubbleBox = (await bubble.boundingBox())!;
          await mouseLongPress(a, bubbleBox.x + bubbleBox.width / 2, bubbleBox.y + bubbleBox.height / 2);
          await expect(button(a, 'Delete for me')).toBeVisible();
          await a.waitForTimeout(250);
          await shot(a, 'menu-dismiss-light-message-open');
          const deleteMe = (await button(a, 'Delete for me').boundingBox())!;
          const deleteMeCentreY = deleteMe.y + deleteMe.height / 2;
          await dismissAndCheck(a, 'menu-dismiss-light-message-horizontal', () =>
            touchSwipe(
              a,
              cdp,
              { x: deleteMe.x + deleteMe.width / 2, y: deleteMeCentreY },
              { x: deleteMe.x - 100, y: deleteMeCentreY + 100 },
              { steps: 8, stepDelay: 12 },
            ),
          );
          await button(a, 'Back').click();
          await expect(row(a, bob.name)).toBeVisible();
        }
      }
    } finally {
      await alice.ctx.close();
      await bob.ctx.close();
    }
  });
});
