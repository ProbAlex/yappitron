#!/usr/bin/env node
// Precompresses static web bundle files with Brotli (quality 11) and gzip (level 9) in parallel
// so yap-server's ServeDir(.precompressed_br().precompressed_gzip()) serves optimal static files
// with zero per-request CPU cost and full Content-Length / 304 support.
//
// Usage: node scripts/compress-web.mjs [dir]   (defaults to app/build/web)

import crypto from 'node:crypto';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { fileURLToPath } from 'node:url';
import { promisify } from 'node:util';
import zlib from 'node:zlib';

const fsp = fs.promises;
const brotliCompress = promisify(zlib.brotliCompress);
const gzip = promisify(zlib.gzip);

const __dirname = path.dirname(fileURLToPath(import.meta.url));
const EXTS = new Set(['.js', '.wasm', '.json', '.svg', '.html', '.ttf', '.otf', '.css']);
const TEXT_EXTS = new Set(['.js', '.json', '.svg', '.html', '.css']);
const MIN_BYTES = 256;

const rootDir = path.resolve(process.argv[2] || path.join(__dirname, '..', 'app', 'build', 'web'));

async function collectFiles(dir, out = []) {
  const entries = await fsp.readdir(dir, { withFileTypes: true });
  for (const entry of entries) {
    const full = path.join(dir, entry.name);
    if (entry.isDirectory()) {
      await collectFiles(full, out);
    } else if (entry.isFile()) {
      const ext = path.extname(entry.name).toLowerCase();
      if (EXTS.has(ext)) out.push(full);
    }
  }
  return out;
}

async function removeIfExists(p) {
  try {
    await fsp.unlink(p);
  } catch (err) {
    if (err.code !== 'ENOENT') throw err;
  }
}

async function fingerprintFonts(dir) {
  const manifestPath = path.join(dir, 'assets', 'FontManifest.json');
  let rawManifest;
  try {
    rawManifest = await fsp.readFile(manifestPath, 'utf8');
  } catch (err) {
    if (err.code === 'ENOENT') return;
    throw err;
  }

  const manifest = JSON.parse(rawManifest);
  if (!Array.isArray(manifest)) return;

  const renamed = new Map();
  let fingerprintedCount = 0;

  for (const family of manifest) {
    if (!Array.isArray(family?.fonts)) continue;
    for (const font of family.fonts) {
      if (typeof font?.asset !== 'string' || !font.asset) continue;
      const originalAsset = font.asset.replace(/\\/g, '/');

      if (renamed.has(originalAsset)) {
        font.asset = renamed.get(originalAsset);
        continue;
      }

      const srcPath = path.join(dir, 'assets', ...originalAsset.split('/'));
      let bytes;
      try {
        bytes = await fsp.readFile(srcPath);
      } catch (err) {
        if (err.code === 'ENOENT') continue;
        throw err;
      }

      const hash = crypto.createHash('sha256').update(bytes).digest('hex').slice(0, 8);
      const assetDir = path.posix.dirname(originalAsset);
      const base = path.posix.basename(originalAsset);
      const ext = path.posix.extname(base);
      const rawStem = base.slice(0, base.length - ext.length);
      const stem = rawStem.replace(/\.[0-9a-f]{8}$/, '');
      const targetBase = `${stem}.${hash}${ext}`;
      const targetRel = assetDir === '.' ? targetBase : `${assetDir}/${targetBase}`;

      if (targetRel !== originalAsset) {
        const dstPath = path.join(dir, 'assets', ...targetRel.split('/'));
        await fsp.rename(srcPath, dstPath);
        await Promise.all([removeIfExists(`${srcPath}.br`), removeIfExists(`${srcPath}.gz`)]);
        fingerprintedCount++;
      }

      renamed.set(originalAsset, targetRel);
      font.asset = targetRel;
    }
  }

  const nextManifest = JSON.stringify(manifest);
  if (nextManifest !== rawManifest) {
    await fsp.writeFile(manifestPath, nextManifest, 'utf8');
  }
  if (fingerprintedCount > 0) {
    console.log(`Fingerprinted ${fingerprintedCount} font files in FontManifest.json`);
  }
}

async function compressFile(filePath) {
  const stat = await fsp.stat(filePath);
  const brPath = `${filePath}.br`;
  const gzPath = `${filePath}.gz`;

  if (stat.size < MIN_BYTES) {
    await Promise.all([removeIfExists(brPath), removeIfExists(gzPath)]);
    return { raw: stat.size, br: stat.size, gz: stat.size, skipped: true };
  }

  const ext = path.extname(filePath).toLowerCase();
  const mode = TEXT_EXTS.has(ext)
    ? zlib.constants.BROTLI_MODE_TEXT
    : zlib.constants.BROTLI_MODE_GENERIC;

  const raw = await fsp.readFile(filePath);
  const [brBuf, gzBuf] = await Promise.all([
    brotliCompress(raw, {
      params: {
        [zlib.constants.BROTLI_PARAM_QUALITY]: 11,
        [zlib.constants.BROTLI_PARAM_MODE]: mode,
        [zlib.constants.BROTLI_PARAM_SIZE_HINT]: raw.length,
      },
    }),
    gzip(raw, { level: 9 }),
  ]);

  const writes = [];
  if (brBuf.length < raw.length) {
    writes.push(
      fsp.writeFile(brPath, brBuf).then(() => fsp.utimes(brPath, stat.atime, stat.mtime)),
    );
  } else {
    writes.push(removeIfExists(brPath));
  }
  if (gzBuf.length < raw.length) {
    writes.push(
      fsp.writeFile(gzPath, gzBuf).then(() => fsp.utimes(gzPath, stat.atime, stat.mtime)),
    );
  } else {
    writes.push(removeIfExists(gzPath));
  }
  await Promise.all(writes);
  return {
    raw: raw.length,
    br: Math.min(brBuf.length, raw.length),
    gz: Math.min(gzBuf.length, raw.length),
    skipped: false,
  };
}

async function main() {
  const t0 = Date.now();
  await fingerprintFonts(rootDir);
  const files = await collectFiles(rootDir);
  // Process largest files first so parallel workers finish together without a straggler tail.
  const sized = await Promise.all(
    files.map(async (f) => ({ f, size: (await fsp.stat(f)).size })),
  );
  sized.sort((a, b) => b.size - a.size);

  const concurrency = Math.max(1, Math.min(os.cpus().length, 8));
  let idx = 0;
  let totalRaw = 0;
  let totalBr = 0;
  let totalGz = 0;
  let compressedCount = 0;

  async function worker() {
    while (idx < sized.length) {
      const current = sized[idx++];
      const res = await compressFile(current.f);
      totalRaw += res.raw;
      totalBr += res.br;
      totalGz += res.gz;
      if (!res.skipped) compressedCount++;
    }
  }

  await Promise.all(Array.from({ length: concurrency }, () => worker()));
  const elapsed = ((Date.now() - t0) / 1000).toFixed(1);
  const mb = (n) => `${(n / 1024 / 1024).toFixed(2)} MB`;
  console.log(
    `Precompressed ${compressedCount} files in ${elapsed}s: raw ${mb(totalRaw)} -> gz ${mb(totalGz)}, br ${mb(totalBr)}`,
  );
}

main().catch((err) => {
  console.error(err);
  process.exit(1);
});
