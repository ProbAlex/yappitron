// Prints a JSON line with a fresh room name and one token per identity for native test runs.
import fs from 'node:fs';
import path from 'node:path';
import { fileURLToPath } from 'node:url';
import { mintToken } from './token.mjs';

const cfg = fs.readFileSync(path.join(path.dirname(fileURLToPath(import.meta.url)), '..', 'livekit', 'livekit.local.yaml'), 'utf8');
const [, apiKey, apiSecret] = cfg.match(/^\s+(APIspike\w+):\s*(\S+)/m);
const room = `native-${Math.random().toString(36).slice(2, 8)}`;
const tokens = Object.fromEntries(['linux-a', 'linux-b'].map((id) => [id, mintToken({ apiKey, apiSecret, identity: id, room })]));
process.stdout.write(JSON.stringify({ room, tokens }) + '\n');
