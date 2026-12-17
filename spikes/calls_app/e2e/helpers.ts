import crypto from 'node:crypto';
import fs from 'node:fs';
import path from 'node:path';
import type { Page } from '@playwright/test';
import { mintToken } from './token.mjs';

// API key/secret come from the locally generated livekit.local.yaml (never committed).
const cfgPath = path.join(__dirname, '..', 'livekit', 'livekit.local.yaml');
const keyMatch = fs.readFileSync(cfgPath, 'utf8').match(/^\s+(APIspike\w+):\s*(\S+)/m);
if (!keyMatch) throw new Error('livekit.local.yaml has no spike key; run livekit/run.sh first');
export const API_KEY = keyMatch[1];
export const API_SECRET = keyMatch[2];

export const PAGE_URL = process.env.PAGE_URL ?? 'http://127.0.0.1:8080/';
export const WS_URL = process.env.WS_URL ?? 'ws://127.0.0.1:8080';

export const randomKeyHex = () => crypto.randomBytes(32).toString('hex');
export const roomName = () => `spike-${crypto.randomBytes(4).toString('hex')}`;
export const tokenFor = (identity: string, room: string) =>
  mintToken({ apiKey: API_KEY, apiSecret: API_SECRET, identity, room });

export async function openApp(page: Page) {
  await page.goto(PAGE_URL);
  await page.waitForFunction(() => (window as any).spike !== undefined, null, { timeout: 60_000 });
}

export async function spike(page: Page, fn: string, ...args: unknown[]) {
  return page.evaluate(
    ([f, a]) => (window as any).spike[f](...a),
    [fn, args] as const,
  );
}

export async function stats(page: Page): Promise<any> {
  return JSON.parse(await spike(page, 'stats'));
}

export async function waitUntil<T>(
  label: string,
  probe: () => Promise<T | undefined | false>,
  timeoutMs = 60_000,
): Promise<T> {
  const start = Date.now();
  let last: unknown;
  while (Date.now() - start < timeoutMs) {
    try {
      const v = await probe();
      if (v) return v;
    } catch (e) {
      last = e;
    }
    await new Promise((r) => setTimeout(r, 500));
  }
  throw new Error(`timed out waiting for ${label}; last error: ${last}`);
}
