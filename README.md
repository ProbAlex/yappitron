# Yappitron

A self-hosted, end-to-end encrypted messenger with **live typing**: see what the other person is typing as they type it. Built to replace IMO HD.

- One Flutter codebase: web, Windows, macOS, Linux, Android, iOS
- Rust backend in Docker, designed to scale across servers
- End-to-end encryption (MLS), OPAQUE password login, no metadata logs
- Direct chats and group chats of up to 10 people. Typing previews work in both.
- Typing can be a live preview, just a "typing" indicator, or off, for all chats or one at a time. Turning it off only changes what you send.
- Delivered and read receipts with the same switches
- Photos, video, Markdown and text files shown inside the chat, plus link cards built by the sender so the recipient never contacts the site
- Voice messages: hold to record, slide to cancel, slide up to lock, with a waveform, speed control and automatic playback of the next unplayed note
- Long-press and right-click menus on chats and messages: pin, mute, mark unread, delete (with undo), block, reactions, replies, edit and delete for everyone
- iMessage-style New message sheet for direct chats and groups, chat search, a shared media gallery, and invite links (`/@name`) with a locally drawn QR code
- Desktop browser push notifications, native FCM notifications for iOS and Android, and native phone-call ringing (iOS PushKit + CallKit, Android Telecom / `CallStyle` full-screen incoming calls) (see [docs/PUSH.md](docs/PUSH.md))
- Disappearing messages, an app lock with a PIN, hiding the app in the switcher, Terms/Privacy/Child Safety/Account Deletion pages, in-app moderation reporting and blocking, and a settings screen that says what the server can and cannot see
- Voice and video calls, 1:1 and groups of up to 10, with screen sharing. Media is end to end encrypted with keys from the chat's MLS group, through a self-hosted LiveKit SFU (see [docs/CALLS.md](docs/CALLS.md))

> **Status: pre-release.** The crypto core, accounts, the messaging server and the Flutter app work end to end and are covered by automated tests on the web and on Linux. Calls are verified in the browser against a real SFU. Android and iOS native integrations (Rust FFI build scripts, CallKit/PushKit, Android Telecom/FGS, native HEIC encoder, adaptive icons, privacy manifests, and mobile release CI) are wired and ready for store builds, though real physical-device APNs/FCM/CallKit/NAT64 verification waits on connecting Apple Developer, Google Play, and Firebase credentials (see [docs/STORE_LAUNCH.md](docs/STORE_LAUNCH.md)). Not audited. Do not use for high-risk communication.

See [docs/DESIGN_SYSTEM.md](docs/DESIGN_SYSTEM.md) for how the app looks, [docs/MEDIA.md](docs/MEDIA.md) for photos, video and files, [docs/PUSH.md](docs/PUSH.md) for push notifications, [docs/STORE_LAUNCH.md](docs/STORE_LAUNCH.md) for App Store and Google Play launch steps, [docs/CI.md](docs/CI.md) for the test suites, [docs/CALLS.md](docs/CALLS.md) for calls, [docs/API.md](docs/API.md) for the server API, [docs/CORE_API.md](docs/CORE_API.md) for the client crypto boundary, [docs/THREAT_MODEL.md](docs/THREAT_MODEL.md) for what the server can and cannot see, and [docs/CHANGELOG.md](docs/CHANGELOG.md) for the project history and past releases.

## Layout

```
crates/yap-proto    wire envelopes
crates/yap-core     client core: MLS, OPAQUE client, typing frames (native + WASM)
crates/yap-ffi      C ABI over the core (native Flutter platforms)
crates/yap-wasm     wasm-bindgen binding over the core (browser)
crates/yap-server   gateway server
app/                Flutter app (UI, API client, local storage)
e2e/                browser end-to-end tests (Playwright)
deploy/             Docker Compose (home) and HAProxy/WireGuard (VPS)
docs/               design and threat model
```

## Development

Requires Rust (stable) with the `wasm32-unknown-unknown` target, the Flutter SDK, Docker, and
[just](https://github.com/casey/just) (optional: the recipes are plain commands).

```sh
just test         # Rust unit + core tests (server integration tests skip without a database)
just test-server  # server integration tests against a throwaway Postgres (needs Docker)
just app-test     # Dart tests: the real Rust core called over FFI
just wasm-test    # run the core's MLS + OPAQUE tests inside WASM (needs wasm-bindgen-cli)
just web-app      # build the Rust core to WASM and the Flutter web app
just e2e          # real browsers and native clients chat through a real gateway (after `just web-app`)
scripts/check.sh  # every check CI runs; add `calls` for browser calls through a real SFU (needs Xvfb and Docker)
just lint         # fmt + clippy
```

Quickest way to try it: `just web-app && scripts/dev.sh start`, then open http://127.0.0.1:18095
(or point the Linux app at it). Verification codes are written to a file instead of emailed:
`scripts/dev.sh code`.

To run the pieces yourself, run Postgres and the gateway (`cargo run -p yap-server`) with the variables
from `.env.example`. For local development set `YAP_DEV_MAIL_FILE` (emails, including the
verification code, are appended to that file instead of being sent) and `YAP_WEB_DIR=app/build/web`
(the gateway then also serves the web app). `YAP_DOMAIN` must equal the hostname you browse to,
because OPAQUE binds it into the login.

Desktop (Linux verified): `cd app && flutter build linux --release` builds the Rust core as part
of the app and bundles it. Web: `just web-app`, then serve `app/build/web` (the gateway does it
with `YAP_WEB_DIR`). Other platforms need their native build integration; see "Status".

Copy `.env.example` to `.env` for local config. Never commit `.env`.

## License

[AGPL-3.0-or-later](LICENSE)
