// Opens every settings section at phone (390x844) and desktop (1280x800) widths and saves a
// screenshot of each to e2e/screenshots/ (git-ignored). Skipped unless E2E_SCREENSHOTS=1, because
// it is for looking at the layout, not for pass or fail.
import { test, expect, Page } from '@playwright/test';
import { mkdirSync } from 'node:fs';
import { join } from 'node:path';
import { signup, button } from './helpers';

const SHOTS = join(__dirname, '..', 'screenshots');
const DARK = process.env.E2E_SCHEME === 'dark' ? '-dark' : '';
const SECTIONS = ['Privacy', 'Chats', 'Media', 'Appearance', 'Security', 'Calls', 'Account', 'About'];
const sizes = [
  { name: 'phone', width: 390, height: 844 },
  { name: 'desktop', width: 1280, height: 800 },
];

test.skip(!process.env.E2E_SCREENSHOTS, 'set E2E_SCREENSHOTS=1 to save the settings screenshots');

/** A section row: the page exposes it as a button named "Privacy Who can reach you, ...". */
const sectionButton = (page: Page, section: string) =>
  page.getByRole('button', { name: new RegExp(`^${section}\\b`) });

/** Open Settings from the home menu. */
async function openSettings(page: Page) {
  await button(page, 'Account').click();
  await page.getByRole('menuitem', { name: 'Settings' }).click();
  await expect(page.getByText('Settings').first()).toBeVisible();
}

for (const size of sizes) {
  test(`settings screens at ${size.name} size`, async ({ browser }) => {
    mkdirSync(SHOTS, { recursive: true });
    const ctx = await browser.newContext({
      viewport: { width: size.width, height: size.height },
      colorScheme: process.env.E2E_SCHEME === 'dark' ? 'dark' : 'light',
    });
    const page = await ctx.newPage();
    const name = `e2eshots${Math.random().toString(36).slice(2, 8)}`;
    await signup(page, name);
    await openSettings(page);
    await page.screenshot({ path: join(SHOTS, `${size.name}${DARK}-00-list.png`) });

    for (const [i, section] of SECTIONS.entries()) {
      if (size.width < 600) {
        // Phone: a section opens as its own page. Go back to the list afterwards.
        // force: an empty accessibility node left by the previous section sits over the row and fails
        // Playwright's hit test; a real pointer reaches the row.
        await sectionButton(page, section).click({ force: true });
        await page.waitForTimeout(600);
        await page.screenshot({ path: join(SHOTS, `${size.name}${DARK}-${String(i + 1).padStart(2, '0')}-${section.toLowerCase()}.png`) });
        await button(page, 'Back').click({ force: true });
        await page.waitForTimeout(400);
      } else {
        // Desktop: the sections sit on the left, the chosen one on the right.
        // force: an empty accessibility node left by the previous section sits over the row and fails
        // Playwright's hit test; a real pointer reaches the row.
        await sectionButton(page, section).click({ force: true });
        await page.waitForTimeout(600);
        await page.screenshot({ path: join(SHOTS, `${size.name}${DARK}-${String(i + 1).padStart(2, '0')}-${section.toLowerCase()}.png`) });
      }
    }
    await ctx.close();
  });
}
