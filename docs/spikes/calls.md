# Calls spike: verified results and implementation notes

Spike code: `spikes/calls_app/` (standalone Flutter app, no Yappitron code). Verified on Linux
(web via Chromium, and a Linux desktop build) against LiveKit in Docker. Android, iOS, macOS and
Windows were NOT built or run (no SDK or Xcode here); their files are snippets only.

**Environment trap:** the dev desktop is Wayland (Hyprland, `WAYLAND_DISPLAY` set). Apps started
there run on the real desktop, not Xvfb. All results below come from a pure X11 run:
`env -u WAYLAND_DISPLAY -u XDG_SESSION_TYPE DISPLAY=:99 GDK_BACKEND=x11`, plus `--ozone-platform=x11`
for Chromium.

## Versions (from `spikes/calls_app/pubspec.lock`)

| Component | Version | Note |
|---|---|---|
| Flutter / Dart | 3.50.0 / 3.14.0 | |
| livekit_client | 2.15.0 | latest on pub.dev (published 2026-12-04) |
| flutter_webrtc | 1.7.0 | pinned by livekit_client 2.15.0; pub.dev has 1.8.0, unusable with this pin |
| dart_webrtc / webrtc_interface | 1.9.0 / 1.6.0 | |
| LiveKit server | v1.14.0 | `livekit/livekit-server:v1.14.0` |
| Playwright / Chromium | 1.66.0 / 159 | Playwright wants 1259; cached `chromium-1255` used via `executablePath` |

## 1. Self-hosted server: VERIFIED

- `livekit/livekit.yaml` (template) and `livekit/run.sh [node_ip]`. `run.sh` writes
  `livekit.local.yaml` (gitignored; key generated only when missing; `node_ip` always rewritten)
  and starts container `yap-livekit-spike`. Ports 17880 (HTTP/WS), 17881/tcp (ICE-TCP) and
  17882/udp (single UDP mux), all bound to 127.0.0.1.
- `rtc.node_ip` must sit under `rtc:`. A top-level `node_ip` fails to parse (verified).
- Config: `log_level: warn`, `logging.level: warn`, `pion_level: error`, `rtc.use_external_ip: false`,
  `turn.enabled: false`, `keys` in the YAML. Config goes in through `LIVEKIT_CONFIG` because a
  bind mount failed with "permission denied" (SELinux host; `:ro,Z` should work). Note that
  `docker inspect` then shows the secret.
- Privacy: the server log had 0 lines across the full suite (about 30 joins, including the TCP-only
  run). The one WARN line seen earlier came from a deliberately invalid token request and showed a
  path and an error, no IP or identity.

## 2. End-to-end encryption: VERIFIED on web and Linux

API (livekit_client 2.15.0 source):
- `kp = await BaseKeyProvider.create(sharedKey: true)`, then `kp.setRawKey(bytes32, keyIndex: 0)`.
- `Room(roomOptions: RoomOptions(e2eeOptions: E2EEOptions(keyProvider: kp)))`, `connect`,
  then `room.setE2EEEnabled(true)`.
- Rotation: receivers call `kp.setRawKey(newKey, keyIndex: n)`; senders call
  `room.e2eeManager!.setKeyIndex(n)`. Senders must switch only after receivers hold the key.
- State: `room.events.on<TrackE2EEStateEvent>` gives `kOk`, `kMissingKey`, `kDecryptionFailed`, etc.

Results (web unless marked):
- Two clients, 3 s window: camera 61 frames decoded, screen share 16, mic bytes flowing, all `kOk`.
- Mic mute: viewer sees `muted: true`, audio bytes stop, and resume after unmute.
- Sender switched to k1 before receivers had it: receivers `kMissingKey`, 0 frames. Install order
  matters.
- Rotation done in order: decoding resumes once B installs k1.
- Joiner with the old key only, after rotation: `kMissingKey`, 0 frames. Joiner with the new key: `kOk`.
- Wrong key: the SFU forwards (bytes 2 KB to 238 KB in 8 s), but 0 frames decode and state is
  `kDecryptionFailed`. A correct-key viewer of the same track decodes normally.
- Native Linux and web in one room, same key, both directions: `kOk` with frames decoded.

Web build:
- `spikes/calls_app/tool/build_worker.sh` copies `web/*.dart` from the livekit_client 2.15.0 pub
  cache and runs `dart compile js ... -m` into `web/e2ee.worker.dart.js`. The file lands at the site
  root, and dart_webrtc loads `Worker('e2ee.worker.dart.js')` relative to the page. For a subpath
  deploy, set `--dart-define=DART_WEBRTC_WEB_WORKER_PREFIX=/sub/` (from source, untested).
- Build with `flutter build web --no-web-resources-cdn`. Without it CanvasKit loads from gstatic,
  which the CSP blocks.
- CSP: the required policy works unchanged when the WebSocket is same-origin through a proxy. No
  violations were logged, and no `ws:` entry is needed under `'self'` in Chromium. Not tested: whether
  `'wasm-unsafe-eval'` is strictly needed.
- Direct connection to the LiveKit port is blocked by `connect-src 'self'`. It needs
  `ws://HOST:PORT` and `http://HOST:PORT`, since the SDK calls `/rtc/validate` over HTTP. Verified
  with a relaxed CSP. Production should proxy, so no change is needed.

## 3. Camera, mic, screen share on Flutter web: VERIFIED

- `window.spike` bridge (`lib/web_bridge.dart`, dart:js_interop): `join(url, token, keyHex)`,
  `leave`, `setCamera`, `setMic`, `setScreenShare`, `installKey(keyHex, index, switchSender)`,
  `stats()` (JSON per track: bytes, framesDecoded, E2EE state, muted, source).
- `e2e/calls.spec.ts`: 5 tests, all pass in the pure X11 run. Tokens: HS256 minted in Node (`e2e/token.mjs`).
- Chromium flags: fake UI and devices, `--auto-select-desktop-capture-source="Entire screen"`,
  `--auto-accept-this-tab-capture`, `--enable-usermedia-screen-capturing`. Headed Chromium is
  needed; headless screen capture is unreliable.

## 4. Linux desktop: PARTIAL

- `flutter build linux --debug` works after one fix in `linux/CMakeLists.txt`:
  `add_compile_options(-Wno-error=unused-but-set-global)`. flutter_webrtc 1.7.0 fails under clang
  `-Wall -Werror`. The build downloads `libwebrtc-linux-x64-release.zip` from GitHub, so it needs
  network. Tools used: clang, cmake, ninja, pkg-config, gtk+-3.0. Nothing was installed.
- Runs on X11 (Impeller over Mesa). Camera, mic and E2EE work natively (A's camera reached a web
  client, `kOk`).
- Screen share on X11 works: `desktopCapturer.getSources` returns `Screen 1`; the native sender
  sent 28 frames, and a web viewer decoded them (`kOk`, 960 px wide). Pass `sourceId` on Linux
  (required); on web leave it null so the browser picker is used.
- Not verified: Wayland (the PipeWire portal path). A second native client on the same host sent
  0 camera frames in one run, probably because the camera device was busy (not confirmed).

## 5. Android, iOS, macOS screen share: SNIPPETS ONLY (not built)

Files under `spikes/calls_app/platform_snippets/` (excluded from analysis):
- `android/AndroidManifest.calls.xml`: camera, mic and network permissions, `FOREGROUND_SERVICE`,
  `FOREGROUND_SERVICE_MEDIA_PROJECTION`, and the flutter_background service with
  `foregroundServiceType="mediaProjection"`.
- `android/screen_share_dart.dart.txt`: order is `Helper.requestCapturePermission()`, then
  `FlutterBackground.initialize` and `enableBackgroundExecution()`, then `setScreenShareEnabled(true)`.
  The `flutter_background` version (`^1.1.0`, from the example) is unverified; it is not in the cache.
- `ios/Runner.Info.plist.calls.xml`: `RTCAppGroupIdentifier`, `RTCScreenSharingExtension`, camera and
  mic strings, `UIBackgroundModes audio`. Dart side: `ScreenShareCaptureOptions(useiOSBroadcastExtension: true)`.
  Without it flutter_webrtc uses in-app ReplayKit, not the extension.
- `ios/Runner.entitlements.calls.xml`: App Group, for both the app and the extension.
- `ios/broadcast_extension/`: ReplayKit upload Swift and Info.plist, from livekit_client's example
  (Apache-2.0), group id changed to `group.app.yappitron.ios`. Not wired into an Xcode project.
- `macos/entitlements.calls.xml`: sandbox camera, mic and network. Screen recording needs the TCC
  prompt, not an entitlement.
- Windows: no manifest changes; flutter_webrtc uses the desktop picker.

## 6. Deployment networking (partly tested)

- `rtc.node_ip` is the address clients dial, so the VPS public IP when frp fronts the server.
  `use_external_ip: false` keeps STUN from advertising the home IP.
- UDP and TCP ports must match on the VPS and the home server. frp needs one proxy per port
  (`type = udp`, `type = tcp`).
- ICE-TCP alone works for web (tested): with 17882/udp unpublished, the rotation and cross-platform
  tests still passed over TCP 17881. Keep UDP for latency; TCP is the fallback.
- Unverified reasoning: behind frp, LiveKit sees frpc's address, not the client's. The UDP mux only
  works if frpc gives each client address its own local socket. frp carries UDP inside a TCP tunnel,
  so loss causes head-of-line blocking; a QUIC or KCP transport may be better.
- No TURN: networks that block both UDP and TCP 17881 fail. A TURN/TLS on 443 would fix that (not built).

## Implementation instructions for the real feature

1. Pin livekit_client 2.15.0 (flutter_webrtc 1.7.0 with it). Keep the clang `-Wno-error` line in
   `linux/CMakeLists.txt` until upstream fixes it.
2. Generate `e2ee.worker.dart.js` at build time from the same livekit_client version
   (`tool/build_worker.sh`), and serve it from the web root under the strict CSP.
3. Derive the key from MLS and rotate by index: every receiver installs the new key first, then
   senders switch with `e2eeManager.setKeyIndex`. Test this order.
4. Proxy `/rtc` on the app's own origin so `connect-src 'self'` stays strict. Keep LiveKit at
   `log_level: warn` with no webhooks or participant logs.
5. Screen share: Linux needs `sourceId` and must be checked on X11 and Wayland; Android needs the
   mediaProjection service before publishing; iOS needs the broadcast extension and App Group in
   Xcode. Only X11 and web are verified.

## Reproduce

```
cd spikes/calls_app && flutter pub get && ./tool/build_worker.sh && flutter build web --no-web-resources-cdn
flutter build linux --debug && livekit/run.sh
Xvfb :99 &   node e2e/serve.mjs 8080 build/web &
cd e2e && npm ci && env -u WAYLAND_DISPLAY -u XDG_SESSION_TYPE DISPLAY=:99 GDK_BACKEND=x11 npx playwright test
```
