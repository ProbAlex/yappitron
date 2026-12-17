// Calls against a real LiveKit SFU (started by e2e/run.sh with YAP_E2E_CALLS=1). Headed Chromium
// under X11 with fake camera, microphone and screen (see docs/CALLS.md). Skipped without
// YAP_E2E_CALLS so the default `scripts/check.sh e2e` stays fast.
import { test, expect, type Browser } from '@playwright/test';
import { mkdirSync } from 'node:fs';
import path from 'node:path';
import { acceptChat, button, control, expectGone, expectSeen, expectTile, mediaReport, person, openChat, type Person } from './calls.helpers';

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

    await expectSeen(bob.page, `${alice.name} is calling`);
    await shot(bob, 'incoming-call-banner-desktop');
    await button(bob.page, 'Join').click();

    await expectSeen(alice.page, 'Encrypted end to end');
    await expectSeen(bob.page, 'Encrypted end to end');
    // The other person's tile is there, named by username (never a device id).
    await expectTile(alice.page, bob.name, 'microphone', 45_000);
    await expectTile(bob.page, alice.name, 'microphone', 45_000);

    // Media flows both ways: video frames decoded and audio bytes received, and a <video> is playing.
    for (const p of [alice, bob]) {
      await expect
        .poll(async () => {
          const r = await mediaReport(p.page);
          return r.inbound.some((i) => i.kind === 'video' && i.framesDecoded > 0) && r.inbound.some((i) => i.kind === 'audio' && i.bytesReceived > 0);
        }, { timeout: 60_000 })
        .toBe(true);
      await expect
        .poll(async () => (await mediaReport(p.page)).videos.some((v) => v.w > 0 && v.h > 0 && !v.paused), { timeout: 30_000 })
        .toBe(true);
    }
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
    await expectGone(alice.page, 'Encrypted end to end');
    await expectGone(bob.page, 'Encrypted end to end');
  });

  test('a call is also readable on a phone-sized screen', async () => {
    await alice.page.setViewportSize({ width: 390, height: 844 });
    await bob.page.setViewportSize({ width: 390, height: 844 });
    await openChat(alice, bob.name);
    await button(alice.page, 'Start voice call').click();
    await expectSeen(bob.page, `${alice.name} is calling`);
    await shot(bob, 'incoming-call-banner-phone');
    await button(bob.page, 'Join').click();
    await expectTile(alice.page, bob.name, 'microphone', 45_000);
    await shot(alice, 'call-1to1-phone-alice');
    await control(alice.page, 'Leave call').click();
    await control(bob.page, 'Leave call').click();
  });

  test('three people in a group call', async () => {
    test.skip(true, 'the client has no group creation yet (feature/groups); the group grid is covered by widget tests');
  });

  test('a participant with the wrong key does not render video', async () => {
    test.skip(true, 'needs a test hook that installs a wrong key on one side; the spike verified this (docs/spikes/calls.md)');
  });
});
