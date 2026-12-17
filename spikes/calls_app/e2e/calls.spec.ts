import { test, expect, type BrowserContext, type Page } from '@playwright/test';
import { openApp, spike, stats, waitUntil, randomKeyHex, roomName, tokenFor, WS_URL } from './helpers';
const remote = (s: any, identity: string, source: string) =>
  (s.remote as any[]).find((r) => r.identity === identity && r.source === source);

// Each "client" is its own browser context (separate profile, separate Flutter app instance).
async function client(browser: import('@playwright/test').Browser, name: string) {
  const ctx: BrowserContext = await browser.newContext({ viewport: { width: 1280, height: 800 } });
  await ctx.grantPermissions(['camera', 'microphone'], { origin: new URL(WS_URL.replace('ws', 'http')).origin });
  const page: Page = await ctx.newPage();
  page.on('console', (m) => {
    if (m.type() === 'error' || /Content Security Policy/.test(m.text())) console.log(`[${name}]`, m.text());
  });
  await openApp(page);
  return { ctx, page, name };
}

test.describe.configure({ mode: 'serial' });

let browser: import('@playwright/test').Browser;
test.beforeAll(async ({ playwright }) => {
  browser = await playwright.chromium.launch({
    executablePath: process.env.CHROME_PATH ?? `${process.env.HOME}/.cache/ms-playwright/chromium-1255/chrome-linux64/chrome`,
    headless: false,
    args: ['--use-fake-ui-for-media-stream', '--use-fake-device-for-media-stream',
      '--auto-select-desktop-capture-source=Entire screen', '--auto-accept-this-tab-capture',
      '--enable-usermedia-screen-capturing', '--no-sandbox'],
  });
});
test.afterAll(async () => browser.close());

// Samples a remote track twice and returns the deltas; a live track keeps both growing.
async function delta(page: Page, identity: string, source: string, ms = 3000) {
  const a = remote(await stats(page), identity, source);
  await new Promise((r) => setTimeout(r, ms));
  const b = remote(await stats(page), identity, source);
  return {
    framesDelta: (b?.framesDecoded ?? 0) - (a?.framesDecoded ?? 0),
    bytesDelta: (b?.bytesReceived ?? 0) - (a?.bytesReceived ?? 0),
    e2ee: b?.e2ee,
    present: !!b,
  };
}

test('two clients: camera, mic and screen share flow end to end with E2EE on', async () => {
  const room = roomName();
  const key = randomKeyHex();
  const a = await client(browser, 'A');
  const b = await client(browser, 'B');
  await spike(a.page, 'join', WS_URL, tokenFor('alice', room), key);
  await spike(b.page, 'join', WS_URL, tokenFor('bob', room), key);
  await spike(a.page, 'setCamera', true);
  await spike(a.page, 'setMic', true);
  await spike(b.page, 'setCamera', true);
  await spike(b.page, 'setMic', true);
  await spike(a.page, 'setScreenShare', true);

  const cam = await waitUntil('B sees A camera decoding', async () => {
    const r = remote(await stats(b.page), 'alice', 'camera');
    return r && r.framesDecoded > 5 && r.e2ee === 'kOk' && r;
  });
  await waitUntil('B sees A screen share decoding', async () => {
    const r = remote(await stats(b.page), 'alice', 'screenShareVideo');
    return r && r.framesDecoded > 5 && r.e2ee === 'kOk' && r;
  });
  await waitUntil('B receives A mic', async () => {
    const r = remote(await stats(b.page), 'alice', 'microphone');
    return r && r.bytesReceived > 0 && r;
  });

  // Sustained flow over 3 s, not just a first frame.
  const camFlow = await delta(b.page, 'alice', 'camera');
  const scrFlow = await delta(b.page, 'alice', 'screenShareVideo');
  const micFlow = await delta(b.page, 'alice', 'microphone');
  console.log('flow over 3s  camera', camFlow, ' screen', scrFlow, ' mic', micFlow);
  expect(camFlow.framesDelta).toBeGreaterThan(20);
  expect(scrFlow.framesDelta).toBeGreaterThan(5);
  expect(micFlow.bytesDelta).toBeGreaterThan(0);

  // Camera toggle off: frames stop on B. Toggle on: frames resume.
  await spike(a.page, 'setCamera', false);
  await new Promise((r) => setTimeout(r, 1500));
  const camOff = await delta(b.page, 'alice', 'camera');
  const aPubs = (await stats(a.page)).localPublications as any[];
  console.log('A publications after camera off', JSON.stringify(aPubs));
  expect(camOff.framesDelta).toBeLessThan(3);
  await spike(a.page, 'setCamera', true);
  await waitUntil('camera resumes on B', async () => {
    const d = await delta(b.page, 'alice', 'camera', 1000);
    return d.framesDelta > 10 && d;
  });

  // Screen share stop on A: the screen track stops producing frames on B.
  await spike(a.page, 'setScreenShare', false);
  await new Promise((r) => setTimeout(r, 1500));
  const scrOff = await delta(b.page, 'alice', 'screenShareVideo');
  console.log('screen share after stop on A', JSON.stringify(scrOff));
  expect(!scrOff.present || scrOff.framesDelta < 3).toBeTruthy();

  for (const x of [a, b]) {
    await spike(x.page, 'leave');
    await x.ctx.close();
  }
});

test('key rotation mid-call with a new key index keeps media flowing', async () => {
  const room = roomName();
  const k0 = randomKeyHex();
  const k1 = randomKeyHex();
  const a = await client(browser, 'A');
  const b = await client(browser, 'B');
  await spike(a.page, 'join', WS_URL, tokenFor('alice', room), k0);
  await spike(b.page, 'join', WS_URL, tokenFor('bob', room), k0);
  await spike(a.page, 'setCamera', true);
  await spike(b.page, 'setCamera', true);

  const before = await waitUntil('flowing with k0', async () => {
    const r = remote(await stats(b.page), 'alice', 'camera');
    return r && r.framesDecoded > 10 && r.e2ee === 'kOk' && r;
  });
  // Rotation step 1: everyone installs the new key at index 1 (receive side).
  await spike(a.page, 'installKey', k1, 1, false);
  await spike(b.page, 'installKey', k1, 1, false);
  // Step 2: senders switch to index 1.
  await spike(a.page, 'installKey', k1, 1, true);
  await spike(b.page, 'installKey', k1, 1, true);

  const after = await waitUntil('frames keep decoding after rotation', async () => {
    const r = remote(await stats(b.page), 'alice', 'camera');
    return r && r.framesDecoded > before.framesDecoded + 30 && r;
  });
  console.log('rotation: frames before', before.framesDecoded, 'after', after.framesDecoded, 'e2ee', after.e2ee);
  expect(['kOk', 'kKeyRatcheted', 'kNew']).toContain(after.e2ee);

  await spike(a.page, 'leave');
  await spike(b.page, 'leave');
  await a.ctx.close();
  await b.ctx.close();
});

test('participant with the wrong key: SFU forwards bytes, but no frames decode', async () => {
  const room = roomName();
  const good = randomKeyHex();
  const wrong = randomKeyHex();
  const a = await client(browser, 'A');
  const c = await client(browser, 'C-wrong');
  await spike(a.page, 'join', WS_URL, tokenFor('alice', room), good);
  await spike(c.page, 'join', WS_URL, tokenFor('mallory', room), wrong);
  await spike(a.page, 'setCamera', true);

  const seen = await waitUntil('C receives A bytes', async () => {
    const r = remote(await stats(c.page), 'alice', 'camera');
    return r && r.bytesReceived > 0 && r;
  });
  // Give the decoder time to try; with the wrong key nothing should decode.
  await new Promise((r) => setTimeout(r, 8000));
  const later = remote(await stats(c.page), 'alice', 'camera');
  console.log('wrong key: C view of A', JSON.stringify({ seen, later }));
  expect(later.bytesReceived).toBeGreaterThan(seen.bytesReceived);
  expect(later.framesDecoded ?? 0).toBe(0);
  expect(['kDecryptionFailed', 'kMissingKey', 'kInternalError']).toContain(later.e2ee);

  // And the correct-key viewer still decodes A's frames, so the failure is per key, not per room.
  const b = await client(browser, 'B');
  await spike(b.page, 'join', WS_URL, tokenFor('bob', room), good);
  const okB = await waitUntil('B (right key) decodes A', async () => {
    const r = remote(await stats(b.page), 'alice', 'camera');
    return r && r.framesDecoded > 0 && r.e2ee === 'kOk' && r;
  });
  console.log('right key B view of A', JSON.stringify(okB));

  for (const x of [a, b, c]) {
    await spike(x.page, 'leave');
    await x.ctx.close();
  }
});
