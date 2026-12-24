import { test, expect, Browser, BrowserContext, Page } from '@playwright/test';
import { readFileSync, mkdirSync } from 'node:fs';
import { join } from 'node:path';
import { fill, button, openNewChat, addPerson, signup } from './helpers';

// The composer stages chosen and pasted files above the message field instead of opening a
// "Send to <peer>" dialog. A caption is typed in the main field and one Send sends the files with
// it, clears them only after success, and leaves focus in the field (mobile keyboard stays up).
// Screenshots of the staged tray at phone and desktop widths, light and dark, go to
// e2e/screenshots/ for a visual check.

test.setTimeout(180_000);

const FIXTURES = join(__dirname, '..', 'fixtures');
const SHOTS = join(__dirname, '..', 'screenshots');
const photo = readFileSync(join(FIXTURES, 'photo.png'));
const PHONE = { width: 390, height: 844 };
const DESKTOP = { width: 1280, height: 800 };

/** A 24 x 24 four-frame animated GIF, so it stays animated through the send path. */
const ANIMATED_GIF = Buffer.from(
  'R0lGODlhGAAYAIEAAP////9QUAAAAAAAACH/C05FVFNDQVBFMi4wAwEAAAAh+QQAFAAAACwAAAAAGAAYAAAIRwADCBxIsKDBgwgTKlzIsGFCABAjAnA4UGJEigItQsQYQONEjB45hgSpUWRJkhZNpkQpUWVLlhdhbpT5keJImyc56tzJM2FAACH5BAAUAAAALAAAAAAYABgAgf///1Cg/wAAAAAAAAhHAAMIHEiwoMGDCBMqXMiwIUMAECMCcDhQYkSKAi1CxBhA40SMHjmGBKlRZEmSFk2mRClRZUuWF2FulPmR4kibJznq3MnTYEAAIfkEABQAAAAsAAAAABgAGACB////WtyMAAAAAAAACEcAAwgcSLCgwYMIEypcyLChwwAAIkoE8FDgRIkVIV6kWHEjx4ceM4bsuFFkSZIXTaZEOVFlS5YYYUZ0GRPkSZsrM+rcyXNgQAAh+QQAFAAAACwAAAAAGAAYAIH////60lAAAAAAAAAIRgADCBxIsKDBgwgTKlzIsKFDggAiSgTwUOBEiRUDXIyYcSPFih47bhR5keREkxhBjlRZkuVJlykfhoTJkeZHmSsz6tzJMyAAOw==',
  'base64',
);
const PDF = Buffer.from('%PDF-1.4\n1 0 obj\n<< /Type /Catalog >>\nendobj\ntrailer\n<< /Root 1 0 R >>\n%%EOF\n');

async function newUser(browser: Browser, label: string, viewport: { width: number; height: number }): Promise<{ ctx: BrowserContext; page: Page; name: string }> {
  const name = `e2e${label}${Math.random().toString(36).slice(2, 8)}`;
  const ctx = await browser.newContext({ viewport });
  const page = await ctx.newPage();
  page.on('pageerror', (e) => console.log(`[${label}] PAGE ERROR: ${e.message}`));
  await signup(page, name);
  return { ctx, page, name };
}

async function chooseFromMenu(page: Page, menuitem: string, file: { name: string; mimeType: string; buffer: Buffer }): Promise<void> {
  await button(page, 'Attach a photo, video or file').click();
  const chooser = page.waitForEvent('filechooser');
  await page.getByRole('menuitem', { name: menuitem, exact: true }).click();
  await (await chooser).setFiles(file);
}

test('the message bar stages attachments, sends them with a caption, and keeps focus', async ({ browser }) => {
  const alice = await newUser(browser, 'alice', PHONE);
  const bob = await newUser(browser, 'bob', PHONE);
  const field = alice.page.getByRole('textbox', { name: `Message ${bob.name}`, exact: true });

  // Accepted conversation (same steps as the chat test).
  await openNewChat(alice.page);
  await addPerson(alice.page, bob.name);
  await fill(alice.page, `Message ${bob.name}`, 'hi');
  await alice.page.keyboard.press('Enter');
  await bob.page.getByRole('button', { name: /hi/ }).first().click();
  await button(bob.page, 'Accept').click();
  await expect(bob.page.getByRole('textbox', { name: `Message ${alice.name}` })).toBeEnabled();

  // A picked photo stages on the message bar, with no old "Send to" dialog.
  await chooseFromMenu(alice.page, 'Photo or video', { name: 'trail.png', mimeType: 'image/png', buffer: photo });
  await expect(alice.page.getByRole('alertdialog')).toHaveCount(0);
  await expect(alice.page.getByText('Send to')).toHaveCount(0);
  await expect(alice.page.getByRole('button', { name: 'Remove trail.png' })).toBeVisible();
  await expect(alice.page.getByRole('button', { name: 'Send' })).toBeVisible();

  // The caption is typed in the main field; Send delivers files and caption together.
  await fill(alice.page, `Message ${bob.name}`, 'from the trail');
  await button(alice.page, 'Send').click();
  await expect(bob.page.getByLabel('They said: from the trail')).toBeVisible();
  await expect(bob.page.getByLabel('Photo trail.jpg').first()).toBeVisible();
  await expect(alice.page.getByRole('button', { name: 'Remove trail.png' })).toHaveCount(0);
  await expect(field).toHaveValue('');
  await expect(field).toBeFocused();

  // Paste works without the field focused: blur it, then paste an animated GIF and a PDF whose
  // MIME type and name are empty. The bytes decide the types and safe names (image.gif, file.pdf).
  await field.blur();
  await alice.page.evaluate(() => {
    const active = document.activeElement;
    if (active instanceof HTMLElement) active.blur();
  });
  await alice.page.evaluate(({ gif, pdf }) => {
    const bytes = (data: string) => Uint8Array.from(atob(data), (c) => c.charCodeAt(0));
    const transfer = new DataTransfer();
    transfer.items.add(new File([bytes(gif)], '', { type: '' }));
    transfer.items.add(new File([bytes(pdf)], '', { type: '' }));
    document.body.dispatchEvent(new ClipboardEvent('paste', { clipboardData: transfer, bubbles: true, cancelable: true }));
  }, { gif: ANIMATED_GIF.toString('base64'), pdf: PDF.toString('base64') });
  await expect(alice.page.getByRole('alertdialog')).toHaveCount(0);
  await expect(alice.page.getByRole('button', { name: 'Remove image.gif' })).toBeVisible();
  await expect(alice.page.getByRole('button', { name: 'Remove file.pdf' })).toBeVisible();

  // The File menu entry still stages a file, and the chip's remove button takes it out again.
  await chooseFromMenu(alice.page, 'File', { name: 'notes.txt', mimeType: 'text/plain', buffer: Buffer.from('notes') });
  await expect(alice.page.getByRole('button', { name: 'Remove notes.txt' })).toBeVisible();
  await alice.page.getByRole('button', { name: 'Remove notes.txt' }).click();
  await expect(alice.page.getByRole('button', { name: 'Remove notes.txt' })).toHaveCount(0);

  // Add a third staged file for the tray screenshots: phone and desktop, light and dark.
  await chooseFromMenu(alice.page, 'Photo or video', { name: 'trail.png', mimeType: 'image/png', buffer: photo });
  await expect(alice.page.getByRole('button', { name: 'Remove trail.png' })).toBeVisible();
  if (process.env.E2E_SCREENSHOTS === '1') {
    mkdirSync(SHOTS, { recursive: true });
    const openChatIfNeeded = async (peer: string) => {
      await alice.page.waitForTimeout(400);
      if (!(await field.isVisible().catch(() => false))) {
        const row = alice.page.getByRole('button', { name: new RegExp(peer) }).first();
        if (await row.isVisible().catch(() => false)) await row.click();
        await alice.page.waitForTimeout(400);
      }
    };
    await alice.page.setViewportSize(PHONE);
    await alice.page.waitForTimeout(400);
    await alice.page.screenshot({ path: join(SHOTS, 'composer-390-light.png') });
    await alice.page.emulateMedia({ colorScheme: 'dark' });
    await alice.page.waitForTimeout(400);
    await alice.page.screenshot({ path: join(SHOTS, 'composer-390-dark.png') });
    await alice.page.emulateMedia({ colorScheme: 'light' });
    await alice.page.setViewportSize(DESKTOP);
    await alice.page.waitForTimeout(500);
    await openChatIfNeeded(bob.name);
    await alice.page.screenshot({ path: join(SHOTS, 'composer-1280-light.png') });
    await alice.page.emulateMedia({ colorScheme: 'dark' });
    await alice.page.waitForTimeout(400);
    await alice.page.screenshot({ path: join(SHOTS, 'composer-1280-dark.png') });
    await alice.page.emulateMedia({ colorScheme: 'light' });
    await alice.page.setViewportSize(PHONE);
    await alice.page.waitForTimeout(400);
  }

  // Send the pasted GIF, PDF and photo with one caption. GIF and PDF keep their names and kinds.
  await fill(alice.page, `Message ${bob.name}`, 'clip and report');
  await button(alice.page, 'Send').click();
  await expect(bob.page.getByLabel('They said: clip and report')).toBeVisible();
  await expect(bob.page.getByLabel('Photo image.gif')).toBeVisible();
  await expect(bob.page.getByRole('button', { name: /^File file\.pdf,/ })).toBeVisible();
  await expect(bob.page.getByLabel('Photo trail.jpg').first()).toBeVisible();
  await expect(alice.page.getByRole('button', { name: /^Remove / })).toHaveCount(0);
  await expect(field).toHaveValue('');
  await expect(field).toBeFocused();

  // The field still has the same accessible name and cannot be nudged out of place at 360 px.
  await alice.page.setViewportSize({ width: 360, height: 800 });
  await expect(field).toBeVisible();
  const box = await field.boundingBox();
  expect(box).not.toBeNull();
  expect(box!.x).toBeGreaterThanOrEqual(0);
  expect(box!.x + box!.width).toBeLessThanOrEqual(360);

  await alice.ctx.close();
  await bob.ctx.close();
});
