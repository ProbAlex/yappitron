import { test, expect, type Browser, type BrowserContext, type Page } from '@playwright/test';
import { spawn, type ChildProcess } from 'node:child_process';
import path from 'node:path';
import { openApp, spike, stats, waitUntil, randomKeyHex, roomName, tokenFor, WS_URL } from './helpers';

// Each "client" is its own browser context (separate profile, separate Flutter app instance).
async function client(browser: Browser, name: string) {
  const ctx: BrowserContext = await browser.newContext({ viewport: { width: 1280, height: 800 } });
  await ctx.grantPermissions(['camera', 'microphone'], { origin: new URL(WS_URL.replace('ws', 'http')).origin });
  const page: Page = await ctx.newPage();
  page.on('console', (m) => {
    if (m.type() === 'error' || /Content Security Policy/.test(m.text())) console.log(`[${name}]`, m.text());
  });
  await openApp(page);
  return { ctx, page, name };
}

const remote = (s: any, identity: string, source: string) =>
  (s.remote as any[]).find((r) => r.identity === identity && r.source === source);

// Samples a remote track twice; a live track keeps both counters growing.
async function delta(page: Page, identity: string, source: string, ms = 3000) {
  const a = remote(await stats(page), identity, source);
  await new Promise((r) => setTimeout(r, ms));
  const b = remote(await stats(page), identity, source);
  return {
    framesDelta: (b?.framesDecoded ?? 0) - (a?.framesDecoded ?? 0),
    bytesDelta: (b?.bytesReceived ?? 0) - (a?.bytesReceived ?? 0),
    e2ee: b?.e2ee,
    muted: b?.muted,
    present: !!b,
  };
}
const sleep = (ms: number) => new Promise((r) => setTimeout(r, ms));

// Native Linux client: the spike app with LK_AUTOJOIN, reads its STATS lines from stdout.
const LINUX_BIN = path.join(__dirname, '..', 'build', 'linux', 'x64', 'debug', 'bundle', 'calls_app');
function startLinux(identityToken: string, key: string, opts: { cam?: boolean; mic?: boolean; screen?: boolean }) {
  const env: Record<string, string> = {};
  for (const [k, v] of Object.entries(process.env)) if (v !== undefined) env[k] = v;
  // Force a pure X11 session: the dev desktop is Wayland and GTK/Chromium would otherwise use it.
  for (const k of ['WAYLAND_DISPLAY', 'XDG_SESSION_TYPE']) delete env[k];
  Object.assign(env, {
    DISPLAY: process.env.DISPLAY ?? ':99', GDK_BACKEND: 'x11',
    LK_AUTOJOIN: 'true', LK_URL: WS_URL.replace('8080', '17880'), LK_TOKEN: identityToken, LK_KEY: key,
    LK_CAM: String(!!opts.cam), LK_MIC: String(!!opts.mic), LK_SCREEN: String(!!opts.screen),
  });
  const child = spawn(LINUX_BIN, [], { env, stdio: ['ignore', 'pipe', 'pipe'] });
  const lines: string[] = [];
  child.stdout!.on('data', (d) => lines.push(...d.toString().split('\n')));
  child.stderr!.on('data', (d) => lines.push(...d.toString().split('\n')));
  const lastStats = (): any => {
    const l = lines.filter((x) => x.startsWith('STATS ')).pop();
    return l ? JSON.parse(l.slice(6)) : undefined;
  };
  return { child, lines, lastStats };
}
const killLinux = (c: ChildProcess) => { try { c.kill('SIGTERM'); } catch {} };

test.describe.configure({ mode: 'serial' });

let browser: Browser;
test.beforeAll(async ({ playwright }) => {
  browser = await playwright.chromium.launch({
    executablePath: process.env.CHROME_PATH ?? `${process.env.HOME}/.cache/ms-playwright/chromium-1255/chrome-linux64/chrome`,
    headless: false,
    args: ['--ozone-platform=x11', '--use-fake-ui-for-media-stream', '--use-fake-device-for-media-stream',
      '--auto-select-desktop-capture-source=Entire screen', '--auto-accept-this-tab-capture',
      '--enable-usermedia-screen-capturing', '--no-sandbox'],
  });
});
test.afterAll(async () => browser.close());

test('two web clients: camera, mic (incl. mute), screen share with E2EE on', async () => {
  const room = roomName();
  const key = randomKeyHex();
  const a = await client(browser, 'A');
  const b = await client(browser, 'B');
  await spike(a.page, 'join', WS_URL, tokenFor('alice', room), key);
  await spike(b.page, 'join', WS_URL, tokenFor('bob', room), key);
  await spike(a.page, 'setCamera', true);
  await spike(a.page, 'setMic', true);
  await spike(b.page, 'setCamera', true);
  await spike(a.page, 'setScreenShare', true);

  await waitUntil('B sees A camera decoding', async () => {
    const r = remote(await stats(b.page), 'alice', 'camera');
    return r && r.framesDecoded > 5 && r.e2ee === 'kOk' && r;
  });
  await waitUntil('B sees A screen share decoding', async () => {
    const r = remote(await stats(b.page), 'alice', 'screenShareVideo');
    return r && r.framesDecoded > 5 && r.e2ee === 'kOk' && r;
  });
  const camFlow = await delta(b.page, 'alice', 'camera');
  const scrFlow = await delta(b.page, 'alice', 'screenShareVideo');
  const micFlow = await delta(b.page, 'alice', 'microphone');
  console.log('flow over 3s  camera', camFlow, ' screen', scrFlow, ' mic', micFlow);
  expect(camFlow.framesDelta).toBeGreaterThan(20);
  expect(scrFlow.framesDelta).toBeGreaterThan(5);
  expect(micFlow.bytesDelta).toBeGreaterThan(0);

  // Mic mute: the viewer sees the publication muted and audio bytes stop; unmute resumes.
  await spike(a.page, 'setMic', false);
  await sleep(1500);
  const micOff = await delta(b.page, 'alice', 'microphone');
  console.log('mic off', micOff);
  expect(micOff.muted).toBe(true);
  expect(micOff.bytesDelta).toBeLessThan(micFlow.bytesDelta / 10);
  await spike(a.page, 'setMic', true);
  await waitUntil('mic resumes on B', async () => {
    const d = await delta(b.page, 'alice', 'microphone', 1000);
    return d.bytesDelta > 0 && d.muted === false && d;
  });

  // Camera off: frames stop at the viewer. Screen share off: the track disappears or stops.
  await spike(a.page, 'setCamera', false);
  await sleep(1500);
  const camOff = await delta(b.page, 'alice', 'camera');
  expect(camOff.framesDelta).toBeLessThan(3);
  await spike(a.page, 'setCamera', true);
  await waitUntil('camera resumes on B', async () => (await delta(b.page, 'alice', 'camera', 1000)).framesDelta > 10);

  await spike(a.page, 'setScreenShare', false);
  await sleep(1500);
  const scrOff = await delta(b.page, 'alice', 'screenShareVideo');
  console.log('screen share after stop on A', scrOff);
  expect(!scrOff.present || scrOff.framesDelta < 3).toBeTruthy();

  for (const x of [a, b]) {
    await spike(x.page, 'leave');
    await x.ctx.close();
  }
});

test('key rotation: senders switch only after receivers hold the new key; old-key joiners are locked out', async () => {
  const room = roomName();
  const k0 = randomKeyHex();
  const k1 = randomKeyHex();
  const a = await client(browser, 'A');
  const b = await client(browser, 'B');
  await spike(a.page, 'join', WS_URL, tokenFor('alice', room), k0);
  await spike(b.page, 'join', WS_URL, tokenFor('bob', room), k0);
  await spike(a.page, 'setCamera', true);
  await spike(b.page, 'setCamera', true);
  await waitUntil('flowing with k0', async () => {
    const r = remote(await stats(b.page), 'alice', 'camera');
    return r && r.framesDecoded > 10 && r.e2ee === 'kOk' && r;
  });

  // (1) A installs k1 at index 1 and switches its own sender; B does NOT have k1 yet.
  await spike(a.page, 'installKey', k1, 1, true);
  await sleep(1000);
  const early = await delta(b.page, 'alice', 'camera');
  console.log('A switched before B has k1:', early);
  // Expected: B cannot decode index 1 (missing key). This is why receivers must get the key first.
  expect(early.framesDelta).toBeLessThan(3);
  // (2) B installs k1 at index 1: decoding resumes without restarting anything.
  await spike(b.page, 'installKey', k1, 1, false);
  await waitUntil('B decodes after installing k1', async () => (await delta(b.page, 'alice', 'camera', 1000)).framesDelta > 10);

  // (3) A late joiner with the OLD key only (k0 at index 0) must not decode after rotation.
  const oldOnly = await client(browser, 'C-old-key');
  await spike(oldOnly.page, 'join', WS_URL, tokenFor('carol', room), k0);
  await sleep(4000);
  const cOld = await delta(oldOnly.page, 'alice', 'camera');
  console.log('old-key joiner after rotation:', cOld);
  expect(cOld.framesDelta).toBeLessThan(3);

  // (4) A joiner who gets k1 at index 1 decodes.
  const newKey = await client(browser, 'D-new-key');
  await spike(newKey.page, 'join', WS_URL, tokenFor('dave', room), k1);
  await spike(newKey.page, 'installKey', k1, 1, false);
  const dNew = await waitUntil('new-key joiner decodes', async () => {
    const r = remote(await stats(newKey.page), 'alice', 'camera');
    return r && r.framesDecoded > 10 && r.e2ee === 'kOk' && r;
  });
  console.log('new-key joiner view of A', JSON.stringify(dNew));

  for (const x of [a, b, oldOnly, newKey]) {
    await spike(x.page, 'leave');
    await x.ctx.close();
  }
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
  await sleep(8000);
  const later = remote(await stats(c.page), 'alice', 'camera');
  console.log('wrong key: C view of A', JSON.stringify({ seen, later }));
  expect(later.bytesReceived).toBeGreaterThan(seen.bytesReceived);
  expect(later.framesDecoded ?? 0).toBe(0);
  expect(['kDecryptionFailed', 'kMissingKey', 'kInternalError']).toContain(later.e2ee);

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

test('cross-platform: native Linux client and web client in one room, same key', async () => {
  const room = roomName();
  const key = randomKeyHex();
  const linux = startLinux(tokenFor('linux-a', room), key, { cam: true, mic: true });
  try {
    await waitUntil('linux joined', async () => linux.lastStats()?.connected === true && linux.lastStats());
    const web = await client(browser, 'web-B');
    await spike(web.page, 'join', WS_URL, tokenFor('web-b', room), key);
    await spike(web.page, 'setCamera', true);
    await spike(web.page, 'setMic', true);

    const webSeesLinux = await waitUntil('web sees linux camera decoding (kOk)', async () => {
      const r = remote(await stats(web.page), 'linux-a', 'camera');
      return r && r.framesDecoded > 5 && r.e2ee === 'kOk' && r;
    }, 90_000);
    const linuxSeesWeb = await waitUntil('linux sees web camera decoding (kOk)', async () => {
      const r = linux.lastStats()?.remote?.find((x: any) => x.identity === 'web-b' && x.source === 'camera');
      return r && r.framesDecoded > 5 && r.e2ee === 'kOk' && r;
    }, 90_000);
    console.log('cross-platform: web sees linux', JSON.stringify(webSeesLinux));
    console.log('cross-platform: linux sees web', JSON.stringify(linuxSeesWeb));
    await spike(web.page, 'leave');
    await web.ctx.close();
  } finally {
    killLinux(linux.child);
  }
});

test('native Linux screen share (pure X11): frames leave the sender and a web viewer decodes them', async () => {
  const room = roomName();
  const key = randomKeyHex();
  const linux = startLinux(tokenFor('linux-s', room), key, { screen: true });
  try {
    const s = await waitUntil('linux screen share sending frames', async () => {
      const pub = linux.lastStats()?.localPublications?.find((p: any) => p.source === 'screenShareVideo');
      return pub && pub.framesSent > 10 && pub;
    }, 60_000);
    console.log('linux screen share sender stats', JSON.stringify(s));
    const web = await client(browser, 'web-viewer');
    await spike(web.page, 'join', WS_URL, tokenFor('viewer', room), key);
    const v = await waitUntil('web viewer decodes linux screen share', async () => {
      const r = remote(await stats(web.page), 'linux-s', 'screenShareVideo');
      return r && r.framesDecoded > 5 && r.e2ee === 'kOk' && r;
    }, 90_000);
    console.log('web viewer of linux screen share', JSON.stringify(v));
    await spike(web.page, 'leave');
    await web.ctx.close();
  } finally {
    killLinux(linux.child);
  }
});
