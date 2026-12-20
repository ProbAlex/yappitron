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
    await alice.page.mouse.move(rect.x + rect.width / 2, rect.y + rect.height / 2);
    await alice.page.mouse.down();
    await alice.page.waitForTimeout(2200);
    await alice.page.mouse.up();
    await expect(button(bob.page, 'Play voice message')).toBeVisible({ timeout: 30_000 });
    await button(bob.page, 'Play voice message').click();
    await expect(button(bob.page, 'Pause voice message')).toBeVisible();
    await expect(button(bob.page, 'Play voice message')).toBeVisible({ timeout: 15_000 });
  } finally {
    await alice.ctx.close();
    await bob.ctx.close();
  }
});
