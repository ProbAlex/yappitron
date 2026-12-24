// Calls against a real LiveKit SFU (started by e2e/run.sh with YAP_E2E_CALLS=1). Headed Chromium
// under X11 with fake camera, microphone and screen (see docs/CALLS.md). Skipped without
// YAP_E2E_CALLS so the default `scripts/check.sh e2e` stays fast.
import { test, expect, type Browser } from '@playwright/test';
import { mkdirSync } from 'node:fs';
import path from 'node:path';
import { acceptChat, button, control, expectGone, fill, expectSeen, expectTile, mediaReport, person, openChat, type Person } from './calls.helpers';
import { openNewGroup } from './helpers';

const enabled = process.env.YAP_E2E_CALLS === '1';
const origin = new URL(process.env.E2E_URL ?? 'http://127.0.0.1:18090').origin;
const shots = process.env.E2E_SCREENSHOTS === '1';
const shotDir = path.join(__dirname, '..', 'screenshots');

// Use the X display and keep Wayland out of it: the fake screen capture and the X11 windows need it.
const env: Record<string, string> = {};
for (const [k, v] of Object.entries(process.env)) {
  if (v !== undefined && k !== 'WAYLAND_DISPLAY' && k !== 'XDG_SESSION_TYPE') env[k] = v;
}
env.GDK_BACKEND = 'x11';

test.use({
  headless: false,
  viewport: { width: 1280, height: 800 },
  launchOptions: {
    env,
    args: [
      '--ozone-platform=x11',
      '--use-fake-ui-for-media-stream',
      '--use-fake-device-for-media-stream',
      '--auto-select-desktop-capture-source=Entire screen',
      '--auto-accept-this-tab-capture',
      '--enable-usermedia-screen-capturing',
      // Headed windows on a bare X display are often "occluded" by each other; Chromium would then
      // stop drawing them, and Flutter would stop updating that page. Keep every page live.
      '--disable-backgrounding-occluded-windows',
      '--disable-renderer-backgrounding',
      '--disable-background-timer-throttling',
      '--no-sandbox',
    ],
  },
});

async function shot(p: Person, name: string) {
  if (!shots) return;
  mkdirSync(shotDir, { recursive: true });
  await p.page.waitForTimeout(600); // let the last frame paint
  await p.page.screenshot({ path: path.join(shotDir, `${name}.png`) });
}

test.describe('calls', () => {
  test.describe.configure({ mode: 'serial' });
  test.skip(!enabled, 'calls need a LiveKit SFU and a display: set YAP_E2E_CALLS=1 (see docs/CALLS.md)');

  let alice: Person;
  let bob: Person;

  test.beforeAll(async ({ browser }: { browser: Browser }) => {
    alice = await person(browser, 'alice', origin);
    bob = await person(browser, 'bob', origin);
    await acceptChat(alice, bob, 'calls: hello bob');
  });

  test.afterAll(async () => {
    await alice?.ctx.close();
    await bob?.ctx.close();
  });

  test('alice calls bob: bob is rung, joins, and each sees and hears the other, encrypted', async () => {
    await button(alice.page, 'Start video call').click();
    await expectSeen(alice.page, 'Waiting for others to join');

    await expectSeen(bob.page, `Incoming call from ${alice.name}`);
    await shot(bob, 'incoming-call-banner-desktop');
    await button(bob.page, 'Accept').click();

    await expectSeen(alice.page, 'End-to-end encrypted');
    await expectSeen(bob.page, 'End-to-end encrypted');
    // The other person's tile is there, named by username (never a device id).
    await expectTile(alice.page, bob.name, 'microphone', 45_000);
    await expectTile(bob.page, alice.name, 'microphone', 45_000);

    // Media flows both ways. Alice started a video call; Bob joined from the banner, which joins with
    // the camera off. So Bob sees Alice's video and hears her; Alice hears Bob and sees his video
    // only once he turns the camera on.
    const flowing = async (p: Person, video: boolean) => {
      await expect
        .poll(async () => {
          const r = await mediaReport(p.page);
          const audio = r.inbound.some((i) => i.kind === 'audio' && i.bytesReceived > 0);
          const frames = r.inbound.some((i) => i.kind === 'video' && i.framesDecoded > 0);
          return audio && (!video || frames);
        }, { timeout: 60_000 })
        .toBe(true);
    };
    await flowing(bob, true);
    await flowing(alice, false);
    await expect
      .poll(async () => (await mediaReport(bob.page)).videos.some((v) => v.w > 0 && v.h > 0 && !v.paused), { timeout: 30_000 })
      .toBe(true);
    await control(bob.page, 'Turn camera on').click();
    await expectTile(alice.page, bob.name, 'camera on', 30_000);
    await flowing(alice, true);
    await expect
      .poll(async () => (await mediaReport(alice.page)).videos.some((v) => v.w > 0 && v.h > 0 && !v.paused), { timeout: 30_000 })
      .toBe(true);
    // The calls' frame encryption worker is what decodes the frames.
    for (const p of [alice, bob]) expect((await mediaReport(p.page)).workers).toBeGreaterThan(0);
    await shot(alice, 'call-1to1-desktop-alice');
    await shot(bob, 'call-1to1-desktop-bob');
  });

  test('mute and screen share show on the other side', async () => {
    await control(bob.page, 'Mute microphone').click();
    await expectTile(alice.page, bob.name, 'microphone off', 20_000);
    await control(bob.page, 'Unmute microphone').click();
    await expectTile(alice.page, bob.name, 'microphone on', 20_000);

    await control(bob.page, 'Share screen').click();
    await expectSeen(alice.page, 'shared screen', 45_000);
    await expect
      .poll(async () => (await mediaReport(alice.page)).videos.some((v) => v.w >= 640 && v.h > 0), { timeout: 60_000 })
      .toBe(true);
    await shot(alice, 'screen-share-desktop-alice');
    await control(bob.page, 'Stop sharing').click();
    await expectGone(alice.page, 'shared screen', 20_000);
  });

  test('hang up: the other person stays in the call alone until they leave too', async () => {
    await control(bob.page, 'Leave call').click();
    await expectSeen(alice.page, 'Waiting for others to join', 20_000);
    await control(alice.page, 'Leave call').click();
    await expectGone(alice.page, 'End-to-end encrypted');
    await expectGone(bob.page, 'End-to-end encrypted');
  });

  test('a call is also readable on a phone-sized screen', async () => {
    await alice.page.setViewportSize({ width: 390, height: 844 });
    await bob.page.setViewportSize({ width: 390, height: 844 });
    // Bob's browser is a phone browser: it cannot capture a screen (no getDisplayMedia).
    await bob.ctx.addInitScript(() => { delete (MediaDevices.prototype as any).getDisplayMedia; });
    await bob.page.reload();
    await expect(bob.page.getByText(alice.name).first()).toBeVisible();
    await openChat(alice, bob.name);
    await button(alice.page, 'Start voice call').click();
    await expectSeen(bob.page, `Incoming call from ${alice.name}`);
    await shot(bob, 'incoming-call-banner-phone');
    await button(bob.page, 'Accept').click();
    await expectTile(alice.page, bob.name, 'microphone', 45_000);
    await shot(alice, 'call-1to1-phone-alice');
    // Alice can share her screen; Bob is not offered a button that cannot work.
    await expect(control(alice.page, 'Share screen')).toBeVisible();
    await expect(control(bob.page, 'Leave call')).toBeVisible();
    await expect(control(bob.page, 'Turn camera on')).toBeVisible();
    await expect(control(bob.page, 'Share screen')).toHaveCount(0);
    await control(alice.page, 'Leave call').click();
    await control(bob.page, 'Leave call').click();
  });

  test('leaving keeps the call going and the chat header joins it again', async () => {
    test.setTimeout(180_000);
    await expectGone(alice.page, 'End-to-end encrypted');
    await expectGone(bob.page, 'End-to-end encrypted');
    await alice.page.setViewportSize({ width: 1280, height: 800 });
    await bob.page.setViewportSize({ width: 1280, height: 800 });
    // Alice is already in the chat with Bob; start a video call from its header.
    await button(alice.page, 'Start video call').click();
    await expectSeen(bob.page, `Incoming call from ${alice.name}`);
    await button(bob.page, 'Accept').click();
    await expectSeen(alice.page, 'End-to-end encrypted');
    await expectSeen(bob.page, 'End-to-end encrypted');
    await expectTile(alice.page, bob.name, 'microphone', 45_000);
    await expectTile(bob.page, alice.name, 'microphone', 45_000);

    // Alice leaves; Bob stays in the call.
    await control(alice.page, 'Leave call').click();
    await expectGone(alice.page, 'End-to-end encrypted');
    await expectSeen(bob.page, 'Waiting for others to join', 20_000);

    // Back in the chat, Alice sees Join call instead of the start-call buttons.
    await expect(button(alice.page, 'Join call')).toBeVisible({ timeout: 20_000 });
    await expect(button(alice.page, 'Start video call')).toHaveCount(0);
    await shot(alice, 'call-rejoin-button-desktop-alice');

    // Alice joins the same call; both see each other again and media flows.
    await button(alice.page, 'Join call').click();
    await expectSeen(alice.page, 'End-to-end encrypted');
    await expectTile(alice.page, bob.name, 'microphone', 45_000);
    await expectTile(bob.page, alice.name, 'microphone', 45_000);
    await expect
      .poll(async () => {
        const r = await mediaReport(alice.page);
        return r.inbound.some((i) => i.kind === 'audio' && i.bytesReceived > 0);
      }, { timeout: 60_000 })
      .toBe(true);
    await shot(alice, 'call-rejoined-desktop-alice');

    await control(alice.page, 'Leave call').click();
    await control(bob.page, 'Leave call').click();
    await expectGone(alice.page, 'End-to-end encrypted');
    await expectGone(bob.page, 'End-to-end encrypted');
  });

  test('three people in a group call', async ({ browser }: { browser: Browser }) => {
    test.setTimeout(300_000);
    const a = await person(browser, 'alice', origin);
    const b = await person(browser, 'bob', origin);
    const c = await person(browser, 'carol', origin);
    try {
      const title = 'Trio';
      await openNewGroup(a.page);
      for (const other of [b, c]) {
        await fill(a.page, 'Their username', other.name);
        await a.page.keyboard.press('Enter');
      }
      await expect(a.page.getByText('3 of 10')).toBeVisible();
      await fill(a.page, 'Group name (optional)', title);
      // The first message creates the group.
      await fill(a.page, 'Message the group', 'hi all');
      await a.page.keyboard.press('Enter');
      await expect(a.page.getByRole('textbox', { name: 'Message the group' })).toBeVisible();
      for (const p of [b, c]) {
        await button(p.page, `Accept ${title}`).click();
        await p.page.getByRole('button', { name: new RegExp(`^${title}`) }).first().click();
        await expect(p.page.getByRole('textbox', { name: 'Message the group' })).toBeEnabled();
      }

      // Alice rings the group; both accept from their banner.
      await button(a.page, 'Start voice call').click();
      for (const p of [b, c]) {
        await expectSeen(p.page, `Incoming call from ${a.name}`);
        await button(p.page, 'Accept').click();
      }
      // Everyone sees the two others, named by username, in a call that says it is encrypted.
      for (const [p, others] of [[a, [b, c]], [b, [a, c]], [c, [a, b]]] as [Person, Person[]][]) {
        await expectSeen(p.page, 'End-to-end encrypted');
        for (const o of others) await expectTile(p.page, o.name, 'microphone', 60_000);
      }
      // Audio flows to each of them from the other two.
      for (const p of [a, b, c]) {
        await expect
          .poll(async () => (await mediaReport(p.page)).inbound.filter((i) => i.kind === 'audio' && i.bytesReceived > 0).length, { timeout: 60_000 })
          .toBeGreaterThanOrEqual(2);
      }
      await shot(a, 'call-group-desktop-alice');
      for (const p of [c, b, a]) await control(p.page, 'Leave call').click();
      for (const p of [a, b, c]) await expectGone(p.page, 'End-to-end encrypted');
    } finally {
      await a.ctx.close();
      await b.ctx.close();
      await c.ctx.close();
    }
  });

  test('a participant with the wrong key does not render video', async () => {
    test.skip(true, 'needs a test hook that installs a wrong key on one side; the spike verified this (docs/spikes/calls.md)');
  });
});
