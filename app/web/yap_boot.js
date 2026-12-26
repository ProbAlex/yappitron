// Loads the Rust core (compiled to WebAssembly by `just web-core`) before the Flutter app
// starts. The Dart side awaits `yapReady` and then calls:
// - `yapCall(bytes) -> bytes` on the main thread (fast MLS ops & device state)
// - `yapCallAsync(bytes) -> Promise<bytes>` in a lazily started module Web Worker (heavy OPAQUE,
//   Argon2id, blob & vault crypto), with transparent fallback to the main thread if Workers fail.
//
// The WASM binary is fetched and compiled ONCE on the main thread; the resulting compiled
// WebAssembly.Module is passed to the crypto Worker so mobile browsers never download or compile
// the 3.4 MB binary a second time.
import init, { call } from './yap_wasm/yap_wasm.js';

const wasmUrl = new URL('./yap_wasm/yap_wasm_bg.wasm', import.meta.url);

async function compileWasmModule() {
  const response = await fetch(wasmUrl);
  if (!response.ok) {
    throw new Error(`Failed to load crypto core (${response.status})`);
  }
  const contentType = response.headers.get('Content-Type') || '';
  if (typeof WebAssembly.compileStreaming === 'function' && contentType.includes('application/wasm')) {
    try {
      return await WebAssembly.compileStreaming(response);
    } catch (_) {
      const retry = await fetch(wasmUrl);
      if (!retry.ok) {
        throw new Error(`Failed to load crypto core (${retry.status})`);
      }
      return WebAssembly.compile(await retry.arrayBuffer());
    }
  }
  return WebAssembly.compile(await response.arrayBuffer());
}

let compiledWasmModule = null;

function notifyBootError(err) {
  if (typeof window === 'undefined' || typeof CustomEvent !== 'function') return;
  const detail = String(err && err.message ? err.message : err);
  window.dispatchEvent(new CustomEvent('yap-boot-error', { detail }));
}

globalThis.yapReady = compileWasmModule().then(async (mod) => {
  compiledWasmModule = mod;
  await init({ module_or_path: mod });
  globalThis.yapCall = (request) => call(request);
});
globalThis.yapReady.catch(notifyBootError);

const WORKER_INIT_TIMEOUT_MS = 10000;
const METHOD_AUTH_REGISTER_START = 20;
const METHOD_AUTH_REGISTER_FINISH = 21;
const METHOD_AUTH_LOGIN_START = 22;
const METHOD_AUTH_LOGIN_FINISH = 23;

let worker = null;
let workerReadyPromise = null;
let workerDead = false;
let workerServedOpaque = false;
let nextId = 1;
const pending = new Map();
// Maps OPAQUE state handle (u32) -> 'worker' | 'main' so a finish call never looks up a
// worker-created handle in the main-thread WASM registry after a worker crash.
const opaqueHost = new Map();

function requestMethod(req) {
  if (!(req instanceof Uint8Array) || req.byteLength < 2) return -1;
  return req[0] | (req[1] << 8);
}

function requestFirstU32Arg(req) {
  if (!(req instanceof Uint8Array) || req.byteLength < 14) return null;
  const view = new DataView(req.buffer, req.byteOffset, req.byteLength);
  if (view.getUint32(2, true) < 1 || view.getUint32(6, true) !== 4) return null;
  return view.getUint32(10, true);
}

function responseFirstU32Item(res) {
  if (!(res instanceof Uint8Array) || res.byteLength < 13 || res[0] !== 0) return null;
  const view = new DataView(res.buffer, res.byteOffset, res.byteLength);
  if (view.getUint32(1, true) < 1 || view.getUint32(5, true) !== 4) return null;
  return view.getUint32(9, true);
}

async function runOnMain(request, isOpaqueStart) {
  await globalThis.yapReady;
  const res = globalThis.yapCall(request);
  if (isOpaqueStart) {
    const handle = responseFirstU32Item(res);
    if (handle !== null) opaqueHost.set(handle, 'main');
  }
  return res;
}

function failWorker(reason) {
  workerDead = true;
  if (worker) {
    try {
      worker.terminate();
    } catch (_) {}
    worker = null;
  }
  const entries = Array.from(pending.values());
  pending.clear();
  for (const entry of entries) {
    if (entry.allowMainFallback) {
      runOnMain(entry.request, entry.isOpaqueStart).then(entry.resolve, entry.reject);
    } else {
      entry.reject(reason);
    }
  }
}

function ensureWorker() {
  if (workerDead) return Promise.resolve(false);
  if (workerReadyPromise) return workerReadyPromise;
  if (typeof Worker !== 'function') {
    workerDead = true;
    return Promise.resolve(false);
  }
  workerReadyPromise = (async () => {
    try {
      await globalThis.yapReady;
    } catch (_) {
      workerDead = true;
      return false;
    }
    if (workerDead) return false;
    return new Promise((resolve) => {
      let settled = false;
      let initTimer = null;
      const finish = (ok) => {
        if (settled) return;
        settled = true;
        if (initTimer !== null) {
          clearTimeout(initTimer);
          initTimer = null;
        }
        resolve(ok);
      };
      initTimer = setTimeout(() => {
        failWorker(new Error('Crypto worker timed out during initialization'));
        finish(false);
      }, WORKER_INIT_TIMEOUT_MS);
      try {
        const w = new Worker(new URL('./yap_crypto_worker.js', import.meta.url), { type: 'module' });
        worker = w;
        w.addEventListener('message', (event) => {
          const data = event.data;
          if (!data || typeof data !== 'object') return;
          if (data.type === 'ready') {
            finish(true);
            return;
          }
          if (data.type === 'init-error') {
            failWorker(new Error(data.error || 'Crypto worker failed to initialize'));
            finish(false);
            return;
          }
          const entry = pending.get(data.id);
          if (!entry) return;
          pending.delete(data.id);
          if (data.error) {
            entry.reject(new Error(data.error));
          } else {
            entry.resolve(data.res);
          }
        });
        w.addEventListener('error', (event) => {
          const err = new Error((event && event.message) || 'Crypto worker error');
          failWorker(err);
          finish(false);
        });
        w.addEventListener('messageerror', () => {
          failWorker(new Error('Crypto worker message error'));
          finish(false);
        });
        // Share the already-compiled WebAssembly.Module so the worker instantiates in ~1ms
        // without re-fetching or recompiling yap_wasm_bg.wasm.
        try {
          w.postMessage({ type: 'init', module: compiledWasmModule });
        } catch (_) {
          // If an engine refuses structured-cloning WebAssembly.Module, let the worker fetch it.
          w.postMessage({ type: 'init', module: null });
        }
      } catch (_) {
        workerDead = true;
        finish(false);
      }
    });
  })();
  return workerReadyPromise;
}

function sendToWorker(request, { allowMainFallback, isOpaqueStart }) {
  const id = nextId++;
  // Copy into a standalone buffer before transferring so Dart's memory is never detached.
  const copy = new Uint8Array(request);
  return new Promise((resolve, reject) => {
    pending.set(id, {
      request,
      allowMainFallback,
      isOpaqueStart,
      resolve: (res) => {
        if (isOpaqueStart) {
          workerServedOpaque = true;
          const handle = responseFirstU32Item(res);
          if (handle !== null) opaqueHost.set(handle, 'worker');
        }
        resolve(res);
      },
      reject,
    });
    try {
      worker.postMessage({ id, req: copy }, [copy.buffer]);
    } catch (err) {
      pending.delete(id);
      failWorker(err);
      if (!allowMainFallback) {
        reject(new Error('Crypto worker failed during authentication; please try again.'));
        return;
      }
      runOnMain(request, isOpaqueStart).then(resolve, reject);
    }
  });
}

globalThis.yapCallAsync = async (request) => {
  const method = requestMethod(request);
  const isOpaqueStart =
    method === METHOD_AUTH_REGISTER_START || method === METHOD_AUTH_LOGIN_START;
  const isOpaqueFinish =
    method === METHOD_AUTH_REGISTER_FINISH || method === METHOD_AUTH_LOGIN_FINISH;

  if (isOpaqueFinish) {
    const handle = requestFirstU32Arg(request);
    const host = handle !== null ? opaqueHost.get(handle) : undefined;
    if (handle !== null) opaqueHost.delete(handle);
    if (host === 'main') {
      return runOnMain(request, false);
    }
    if (host === 'worker' || (host === undefined && workerServedOpaque && workerDead)) {
      const ok = await ensureWorker();
      if (!ok || !worker || workerDead) {
        throw new Error('Crypto worker failed during authentication; please try again.');
      }
      return sendToWorker(request, { allowMainFallback: false, isOpaqueStart: false });
    }
  }

  const ok = await ensureWorker();
  if (!ok || !worker || workerDead) {
    return runOnMain(request, isOpaqueStart);
  }
  return sendToWorker(request, { allowMainFallback: !isOpaqueFinish, isOpaqueStart });
};

// Load Flutter only after `yapReady` and `yapCallAsync` are attached on globalThis so Dart's
// `openBackend()` never races this module script. Same-origin external script: CSP compliant.
function loadFlutterBootstrap() {
  if (typeof document === 'undefined') return;
  if (document.querySelector('script[src="flutter_bootstrap.js"]')) return;
  const script = document.createElement('script');
  script.src = 'flutter_bootstrap.js';
  script.addEventListener('error', () => {
    notifyBootError(new Error('Could not load the app script. Check your connection and reload.'));
  });
  (document.body || document.head || document.documentElement).appendChild(script);
}
loadFlutterBootstrap();
