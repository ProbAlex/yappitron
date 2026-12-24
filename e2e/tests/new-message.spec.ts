// The "New message" sheet end to end: a direct message, a name nobody has, a group of three with a
// name, and backing out (which creates nothing). Screenshots of the sheet in light and dark, at phone
// width, run only with E2E_SCREENSHOTS=1 and go to e2e/screenshots/ (git-ignored).
import { test, expect, Browser, Page } from '@playwright/test';
import { mkdirSync } from 'node:fs';
import { join } from 'node:path';
import { addPerson, button, fill, openNewChat, openNewGroup, signup } from './helpers';

const PHONE = { width: 390, height: 844 };
const OUT = join(__dirname, '..', 'screenshots');

async function newUser(browser: Browser, label: string, scheme: 'light' | 'dark' = 'light') {
  const name = `e2e${label}${Math.random().toString(36).slice(2, 8)}`;
  const ctx = await browser.newContext({ viewport: PHONE, colorScheme: scheme });
  const page = await ctx.newPage();
  page.on('pageerror', (e) => console.log(`[${label}] PAGE ERROR: ${e.message}`));
  await signup(page, name);
  return { ctx, page, name };
}

/** A name that no account has (lowercase, at least three characters). */
const nobody = () => `e2enobody${Math.random().toString(36).slice(2, 8)}`;

const composerFor = (page: Page, name: string) =>
  page.getByRole('textbox', { name: `Message ${name}`, exact: true });

test.describe('new message', () => {
  test.setTimeout(240_000);

  test('a direct message: one person, and the first message starts the chat', async ({ browser }) => {
    const alice = await newUser(browser, 'alice');
    const bob = await newUser(browser, 'bob');

    await openNewChat(alice.page);
    await addPerson(alice.page, bob.name);
    await expect(alice.page.getByRole('group', { name: /Direct chat/ })).toBeVisible();
    await expect(alice.page.getByText("They'll see this as a request until they accept.")).toBeVisible();

    // Nothing was created by adding the person. The first message creates the chat.
    await fill(alice.page, `Message ${bob.name}`, 'hello bob, it is alice');
    await alice.page.keyboard.press('Enter');
    await expect(alice.page.getByLabel('You said: hello bob, it is alice')).toBeVisible();
    await expect(bob.page.getByText('Message requests')).toBeVisible();
    await expect(bob.page.getByRole('button', { name: /hello bob, it is alice/ })).toBeVisible();
  });

  test('a name nobody has gets one neutral line, and no chip', async ({ browser }) => {
    const alice = await newUser(browser, 'alice');
    await openNewChat(alice.page);
    await fill(alice.page, 'Their username', nobody());
    await alice.page.keyboard.press('Enter');
    await expect(
      alice.page.getByText("We can't find anyone like that, or they don't take messages from new people.").first(),
    ).toBeVisible();
    await expect(alice.page.getByRole('textbox', { name: /^Message / })).toHaveCount(0);
  });

  test('a group of three with a name: the first message makes it', async ({ browser }) => {
    const alice = await newUser(browser, 'alice');
    const bob = await newUser(browser, 'bob');
    const carol = await newUser(browser, 'carol');
    const title = 'Trio';

    await openNewGroup(alice.page);
    await fill(alice.page, 'Their username', bob.name);
    await alice.page.keyboard.press('Enter');
    await fill(alice.page, 'Their username', carol.name);
    await alice.page.keyboard.press('Enter');
    await expect(alice.page.getByText('New group', { exact: true })).toBeVisible();
    await expect(alice.page.getByText('3 of 10')).toBeVisible();
    await fill(alice.page, 'Group name (optional)', title);
    await fill(alice.page, 'Message the group', 'hi all, it is alice');
    await alice.page.keyboard.press('Enter');

    await expect(alice.page.getByLabel('You said: hi all, it is alice')).toBeVisible();
    await expect(alice.page.getByRole('textbox', { name: 'Message the group' })).toBeVisible();
    await expect(bob.page.getByRole('button', { name: new RegExp(`${alice.name} invited you to ${title}`) })).toBeVisible();
    await expect(carol.page.getByRole('button', { name: new RegExp(`${alice.name} invited you to ${title}`) })).toBeVisible();
  });

  test('backing out creates nothing: Cancel, then Escape', async ({ browser }) => {
    const alice = await newUser(browser, 'alice');
    const bob = await newUser(browser, 'bob');

    await openNewChat(alice.page);
    await addPerson(alice.page, bob.name);
    await fill(alice.page, `Message ${bob.name}`, 'never sent');
    await button(alice.page, 'Cancel').click();
    await expect(alice.page.getByRole('textbox', { name: 'Their username', exact: true })).toHaveCount(0);

    await openNewChat(alice.page);
    await addPerson(alice.page, bob.name);
    await alice.page.keyboard.press('Escape');
    await expect(alice.page.getByRole('textbox', { name: 'Their username', exact: true })).toHaveCount(0);

    // The chat list is still empty, and Bob has no request.
    await expect(alice.page.getByText('No conversations yet')).toBeVisible();
    await expect(bob.page.getByText('Message requests')).toHaveCount(0);
  });

  test('screenshots: empty, one person, an error, a group of three with a name (light and dark)', async ({ browser }) => {
    test.skip(!process.env.E2E_SCREENSHOTS, 'set E2E_SCREENSHOTS=1 to take the new message screenshots');
    mkdirSync(OUT, { recursive: true });
    const bob = await newUser(browser, 'bob');
    const carol = await newUser(browser, 'carol');
    const dan = await newUser(browser, 'dan');

    for (const scheme of ['light', 'dark'] as const) {
      const suffix = scheme === 'dark' ? '-dark' : '';
      const alice = await newUser(browser, 'alice', scheme);
      const shot = async (name: string) => {
        await alice.page.waitForTimeout(500);
        await alice.page.screenshot({ path: join(OUT, `new-message-${name}${suffix}.png`) });
      };

      await openNewChat(alice.page);
      await shot('empty');

      await addPerson(alice.page, bob.name);
      await shot('one');

      await fill(alice.page, 'Their username', nobody());
      await alice.page.keyboard.press('Enter');
      await expect(alice.page.getByText("We can't find anyone like that, or they don't take messages from new people.").first()).toBeVisible();
      await shot('error');

      // Group mode: three chips, a name.
      await fill(alice.page, 'Their username', carol.name);
      await alice.page.keyboard.press('Enter');
      await fill(alice.page, 'Their username', dan.name);
      await alice.page.keyboard.press('Enter');
      await fill(alice.page, 'Group name (optional)', 'Trio');
      await expect(alice.page.getByText('4 of 10')).toBeVisible();
      await shot('group');
      await alice.ctx.close();
    }
  });
});
