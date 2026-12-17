# v2 build: plan, contracts and progress

This file is the source of truth for the v2 build (groups, typing modes, receipts, rich media,
redesign, calls, settings, CI). Update the status table as work lands.

## Git flow

```
main  <-  preproduction  <-  feature/<name>   (one branch per feature, forked from preproduction)
```

- A feature branch is merged into `preproduction` only when `scripts/check.sh` is green on it.
- `preproduction` is where the working features come together. When everything is done and
  verified there, it is merged into `main`, then deployed to production.
- Commits are authored as the repository owner (ProbAlex). **No Claude / Co-Authored-By trailers.**
- Parallel checkouts live in `~/yap-wt/<name>` (git worktrees). Each uses its own `YAP_SLOT`
  (separate Postgres containers and ports), see `scripts/check.sh`.

## Status

| Branch | What | Status |
|---|---|---|
| `preproduction` | integration branch; parallel-safe scripts, `app_state.dart` split into part files | done |
| `feature/ci` | GitHub Actions running `scripts/check.sh` stages on pull requests | merged |
| `feature/design` | design system doc, theme tokens, shared widgets | merged |
| `feature/groups` | core remove/leave/roster, signed typing frames v2, server group API | merged (server, core and app: create, invite, remove, leave, rename, typing rows, group info) |
| `feature/settings` | privacy policy, blocks, synced settings blob, account deletion, settings UI | merged (server + client); the stored toggles are wired by `feature/wiring` |
| `feature/receipts` | delivered + read receipts, ticks, "seen by" in groups | merged |
| `feature/media` | link cards, responsive images, inline video, markdown/text preview | merged |
| `feature/redesign` | every screen on the design system | merged (every screen on the design system) |
| `feature/wiring` | stored settings made real: disappearing messages, auto-download, metadata stripping, switches, PIN hash | merged |
| `feature/calls` | LiveKit SFU, E2EE calls (DM + group), camera, screen share | merged (server + client; browser calls verified against a real SFU; native platforms unverified, see docs/CALLS.md) |

## Production

Deployed on 2026-12-17 from `main` (c7dbf86). Calls were switched on later the same day (see below).

- Before the change: database dump, copies of the compose file and env file, the old gateway image
  tagged `pre-v2`, and a copy of the web directory. A second dump was taken just before the cutover.
- Migration `0005_v2.sql` was rehearsed first on a throwaway restore of the dump. All five
  migrations applied, the new gateway started, and row counts matched. In production the same
  migration ran on startup and the counts (accounts, conversations, members, messages, devices,
  blobs, archive) were identical before and after.
- Order: gateway first, then the web files. Only the gateway container was recreated.
- Checked afterwards: the served files are byte-identical to the build, the app boots in a browser
  with no request to any other host and no console errors, and `/api/v1/calls/config` answers 401
  (the route exists, calls are not configured).
- Not done in production: no sign-up smoke test, because creating an account needs a code sent to a
  real email address. Sign-up, chat, groups, receipts, media and calls were exercised only by the
  `e2e*` suites against a local gateway.
- Rolling back: retag the `pre-v2` image as `local`, restore the compose and env copies, restore the
  web copy. The migration only adds columns and tables, so the old gateway runs on the new schema.
- Stale browsers: after the v2 update one browser kept showing the old app. The files were sent with a
  modified date but no `Cache-Control`, and the old build was 33 days old, so a browser could reuse it
  for about three days without asking. The gateway now sends `Cache-Control: no-cache` with the app
  files (`crates/yap-server/tests/web_cache.rs`), deployed the same day. A browser that already holds
  an old copy needs one hard refresh (or its site data cleared) to pick it up.
- Calls: the SFU and a dedicated frp client run on the home server and calls are on. The media port is
  27020 (tcp and udp) because the VPS already allows it. Details and what was checked are in
  "Production state" in [CALLS.md](CALLS.md).

Wired on `feature/wiring`: disappearing messages (timer control message, `ex`, local expiry, `/prune`),
auto-download rules (device-local), photo metadata stripping, markdown and link-confirm switches, PIN hash
(Argon2id, `KDF_SLOW`).

## Decisions made with the owner

- Typing off is **sender-only**: if I turn preview off in a chat, others see only "typing..." from
  me; I still see their full previews. Receipt toggles work the same way (they only change what I send).
- Groups are capped at **10 members** (calls too).
- Calls: media is processed on the home server (LiveKit SFU); the VPS only proxies traffic.
  Screen sharing is in scope on every platform. iOS/macOS/Windows/Android cannot be built on the
  dev machine (Linux, no Android SDK): code is written for them, verified on web + Linux only,
  and reported as unverified.
- App copy is written in plain, human language and passed through the `humanizer` skill. All
  user-facing strings live in `app/lib/src/ui/strings.dart`.
- Design: Stitch design skills without the MCP (`extract-design-md`, `design-md`, `taste-design`,
  `enhance-prompt`) produce `docs/DESIGN_SYSTEM.md`; Flutter theme tokens implement it.
- Deploy: unattended, following the conventions in `memory`/server (backup, rehearsed migration,
  gateway first, then web, then LiveKit). Calls ship behind `YAP_CALLS` (off if they don't verify in prod).

## Contracts (server)

All additive. Old request shapes keep working (real users may still be on an old build).

### Migration `0005_v2.sql`

- `accounts`: `allow_requests TEXT NOT NULL DEFAULT 'everyone'`, `allow_groups TEXT NOT NULL DEFAULT 'everyone'`
  (`'everyone' | 'nobody'`).
- `conversations`: `kind TEXT NOT NULL DEFAULT 'dm'` (`'dm' | 'group'`), `creator_id UUID NULL REFERENCES accounts ON DELETE SET NULL`.
- `conversation_members.state`: now `joined | invited | declined | left | removed`.
- `blocks (account_id, blocked_id)`; `account_settings (account_id PK, version BIGINT, data BYTEA)`.

### Groups

- `POST /api/v1/conversations`: old body `{id, member, welcome, recipients}` = DM. New body
  `{id, members:[username...], welcome, recipients}` = group (2..9 others, total <= 10).
  `recipients` may hold up to 100 devices. The creator is `joined` (and `creator_id`), the others `invited`.
  An account with `allow_requests`/`allow_groups = 'nobody'`, or that blocked the caller, gives
  `403 "this person can't be added"` (same message for both, so it doesn't say which).
- `POST /api/v1/conversations/{id}/members` `{username, commit, welcome, recipients, base_seq}` -> `{seq}`.
  Any joined member adds one account (size <= 10). Same `base_seq` conflict rule as add-device
  (`409 "conversation changed"`). The new account is `invited`; the commit is logged (kind 0).
- `POST /api/v1/conversations/{id}/members/{username}/remove` `{commit, base_seq}` -> `{seq}`.
  Allowed for the creator (anyone), and for any joined member when the target is `left` or
  `declined`. The target becomes `removed`, loses its cursors and welcomes; the commit is logged.
  `409 "already removed"` if it is already done.
- `POST /api/v1/conversations/{id}/leave` -> `204`. State `left`, cursors deleted, and a `member`
  event goes to the rest. **A leaver's leaves stay in the MLS tree until a remaining member commits
  a Remove** (clients do this when they see the event, and on start for any member shown as `left`
  or `declined`). Races resolve through `base_seq`/409; the loser sees `already removed` and stops.
- Group message rules (`post_message`): the "declined" 403 only applies when *every* other member is
  declined/left/removed; the pre-accept message cap only applies while *no* other member has joined.
  DMs keep today's behaviour exactly.
- Typing relay: sender must be `joined`; frames go to `joined` members only (never `invited`).
- `GET /api/v1/conversations` adds `kind` and `creator` (username) to each item; members carry
  `state` including the new values.
- Key packages: the `kp:` limit becomes 120/hour; `recipients` limit 100.
- Name and avatar of a group live **inside** E2EE as a control message, never in a server column.

### Privacy, blocks, settings, account

- `GET/PUT /api/v1/account/privacy` `{allow_requests, allow_groups}`.
- `GET /api/v1/blocks`, `PUT /api/v1/blocks/{username}`, `DELETE /api/v1/blocks/{username}`.
  Blocking also declines a pending request from that account.
- `GET /api/v1/account/settings` -> `{version, data?}`; `PUT` `{version, data}` -> `{version}` or
  `409` with the current one. `data` is sealed under the history key (server sees ciphertext).
- `DELETE /api/v1/account` `{username}` (must equal the session's username): deletes the account's
  blob files from disk first, then the rows (cascade). Signs out everywhere.
- `POST /api/v1/conversations/{id}/prune` `{upto_seq}` -> `204` (disappearing messages): deletes
  log entries with `seq <= upto_seq` that every member device has already acknowledged.

### Calls (feature/calls)

- `YAP_CALLS=on`, `YAP_LIVEKIT_URL` (public wss url), `YAP_LIVEKIT_KEY`, `YAP_LIVEKIT_SECRET`.
- `GET /api/v1/calls/config` -> `{enabled}`.
- `POST /api/v1/conversations/{id}/call` -> `{url, token, room}`; room id = HMAC(server secret,
  conversation id | call nonce), identity = device id, token ttl 10 min, cap 10 participants.
  Other members' devices get ws `{"t":"call","c","from"}` (a ring); the encrypted frames use keys
  derived from the MLS exporter, rotated on every membership change.
- LiveKit logs at `warn`; nothing about participants is persisted.

## Contracts (client)

### Control messages (inside the encrypted payload)

Normal message: `{v:2, ts, body, att?, pv?}`. A **control message** is the same envelope with
`body:""` (so an old client that does `j['body'] as String` doesn't throw) plus `ctl`:

- `{"ctl":"rcpt","d":N,"r":M}`: cumulative "delivered up to seq N" and/or "read up to seq M" watermarks.
  Sent as ordinary kind-1 messages, debounced (~1.5 s), never while a chat is still a request, never
  counted as unread, never archived, never shown, never shown in the chat list preview.
- `{"ctl":"meta","name":"...","avatar":<attachment?>}`: group name/avatar; highest seq wins.
- `{"ctl":"timer","cd":{"s":seconds}}`: disappearing-message timer for the chat (highest sequence number wins). Ordinary messages sent while a timer is on carry `ex` (seconds) in the payload; receivers delete them once `ts + ex` has passed.

### Typing frames v2 (core)

Frame = version 2 | epoch | nonce | AEAD(seq | mode | leaf_index | len | text | pad) | Ed25519
signature by the sender's device signer over `version|epoch|gid|nonce|ciphertext`.
`mode`: 0 = preview (text present), 1 = indicator only (text empty). The receiver verifies the
signature against the roster's leaf for `leaf_index` and learns the verified sender identity
(`username/device-id`). Receivers keep per-sender state (draft, seq, expiry).

### Settings

`AppSettings` (global) + `ChatSettings` overrides (null = inherit). Synced to other devices through
`/account/settings` (JSON sealed under the history key), cached locally. Device-local only: app
lock PIN, screen privacy, auto-download rules.

## Verification rules

- Every branch: `scripts/check.sh` green with its own `YAP_SLOT` before merging to `preproduction`.
- Test accounts are named `e2e*`; never touch the real accounts. Never `docker prune`; never touch
  the `mysql-doctors` container.
- Final: full check on `preproduction`, visual check of screenshots (phone + desktop widths),
  then merge to `main`, deploy, smoke-test prod. Sign-up on prod needs a real email, so the
  smoke test there is read-only (see Production). If an `e2e*` account is ever created on prod,
  delete its files first, then the account.
