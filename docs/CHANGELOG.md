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
(32 core tests in WASM), `web e2e` (20 browser specs in Chromium plus the native e2e files),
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
- Use swarms of DeepSeek V4.1 Flash 1214 agents for the implementation, with code review and app
  review at launch.

### What shipped

(To be finalised once the V3.1 branches are merged.)

### Verification (2026-12-24)

(To be finalised.)

### Production deployment (2026-12-24)

(To be finalised.)
