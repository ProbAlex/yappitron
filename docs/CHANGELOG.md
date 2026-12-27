# Yappitron changelog and history

This is the record of what was built in each round, the decisions made on the owner's behalf, and
the production deployments. The living engineering docs are [API.md](API.md),
[CORE_API.md](CORE_API.md), [DESIGN_SYSTEM.md](DESIGN_SYSTEM.md), [MEDIA.md](MEDIA.md),
[CALLS.md](CALLS.md), [PUSH.md](PUSH.md), [THREAT_MODEL.md](THREAT_MODEL.md) and
[CI.md](CI.md). Earlier planning documents and their full text are in git history.

## V1 (initial build)

Yappitron is a self-hosted, end-to-end encrypted messenger meant to replace IMO HD. One Flutter
codebase covers web, Windows, macOS, Linux, Android and iOS; a Rust gateway runs in Docker.

Goals: mandatory end-to-end encryption (the server only ever sees ciphertext), live typing (the
recipient sees a draft as it is typed, batched every 200 ms), no metadata logs, one codebase plus a
browser client, and stateless gateways that can scale.

Shipped in V1: signup with email verification, password reset, 1:1 text chat by exact username,
message requests, live typing, multi-device approval with a recovery key, history archive,
photos/videos/files with link previews, self-hosted web fonts. Architecture decisions: MLS
(OpenMLS) in `yap-core`, OPAQUE password login, a byte-level core API (`crates/yap-ffi`,
`crates/yap-wasm`), and a Postgres schema that stores only ciphertext per `(conversation, seq)`.
See [CORE_API.md](CORE_API.md), [API.md](API.md) and [THREAT_MODEL.md](THREAT_MODEL.md).

Milestones reached in V1: M0 (MLS + OPAQUE on native and WASM), M1 (server auth), M2 (message
requests, 1:1 messaging, log catch-up), M3 (live typing), M4 (multi-device approval, archive,
recovery key), M4b (encrypted attachments and link previews), M5 (platform builds, backups,
no-log audit).

## V2 (2026: groups, receipts, media, calls, settings, CI, redesign v1)

Shipped and deployed on 2026-12-17:

- Groups of up to 10 accounts, with create, invite, accept, leave, remove and rename.
- Delivered and read receipts, "seen by" in groups, and per-chat receipt switches.
- Rich media: photos, video, Markdown/text previews, link cards, download/save.
- Voice and video calls (1:1 and groups), E2EE through a self-hosted LiveKit SFU, with screen
  sharing; calls were switched on the same day.
- Settings, privacy flags, blocks, synced sealed settings, account deletion, disappearing
  messages, auto-download rules, photo metadata stripping, app lock PIN.
- GitHub Actions CI running `scripts/check.sh` stages, and the V2 design system.

Key decisions: groups are capped at 10 members; typing off and receipt off are sender-only;
media is processed on the home server's SFU; copy is plain and lives in
`app/lib/src/ui/strings/`; platform builds other than web and Linux are written but not verified on
the dev machine.

Production deployment (2026-12-17, from `main` `c7dbf86`, then calls enabled):

- Before the change: database dump, copies of the compose and env files, the old gateway image
  tagged `pre-v2`, and a copy of the web directory; a second dump just before cutover.
- Migration `0005_v2.sql` was rehearsed on a throwaway restore (all five migrations applied, row
  counts matched), then ran on gateway start in production with identical row counts.
- Order: gateway first, then web files. Only the gateway container was recreated.
- Verified: served files byte-identical to the build, app boots with no third-party requests and no
  console errors, `/api/v1/calls/config` returns 401 unauthenticated. No sign-up smoke test on
  production (it needs a real email code).
- Rollback: retag `pre-v2`, restore compose/env/web copies. Migration 0005 only adds columns and
  tables, so the old gateway runs on the new schema.
- Stale browsers: after the update a browser kept showing the old app because app files had no
  `Cache-Control`. The gateway now sends `Cache-Control: no-cache` with app files
  (`crates/yap-server/tests/web_cache.rs`), deployed the same day.
- Calls: SFU and a dedicated frp client run on the home server; media port 27020 tcp/udp through
  the VPS tunnel. The VPS frp server logs client IPs at its default log level; raising it to `warn`
  restarts the owner's game tunnels, so it was left for the owner.

## V3 (2026-12-23: design refresh and the owner's ten requests)

The owner asked for:

1. Photos load on iPhone instead of "could not load this photo".
2. Videos download on iPhone instead of silently doing nothing.
3. A modern look instead of the old UI.
4. Voice messages: hold the voice icon to record and send.
5. Delete chats from the main chat list.
6. Long-press options on messages and chats (copy, delete, mute, block, and so on).
7. A real Block button in the app.
8. New chat and group buttons in the Chats area instead of a floating button.
9. An iMessage-style New message flow instead of one input field.
10. A polish pass so it does not look like a preproduction MVP.

The owner also approved desktop Web Push (no push on phone browsers in web-only mode; native apps
get FCM/APNs), and the extras: reactions, replies, undo send, pinned chats, search in chat, shared
media gallery, edit a sent message, invite links `/@name` with local QR codes, local send/receive
sounds, camera capture and image paste.

Shipped in V3 (the `feature/polish` integration branch):

- iPhone media fix: HEIC and large photos redrawn in the browser before sending (also removes
  location data), clear error states, Diagnostics screen, WebKit test lane; video progress, limits
  and Save fallback.
- V3 design system ("glow means live"): shared tokens, Figtree font, six palettes with Tidepool
  default, light and dark, boot screen, glass bars, ghost typing bubble, grouped bubbles, sheets,
  skeletons, motion and reduced motion.
- New chat screen: day chips, grouped bubbles, new-message divider, jump button, morphing composer,
  reply/edit modes, reaction chips, edit marker, ghost bubble, five-second Undo pill.
- New message sheet: To: chips, Recent, From your groups, exact-name lookup, one person = direct
  chat, two or more = group (up to 10), chat created when the first message is sent.
- `YapActionMenu`: shared long-press/right-click/keyboard/screen-reader menu for chat rows, message
  requests, group members and messages, plus the chat header menu; Pin/Mute/delete with undo/Block
  entry points.
- Voice messages: browser `MediaRecorder` / native `record` recorder layers, voice attachment
  fields (`kd`, `du`, `pk`), send/load/played state, auto-download default on; the UI (hold to
  record, slide to cancel or lock, waveform, speed, unplayed dot, auto-play next) on
  `feature/polish`.
- Search in chat, shared media gallery, invite links `/@name` with local QR, camera capture and
  image paste.
- Desktop Web Push (service worker without any `fetch` handler, VAPID key generated and sealed
  under `YAP_SERVER_SECRET`) and a deferred native FCM client. Native push waits for the owner's
  Firebase project, APNs key and `YAP_FCM_*` settings ([PUSH.md](PUSH.md)).

Decisions made for the owner (they were asleep): no design checkpoint; delete for everyone is
allowed with an honest caveat; photos default to Standard (2560 px, JPEG 85) with an Original
option; voice uses the browser's recorder rather than a hand-built WASM Opus codec; Tidepool is the
default palette; notifications are desktop-browser only in web mode; finished milestones go straight
to production after a backup; a plain Block keeps the chat in the list while "Block and delete"
hides it (unconfirmed by the owner).

Verification on 2026-12-23: `scripts/check.sh lint rust app` (731 Dart tests), `server wasm`
(32 core tests in WASM), `web e2e` (20 browser tests in Chromium plus the native e2e files),
`webkit` (2 iPhone 14 profile WebKit tests), `calls` (5 tests against a real LiveKit SFU, 1
spec-skipped test), plus screenshot runs in light and dark. Real iPhone, real microphones, native
builds and native push remain unverified here.

Production deployment (2026-12-23):

- Backups in `/home/adial/office`: `backup-pre-v3-20261223-235353.sql`, a second
  `backup-pre-v3-cutover-20261223-235353.sql`, compose/env copies, `web.pre-v3-20261223-235353`,
  and the previous image tagged `yappitron-gateway:pre-v3` (`db8f859e1b4c`).
- Migration `0006_push.sql` was rehearsed on a throwaway restore (all six migrations applied,
  row counts matched, health check passed, push and calls config routes returned 401). Production
  applied migration 6 on gateway start.
- Source `main` (`e244e20`) transferred by git bundle and fast-forwarded in
  `/home/adial/office/yappitron-src`; image built with `docker compose build yappitron-gateway`
  (`sha256:78ef9847...`). Only `yappitron-gateway` was recreated.
- Web files synced in place (785 files); served `sw.js` and `main.dart.js` SHA-256 matched the
  build.
- Verified after deploy: migrations 1-6 `success`, row counts unchanged (accounts 3, devices 6,
  conversations 3, members 6, messages 109, blobs 15, archive 166, push_subscriptions 0),
  `server_config` has `opaque_setup_v1` and `vapid_key_v1`, `GET /` sends `Cache-Control: no-cache`
  and the strict CSP, `/api/v1/push/config` and `/api/v1/calls/config` return 401 without a session,
  `sw.js` has no `fetch` handler, and a headless Chromium load made 19 requests all to our host
  with no console or page errors.
- Not verified in production: authenticated push config response, a live call, and a real push
  delivery. Rollback: retag `yappitron-gateway:pre-v3` as `local`, restore the web copy, recreate
  only the gateway (migration 0006 is additive).

## V3.1 (2026-12-24: fixes after real-device use)

### What the owner asked for

- Pin messages in chats.
- Fix deleting chats from the main Chats screen by swipe-left + Delete; make all row actions work.
- On desktop, right-click instead of the mobile swipe UI.
- Make everything render properly on mobile and PC.
- Make the UI not feel laggy on mobile.
- Use Google's Stitch design skill (`google-labs-code/stitch-skills`) so the UI does not look sloppy.
- Fix cameras flickering in calls.
- Let people rejoin a call while someone else is still in it, instead of starting a new out-of-sync call.
- Sending must not flicker or reset the mobile keyboard.
- The caret in "Message" was in the middle of the M; it must sit at the start.
- The voice microphone must be hold-to-record with swipe to lock or cancel, not click-to-open.
- Clean up and consolidate completed markdown files.
- Attach photos/videos on the message bar instead of the old submenu/dialog.
- Paste images, GIFs and any other files.
- Make links in message text clickable (not only links in embed cards).
- Stop the website going entirely black when swiping out of a menu.
- An independent code review and app review before launch.

### What shipped

- **Pinned messages.** A new encrypted control message `ctl: 'pin'`, `cd: {t: seq, on: bool}` (highest sequence number wins, idempotent, order-independent, never unread, never a push). Any joined member of a direct chat or group can pin or unpin any ordinary message. Pins are kept in `TargetControls` (`"p": {"s": seq, "on": bool}`), survive reload and archive replay, and are cleared by a retract or expiry. The message menu has Pin message / Unpin message, the bubble shows a pin mark, and a 44 dp bar under the chat header shows the newest pinned message. Tapping it jumps to the message; with more than one pin a count button opens a "Pinned messages" sheet where each row can jump to or unpin its message.
- **Clickable links in message text.** `LinkText` inside bubbles now renders each link as an inline interactive widget with a real semantics node (`link: true`, the URL as its label, a tap action and a pointer cursor) instead of relying on a canvas `TapGestureRecognizer` hidden under the bubble's semantics group. Tapping a link follows the "Ask before opening links" setting and its confirmation dialog. Selectable text in document readers keeps the old span recognizer.
- **Swipe actions fixed and desktop right-click.** `SwipeRow` now shares a gesture arena team with the row's long-press menu target, so a horizontal swipe past the touch slop wins immediately and cancels the long press. It uses one `AnimationController` and `Transform.translate` (transform-only animation) instead of rebuilding the row per pixel. Swipe-left reveals Mute and Delete (or Leave), with the confirm sheet, "Chat deleted." toast and Undo; swipe-right reveals Pin and Mark read/unread. Row action errors are shown in a SnackBar, and `onDeleted` clears the wide-layout detail pane immediately. Swipe is enabled only on touch platforms and non-wide layouts: on desktop, right-click opens the compact menu at the cursor (tested at 1280 and 780 widths) and the hover "..." button works; browser context-menu disabling is reference-counted across hovered targets.
- **Menu overlay rewrite (black screen).** The action menu no longer pushes a `PageRouteBuilder`; it is hosted in the root `Overlay` by `YapMenuTarget`/`showYapActionMenu`, with a fixed-radius backdrop blur (desktop only) and opacity-only animation. System/browser back, Escape, outside tap, vertical swipe and horizontal swipe all close it without leaving a black frame or popping the screen below. `CallsOverlay` now listens to the app directly so ring and call layers repaint reliably (this was the cause of the callee not seeing the incoming-call banner after the root rebuild scoping).
- **Message bar attachments, paste, caret and send focus.**
  - Chosen or pasted photos, GIFs, videos and files stage as chips above the text field (image thumbnails, file badges, remove buttons, upload progress). Caption is typed in the main message field; one Send sends files and caption. Files and text are cleared only after success and kept on failure. The old "Send to <peer>" dialog is gone from the send flow.
  - Paste reads every `clipboardData.items` file (and falls back to `clipboardData.files`), sniffs GIF/PNG/JPEG/WebP/PDF from the bytes when the clipboard gives no usable type, and stages them: images, animated GIFs (kept as GIF), videos and any other files.
  - The caret/hint misalignment is fixed: the field uses an `InputDecoration` hint at the same padding as the caret, so the typing bar starts at the start of "Message". Border width no longer changes on focus.
  - Sending keeps focus in the field: focus is requested synchronously before clearing, the field stays mounted, the busy indicator is in a fixed 4 px slot and the Undo pill floats in the message stack instead of shifting the composer. Typing during a slow send is preserved (the controller clears only if it still holds the sent text; attaching/pasting is paused while sending).
  - Attaching files now also shows the Undo pill.
- **Voice microphone gesture.** Hold the mic for 250 ms to start recording (a plain tap does nothing). While held, slide left for a pending-cancel state ("Release to cancel"); releasing cancels, sliding back right resumes. Slide up to lock hands-free with Delete/Pause/Stop/Send/listen-back. Release sends, under 1 s is discarded, 5 minutes/8 MB caps remain. Enter/Space and screen readers still toggle hands-free. Tests cover a tap, short hold, slide-left, slide-back, slide-up lock, 200% text, dark mode and reduced motion.
- **Mobile performance.** `YapRoot` now listens only to a `rootChanges` notifier (phase, theme, accent, text scale, reduce motion, haptics) instead of the whole app, so typing and message notifications no longer rebuild `MaterialApp` and every route. Incoming typing notifications are coalesced with a 90 ms trailing throttle (the final preview text is always delivered). `GlassBar` uses a solid surface on Android and iOS (desktop and desktop web keep the frosted blur). `LiveGlow` keeps static shadow geometry and animates only opacity. `ChatMessageList` replaced the per-row `GlobalKey` map with row contexts, adds `RepaintBoundary` around rows, and avoids duplicate header measurements. `GhostBubble` builds settled text statically.
- **Stitch taste-design polish.** Applied the offline `taste-design` skill from `google-labs-code/stitch-skills` (Stitch MCP itself is not configured here): transform/opacity-only motion, clean spatial separation, real input hints, 44 px targets, skeletons/empty/error states, no slop. The New message sheet's To: field is now one clean wrapped input with the "Their username" prompt aligned with the caret and the exact accessible name kept; chips, group-name field, counters and error/notice blocks are restyled. Shared widgets gained `YapPressable` (transform-only press scale), cleaner tiles, headers, cards, avatars and empty states. Chat banners, group info/chrome and image/video/file cards were tightened for 360/390/768/1280 widths, light/dark, 100%/200% text; group info dialogs use `TextFormField` to avoid a disposed-controller crash.
- **Calls: camera flicker and rejoin.**
  - `CallScreen` is now one persistent keyed `Stack` of positioned tiles; tiles change geometry only, never their tree position. `VideoTrackRenderer` keys no longer include the changing `mediaStreamTrack.id`, video renderers are in `RepaintBoundary`, video tiles use an opacity-only speaking ring instead of the shadow animation, and media notifications are coalesced and deduplicated by a signature.
  - New server route `GET /api/v1/conversations/{id}/call/active` (join token tags the LiveKit room metadata with an opaque HMAC conversation tag plus the random call id; the route calls `RoomService/ListRooms` with a 60 s `roomList`-only token; 401/403/404/429/502 as documented in API.md; no DB migration).
  - Joining tags: `OngoingCall` per chat, `refreshActiveCall` with a short cache, header polling only while the chat is current, the app is in the foreground and this device is not in a call, and a `Join call` button in the chat header. Starting a call while one is ongoing joins that call; a failed lookup refuses to start a second room instead of splitting people. Leaving while others remain sends `leave` and keeps the room; only the last participant sends `end`. The real-LiveKit spec now leaves a call, sees Join call, rejoins the same room and has media flowing again.
- **Wide-layout / integration fixes.** Opening an unread chat on the wide layout no longer calls `markRead` during build (moved to a post-frame callback, with a regression test); the menu backdrop blur test explicitly runs on a desktop platform; the voice scrubber test uses the semantics owner API.
- **Review hardening and integration fixes.** Code review of the integrated branch fixed: screen-reader tap actions on menu rows and swipe panels; the desktop-web blur rule (only Android/iOS go solid); message-row state preservation on insert (`findChildIndexCallback`); menu dismissal by swipe distance instead of velocity and proper overlay-entry disposal; edit-send single-flight and draft preservation while a send or edit is in flight (including appended text); pasted MIME/name handling when the clipboard omits the name; pin-target validation against control messages in both arrival orders; clearing stored pin state on retract; pin marks on media-only messages and a full-height pinned bar; call `end` handling by any remaining member, stale-cache rejection, join/leave cancellation and media cleanup, camera-notice clearing, calls-config retry, request-generation guards, and ListRooms response streaming with a size cap; voice recorder pause/resume/dispose races; New message To-field element/focus stability, suggestion memoization and constant focus-border width; wide-layout mark-read after the frame; and moving root notifications before other app listeners. Added tests for each (native e2e, widget and browser), plus `message_list_state_test.dart`, `call_media_notify_test.dart`, `paste_naming_test.dart` and `layout_audit_test.dart`.
- **Docs consolidation.** Completed planning and hand-off documents were merged into this changelog and the living docs: V3 contracts (message envelope, controls including `pin`, voice fields, synced chat state, push routes, active-call route, room metadata) moved into `CORE_API.md` and `API.md`, design and platform notes kept in `DESIGN_SYSTEM.md`/`CALLS.md`/`PUSH.md`/`THREAT_MODEL.md`, and `DESIGN.md`, `V2_PLAN.md`, `V3_PLAN.md`, `HANDOFF_V3.md`, `V3_AGENT_RULES.md` and `spikes/calls.md` removed. Code comments were updated to point at the living docs. (The applied migration `0005_v2.sql` still has its original comment naming `V2_PLAN.md`; a migration file must not change because sqlx checks its checksum.)

### Verification (2026-12-24)

Run on `preproduction` at `dd13dba` (identical code to the `main` merge; later commits are documentation only):

- `scripts/check.sh lint rust server wasm app web e2e`: passed (`all selected stages passed: lint rust server wasm app web e2e`). This covers cargo fmt, clippy, flutter analyze, the Rust workspace tests, server integration tests (including active-call discovery), 32 core tests in WASM, 891 Dart tests passed with 33 skipped native-e2e cases, 25 browser tests passed in Chromium (14 calls/screenshot tests skipped in this stage), and the native e2e files (`+6`, `+15`, `+1`, `+2`, `+1`).
- `scripts/check.sh webkit`: passed (`2 passed (2.3m)`, iPhone 14 profile WebKit run of the iPhone media specs).
- `scripts/check.sh calls`: passed (`6 passed (3.0m)`, including the leave-and-rejoin-same-room test; 1 test is skipped by the existing spec because it needs a test hook that installs a wrong key).
- App review: browser screenshot runs (light and dark, phone 360/390 and desktop 1280) and the final review pass were inspected by me, including the new pinned-message bar and sheet, staged attachment tray, voice hold/locked recorder, message menu, call rejoin button and New message sheet. Selected images are in `docs/img/design-v3/` and linked from [DESIGN_SYSTEM.md](DESIGN_SYSTEM.md).
- Code review: three independent DeepSeek V4.1 Flash 1214 review subagents audited the full diff (`324fefd..preproduction`) for crypto/server contracts, UI lifecycle/concurrency and test/docs hygiene. All High and Medium findings were fixed in follow-up commits (see "Review hardening and integration fixes" above), and the advisor reviewed the integrated state before the final run.
- Documentation check: all 79 relative links and images in README.md and docs/*.md resolve; no references remain to the removed documents (except the immutable comment in `0005_v2.sql`).

Not verified on this Linux machine: a physical iPhone and iOS Safari, real microphones/speakers, real cameras on devices, native push (needs the owner's Firebase/APNs setup), and the iOS, Android, macOS and Windows builds.

### Production deployment (2026-12-24)

Deployed to `yap.leafyserver.tech` on the home server from `main` (`1207f6b`).

- **Backups** in `/home/adial/office` (timestamp `20261224-062000`): `backup-pre-r2-20261224-062000.sql`, a second `backup-pre-r2-cutover-20261224-062000.sql` immediately before cutover, copies of `docker-compose.yml` and `yappitron.env`, `web.pre-r2-20261224-062000`, and the previous image tagged `yappitron-gateway:pre-r2` (`78ef9847b8e9`).
- **Migration rehearsal:** the dump was restored into a throwaway Postgres on an isolated Docker network and the new gateway image was run against it. All six migrations were already applied (`init`, `messaging`, `multidevice`, `blobs`, `v2`, `push`), row counts matched (`3|6|4|9|187|20|187|0`), the health check passed, and push/calls config routes returned 401; the throwaway containers were removed. V3.1 adds no new migration.
- **Source and build:** `main` (`1207f6b`) was copied by git bundle and fast-forwarded in `/home/adial/office/yappitron-src`; the image was built with `docker compose build yappitron-gateway` (`sha256:04ad0af642b6678d05322de3e81c21d0d19f545ea1526089033e4d10b7613a5d`).
- **Cutover:** only `yappitron-gateway` was recreated with `docker compose up -d --no-deps --no-build yappitron-gateway`. The database, LiveKit, frpc and the unrelated `office-*` containers were untouched (`Up 3 days`). The web files were synced in place (785 files) before the recreate so SELinux relabelled them.
- **Verified after deploy:** migrations 1-6 all `success`; row counts unchanged (accounts 3, devices 6, conversations 4, members 9, messages 187, blobs 20, archive 187, push_subscriptions 0); `GET /` returns 200 with `cache-control: no-cache` and the strict CSP; `GET /api/v1/push/config`, `GET /api/v1/calls/config` and `GET /api/v1/conversations/{id}/call/active` return 401 `{"error":"unauthorized"}` without a session; served `sw.js`, `main.dart.js` and `index.html` SHA-256 match the build; `sw.js` has no `fetch` handler; a headless Chromium load of `https://yap.leafyserver.tech/` made 19 requests, all to our host, with no console or page errors and no failed responses, and showed the Log in screen; gateway logs had no lines.
- **Rollback:** retag `yappitron-gateway:pre-r2` as `yappitron-gateway:local`, restore `web.pre-r2-20261224-062000` in place, and recreate only the gateway. V3.1 has no schema changes.
- **Not verified in production:** an authenticated session (login, call rejoin, pinning, push delivery) was not exercised on production; all of those are covered by the local automated tests. Physical-device behaviour (iPhone, microphones, cameras) remains for the owner to check.

## V4 (2026-12-26: brand identity, web performance overhaul, store readiness, native calls/push & security hardening)

### What shipped

- **Brand identity, icons & splash screens.** Designed the Tidepool "Live Typing" speech-bubble mark (`scripts/generate-icons.py`) and exported platform assets for iOS (standard, dark, and iOS 18+ tinted 1024px icons + dark/light `LaunchBackground` storyboard), Android (adaptive foreground/background/monochrome icons, notification status icon `ic_stat_yappitron`, Android 12+ dark/light splash themes), Web (favicon + maskable PWA icons), macOS, and Windows.
- **Web performance & lag elimination.**
  - Built `yap-wasm` with `[profile.release-wasm]` (`opt-level = "z"`, LTO) and precompressed static web assets (`.gz` + gateway `CompressionLayer` on static/legal routes only; `main.dart.js` 1.4 MB gzip, `yap_wasm_bg.wasm` 662 KB gzip) with `immutable` caching on `/fonts/*`, `/canvaskit/*`, `/assets/fonts/*` and `no-cache` on entrypoints.
  - Offloaded heavy WASM crypto (Argon2id PIN KDF, OPAQUE auth, vault/blob sealing) to `app/web/yap_crypto_worker.js` with transferable `ArrayBuffer`s, a 10s init timeout, OPAQUE host tracking, and race-free boot sequencing (`yap_boot.js` loads `flutter_bootstrap.js` after exposing `yapReady`).
  - Moved web vault storage from 5 MB `localStorage` to IndexedDB (`yappitron_vault`) with `onversionchange`/`onclose` auto-recovery and split-brain fallback protection.
  - Gated Flutter web's forced semantics tree (`semantics_gate_web.dart`) to automation (`navigator.webdriver` / `?e2e` / dart-define) so normal browsers render CanvasKit with 0 forced `<flt-semantics>` nodes while preserving `<flt-semantics-placeholder>` screen-reader activation and native text-field focus.
  - Scoped `YapApp` change notifications (`chatListChanges`, `messagesChanges(id)`, `typingChanges(id)`, `callChanges`, `lockChanges`, `rootChanges`) across Home, Chat, Groups, Settings, and Calls so ~11 Hz live typing never rebuilds the message list, chat list, or call screen; memoized timelines/pins/link splitting/row indices; eliminated per-frame `BoxShadow` blur in `LiveGlow`/`GhostBubble`/`ParticipantTile`, removed `GlassBar` from `ChatComposer` and `CallScreen` video overlays, fixed `MessageRow` constant tree depth across enter/highlight transitions, and eliminated undisposed `CurvedAnimation` leaks.
  - Switched web PCM message tones and call ringtones to same-origin `blob:` URLs (`sound_source_web.dart`) so audio playback satisfies the strict `media-src 'self' blob:` CSP with zero console violations.
- **App Store & Google Play Store readiness.**
  - Unified bundle/application ID (`tech.leafyserver.yappitron`), iOS Broadcast Extension (`tech.leafyserver.yappitron.BroadcastExtension`), and App Group (`group.tech.leafyserver.yappitron`); added 16 KB ELF page alignment in `.cargo/config.toml`, Android `abiFilters` (`arm64-v8a`, `x86_64`), R8 keep rules, backup exclusion rules, iOS `PrivacyInfo.xcprivacy`, macOS encryption/local-network plist declarations, FFI build scripts (`scripts/build-android-ffi.sh`, `scripts/build-ios-ffi.sh`), and manual `workflow_dispatch` release CI (`.github/workflows/release-mobile.yml`).
  - Added self-contained server legal & discovery routes (`/privacy`, `/terms`, `/support`, `/delete-account`, `/child-safety`, `/.well-known/apple-app-site-association`, `/.well-known/assetlinks.json`), fresh-install unchecked Terms/EULA gate on `AuthScreen`, in-app moderation reporting (`POST /api/v1/reports`, `showReportSheet` wired into message/chat/request/group menus), `AboutSection` legal/support/licenses links, and Universal/App Links (`app_links`).
  - Wired native incoming-call layers: direct HTTP/2 APNs VoIP pushes (`crates/yap-server/src/push/apns.rs`) + iOS PushKit/CallKit (`YapCallKitManager.swift`, including killed-state audio session sync, `call_cancel` background push handling, `isOutgoing` gating, and single native `callKitEnabled` flag) and Android data-only FCM (`YapFirebaseMessagingService.kt`) + `YapCallService.kt` / `YapConnectionService.kt` / `IncomingCallActivity.kt` (direct Activity `PendingIntent` avoiding Android 12+ notification trampolines, lock-screen keyguard enforcement, guaranteed FGS fallback promotion, single-owner `calls_v2` ringtone, predictive-back guard, and `flutter_background` removal).
  - Wired native mobile photo/video gallery saving (`YapMediaHandler.kt` / `YapPhotoEncoder.swift`), HEIC/EXIF native photo conversion (`photo_encoder_io.dart`), mobile call speakerphone/camera-flip controls, and iPad two-pane push-tap routing (`shell_nav.dart`).
- **Security & reliability hardening (independent multi-agent audit).**
  - Database migration `0007_store_launch.sql` (strictly additive: `accounts.suspended_at`, `moderation_reports`, `moderation_events`, `voip_subscriptions` with `muted`; nullable `reporter_account_id`/`actor_account_id` `ON DELETE SET NULL` so victim account deletion preserves open moderation/CSAE reports).
  - Fixed single-IP rate-limit eviction bypass (`auth_limiter` separated from authenticated `limiter`, IP checks short-circuited before secondary email/username buckets, bounded capacity eviction preserving saturated buckets under tied timestamps), added `signup_start` rate limiting, removed unauthenticated suspended-account enumeration from `login_start`, added periodic WebSocket session/suspension revalidation + post-`connect` TOCTOU recheck + 75s idle timeout, fixed `remove_member` pending-device leak, hardened `get_messages` authorization and `Hub::members` invalidation generations, serialized `put_key_packages` with `FOR UPDATE`, guarded concurrent FCM/APNs 401/403 token clears, offloaded `TempFileGuard::drop` unlinking to `spawn_blocking`, added `Cache-Control: no-store` and gateway security headers on `/api/*` while keeping `/api/*` uncompressed (BREACH protection), and added `wss:` origin pinning to `WEB_CSP` for Safari WebSockets.
  - Fixed upgrade-safe/reinstall-safe iOS Keychain dual-marker reconciliation and non-destructive `PlatformException` handling with `first_unlock_this_device` accessibility in `local_store_io.dart`, fixed `AppLockGate` `OverlayEntry` disposal and keyboard `SafeArea`, fixed ReplayKit `BroadcastExtension` `AF_UNIX` socket setup/RunLoop/memory cap, fixed `Realtime._send()` auth ordering, added ref-counted `WakelockGuard`, fixed offline-boot push recovery, and added an 8s post-leave active-call grace window for transient LiveKit `ListRooms` lag.
  - Fixed UI/UX accessibility & polish issues across sheets (bottom `SafeArea` above home indicator, in-sheet `InlineError`, compact 44dp report reason pills), keyboard focus rings (`_InlineLegalLink`, `GlowSendButton`, audio/video scrubbers), 44dp touch targets, 200% text scaling (`PinnedMessagesBar`, `CallScreen`), phone navigation (`NotificationsSection` back button + `WidgetsBindingObserver` permission refresh, `ChatScreen` fallback `AppBar`), and native copy (removing `"browser"`/`"Android"` leaks).

### Verification (2026-12-26)

- Rust: `cargo fmt --all -- --check`, `cargo clippy --workspace --all-targets -- -D warnings`, `cargo test --workspace`, `scripts/check.sh server` (Postgres 17 integration tests including 18/18 `store_launch`, 15/15 `push_flow`, 14/14 `group_flow`, etc.), and `cargo test -p yap-core --target wasm32-unknown-unknown --test wasm` (34/34 passed in Node).
- Flutter: `flutter analyze` (0 issues) and full `flutter test -j 2` over real Rust FFI (all tests passing including new `local_store_io_test.dart`, `store_launch_ui_test.dart`, and `stream_e_core_fixes_test.dart`).
- Browser & Native E2E: `e2e/run.sh` (25/25 Chromium E2E tests + 25/25 native Dart E2E tests across all 5 suites), `scripts/check.sh webkit` (2/2 iPhone 14 WebKit Docker specs), `scripts/check.sh calls` (6/6 LiveKit SFU calls E2E specs), plus standalone non-webdriver browser verification confirming 0 forced `<flt-semantics>` nodes, native text-field focus, IndexedDB `yappitron_vault` storage (649 B `localStorage`), Web Crypto Worker loading, gzip compression, caching/CSP/`no-store` headers, and legal/`.well-known` routes.
- Not built/verified on this Linux machine: signed Android `.aab` (no local Android SDK/NDK) and iOS `.ipa` (no local macOS/Xcode), plus real Firebase/APNs delivery on physical devices (deferred until owner supplies store credentials per `docs/STORE_LAUNCH.md`).

### Production deployment (2026-12-26)

Deployed to `yap.leafyserver.tech` on `leafy-server` from `main` (`ba2212e`, GitHub CI run `52011294537` 7/7 jobs green).

- **Backups** in `/home/adial/office`: `backup-pre-v4-20261226-163034.sql`, pre-cutover `backup-pre-v4-cutover-20261226-163300.sql`, copies of `docker-compose.yml` and `yappitron.env` (mode `600`), `web.pre-v4-20261226-163034`, and previous image tagged `yappitron-gateway:pre-v4` (`sha256:04ad0af642b6678d05322de3e81c21d0d19f545ea1526089033e4d10b7613a5d`).
- **Migration rehearsal:** `backup-pre-v4-20261226-163034.sql` restored into throwaway `postgres:17-alpine` on isolated `yap-rehearsal-net` and booted with `yappitron-gateway:v4-candidate` (`sha256:b38efdf64931c932190d8aa674c5f33c5861db44b41e62b5a38baf967178ebd8`) using production `yappitron.env` (with `YAP_DEV_MAIL_FILE` override). Migrations 1–7 (`7|store launch`) applied cleanly, row counts matched identically (`4|7|5|11|243|24|239|0`), `/healthz`, `/privacy`, `/terms`, `/support`, `/delete-account`, `/child-safety`, `/.well-known/*` returned 200, and `/api/v1/me` returned 401 uncompressed with `Cache-Control: no-store`. Throwaway containers and network removed afterward.
- **Cutover:** `/home/adial/office/yappitron-src` fast-forwarded `1207f6b..ba2212e` from git bundle; 817 built web files synced in place into `/home/adial/office/yappitron/web` (preserving SELinux `:ro,Z` relabeling); only `yappitron-gateway` recreated (`docker compose up -d --no-deps --no-build yappitron-gateway`). `yappitron-db`, `yappitron-livekit`, `yappitron-frpc`, and all unrelated containers stayed untouched (`Up 5 days`).
- **Verified after deploy:** Migrations 1–7 all `t`; row counts unchanged (`4|7|5|11|243|24|239|0`); gateway logs empty (zero errors/leaks); `/healthz` 200; `/main.dart.js`, `/yap_wasm/yap_wasm_bg.wasm`, `/index.html` served with `gzip`, `no-cache`, strict CSP (`connect-src 'self' wss://yap.leafyserver.tech`), `nosniff`, `DENY`; `/canvaskit/canvaskit.wasm` served `gzip` + `immutable`; `/privacy`, `/terms`, `/child-safety`, `/support`, `/delete-account`, `/.well-known/*` all 200; `/api/v1/{me,push/config,calls/config}` and `POST /api/v1/reports` all 401 uncompressed with `Cache-Control: no-store`; `index.html`, `sw.js`, `yap_boot.js`, `yap_crypto_worker.js`, `favicon.png` SHA-256 identical to build; headless non-webdriver Chromium loaded `https://yap.leafyserver.tech/` in 19 requests with 0 third-party requests, 0 console/page errors, 0 forced `<flt-semantics>` nodes, and rendered the new Tidepool mark and Terms gate.
- **Rollback:** `docker tag yappitron-gateway:pre-v4 yappitron-gateway:local`, restore `web.pre-v4-20261226-163034` into `/home/adial/office/yappitron/web` in place, and run `docker compose up -d --no-deps --no-build yappitron-gateway` (migration `0007_store_launch.sql` is strictly additive).

## V5 (2026-12-26: Android keyboard GIFs, viewport/focus fixes, 0ms instant send, MLS decrypt hardening, scroll performance & UI/UX redesign)

### What shipped

- **Android keyboard GIFs & web image/GIF paste.**
  - Native Android `ContentInsertionConfiguration` in `ChatComposer` accepts rich GIF/sticker/image content directly from Gboard, Samsung Keyboard, and SwiftKey without dropping focus.
  - Web clipboard/drop capture (`paste_images_web.dart`) listens in capture phase on `paste`, `beforeinput` (`insertFromPaste`), `drop`, and `dragover` with 80 ms dedup, strict `data:image/(gif|png|jpeg|webp);base64,...` fallback, 0-byte guard, `image/gif,.gif` in `photoAccept`, `ANIMEXTS1.0` preservation alongside `NETSCAPE2.0` in `strip_metadata.dart`, and animated-GIF-safe staged thumbnails.
- **Mobile web keyboard, focus & viewport stability.**
  - Enabled `interactive-widget=resizes-content` in `app/web/index.html`, locked `html`/`body` against rubber-band/viewport scroll drift, and added external CSP-clean `app/web/yap_viewport.js` (`visualViewport` + `focusout` recovery + `globalThis.yapResetViewport`) to eliminate phantom keyboard gaps and the composer-stuck-at-top-with-void bug when reopening chats.
  - Wrapped `ChatComposer` and `ChatScreen` interactions in `TextFieldTapRegion` with `onTapOutside: (_) {}` so touching the timeline no longer dismisses the keyboard; unfocuses cleanly, resets viewport, and syncs opaque browser history (`web_history_web.dart`) on chat exit so Android Chrome Back pops `ChatScreen`.
- **Always open to latest message.**
  - `ChatScreen` opens directly at offset `0` (newest message), removed unread auto-reveal jump, disabled `ScrollController(keepScrollOffset: false)` restoration, reset scroll state on conversation switch, guarded pre-hydration scroll events, and fixed `_seek()` jump oscillation.
- **0ms optimistic instant send & FIFO outbox.**
  - Text sends now insert a pending bubble immediately (`MessageSendStatus { sending, sent, failed }`, `localId`, per-chat FIFO outbox, `Icons.schedule` sending mark, `FailedRow` inline error + Retry / Dismiss, burst-safe `UndoPill` cancel, and `seq > 0` guard preventing fake delivery ticks on pending messages).
- **MLS "Message cannot be decrypted" root-cause fixes (Rust core, Postgres server & Dart state).**
  - Raised OpenMLS `MAX_PAST_EPOCHS = 32` and `SenderRatchetConfiguration::new(64, 2000)` on new, rejoined, and auto-upgraded persisted groups in `yap-core`; added `Device::join_expected(welcome, expected_group_id)` rejecting mismatched group IDs and active-group epoch downgrades before replacing stale groups on rejoin; added `Error::OwnCommit` and `Device::delete_conversation` (`CONV_DELETE = 28`).
  - Additive Postgres migration `0008_commit_epoch_guard.sql` adds `conversations.last_commit_seq` (backfilled from `MAX(seq)` where `kind = 0`); `POST /api/v1/conversations/{id}/messages` accepts optional `base_seq` and returns `409 Conflict` when a concurrent commit advanced the epoch so clients sync and retry cleanly.
  - Hardened client MLS persistence and sync: atomic single-tx IndexedDB `putBytesBatch`, `StorageTransientException` preventing transient IDB timeouts from wiping device state, durable `pendingCommitHash` saved before commit POST (strict hash match only, cleared on peer commit, staged commit discarded only on 4xx), `_advanceOwn` advancement tracking, MLS error diagnostics logging, archive self-healing for failed seqs, and Web Locks + `BroadcastChannel` single-tab coordination (`tab_lock_web.dart`) with a calm `"Use here"` takeover banner.
- **Scroll, image & native rendering performance.**
  - Sharded encrypted message vaults (`msgs.<name>.<id>.p<page>`, 200 messages/shard) with atomic V4 migration and unloaded-shard cleanup; coalesced non-MLS vault writes with lifecycle flush; O(1) message/expiry/own-seq lookups; precomputed `orderChats` timestamps; bounded LIFO attachment download queue with viewport cancellation; tuned `imageCache` (48 MiB) & blob cache (20 MiB); `AttachmentImageProvider` with sync `peek`, static resize caps, animated GIF/WebP/APNG preservation, scroll-velocity deferral, and zero-`saveLayer` opacity; cached `MediaHost`, lazy `ImageViewer` transform controller, O(1) `FileCard`, 16 KB memoized `DocumentCard`, and LRU `LinkText`.
  - Offloaded native `NativeBackend.callAsync` FFI calls to a persistent background `Isolate` (`TransferableTypedData`) with clean `dispose()` lifecycle.
- **V5 UI/UX redesign & polish.**
  - Refined light/dark visual hierarchy (`surfaceRaised: #ECEAE2`, crisp `#FFFFFF` incoming bubbles with hairline border, `YapMotion.enter = Cubic(0.23, 1.0, 0.32, 1.0)`, disabled WebGL `BackdropFilter` on web, GPU-composited pulsing `YapSkeleton`, symmetric 40dp composer controls, hairline icon cards for reply/edit bars and quotes, bottom-right bubble metadata, transparent long-press lift, 16px/14px chat-row title/preview hierarchy, 46dp avatars, calm `"typing…"` header subtitle, compact auth vertical rhythm fitting phone screens without clipping, and unified 16dp settings cards). Documented in [DESIGN_SYSTEM.md](DESIGN_SYSTEM.md).

### Verification (2026-12-26)

- Rust & Server: `cargo fmt --all -- --check`, `cargo clippy --workspace --all-targets -- -D warnings`, `cargo test --workspace` (19/19 `yap-core` unit tests, 34/34 native tests, 3/3 `yap-ffi` tests), `scripts/check.sh server wasm` (Postgres 17 integration tests including `base_seq` 409 conflict guard + 34/34 WASM Node tests).
- Flutter: `flutter analyze` (0 issues), full `flutter test -j 2` over real Rust FFI (999 passed, 0 failed, 33 skipped native-e2e cases; includes new `v5_reliability_perf_test.dart`, `v5_media_paste_test.dart`, and `v5_chat_ux_test.dart`).
- Web build & E2E: `scripts/check.sh web` (39 precompressed assets: raw 37.14 MB -> gz 13.87 MB, br 10.75 MB), `e2e/run.sh` (25/25 Chromium E2E tests + all 5 Native Dart E2E suites), `scripts/check.sh webkit` (iPhone 14 WebKit Docker suite), plus visual inspection of V5 phone & desktop light/dark screenshots.

### Production deployment (2026-12-27)

Deployed to `yap.leafyserver.tech` on `leafy-server` from `main`.

- **Backups** in `/home/adial/office` (timestamp `20261227-005639`): `backup-pre-v5-20261227-005639.sql`, pre-cutover `backup-pre-v5-cutover-20261227-005639.sql` (mode `600`), `web.pre-v5-20261227-005639` (135 files excluding `fonts/s`), and previous image tagged `yappitron-gateway:pre-v5`.
- **Migration rehearsal:** `backup-pre-v5-20261227-005639.sql` restored into throwaway `postgres:17-alpine` on isolated `yap-v5-rehearsal-net` and booted with `yappitron-gateway:v5-candidate` (`sha256:2f1c505170deeb198f541e42cf31fd8954756d83adebc9f588b5383dbd0b45e3`). Migrations 1–8 (`8|commit epoch guard`) applied cleanly, `conversations.last_commit_seq` backfilled identically on all 5 conversations, row counts matched identically (`4|7|5|11|312|26|327|0`), `/healthz` returned 200, and `/api/v1/me` returned 401 with `Cache-Control: no-store`. Throwaway containers and network removed afterward.
- **Cutover:** `/home/adial/office/yappitron-src` fast-forwarded to `main`, built V5 web assets synced in place into `/home/adial/office/yappitron/web` (preserving 728 fallback fonts in `fonts/s/`), and only `yappitron-gateway` recreated (`docker compose up -d --no-deps --no-build yappitron-gateway`). `yappitron-db`, `yappitron-livekit`, `yappitron-frpc`, and all unrelated containers stayed untouched (`Up 5 days`).
- **Live post-deploy fix:** Live browser verification caught Flutter Web replacing `<meta name="viewport">` at boot with `<meta flt-viewport="" ...>` and stripping `interactive-widget=resizes-content`; `yap_viewport.js` now observes `document.head` via `MutationObserver` to preserve `interactive-widget=resizes-content` after Flutter boot.
- **Rollback:** `docker tag yappitron-gateway:pre-v5 yappitron-gateway:local`, restore `web.pre-v5-20261227-005639` into `/home/adial/office/yappitron/web` in place, and recreate only `yappitron-gateway` (migration `0008_commit_epoch_guard.sql` is strictly additive).

## V5.1 (2026-12-27: texture/avatar clipping fixes, fingerprinted icon fonts, Android GIF & clipboard fixes, and E2EE profile pictures)

### What shipped

- **Fixed missing `+` attachment button & stale V4 icon font cache.**
  - Added idempotent SHA-256 font fingerprinting to `scripts/compress-web.mjs` (`MaterialIcons-Regular.<sha8>.otf`, `CupertinoIcons.<sha8>.ttf`, and bundled web fonts rewritten in `assets/FontManifest.json`) so every release immediately busts browsers' cached icon subsets.
  - Tightened `web_cache_control` in `crates/yap-server/src/lib.rs` and `deploy/home/caddy/Caddyfile` so `immutable` applies only to `/fonts/s/*` and fingerprinted `/assets/*.<hash>.(otf|ttf|woff2)` files; unversioned fonts, `/canvaskit/*`, and `/assets/packages/*` stay `no-cache`.
- **Fixed top-clipped profile pictures, header clearances & viewport safe areas.**
  - Replaced `SizedBox` + `ListTile` in `ChatRow` (whose Material 3 `compact` layout branch placed 46 dp avatars at `y = -2.8..-6.8 px`, clipped flat by `SwipeRow`'s mobile `ClipRect`) with a vertically centered custom row (`ConstrainedBox(minHeight: chatRowHeight)`), preserving non-nested button semantics for both chat rows and request rows and excluding decorative avatar labels so group rows announce their title first.
  - Centered `_AccountButton` in `ChatList`'s `SliverAppBar` with balanced `actionsPadding`, added bottom `SliverSafeArea`, fixed `GroupAvatar` sizing/ring color/divider alignment, added `TextScaler.noScaling` + reduced `LiveGlow(spread: 8)` in `YapAvatar`, fixed `ChatHeader` & `ParticipantTile` clearances, dispatched `resize` on `window.visualViewport` (in addition to `window`) in `yap_viewport.js`, and included `MediaQuery.padding.top` in `ChatScreen` header re-measurement.
- **Android GIF & Web clipboard/picker improvements.**
  - Added `'image/*'` (last) to native Android `ContentInsertionConfiguration.allowedMimeTypes`, disabled media insertion and the `+` button while editing, surfaced errors when `content.data` is empty, and fixed wildcard/`image/jpg` MIME handling in `paste_naming.dart` so magic-byte sniffing runs reliably.
  - Preserved `file.type` and pre-checked `maxAttachmentBytes` in `browser_photos_web.dart` + sniffed extensionless Android picks in `prepareOutgoingFile`; added `GIF` and 1-tap `Paste from clipboard` (`navigator.clipboard.read()` prioritizing `image/gif` over `image/png`) to the `+` attach menu; added same-origin `blob:` `<img src>` paste handling (with `blob:` in `connect-src`), pill splash radius on `_PlusButton`, and gated the `window.focus` cancel timer on `!oncancel`.
- **End-to-end encrypted Profile Pictures in Settings.**
  - Additive Postgres migration `0009_avatars.sql` (`account_avatars` with `ON DELETE CASCADE` and monotonic `version` preserved across removal) and zero-logging routes `PUT`/`DELETE /api/v1/account/avatar` and `GET /api/v1/users/{username}/avatar` (strictly requires self or mutual `'joined'` conversation with no two-way block, uniform `404`, ETag `304`, `Cache-Control: private, no-cache`, 25 B..256 KiB cap).
  - Square 320×320 EXIF-stripped avatar encoding (Web Canvas, native Android `YapMediaHandler.kt`, native iOS `YapPhotoEncoder.swift`, and Desktop `dart:ui` fallback), sealed with a fresh 32-byte key via `yap_core::blob`, synced to own devices via highest-version-wins `AppSettings.avatar`, shared with joined peers via silent MLS control `ctl: 'avatar'`, cached with bounded LRU memory (64 entries / 4 MiB) + sealed local vault, and rendered reactively everywhere via `YapAvatarsScope` + `YapAvatar` (including local/remote call tiles without `"You"`/`"Participant"` collisions).
  - Added tappable camera-badge edit control on `SettingsProfileCard`, `"Profile picture"` row in `AccountSection`, and accessible `AvatarPickerSheet` (Choose photo, Take photo on mobile, Remove photo, light/dark/200% text scale).

### Verification (2026-12-27)

- Rust & Server: `cargo fmt --all -- --check`, `cargo clippy --workspace --all-targets -- -D warnings`, `cargo test --workspace`, `scripts/check.sh server wasm` (including 4/4 `avatars_flow`, 4/4 `web_cache`, 18/18 `store_launch`, and 34/34 WASM Node tests).
- Flutter: `flutter analyze` (0 issues), full `flutter test -j 2` over real Rust FFI (1,032+ passed, 0 failed; includes new `avatar_state_test.dart` and `avatar_ui_clipping_test.dart`).
- Web build & E2E: `scripts/check.sh web` (9 fonts fingerprinted in `FontManifest.json`, 39 precompressed assets), `e2e/run.sh` (26/26 Chromium E2E tests including `avatars.spec.ts` + all 5 Native Dart E2E suites), `scripts/check.sh webkit` (iPhone 14 WebKit Docker), plus high-res visual inspection of phone Settings, Avatar Picker, Chat List, and Chat Screen screenshots.
