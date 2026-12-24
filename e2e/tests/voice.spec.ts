import { test, expect, type Browser } from '@playwright/test';
import { addPerson, button, fill, openNewChat, signup } from './helpers';

test.use({ launchOptions: { args: ['--use-fake-device-for-media-stream', '--use-fake-ui-for-media-stream'] } });

async function person(browser: Browser, label: string) {
  const ctx = await browser.newContext({ viewport: { width: 390, height: 844 }, permissions: ['microphone'] });
  const page = await ctx.newPage();
  const name = `e2e${label}${Math.random().toString(36).slice(2, 8)}`;
  await signup(page, name);
  return { ctx, page, name };
}

test('hold to record, send, and play a voice note', async ({ browser }) => {
  test.setTimeout(240_000);
  const alice = await person(browser, 'voicealice');
  const bob = await person(browser, 'voicebob');
  try {
    await openNewChat(alice.page);
    await addPerson(alice.page, bob.name);
    await fill(alice.page, `Message ${bob.name}`, 'voice test');
    await alice.page.keyboard.press('Enter');
    await bob.page.getByRole('button', { name: /voice test/ }).first().click();
    await button(bob.page, 'Accept').click();
    const mic = button(alice.page, 'Record voice message');
    await expect(mic).toBeEnabled();
    const rect = await mic.boundingBox();
    if (!rect) throw new Error('Microphone control not visible');
    // A click is not a hold: it must not open the recorder.
    await mic.click();
    await alice.page.mouse.move(0, 0);
    await alice.page.waitForTimeout(600);
    await expect(alice.page.getByRole('button', { name: 'Stop recording' })).toHaveCount(0);
    await expect(button(alice.page, 'Record voice message')).toBeVisible();
    await alice.page.mouse.move(rect.x + rect.width / 2, rect.y + rect.height / 2);
    await alice.page.mouse.down();
    await alice.page.waitForTimeout(2200);
    await alice.page.mouse.up();
    await expect(button(bob.page, 'Play voice message')).toBeVisible({ timeout: 30_000 });
    await button(bob.page, 'Play voice message').click();
    // Move the pointer off the button: while hovered its tooltip is part of the
    // button's accessible name on Flutter web, so an exact-name match would miss it.
    await bob.page.mouse.move(0, 0);
    await expect(button(bob.page, 'Pause voice message')).toBeVisible();
    await expect(button(bob.page, 'Play voice message')).toBeVisible({ timeout: 15_000 });
  } finally {
    await alice.ctx.close();
    await bob.ctx.close();
  }
});
