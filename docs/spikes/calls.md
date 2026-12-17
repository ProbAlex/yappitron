# Calls spike: what was verified, and how to build the real feature

Spike code: `spikes/calls_app/` (standalone Flutter app, no Yappitron code). Verified on Linux with
Chromium (web) and a Linux desktop build, against LiveKit in Docker. Android, iOS, macOS and
Windows were NOT built or run (no SDK/Xcode here); their files are snippets only.

## Versions (resolved in `spikes/calls_app/pubspec.lock`)

| Component | Version | Note |
|---|---|---|
| Flutter / Dart | 3.50.0 / 3.14.0 | |
| livekit_client | 2.15.0 | latest on pub.dev (published 2026-12-04) |
| flutter_webrtc | 1.7.0 | pinned exactly by livekit_client 2.15.0; pub.dev has 1.8.0 but it cannot be used |
| dart_webrtc / webrtc_interface | 1.9.0 / 1.6.0 | |
| LiveKit server | v1.14.0 (`livekit/livekit-server`) | pinned tag; v1.14.1 existed but was not tried |
| Playwright | 1.66.0 | expects Chromium 1259; cached Chrome 159 (`chromium-1255`) used via `executablePath` |

## 1. Self-hosted server: VERIFIED

- Files: `spikes/calls_app/livekit/livekit.yaml` (template), `run.sh` (generates `livekit.local.yaml`
  with a random key/secret, gitignored, and starts container `yap-livekit-spike`).
- Ports: container 17880 (HTTP/WS), 17881/tcp (ICE-TCP), 17882/udp (single UDP mux), published on
  127.0.0.1 only. `run.sh [node_ip]` sets `rtc.node_ip`; it must be under `rtc:` (top-level
  `node_ip` fails to parse, verified).
- Config: `log_level: warn`, `logging.level: warn`, `pion_level: error`, `rtc.use_external_ip: false`,
  `turn.enabled: false`, `keys` in the YAML. Config is passed as `LIVEKIT_CONFIG` env; a bind mount
  of the file failed with "permission denied" on this SELinux host.
- Evidence: two clients joined one room; after roughly 20 joins across 4 suite runs, the server log
  contained one WARN line (a deliberately invalid token request). It shows path and error, no IP and
  no identity. Check this again after failures (ICE failures are the likely source of warn-level IPs).

## 2. End-to-end encryption (frame encryption, shared key): VERIFIED on web and Linux

API (from livekit_client 2.15.0 source):
- `final kp = await BaseKeyProvider.create(sharedKey: true);`
- `await kp.setRawKey(bytes32, keyIndex: 0);` (`setKey(String, keyIndex:)` also exists; `setRawKey`
  round-trips binary bytes through `String.fromCharCodes`).
- `Room(roomOptions: RoomOptions(e2eeOptions: E2EEOptions(keyProvider: kp)))`, then `connect`, then
  `room.setE2EEEnabled(true)`.
- Rotation: (1) every participant calls `kp.setRawKey(newKey, keyIndex: 1)`; (2) senders call
  `room.e2eeManager!.setKeyIndex(1)`. The receiver picks the key from the frame's key index.
- State: `room.events.on<TrackE2EEStateEvent>` gives `kNew/kOk/kMissingKey/kDecryptionFailed/...`.

Results (Playwright, two or three browser contexts):
- Two clients: remote camera, screen share and mic decode with state `kOk`. Over 3 s: camera 61 frames,
  screen 15 frames, mic bytes flowing.
- Rotation mid-call (new key index 1, installed then switched): frames went 13 to 46 and kept
  decoding, state `kOk`.
- Wrong key: the SFU forwards (bytes 1.1 KB to 240 KB in 8 s), but `framesDecoded` stays 0 and state is
  `kDecryptionFailed`. A correct-key viewer of the same track decodes normally.

Web build:
- Worker: `spikes/calls_app/tool/build_worker.sh` copies `web/*.dart` from the livekit_client 2.15.0
  pub cache and runs `dart compile js worker/e2ee.worker.dart -o web/e2ee.worker.dart.js -m`. Flutter
  then copies `web/` into the build, so the file lands at the site root. dart_webrtc creates
  `Worker('e2ee.worker.dart.js')` relative to the page. For a subpath deploy, set
  `--dart-define=DART_WEBRTC_WEB_WORKER_PREFIX=/sub/path/` (read from source, not tested).
- Build: `flutter build web --no-web-resources-cdn`. Without it CanvasKit loads from gstatic, which the
  CSP blocks.
- CSP: the required policy works unchanged when the page and the WebSocket share one origin through a
  reverse proxy. Playwright ran with it and saw no violations. `ws:` needs no entry for same-origin
  under `'self'` in Chromium. Not tested: whether `'wasm-unsafe-eval'` is strictly needed.
- Direct connection to the LiveKit port (different origin) was blocked, and needs
  `connect-src 'self' ws://HOST:PORT http://HOST:PORT`. The `http:` entry is needed because the SDK
  first calls `/rtc/validate` over HTTP. Verified with a relaxed CSP. Production should proxy, so no
  change is needed.

## 3. Camera, mic, screen share on Flutter web: VERIFIED

- `window.spike` bridge (`lib/web_bridge.dart`, dart:js_interop): `join(url, token, keyHex)`, `leave`,
  `setCamera(bool)`, `setMic(bool)`, `setScreenShare(bool)`, `installKey(keyHex, index, switchSender)`,
  `stats()` (JSON: per remote track bytes, framesDecoded, E2EE state, source; local publications).
- Tests: `e2e/calls.spec.ts`, 3 tests, all pass (`npx playwright test` with `DISPLAY=:99`, Xvfb
  started manually). Headed Chromium is required; headless screen capture is unreliable.
- Flags: fake UI/media devices, `--auto-select-desktop-capture-source="Entire screen"`,
  `--auto-accept-this-tab-capture`, `--enable-usermedia-screen-capturing`. Camera off -> `muted: true` at the sender and frames stop at
  the viewer; screen share stop -> track disappears at the viewer.

## 4. Linux desktop: PARTIAL

- `flutter build linux --debug` works with ONE workaround in `linux/CMakeLists.txt`:
  `add_compile_options(-Wno-error=unused-but-set-global)`. flutter_webrtc 1.7.0 fails under clang
  `-Wall -Werror` (`flutter_common.cc`). The build downloads `libwebrtc-linux-x64-release.zip` from
  GitHub at build time, so it needs network. Build tools used: clang, cmake, ninja, pkg-config,
  gtk+-3.0. No packages were installed.
- The bundle runs under Xvfb (Impeller, OpenGL via Mesa).
- Two native clients, E2EE on: A's camera and mic reached B (`kOk`, 540 frames decoded). B's camera
  sent 0 frames. Cause not determined; likely the second process could not use the
  shared camera device, but this is not verified.
- Screen share: `desktopCapturer.getSources` returns `Screen 1` and `setScreenShareEnabled` publishes
  the track, but the sender reported 0 frames sent over 30+ s under Xvfb. NOT VERIFIED: X11 capture
  on a real desktop, and Wayland (PipeWire portal) were not tested.
- On Linux, `ScreenShareCaptureOptions(sourceId: ...)` is required (from `desktopCapturer.getSources`).
  On web, leave it null so the browser picker is used.

## 5. Android, iOS, macOS screen share: SNIPPETS ONLY (not built)

Files in `spikes/calls_app/platform_snippets/`:
- `android/AndroidManifest.calls.xml`: camera, mic, network and Bluetooth permissions, plus
  `FOREGROUND_SERVICE`, `FOREGROUND_SERVICE_MEDIA_PROJECTION`, and the flutter_background service
  with `foregroundServiceType="mediaProjection"`.
- `android/screen_share_dart.dart`: order is `Helper.requestCapturePermission()` ->
  `FlutterBackground.initialize` + `enableBackgroundExecution()` -> `setScreenShareEnabled(true)`.
  `flutter_background` is not in the pub cache, so its version (`^1.1.0` from the example) is unverified.
- `ios/Runner.Info.plist.calls.xml`: `RTCAppGroupIdentifier` (read by flutter_webrtc),
  `RTCScreenSharingExtension` (extension bundle id), camera and mic usage strings, `UIBackgroundModes audio`.
- `ios/Runner.entitlements.calls.xml`: App Group, required in both the app and the extension.
- `ios/broadcast_extension/`: ReplayKit upload extension Swift files and Info.plist, copied from
  livekit_client's example (Apache-2.0), with the group id changed to `group.app.yappitron.ios`.
  The extension must be added as a target in Xcode. It is not wired into any project.
- `macos/entitlements.calls.xml`: sandbox camera, mic and network entitlements. Screen recording
  needs the TCC prompt, not an entitlement.
- Windows: flutter_webrtc uses the desktop picker (`desktopCapturer`) with no manifest changes.

## 6. Deployment networking (reasoning, partly tested)

- `rtc.node_ip` must be the public address clients dial: the VPS IP if frp fronts the server.
  LiveKit advertises it in ICE candidates. `use_external_ip: false` avoids STUN discovery
  returning the home IP.
- The UDP port and TCP port must be the same on the VPS and the home server. frp forwards each
  one as its own proxy (`type = udp`, `type = tcp`).
- ICE-TCP alone works for web clients (tested): with 17882/udp unpublished, the two-client rotation
  test still passed, and the only reachable path was TCP 17881. Keep UDP for latency. TCP is a
  fallback for UDP-blocked networks only.
- Behind frp UDP, LiveKit probably sees frpc's address, not the real IP (untested). The VPS sees client IPs.
- No TURN. Networks that block both UDP and the TCP port 17881 will fail. A TURN/TLS on 443 would
  be the fix, and is out of scope here.

## Implementation instructions for the real feature

1. Use livekit_client 2.15.0, and never `dart pub upgrade` past its flutter_webrtc 1.7.0 pin.
   Apply the clang `-Wno-error` workaround to `linux/CMakeLists.txt` until upstream fixes it.
2. Generate `e2ee.worker.dart.js` at build time from the same livekit_client version (see
   `tool/build_worker.sh`), and serve it from the web root under the strict CSP.
3. Derive the media key from MLS and rotate by key index: install the new key on all participants
   first, then switch senders with `e2eeManager.setKeyIndex`. Do not switch senders before every
   receiver has the key.
4. Proxy `/rtc` and the signalling WebSocket through the app's own origin, so `connect-src 'self'`
   stays strict. Keep LiveKit at `log_level: warn` and do not enable webhooks or participant logs.
5. Before enabling screen share on Linux, test the X11/Wayland capture path on a real session.
   Android needs the mediaProjection foreground service before publishing. iOS needs the broadcast
   extension and App Group in Xcode. Neither has been verified here.

## Reproduce

```
cd spikes/calls_app && flutter pub get && ./tool/build_worker.sh && flutter build web --no-web-resources-cdn
livekit/run.sh                       # container yap-livekit-spike on 127.0.0.1:17880-17882
Xvfb :99 &  ;  node e2e/serve.mjs 8080 build/web &  ;  cd e2e && npm ci && DISPLAY=:99 npx playwright test
```
