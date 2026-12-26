// Dedicated ES module Web Worker for heavy Rust crypto operations (OPAQUE password exchange,
// Argon2id PIN hashing, blob & vault sealing/opening) so the browser UI thread never stutters.
// Stateless ops and OPAQUE start/finish pairs run here; MLS device state stays on the main thread.
//
// Receives the already-compiled WebAssembly.Module from yap_boot.js via `{ type: 'init', module }`
// so mobile browsers never re-download or recompile yap_wasm_bg.wasm.
import init, { call } from './yap_wasm/yap_wasm.js';

let readyPromise = null;

function startInit(compiledModule) {
  if (readyPromise) return readyPromise;
  const arg = compiledModule ? { module_or_path: compiledModule } : undefined;
  readyPromise = init(arg);
  readyPromise.then(
    () => self.postMessage({ type: 'ready' }),
    (err) => self.postMessage({ type: 'init-error', error: String(err && err.message ? err.message : err) }),
  );
  return readyPromise;
}

self.addEventListener('message', async (event) => {
  const data = event.data;
  if (!data || typeof data !== 'object') return;
  if (data.type === 'init') {
    startInit(data.module || null);
    return;
  }
  const { id, req } = data;
  if (typeof id !== 'number' || !(req instanceof Uint8Array)) return;
  try {
    await startInit(null);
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
