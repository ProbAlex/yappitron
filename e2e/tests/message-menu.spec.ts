import { test, expect, type Browser, type Page } from '@playwright/test';
import { addPerson, button, fill, openNewChat, signup } from './helpers';

async function person(browser: Browser, label: string) {
  const ctx = await browser.newContext({ viewport: { width: 390, height: 844 } });
  const page = await ctx.newPage();
  const name = `e2e${label}${Math.random().toString(36).slice(2, 8)}`;
  await signup(page, name);
  return { ctx, page, name };
}

async function openActions(page: Page, label: string) {
  const message = page.getByLabel(label, { exact: true });
  await expect(message).toBeVisible();
  const rect = await message.boundingBox();
  if (!rect) throw new Error('Missing message bounds');
  await page.mouse.move(rect.x + rect.width / 2, rect.y + rect.height / 2);
  await page.mouse.down();
  await page.waitForTimeout(1000);
  await page.mouse.up();
  await expect(button(page, 'Delete for me')).toBeVisible();
}

test('message actions edit, react, reply, retract, and hide locally', async ({ browser }) => {
  test.setTimeout(240_000);
  const alice = await person(browser, 'menualice');
  const bob = await person(browser, 'menubob');
  try {
    const a = alice.page;
    const b = bob.page;
    await openNewChat(a);
    await addPerson(a, bob.name);
    await fill(a, `Message ${bob.name}`, 'original message');
    await a.keyboard.press('Enter');
    await b.getByRole('button', { name: /original message/ }).first().click();
    await button(b, 'Accept').click();
    await openActions(a, 'You said: original message');
    await button(a, 'Edit').click();
    await fill(a, `Message ${bob.name}`, 'corrected message');
    await button(a, 'Send').click();
    await expect(b.getByLabel('They said: corrected message')).toBeVisible();

    await openActions(b, 'They said: corrected message');
    await button(b, 'React with Heart').click();
    await expect(b.getByRole('button', { name: /❤️/ })).toBeVisible();
    await openActions(b, 'They said: corrected message');
    await button(b, 'Reply').click();
    await fill(b, `Message ${alice.name}`, 'thanks for clarifying');
    await button(b, 'Send').click();
    await expect(a.getByLabel('They said: thanks for clarifying')).toBeVisible();

    await openActions(a, 'You said: corrected message');
    await button(a, 'Delete for everyone').click();
    await button(a, 'Delete for everyone').click();
    await expect(b.getByText('Message deleted').first()).toBeVisible();
    await openActions(a, 'They said: thanks for clarifying');
    await button(a, 'Delete for me').click();
    await expect(a.getByLabel('They said: thanks for clarifying')).toHaveCount(0);
    await expect(b.getByLabel('You said: thanks for clarifying')).toBeVisible();
  } finally {
    await alice.ctx.close();
    await bob.ctx.close();
  }
});
