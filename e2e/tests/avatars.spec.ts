// End-to-end profile pictures: set in Settings, E2EE-shared with an accepted peer, shown on
// phone chat list & chat header (with visual screenshots), and removed cleanly.
import { test, expect, Browser, Page } from '@playwright/test';
import { mkdirSync } from 'node:fs';
import { join } from 'node:path';
import { fill, button, openNewChat, addPerson, signup } from './helpers';

const SHOTS = join(__dirname, '..', 'screenshots');
mkdirSync(SHOTS, { recursive: true });

// A real 4x4 vibrant teal/coral PNG so the browser can decode, center-crop, and display it.
const SAMPLE_PNG = Buffer.from(
  'iVBORw0KGgoAAAANSUhEUgAAAAQAAAAECAIAAAAmkwkpAAAAFElEQVR4nGP4z8DAAMb//0MZBDkA+EkT7YP5CsUAAAAASUVORK5CYII=',
  'base64',
);

test('user sets an E2EE profile picture in Settings, peer sees it, and removal reverts it', async ({ browser }: { browser: Browser }) => {
  test.setTimeout(180_000);
  const origin = new URL(process.env.E2E_URL ?? 'http://127.0.0.1:18090').host;
  const foreign: string[] = [];
  const errors: string[] = [];

  async function phoneUser(label: string) {
    const name = `e2e${label}${Math.random().toString(36).slice(2, 8)}`;
    const ctx = await browser.newContext({
      viewport: { width: 390, height: 844 },
      isMobile: true,
      hasTouch: true,
    });
    const page = await ctx.newPage();
    page.on('pageerror', (e) => errors.push(`[${label}] pageerror: ${e.message}`));
    page.on('console', (m) => {
      if (m.type() === 'error' && !/status of 404/.test(m.text())) {
        errors.push(`[${label}] console.error: ${m.text()}`);
      }
    });
    page.on('request', (r) => {
      const u = new URL(r.url());
      if (u.protocol.startsWith('http') && u.host !== origin) foreign.push(`${label}: ${u.host}`);
    });
    await signup(page, name);
    return { ctx, page, name };
  }

  const alice = await phoneUser('ava');
  const bob = await phoneUser('avb');

  try {
    // Establish an accepted 1:1 conversation.
    await openNewChat(alice.page);
    await addPerson(alice.page, bob.name);
    await fill(alice.page, `Message ${bob.name}`, 'avatar check');
    await button(alice.page, 'Send').click();
    await expect(alice.page.getByLabel('You said: avatar check')).toBeVisible();

    await bob.page.getByRole('button', { name: /avatar check/ }).first().click();
    await button(bob.page, 'Accept').click();
    await expect(bob.page.getByRole('textbox', { name: `Message ${alice.name}` })).toBeEnabled();

    // Go back to Chats on both phones.
    await button(alice.page, 'Back').click();
    await button(bob.page, 'Back').click();

    // Alice opens Settings and sets her profile picture from the Settings profile card.
    await button(alice.page, 'Account').click();
    await alice.page.getByRole('menuitem', { name: 'Settings' }).click();
    await expect(alice.page.getByRole('button', { name: 'Change profile picture' })).toBeVisible({ timeout: 15_000 });

    // Start listening for Bob's encrypted avatar fetch before Alice uploads.
    const bobAvatarFetch = bob.page.waitForResponse(
      (r) => r.url().includes(`/api/v1/users/${alice.name}/avatar`) && r.status() === 200,
      { timeout: 30_000 },
    );

    await alice.page.getByRole('button', { name: 'Change profile picture' }).click();
    await expect(button(alice.page, 'Choose photo')).toBeVisible();

    const alicePut = alice.page.waitForResponse(
      (r) => r.url().endsWith('/api/v1/account/avatar') && r.request().method() === 'PUT',
      { timeout: 20_000 },
    );
    const chooserPromise = alice.page.waitForEvent('filechooser');
    await button(alice.page, 'Choose photo').click();
    await (await chooserPromise).setFiles({
      name: 'portrait.png',
      mimeType: 'image/png',
      buffer: SAMPLE_PNG,
    });

    const putResp = await alicePut;
    expect(putResp.status()).toBe(200);
    await expect(button(alice.page, 'Remove photo')).toBeVisible({ timeout: 15_000 });
    await alice.page.waitForTimeout(400);
    await alice.page.screenshot({ path: join(SHOTS, 'v51-avatar-sheet-phone.png') });

    await button(alice.page, 'Done').click();
    await alice.page.waitForTimeout(400);
    await alice.page.screenshot({ path: join(SHOTS, 'v51-settings-avatar-phone.png') });

    // Bob automatically receives Alice's E2EE avatar key via MLS control and fetches her avatar.
    const fetched = await bobAvatarFetch;
    expect(fetched.headers()['cache-control']).toContain('private');
    await bob.page.waitForTimeout(600);
    await bob.page.screenshot({ path: join(SHOTS, 'v51-chatlist-avatar-phone.png') });

    // Bob opens the chat and verifies header avatar + '+' attach menu with GIF option.
    await bob.page.getByRole('button', { name: new RegExp(alice.name) }).first().click();
    await expect(bob.page.getByRole('textbox', { name: `Message ${alice.name}` })).toBeEnabled();
    await bob.page.waitForTimeout(500);
    await bob.page.screenshot({ path: join(SHOTS, 'v51-chat-avatar-phone.png') });

    await button(bob.page, 'Attach a photo, video or file').click();
    await expect(bob.page.getByRole('menuitem', { name: 'Photo or video' })).toBeVisible();
    await expect(bob.page.getByRole('menuitem', { name: 'GIF' })).toBeVisible();
    await expect(bob.page.getByRole('menuitem', { name: 'File' })).toBeVisible();
    await bob.page.keyboard.press('Escape');

    // Alice opens Account -> Profile picture and removes her profile picture.
    await alice.page.getByRole('button', { name: /^Account\b/ }).click();
    await expect(alice.page.getByRole('button', { name: /^Profile picture/ })).toBeVisible({ timeout: 15_000 });
    await alice.page.getByRole('button', { name: /^Profile picture/ }).click();
    await expect(button(alice.page, 'Remove photo')).toBeVisible();

    const aliceDel = alice.page.waitForResponse(
      (r) => r.url().endsWith('/api/v1/account/avatar') && r.request().method() === 'DELETE',
      { timeout: 20_000 },
    );
    await button(alice.page, 'Remove photo').click();
    expect((await aliceDel).status()).toBe(200);
    await expect(button(alice.page, 'Remove photo')).toHaveCount(0, { timeout: 15_000 });

    expect(errors).toEqual([]);
    expect(foreign, 'the app must never contact a third party').toEqual([]);
  } finally {
    await alice.ctx.close();
    await bob.ctx.close();
  }
});
