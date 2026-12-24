import { test, expect, Browser, BrowserContext, Page, FileChooser } from '@playwright/test';
import { readFileSync } from 'node:fs';
import { join } from 'node:path';
import { fill, button, openNewChat, addPerson, signup } from './helpers';

// Photos and a video as an iPhone sends them, checked on the other side. Each photo arrives shown
// and saves as the bytes that were sent or the re-encoded copy: a JPEG with location data arrives
// with none, a large PNG is scaled to 2560 px, a WebP is re-encoded as JPEG, an MP4 is downloaded
// as it was sent and plays or says why it cannot. A HEIC whose bytes cannot be read is refused,
// and nothing is uploaded. Runs in Chromium here; the WebKit lane (scripts/check.sh webkit) runs
// the same file with the iPhone 14 profile.

test.describe.configure({ retries: 2 });
test.setTimeout(150_000);

const FIXTURES = join(__dirname, '..', 'fixtures');
const jpeg = readFileSync(join(FIXTURES, 'field.jpg'));
const big = readFileSync(join(FIXTURES, 'big.png'));
const webp = readFileSync(join(FIXTURES, 'pic.webp'));
/** The start of an MP4: an ftyp box, enough for the browser to be asked to open it. */
const mp4 = Buffer.concat([Buffer.from([0, 0, 0, 0x18]), Buffer.from('ftypisom'), Buffer.from([0, 0, 2, 0]), Buffer.from('isommp41')]);
/** Not a picture: nothing in it can be decoded. Named like an iPhone photo. */
const heic = Buffer.from('these bytes are not a photo, and no browser can read them');

const PHOTO_FAILED = /Could not load this photo|can't be shown here|could not be decrypted|could not be downloaded/;
const VIDEO_CANNOT_PLAY = 'This video could not be played here.';
const HEIC_REFUSED = "This photo format can't be sent from this browser.";
const PHONE = { width: 390, height: 844 };

async function newUser(browser: Browser, label: string, viewport?: { width: number; height: number }): Promise<{ ctx: BrowserContext; page: Page; name: string }> {
  const name = `e2e${label}${Math.random().toString(36).slice(2, 8)}`;
  const ctx = await browser.newContext(viewport ? { viewport } : {});
  const page = await ctx.newPage();
  page.on('pageerror', (e) => console.log(`[${label}] PAGE ERROR: ${e.message}`));
  await signup(page, name);
  return { ctx, page, name };
}

async function acceptedChat(browser: Browser): Promise<{ alice: Awaited<ReturnType<typeof newUser>>; bob: Awaited<ReturnType<typeof newUser>> }> {
  const alice = await newUser(browser, 'alice');
  const bob = await newUser(browser, 'bob', PHONE);
  await openNewChat(alice.page);
  await addPerson(alice.page, bob.name);
  await fill(alice.page, `Message ${bob.name}`, 'hi');
  await alice.page.keyboard.press('Enter');
  await bob.page.getByRole('button', { name: /hi/ }).first().click();
  await button(bob.page, 'Accept').click();
  await expect(bob.page.getByRole('textbox', { name: `Message ${alice.name}` })).toBeEnabled();
  return { alice, bob };
}

/** The attach menu: pictures and videos go through "Photo or video", anything else through "File". */
async function chooseKind(page: Page, mimeType: string): Promise<FileChooser> {
  await button(page, 'Attach a photo, video or file').click();
  const chooser = page.waitForEvent('filechooser');
  await page.getByRole('menuitem', { name: /^(image|video)\//.test(mimeType) ? 'Photo or video' : 'File' }).click();
  return chooser;
}

async function attach(page: Page, peer: string, name: string, mimeType: string, buffer: Buffer, caption: string) {
  const chooser = await chooseKind(page, mimeType);
  await chooser.setFiles({ name, mimeType, buffer });
  // The chosen file stages on the message bar; the caption goes in the main message field.
  const chip = page.getByRole('button', { name: `Remove ${name}` });
  await expect(chip).toBeVisible();
  await expect(page.getByText('Send to')).toHaveCount(0);
  await fill(page, `Message ${peer}`, caption);
  await button(page, 'Send').click();
  await expect(chip).toHaveCount(0, { timeout: 30_000 });
}

/** Saves the photo or file with the button at [name] and returns the download. */
async function saveFrom(page: Page, name: string | RegExp, which: 'first' | 'last' = 'first') {
  const download = page.waitForEvent('download');
  await page.getByRole('button', { name, exact: typeof name === 'string' })[which]().click();
  return download;
}

/** Width and height from a JPEG's frame header, or null. */
function jpegSize(b: Buffer): { w: number; h: number } | null {
  let i = 2;
  while (i + 9 < b.length) {
    if (b[i] !== 0xff) return null;
    const marker = b[i + 1];
    const len = b.readUInt16BE(i + 2);
    if (marker >= 0xc0 && marker <= 0xc3) return { h: b.readUInt16BE(i + 5), w: b.readUInt16BE(i + 7) };
    i += 2 + len;
  }
  return null;
}

test('a JPEG with location data, a large PNG, a WebP and an MP4 arrive, show, and save', async ({ browser }) => {
  const { alice, bob } = await acceptedChat(browser);
  const pageErrors: string[] = [];
  bob.page.on('console', (m) => {
    if (m.type() === 'error' && /Content Security Policy|violates/.test(m.text())) pageErrors.push(m.text());
  });

  // A JPEG with a GPS position and a camera name: the copy that arrives has neither.
  await attach(alice.page, bob.name, 'field.jpg', 'image/jpeg', jpeg, 'the field');
  await expect(bob.page.getByLabel('Photo field.jpg')).toBeVisible();
  await expect(bob.page.getByText(PHOTO_FAILED)).toHaveCount(0);
  await bob.page.getByLabel('Photo field.jpg').click();
  const jpegFile = readFileSync(await (await saveFrom(bob.page, 'Save')).path());
  expect(jpegFile.subarray(0, 2)).toEqual(Buffer.from([0xff, 0xd8]));
  expect(jpegFile.indexOf(Buffer.from('Exif'))).toBe(-1);
  expect(jpegFile.indexOf(Buffer.from('YapTestCam'))).toBe(-1);
  expect(jpegSize(jpegFile)).toEqual({ w: 640, h: 480 });
  await button(bob.page, 'Close').click();

  // A large PNG is scaled down: the long edge is at most 2560 px, and it is a JPEG now.
  await attach(alice.page, bob.name, 'big.png', 'image/png', big, 'the big one');
  await expect(bob.page.getByLabel('Photo big.jpg')).toBeVisible();
  await expect(bob.page.getByText(PHOTO_FAILED)).toHaveCount(0);
  await bob.page.getByLabel('Photo big.jpg').click();
  const bigDownload = await saveFrom(bob.page, 'Save');
  expect(bigDownload.suggestedFilename()).toBe('big.jpg');
  const bigSize = jpegSize(readFileSync(await bigDownload.path()));
  expect(bigSize).not.toBeNull();
  expect(Math.max(bigSize!.w, bigSize!.h)).toBe(2560);
  await button(bob.page, 'Close').click();

  // A WebP is re-encoded as a JPEG.
  await attach(alice.page, bob.name, 'pic.webp', 'image/webp', webp, 'and a webp');
  await expect(bob.page.getByLabel('Photo pic.jpg')).toBeVisible();
  await bob.page.getByLabel('Photo pic.jpg').click();
  const webpDownload = await saveFrom(bob.page, 'Save');
  expect(webpDownload.suggestedFilename()).toBe('pic.jpg');
  expect(jpegSize(readFileSync(await webpDownload.path()))).toEqual({ w: 320, h: 240 });
  await button(bob.page, 'Close').click();

  // An MP4 waits for a tap, is downloaded as it was sent, and either plays or says why it cannot.
  await attach(alice.page, bob.name, 'clip.mp4', 'video/mp4', mp4, 'a clip');
  await expect(bob.page.getByLabel('Video clip.mp4')).toBeVisible();
  await bob.page.getByRole('button', { name: /^Tap to download/ }).click();
  await expect(bob.page.getByRole('button', { name: 'Play' }).last()).toBeVisible({ timeout: 20_000 });
  await bob.page.getByRole('button', { name: 'Play' }).last().click();
  // Silence fails the test: either the video plays, or the page says it cannot be played here.
  await expect(bob.page.getByRole('button', { name: 'Pause' }).first().or(bob.page.getByText(VIDEO_CANNOT_PLAY))).toBeVisible({ timeout: 30_000 });
  const clipDownload = await saveFrom(bob.page, 'Save file', 'last');
  expect(clipDownload.suggestedFilename()).toBe('clip.mp4');
  expect(readFileSync(await clipDownload.path()).equals(mp4)).toBe(true);

  expect(pageErrors).toEqual([]);
});

test('a HEIC photo whose bytes cannot be read is refused on the device and never uploaded', async ({ browser }) => {
  const { alice, bob } = await acceptedChat(browser);
  let uploads = 0;
  alice.page.on('request', (r) => {
    if (r.method() === 'PUT' && /\/blobs/.test(r.url())) uploads++;
  });

  // The photo stages on the message bar, then Send refuses it on the device and keeps it staged.
  const chooser = await chooseKind(alice.page, 'image/heic');
  await chooser.setFiles({ name: 'photo.heic', mimeType: 'image/heic', buffer: heic });
  await expect(alice.page.getByRole('button', { name: 'Remove photo.heic' })).toBeVisible();
  await expect(alice.page.getByText('Send to')).toHaveCount(0);
  await fill(alice.page, `Message ${bob.name}`, 'from my phone');
  await button(alice.page, 'Send').click();

  // The message is also read out by the live region, so the first match is the visible one.
  await expect(alice.page.getByText(HEIC_REFUSED).first()).toBeVisible();
  await expect(alice.page.getByRole('button', { name: 'Remove photo.heic' })).toBeVisible();
  await alice.page.waitForTimeout(1500);
  expect(uploads).toBe(0);
  await expect(bob.page.getByLabel(/^Photo /)).toHaveCount(0);
  await expect(bob.page.getByText('from my phone')).toHaveCount(0);
});
