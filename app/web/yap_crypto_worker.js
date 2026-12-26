// Dedicated ES module Web Worker for heavy Rust crypto operations (OPAQUE password exchange,
// Argon2id PIN hashing, blob & vault sealing/opening) so the browser UI thread never stutters.
// Stateless ops and OPAQUE start/finish pairs run here; MLS device state stays on the main thread.
import init, { call } from './yap_wasm/yap_wasm.js';

const ready = init();
ready.then(
  () => self.postMessage({ type: 'ready' }),
  (err) => self.postMessage({ type: 'init-error', error: String(err && err.message ? err.message : err) }),
);

self.addEventListener('message', async (event) => {
  const { id, req } = event.data || {};
  if (typeof id !== 'number' || !(req instanceof Uint8Array)) return;
  try {
    await ready;
    const res = call(req);
    // Ensure we only transfer a standalone ArrayBuffer (never a view into WASM linear memory).
    const out =
      res instanceof Uint8Array &&
      res.byteOffset === 0 &&
      res.byteLength === res.buffer.byteLength
        ? res
        : new Uint8Array(res);
    self.postMessage({ id, res: out }, [out.buffer]);
  } catch (err) {
    self.postMessage({ id, error: String(err && err.message ? err.message : err) });
  }
});
