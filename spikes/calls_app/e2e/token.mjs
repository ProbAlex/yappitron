// Mints LiveKit access tokens (HS256 JWT) with Node crypto only. Used by the tests.
import crypto from 'node:crypto';

export function mintToken({ apiKey, apiSecret, identity, room, ttlSeconds = 600, canPublish = true }) {
  const now = Math.floor(Date.now() / 1000);
  const b64 = (o) => Buffer.from(JSON.stringify(o)).toString('base64url');
  const header = b64({ alg: 'HS256', typ: 'JWT' });
  const payload = b64({
    iss: apiKey,
    sub: identity,
    name: identity,
    nbf: now - 10,
    exp: now + ttlSeconds,
    video: { room, roomJoin: true, canPublish, canSubscribe: true, canPublishData: true },
  });
  const sig = crypto.createHmac('sha256', apiSecret).update(`${header}.${payload}`).digest('base64url');
  return `${header}.${payload}.${sig}`;
}
