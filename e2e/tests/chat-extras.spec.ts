import { test, expect } from '@playwright/test';
import { readFileSync } from 'node:fs';
import { join } from 'node:path';
import { button, fill, signup } from './helpers';

test('profile invite, local search, pasted photo and shared media', async ({ browser }) => {
  test.setTimeout(240_000);
  const ctxA = await browser.newContext({ viewport: { width: 390, height: 844 } });
  const ctxB = await browser.newContext({ viewport: { width: 390, height: 844 } });
  const a = await ctxA.newPage();
  const b = await ctxB.newPage();
  const tag = Math.random().toString(36).slice(2, 8);
  const alice = `e2eextraa${tag}`;
  const bob = `e2eextrab${tag}`;
  try {
    await signup(a, alice);
    await signup(b, bob);
    await a.goto(`/@${bob}`);
    await expect(a.getByRole('textbox', { name: `Message ${bob}`, exact: true })).toBeVisible();
    await fill(a, `Message ${bob}`, 'meet at the library');
    await a.keyboard.press('Enter');
    await expect(a.getByLabel('You said: meet at the library')).toBeVisible();
    await b.getByRole('button', { name: /meet at the library/ }).first().click();
    await button(b, 'Accept').click();

    await button(a, 'Chat menu').click();
    await button(a, 'Search in chat').click();
    await fill(a, 'Search in chat', 'library');
    await a.getByRole('button', { name: /meet at the library/ }).click();
    await expect(a.getByLabel('You said: meet at the library')).toBeVisible();

    // Create a clipboard event with an image, just as a browser does when pasting a screenshot.
    // The file stages on the message bar; the caption is typed in the main message field.
    await a.getByRole('textbox', { name: `Message ${bob}` }).click();
    const photo = readFileSync(join(__dirname, '..', 'fixtures', 'photo.png')).toString('base64');
    await a.evaluate((data) => {
      const bytes = Uint8Array.from(atob(data), c => c.charCodeAt(0));
      const transfer = new DataTransfer();
      transfer.items.add(new File([bytes], 'pasted.png', { type: 'image/png' }));
      document.activeElement?.dispatchEvent(new ClipboardEvent('paste', { clipboardData: transfer, bubbles: true, cancelable: true }));
    }, photo);
    await expect(a.getByRole('alertdialog')).toHaveCount(0);
    await expect(a.getByRole('button', { name: 'Remove pasted.png' })).toBeVisible();
    await fill(a, `Message ${bob}`, 'from the clipboard');
    await button(a, 'Send').click();
    await expect(b.getByLabel('They said: from the clipboard')).toBeVisible();
    await expect(b.getByLabel(/pasted\.jpg/).first()).toBeVisible();
    await button(a, 'Chat menu').click();
    await button(a, 'Shared media').click();
    await expect(a.getByText('Shared media').first()).toBeVisible();
    await expect(a.getByLabel(/pasted\.jpg/).first()).toBeVisible();
  } finally {
    await ctxA.close();
    await ctxB.close();
  }
});
