# V3 hand-off

> **Historical record.** V3 was completed and deployed on 2026-12-23. The final status, verification and deployment record are in [V3_PLAN.md](V3_PLAN.md) section 11. The remaining-work list below describes the state on 2026-12-17 and is kept for history.

Written for an engineering agent that takes over the V3 build with no earlier context. Everything you need
to continue is in this file and the files it points to. Read sections 1 to 5 completely before you touch
anything, then work through section 9 in order.

State described here: 2026-12-17, `preproduction` at `7ec9aaf`, `main` at `b045e20`. Nothing from V3 except one
bug fix is deployed. Nothing was pushed to GitHub.

## Contents

1. The project
2. What the owner asked for, in their words
3. The ten requests and where each one stands
4. Design decisions (the redesign)
5. Decisions already made for the owner
6. Code map
7. Contracts you must keep
8. Current state of the repository
9. Remaining work, in order
10. How to work here
11. Pitfalls found so far
12. Deploying
13. Hard rules
14. Open decisions and things nobody could test
15. Definition of done

---

## 1. The project

**Yappitron** is a self-hosted, end-to-end encrypted messenger meant to replace IMO HD for a small group of
people. Its defining feature is **live typing**: you see the other person's words appear as they type
(modes per chat: preview, indicator only, off). It runs at `https://yap.leafyserver.tech`, in production,
with real users, on the owner's home server (Docker, a Xeon box) behind a VPS tunnel.

| Part | What it is |
|:--|:--|
| `crates/yap-proto` | Wire types shared by server and clients |
| `crates/yap-core` | Client crypto: OpenMLS group encryption, OPAQUE password login, typing frames |
| `crates/yap-ffi`, `crates/yap-wasm` | The core for native Flutter (FFI) and for the browser (WASM) |
| `crates/yap-server` | The gateway: axum, sqlx and Postgres, serves the web app, WebSocket relay, push, calls signalling |
| `app/` | The Flutter app: web (WASM core, CanvasKit, with a semantics DOM) and native (FFI) |
| `e2e/` | Playwright browser tests against a real gateway and a throwaway Postgres |
| `deploy/` | Compose files and notes for the home server and the VPS |

What the server must never learn: message text, attachment contents, group names, who typed what. It sees
blob sizes, who is in a conversation, and (for push) which device muted which chat. Every change that adds
something a server or a push service can see must be written into [THREAT_MODEL.md](THREAT_MODEL.md).

Earlier work (V2: groups, receipts, rich media, calls, settings, CI, redesign v1) is done and live. Its record is
[V2_PLAN.md](V2_PLAN.md), including the production deploy routine. This document is about **V3**.

## 2. What the owner asked for, in their words

The owner's first message of the V3 round, unedited:

> 1. The image embeds are not working when you send an image, "could not load this photo" on iPhone.
> 2. Videos say tap to download but do not download on iPhone.
> 3. The ui looks sad and old. Make it look like an actually new modern app while adhering to your design skills.
> 4. Add voice messages where you hold down a voice icon on the message bar to record and send a voice message
> 5. Make it possible to delete chats in the main chat menu.
> 6. Make it so you get options when you hold down on a message or chat. So it's easy to copy and paste, delete a message, delete a chat, mute a chat, block someone, etc.
> 7. Make sure there's an actual block button, I don't think it's possible to block people yet? That should be implemented.
> 8. Move the new chat and group chat button to be in the actually chats area instead of being a floating button it looks ugly right now. Have it be like how apps actually have it.
> 9. Make new chat creation more like iMessage instead of just being a weird input field, your group implementation already has some of it but it's definitely not perfect.
> 10. Polish the app, it shouldn't look like a preproduction MVP, it works, so it needs to look good to match.
>
> Give me a requirements summary and a plan. Be creative.

After reading the plan ([V3_PLAN.md](V3_PLAN.md)) the owner replied, then went to sleep:

> Implement it all. I will be sleeping while you do. You are permitted to pick another color palette.
> Blue-green-black is good in my head, but I don't know. Just make sure it looks tasteful and not clunky
> and old. Make push notifications to browser for desktop, mobile devices don't need any while it's in web
> only mode, the native app from their AppStore's should have push notifications and you should build push
> notifications for those. Add your suggestions as well. Use a swarm of haiku agents like before. I'm
> going to bed while you do this unattended.

Later, the owner asked to stop gracefully, commit everything to its branch and report. That is why the work
is split across branches now (section 8).

Standing instructions from earlier in the project, still in force:

- Git flow: `feature/<name>` into `preproduction` into `main`, then deploy. One branch per feature.
- Commits are authored as the repository owner. **No Claude, AI or `Co-Authored-By` trailers, ever.**
- The owner will review everything afterwards and run their own code review. They want a finished
  replacement app, not a demo.
- No pause points were requested. Work unattended, decide sensibly, record decisions.
- App copy is plain and human: short sentences, no "seamless", "robust" or "leverage", no em dashes, no
  showy triads. The owner uses a `humanizer` skill for this; if you do not have it, follow its spirit.
- Do not push to GitHub unless the owner asks.

## 3. The ten requests and where each one stands

| # | Request | Status |
|:--|:--|:--|
| 1 | Photos load on iPhone | **Done and live in production** (web files only). HEIC and big photos are redrawn in the browser before sending (also removes the location data that HEIC used to leak), clear error states, Diagnostics screen. Branch `fix/iphone-media`, deployed from `release/m0-iphone-media`. Not verified on a real iPhone. |
| 2 | Videos download on iPhone | Same fix, same status: progress, refusal over 150 MB or unplayable type with a Save button, a reason on every failure. Not verified on a real iPhone. |
| 3 | Modern look | **About 60% done.** Design system, tokens, font, palettes, boot screen, shared widgets, sign-in, settings, call screens and the Chats home are on `preproduction`. The chat screen (`feature/shell-chat`) and media cards (`feature/shell-media`) are finished on branches but not merged. |
| 4 | Voice messages | **Logic done, no screens.** Recorder, player, protocol and state are on `preproduction`. The hold-to-record button, recorder strip and voice bubble player are not built. |
| 5 | Delete chats | State done (`deleteChat` with undo). The menu entries exist in the chat-list menu on `feature/action-menu` (unmerged). The chat header "..." menu is not built. |
| 6 | Long-press options on messages and chats | The menu component and the chat-row menu are on `feature/action-menu` (unmerged). **The message menu is not built.** |
| 7 | A real Block button | State done. Entry points (chat row menu, request, group member, "Block and delete") are on `feature/action-menu` (unmerged). Chat header entry not built. |
| 8 | New chat and group buttons out of the floating spot | **Done**, on `preproduction` (compose button in the Chats header). |
| 9 | iMessage-style new chat | Built on `feature/new-message` (unmerged, browser tests not yet passing). |
| 10 | Polish | Not started as a pass. The design foundations carry a lot of it. |

Added by the owner's "add your suggestions": reactions, replies, undo send, pinned chats, search in a chat, shared
media gallery, edit a sent message, invite links with QR codes. The state for reactions, replies, edit,
undo and pins exists. Their screens, search, the gallery and invite links mostly do not. Push notifications
are in section 8.

## 4. Design decisions (the redesign)

The redesign started and is partly landed. The full specification is [DESIGN_SYSTEM.md](DESIGN_SYSTEM.md)
(rewritten for V3 on `preproduction`, with measured contrast numbers). Read it. This section gives the
reasoning so you can make consistent choices for the screens that are still missing.

**Why it looked old.** The V2 brief asked for flat surfaces, the system font, no springs, no looping animation.
That was deliberate for V2. V3 reverses part of it.

**The idea: glow means live.** Yappitron exists to show words as they are typed, so the look comes from that.
Anything live glows (a typing preview, the speaking ring in a call, the recording waveform, a send button
that has something to send, a new unread dot). Everything at rest is calm. That gives motion a job.

| V2 | V3 |
|:--|:--|
| Flat, shadows only on sheets | Layered: frosted top bar (`GlassBar`) and composer over scrolling content, soft elevation on cards and menus |
| System font | One bundled variable font, **Figtree** (Latin, about 113 KB, OFL licence), served from our own server. The existing mirrored fallback fonts still cover other scripts |
| One flat accent | An accent gradient used only for live things and your own bubbles |
| No springs | Springs for press, lift, sheets and new bubbles. **Reduce motion turns all of it off** |
| No looping animation | Allowed for live things only (caret, dots, waveform, ring) |
| Plain bubbles | Grouped bubbles, a tail on the last one, 22 dp continuous corners, tight gaps in a group |

**Signature element: the ghost bubble** (`ui/theme/ghost_bubble.dart`). In preview mode the other person's
words appear in a translucent bubble with a glowing caret, letters easing in. On send the ghost solidifies into
the real bubble. Indicator mode is three glowing dots. Off shows nothing.

**Palettes** (`ui/theme/palettes.dart`, picker in Settings, Appearance). The owner said blue-green-black was
the picture in their head but they were open. Default is **Tidepool** (ink blue-black with teal and cyan
accent, richer than V2's teal). Also: Dusk (indigo to violet), Citrus (coral to amber), Rose, Forest,
Graphite. Each is contrast-checked for white text at both ends of the bubble gradient. Dark mode is
first-class: blue-black, never pure black, lighter surfaces for higher layers.

**Shared components you must reuse** (all in `app/lib/src/ui/theme/`; `ui/widgets/action_menu.dart` joins them when `feature/action-menu` merges): `GlassBar`,
`LiveGlow`, `GhostBubble`, `BubbleCluster`, `YapAvatar` (gradient monogram), `YapSheet`, `YapSkeleton`,
`YapEmptyState`, `GlowSendButton`, `Haptics` (a no-op on iPhone web, which has no haptics API), the spacing,
radius and motion tokens (`YapSpace`, `YapMotion`), and the colour roles (`context.yap`). Do not make new
colours or hard-code sizes. Do not put decorative gradients on large surfaces. No neon, no purple default.

**Rules every screen must meet:** works at 390 px and 1280 px width, in light and dark, with the largest
text scale, with reduce-motion on, with a keyboard, and with a screen reader. Empty, loading and error
states are designed, not blank. Strings live in `app/lib/src/ui/strings/<area>.dart`, never inline.

**The chat screen design** (built on `feature/shell-chat`): day chips, grouped bubbles, an "N new messages"
divider, a scroll-to-latest button, a pill composer that morphs mic into send, a "+" popover for photo,
camera and file, reply quotes, reactions as chips under bubbles, edited marker, the ghost bubble, undo
pill for five seconds after sending.

**Chats header** (done): a large "Chats" title, a search field, filter chips (All, Unread, Groups, Requests),
the compose button at the top right (the sidebar top on wide screens), no floating buttons, swipe actions
on rows.

**Known visual nits** on `preproduction` that nobody fixed: the "Accept" button on a request row is heavy,
the filter chip row is clipped at phone width, and the header is tall (avatar above the large title).

**Menus** (`ui/widgets/action_menu.dart` on `feature/action-menu`): one component for every long-press and
right-click menu. On a phone, a long-press lifts the target and blurs the rest with a haptic tick. On
desktop it opens at the cursor, plus a "..." button on hover. Keyboard: the Menu key or Shift+F10. Screen
readers get the same actions as custom semantic actions.

**Voice design** ([V3_PLAN.md](V3_PLAN.md) section 4.2, the part you still have to build): the composer shows a
mic when the field is empty and a send arrow when it has text. Hold 250 ms to start. While held, the composer
becomes a recorder strip with a live waveform and a timer. Slide left to cancel, slide up to lock for
hands-free (Stop, Pause, Delete, Send, with a listen-back). Release to send. Under 1 s is discarded, 5 min is
the cap. The mic is also a toggle (Enter or Space starts, again stops) because hold gestures exclude some
people. A screen reader announces state and elapsed time. The player has play and pause, scrubbing on the
waveform, a 1x, 1.5x and 2x chip, an unplayed dot, and the next unplayed voice message plays on its own.

## 5. Decisions already made for the owner

The owner was asleep, so these were decided on their behalf. They are also in V3_PLAN section 9. Change them
only for a good reason, and say so.

| Question | Decision |
|:--|:--|
| Checkpoint for design review | None. Build it, owner reviews on their phone afterwards |
| Delete for everyone | Yes, with an honest caveat in the dialog (it cannot be forced on a modified client or against a screenshot) |
| Photo quality | Standard (long edge 2560 px, JPEG 85) by default, "Original" as an option |
| Voice codec | **MediaRecorder on web** (AAC in MP4 first, then WebM or Ogg Opus) and the `record` package on native. No hand-built WASM Opus codec: nobody can test it on a real iPhone overnight. The player checks what the device can decode and offers Save when it cannot |
| Palette | Tidepool default, five more |
| Notifications | Web Push for **desktop browsers only**, nothing on phone browsers while the app runs as a web page. Native apps get FCM (iOS through APNs behind Firebase). Push payloads never contain text or group names. Default banner "New message", an opt-in adds the sender's username |
| Preview site | None. Finished milestones go straight to production after a backup |
| Plain "Block" in a chat row | Keeps the chat in the list. "Block and delete" hides it. Reason: the chat menu must offer Unblock, and a hidden chat could not. **The owner has not confirmed this** |

## 6. Code map

```
app/lib/src/
  api/            ApiClient (HTTP and WebSocket)
  audio/          voice recorder and player interfaces, web and native implementations, peaks, limits
  core/           the Rust core behind a Backend interface (FFI or WASM)
  push/           push registrar (web, io, stub) and FCM wrapper        [on feature/push-client]
  state/          AppState, split into part files:
                    app_state.dart                  the class, the `part` lines, debug helpers
                    app_state_session / _sync / _archive / _conversations / _messaging / _groups / _typing
                    app_state_receipts / _settings / _control / _calls / _linking / _expiry
                    app_state_message_actions.dart  retract, undo, react, edit, reply (sendMessage replyToSeq)
                    app_state_chat_actions.dart     pin, mute, mark unread, delete chat (with undo), leave
                    app_state_blocking.dart         block / unblock, hidden messages from blocked senders
                    app_state_lookup.dart           lookupUser (exact-name check for the New message sheet)
                    app_state_voice.dart            sendVoice, loadVoice, isPlayed, markPlayed
                    app_state_push.dart             [feature/push-client]
                    app_state_message_hide.dart     deleteMessageForMe [feature/action-menu]
                    models.dart, settings.dart (AppSettings, ChatSettings, ChatPref)
  ui/
    theme/        tokens, palettes, GlassBar, LiveGlow, GhostBubble, haptics ...
    home/         Chats list, rows, compose, swipe rows
    chat/         chat screen pieces [feature/shell-chat]; today only timer_chip.dart on preproduction
    chat_screen.dart   the OLD chat screen on preproduction (shell-chat rewrites it)
    media/        image tile and viewer, video card, file card, link cards, document card
    receipts/     ticks and "seen by"
    groups/       group info, member tiles
    settings/     settings screens, appearance, accent picker, diagnostics
    call/         call screens
    new_message/  the New message sheet [feature/new-message]
    widgets/      action_menu.dart [feature/action-menu]
    strings/      all user-facing copy, one file per area
app/web/          index.html (boot screen), sw.js [feature/push-client], fonts
app/test/         widget and unit tests, plus native end-to-end tests with the real core (e2e_*_native_test.dart)
e2e/tests/        Playwright specs: chat, groups, receipts, media, iphone-media, screens, settings-screens, calls, ...
docs/             API, CALLS, CORE_API, DESIGN_SYSTEM, MEDIA, PUSH, THREAT_MODEL, V2_PLAN, V3_PLAN, this file
```

## 7. Contracts you must keep

The binding contracts are [V3_PLAN.md](V3_PLAN.md) **section 10**. Read it. Summary of what matters most:

- **Control messages** (`retract {t}`, `react {t,e,on}`, `edit {t,b}`) travel inside the encrypted payload as
  ordinary messages with `body:""` plus `ctl`. `t` is the target's **server sequence number** in the same
  conversation. Author-only, edit window 900 s, highest sequence wins, handlers are idempotent and order
  independent. An unknown `ctl` is ignored by old clients and not counted as unread, so adding kinds is
  safe.
- **Replies** are normal messages carrying `rp: {s: seq}`. No copy of the quoted text.
- **Voice** is a normal message with one attachment that carries `kd:"voice"`, `du` (ms), `pk` (64 peaks, 0 to
  255). Max 5 min and 8 MB, min 1 s.
- **Synced chat state:** `AppSettings.chatPrefs` maps conversation id to `ChatPref` (pin, mute until,
  delete high-water mark, marked unread). It travels in the sealed settings blob.
- **Delete chat** sets `del`, erases local history, the stored archive (`DELETE /api/v1/archive/{id}`) and cached
  blobs, keeps membership. A newer message revives the chat with only newer messages.
- **Server:** `notify: true|false` on post-message (only ordinary messages push); `GET /api/v1/users/{username}`
  exact match, `404` for missing, blocked, "nobody can start chats", and yourself; push routes under
  `/api/v1/push/*`; migration `0006_push.sql` (`0007` is reserved). VAPID keys are generated on first start and
  sealed in the database under `YAP_SERVER_SECRET`.
- **Service worker `app/web/sw.js` handles `push` and `notificationclick` only. It must never get a `fetch`
  handler.** A fetch handler brings back the stale-app bug fixed on 2026-12-17. The gateway sends
  `Cache-Control: no-cache` for the app files; do not change that.
- **Accessible names are test contracts.** The browser tests find controls through Flutter's accessibility
  tree by role and name. Renaming a button, field label or tooltip breaks specs; update the specs in the same
  commit and say so.
- **Never weaken or delete an existing test to get green.** Update one only when your feature truly changes
  its expectation, and say why.

## 8. Current state of the repository

### 8.1 Git

- Main checkout: `~/VScodeProjects/Yappitron`, branch `preproduction` (`7ec9aaf`, 58 commits ahead of `main`).
- Remote `origin` is the owner's public GitHub repository. `origin/preproduction` is old. Nothing from this
  round was pushed.
- Parallel checkouts are git worktrees under `~/yap-wt/<name>`, one per branch. All are clean: every change is committed.
- Tag `deploy-m0-iphone-media` marks what is live in production. That fix is **not** in `main`; it was shipped from
  `release/m0-iphone-media` (a branch cut from `main` with the fix cherry-picked onto it) as a web-files-only deploy. `fix/iphone-media` itself is
  merged into `preproduction`, so when `preproduction` is merged to `main` it arrives in the normal way.

### 8.2 What is on `preproduction` (merged)

| Branch | Contents |
|:--|:--|
| `fix/iphone-media` | Photo redraw before send, HEIC and big photo handling, clear photo and video errors, Diagnostics screen, `webkit` check stage |
| `feature/design-v2` | Design system doc, tokens, Figtree, six palettes, boot screen, shared widgets |
| `feature/push-server` | Push tables, VAPID, Web Push (RFC 8291) and FCM senders, routes, migration `0006` |
| `feature/user-lookup` | `GET /api/v1/users/{username}` |
| `feature/messages-core` | Retract, react, edit, reply, undo send (state only) |
| `feature/chats-core` | Pin, mute with durations, mark unread, delete chat with undo, block state (state only) |
| `feature/voice-core` | Recorder and player layers, voice attachment, peaks, `sendVoice`, played marks (no screens) |
| `feature/shell-settings` | Settings, appearance, sign-in and sign-up, devices |
| `feature/shell-calls` | Call screens |
| `feature/shell-home` | Chats header, compose button, filters, rows, swipe actions |

After the last merge I ran `flutter analyze` (clean) and the voice, peaks, home and settings tests (pass). **The
full `scripts/check.sh` has not been re-run on `preproduction` since the last three merges.** Do that first
(section 9, step 0).

### 8.3 Branches with finished-but-unmerged work

Every one of these is committed and its worktree is clean. Each is behind `preproduction` (9 or 15 commits) and needs
`git merge preproduction` into the branch first. Likely conflicts: the `part` lines and debug helpers in
`app_state.dart`, `ui_home_test.dart`, `e2e/tests/helpers.ts`, `pubspec.lock`, strings files.

| Branch (tip) | Worktree, slot | What it contains | Verification so far | Known problems |
|:--|:--|:--|:--|:--|
| `feature/new-message` (`daaa81d`) | `~/yap-wt/new-message`, 41 | The "New message" sheet: To: field with chips, "Recent" and "From your groups", exact-name lookup, one person is a direct chat, two or more is a group (cap 10 including you), group name field, composer at the bottom, **the chat is created when the first message is sent** (closing the sheet creates nothing). Removes the old group screen and the popup menu. Edits the e2e helpers and specs to the new flow (`openNewChat`, `addPerson`) and adds `new-message.spec.ts` | `lint rust app` pass, 28 widget tests pass | A browser run failed 4 specs because the To: field had no accessible name (it always holds a hidden zero-width character, so the decoration label never shows or reaches the accessibility tree). Fixed in `daaa81d` with an explicit `Semantics` label and a drawn prompt, **not re-run in a browser**. `new-message.spec.ts` never ran. Screenshots not reviewed or copied |
| `feature/action-menu` (`c135083`) | `~/yap-wt/action-menu`, 42 | `YapActionMenu` component (`showYapActionMenu`, `YapMenuTarget`, `YapReactionBar`, entries, placement), chat-row menu, request menu, group member actions, three-way Block sheet with Undo toast, Delete chat with Undo toast, `deleteMessageForMe(conversationId, seq)` (local tombstone, calls `deleteArchive` first), strings in `ui/strings/menu.dart` | `lint rust app` pass, 546 app tests (agent-reported, I did not re-run them) | `menus.spec.ts` fails, see section 11 items 1 to 3 |
| `feature/shell-chat` (`ed0794e`) | `~/yap-wt/shell-chat`, 22 | New chat screen split into `ui/chat/*` (header, timeline, message list, bubbles with grouping, quotes and reaction chips, composer with reply and edit modes, banners, typing ghost, undo pill). Provides the `ChatActions` seam (`startReply`, `startEdit`, `scrollToSeq`, `react`) and `ChatActionsScope`. The composer has a `micSlotBuilder` hook for the voice button. Leaves `TODO(menu)` in `chat_header.dart` for the "..." menu | `lint` and `app` pass (agent-reported, I did not re-run them), a 731-line widget test file | Its final `web e2e` run never started (queued, then stopped). `screens.spec.ts` on the branch has chat scene screenshots in light and dark, but no run has produced or reviewed them, and no chat screenshots are in `docs/img/design-v3/` |
| `feature/push-client` (`0b585fb`) | `~/yap-wt/push-client`, 25 | Desktop Web Push client (`sw.js`, registrar, settings section "Notifications", hidden on phone browsers), native FCM client behind a conditional import and `--dart-define` config, `app_state_push.dart`, `push.spec.ts`, `docs/PUSH.md` | Unit and widget tests reported passing by the agent, not re-run by me | `push.spec.ts` was still failing on the last run (a subscription assertion, then a status assertion). The last two fixes are committed and **not re-run**. A later full run on this branch also failed in older specs (chat, groups, media, iphone-media, receipts), likely because the branch was cut before the Chats home merged. Not diagnosed |
| `feature/shell-media` (`c321670`) | `~/yap-wt/shell-media`, 26 | Restyled media: image tiles, viewer, video card, file kinds, link hero cards, document card, "seen by" sheet, picker chips, skeletons; two screenshots in `docs/img/design-v3/` | Widget tests reported passing by the agent, not re-run by me | `media.spec.ts` failed on its last run; later spec fixes are committed and not re-run. The image viewer supports a `gallery` argument, but nothing passes it yet (the chat screen is not this branch's file) |

### 8.4 Not started

1. **Message long-press menu in the chat** (section 9, step 6).
2. **Voice UI**: the hold-to-record button, recorder strip, voice bubble and player.
3. **Chat header "..." menu.**
4. **Pinned chats UI details, search in a chat, shared media gallery, invite links with QR codes (`/@name`)**
   (pin state and list ordering exist).
5. **Polish pass** (motion, haptics, 200% text, empty states, copy), optional send and receive sounds
   (the setting exists in Appearance, nothing plays), the "recording a voice message" typing indicator (optional
   stretch, needs a new state in the signed typing frames in `yap-core`).
6. Final integration check and the **deploy**.

## 9. Remaining work, in order

Do these in order. Each step ends with its checks green before the next begins. Use one worktree per branch
(section 10). Update the status table at the end of [V3_PLAN.md](V3_PLAN.md) (section 11) on every merge.

**Step 0. Verify the baseline.** In the main checkout on `preproduction`: `scripts/check.sh lint rust app`,
then (under the heavy lock, see section 10) `scripts/check.sh web e2e`. Expect the earlier-merged specs to pass. The
shell-home run before the last fixes had one failing test (the chat-list spec used `getByText` on a row whose
text is merged into the button name; fixed afterwards in `9b7b4d9`). Fix anything that fails and is not explained.

**Step 1. Merge `feature/new-message`.** Merge `preproduction` into it. In a browser run, check
`chat.spec.ts`, `groups.spec.ts`, `media.spec.ts`, `receipts.spec.ts`, `iphone-media.spec.ts`, `screens.spec.ts`,
`calls.spec.ts` (via the `calls` stage) and the new `new-message.spec.ts`. Run once with `E2E_SCREENSHOTS=1`, look at
`e2e/screenshots/new-message-*.png` (light and dark, empty, one person, error, group), fix what looks wrong, copy three to
`docs/img/design-v3/`. Confirm the To: field has the accessible name "Their username".
Acceptance: opening and closing the sheet creates no chat on the server, one name sends a direct chat request,
two or more creates a group when the first message is sent.

**Step 2. Merge `feature/action-menu`.** Merge `preproduction` (now with new-message) into it. Fix `menus.spec.ts`:
start chats with `addPerson` and a first message instead of "Start chat", hold the mouse **at least 1000 ms** for a long
press, set the test timeout to 240 s or less. Decide the Block question in section 5 (keep the recorded decision
unless you have a reason). Run the spec and the screenshots (`menu-phone-light.png`, dark and desktop come out of
the spec). Acceptance: long-press and right-click open the same menu on a chat row; Pin moves the chat up; Mute with a
duration shows the muted glyph; Delete chat with Undo works; Block and delete hides the chat and the person
appears under Settings, Privacy.

**Step 3. Merge `feature/shell-chat`.** This rewrites `chat_screen.dart`, so it conflicts with anything that
touched it. After merging, re-run the whole browser suite: `chat`, `receipts`, `groups`, `media`, `iphone-media` and the
screenshot spec. Review the chat screenshots at phone and desktop width, light and dark. Fix what is off.

**Step 4. Merge `feature/push-client`.** Fix `push.spec.ts` (read its last log lines, the remaining failure was the
assertion on the switch's accessible name; the browser name carries the status text). Confirm: `sw.js` still has no
`fetch` handler, the Notifications setting is hidden on phone-sized or touch browsers, the app does not import
`firebase_messaging` on web, in `flutter analyze` or in Linux tests, and nothing is logged with endpoints or tokens.
Native push cannot be verified without the owner's Firebase and Apple setup ([PUSH.md](PUSH.md)); report it as unverified.

**Step 5. Merge `feature/shell-media`.** Merge, run `media.spec.ts` and the screenshot spec, review the media
screenshots. Wire the image viewer's `gallery` argument in the chat screen when you build the gallery (step 6d).

**Step 6. Build what is missing** (new branches from the updated `preproduction`, one per item, merge each when green):

- **6a. Message menu** (`feature/message-menu`). Wrap each bubble in `YapMenuTarget` (long-press on touch,
  right-click on desktop, the "..." button on hover, Menu key or Shift+F10). Entries by target: a `YapReactionBar`
  header (quick emoji, calls `ChatActions.react`); Reply (`startReply`); Copy text; Copy link (on link cards);
  Copy or Save image; Select text (web); Edit (mine, text only, within 15 minutes, `canEdit`, then `startEdit`);
  Delete for me (`app.deleteMessageForMe`); Delete for everyone (mine, `canRetract`, with a confirm dialog that says
  honestly it cannot be forced on a modified client or against a screenshot, then `retractMessage`); Seen by
  (groups, the existing sheet). The five-second undo pill in the composer already exists. Screen readers get the same actions
  as custom semantic actions (the component does this). Acceptance: each action works in a widget test with the
  real core where possible and in a browser spec (use a long press of 1000 ms or more, see section 11).
- **6b. Voice UI** (`feature/voice-ui`). Fill the composer's `micSlotBuilder`. Hold 250 ms to start, slide left to
  cancel, slide up to lock (Stop, Pause, Delete, Send, listen back), release to send, tap or Enter or Space toggles.
  Use `createVoiceRecorder()` from `audio/voice_recorder_factory.dart` (`start`, `stop` returns a `VoiceClip`,
  `cancel`, `levels` for the live waveform, `elapsed`, `pause`, `resume`), then `app.sendVoice(conversation, clip)`.
  The voice bubble uses `createVoicePlayer()` (`load(bytes, mime, knownDuration:)`, `play`, `pause`, `seek`,
  `setRate`, `states`, `position`), the stored peaks (`pk`) for the waveform, the 1x, 1.5x, 2x chip, an unplayed dot
  (`isPlayed`, `markPlayed`), and plays the next unplayed voice message (`nextUnplayedVoice`). Download with
  `app.loadVoice(attachment)`. Voice should download automatically by default (it is small): the device rules in
  `state/settings_device.dart` and Settings, Chats and media only cover images, videos and files today, so add a
  voice rule there (default on). A recording the device cannot decode shows a reason and a Save button. Errors
  (`VoiceError`: permission denied, no microphone, failed) get plain messages from `ui/strings/voice.dart`. The web
  recorder already holds a Wake Lock while recording. Real microphones cannot be tested here; test with the fakes in
  `app/test/voice_fakes.dart` and a browser spec with a fake media stream.
- **6c. Chat header menu** (in the same branch as 6a or its own). Replace the `TODO(menu)` in `chat_header.dart`
  with the menu: Mute (1 hour, 8 hours, 1 day, 1 week, always) or Unmute, Search in chat, Shared media, Mark unread, Chat
  settings, Delete chat, Block or Unblock (direct chats), Leave group (groups), Group info (groups). The helpers
  `confirmAndDeleteChat`, `showMuteSheet`, `confirmAndBlock`, `unblockFromChat`, `showDeleteToast` in
  `ui/home/chat_actions_ui.dart` already do the dialogs.
- **6d. Extras UI** (one branch each is fine). **Search in a chat** (local only, history is on the device; highlights
  and jumps with `scrollToSeq`). **Shared media gallery** per chat (a grid of photos, videos, files and voice
  messages from the local history; pass the list as `gallery` to the image viewer so the viewer pages through it).
  **Invite links and QR codes:** the profile link is `https://<domain>/@name`. The gateway already serves the
  app's `index.html` for unknown paths (`ServeDir` fallback in `crates/yap-server/src/lib.rs`), so no server
  change is needed. The app reads the path at start (and after sign-in), opens the New message sheet with that
  name prefilled and checked, and Settings gets "My link" with copy, share and a QR code (draw the QR locally,
  no network). A pinned-chats section header in the list if the design calls for it.
- **6e. Polish and accessibility.** One pass over every screen: spring and settle motion with reduce-motion honoured,
  haptics where the platform allows, 200% text scale, empty and error states, tab order and semantics labels,
  copy (plain, short), loading skeletons. Fix the known nits in section 4. Optional: send and receive sounds
  behind the existing Appearance switch (default off).
- **6f. Docs.** Keep [DESIGN_SYSTEM.md](DESIGN_SYSTEM.md), [THREAT_MODEL.md](THREAT_MODEL.md), [PUSH.md](PUSH.md) and
  [V3_PLAN.md](V3_PLAN.md) true. Screenshots go to `docs/img/design-v3/`.

**Step 7. Full integration check** on `preproduction`: `scripts/check.sh lint rust server wasm app web e2e`, then
`scripts/check.sh webkit` and `scripts/check.sh calls`. Then the screenshot matrix at 390x844, 360x800 and 1280x800,
light and dark, text at 100% and 200%, reduced motion on and off. Look at the images yourself. Fix failures you
caused; report any you did not.

**Step 8. Deploy** (section 12). Only after step 7 is green. Merge `preproduction` into `main`, then deploy with
backups and a rehearsed migration. Then smoke-test production read-only.

## 10. How to work here

### Environment

- Linux, 22 cores, **14 GB RAM shared by everything**, btrfs. Docker is available.
- `export PATH="$HOME/dev/flutter/bin:$HOME/.cargo/bin:$PATH"`, `export CARGO_BUILD_JOBS=3`, and prefix long builds with
  `nice -n 10`.
- iOS, macOS, Windows and Android builds cannot be done here. The native code is written for them but is verified on
  Linux and web only. A real iPhone, real microphones and native push cannot be tested. Say "unverified" in
  your report for each.

### Worktrees and slots

```
cd ~/VScodeProjects/Yappitron
git worktree add ~/yap-wt/<name> -b feature/<name> preproduction
cp -r --reflink=always target ~/yap-wt/<name>/target        # warm Rust build cache (btrfs, cheap)
export YAP_SLOT=<number not in use>                       # own Postgres container and ports
```

Slots in use so far: 11 iphone-media, 12 design, 13 push-server, 14 user-lookup, 15 messages, 16 chats,
17 voice, 21 home, 22 chat, 23 settings, 24 calls, 25 push-client, 26 media, 31 release-m0, 41 new-message, 42 action-menu. Pick new ones
(51 and up). A slot gives `yap-test-pg-<slot>`, `yap-e2e-pg-<slot>`, `yap-livekit-e2e-<slot>` and a port offset.
Remove only containers with those names for your own slot. **Never `docker prune`. Never touch `mysql-doctors`.**

### Checks

`scripts/check.sh [stage ...]`, stages `lint rust server wasm app web e2e calls webkit`. With no argument it runs
`lint rust server wasm app web e2e`.

| Stage | What | Weight |
|:--|:--|:--|
| `lint` | `cargo fmt --check`, `clippy -D warnings`, `flutter analyze` | light |
| `rust` | `cargo test --workspace` | light |
| `app` | all Dart tests with the real core over FFI (`YAP_NATIVE_LIB` points at `libyap_ffi.so`) | light |
| `server` | gateway integration tests against a throwaway Postgres | heavy |
| `wasm` | the core's tests inside WASM | heavy |
| `web` | builds the Flutter web app (about 45 s of compile plus the WASM core and fonts) | heavy |
| `e2e` | Playwright against a real gateway, Postgres and the built web app (10 to 25 minutes) | heavy |
| `webkit` | the iPhone media spec in WebKit (Docker) | heavy |
| `calls` | call specs against a real LiveKit SFU (needs Xvfb) | heavy |

A single dart test file needs the native library: `YAP_NATIVE_LIB=<worktree>/target/debug/libyap_ffi.so flutter test
test/<file>.dart` (build it with `cargo build -p yap-ffi`). Without it, any test that opens the real core fails in
`setUpAll` with "Failed to load dynamic library".

**Heavy stages must not run at the same time** (RAM). Wrap them in a shared lock:
`flock /tmp/yappitron-heavy.lock nice -n 10 scripts/check.sh web e2e`. One run of `web e2e` takes 15 to 25
minutes, and when several are queued the wait is long. Develop with widget tests and the `app` stage, and use
the heavy stages twice per branch at most: once to look at the screens, once at the end. To run one spec:
`E2E_ONLY=web e2e/run.sh tests/<spec>.ts` (needs the built web app and Docker). `E2E_SCREENSHOTS=1` makes the
screenshot specs write PNGs to `e2e/screenshots/`; `E2E_SCHEME=dark` for dark.

### Writing browser tests (the app is Flutter, so this is not ordinary DOM testing)

- Controls are found through the **accessibility tree** (role and accessible name). `helpers.ts` has `button(page,
  name)`, `fill(page, label, text)`, `openNewChat`, `addPerson` (after new-message merges), and `calls.helpers.ts` has
  `person(browser, label, origin)` which signs up a throwaway account (codes are read from a dev mail file).
- Test accounts are named `e2e<label><random>`. Never create one on production. If one is ever created there, delete its
  files first, then the account.
- Flutter web, with semantics on, **holds back a mouse `pointerdown` on a tappable node for about 200 ms**
  (`ClickDebouncer` in the engine). A long-press whose recogniser needs 350 ms will therefore need a hold of
  about 550 ms or more. In tests hold the mouse for **1000 ms or more**.
- A `TextField`'s `labelText` is dropped from the accessibility tree when the field's text is not empty. If a field
  holds a hidden character (the To: field does), name it with `Semantics(label: ...)` instead.
- A chat row's text is merged into one button name: find a row with `getByRole('button', {name: /name/})`, not
  `getByText`.
- Known harmless console noise in logs: `Null check operator used on a null value` and `Failed to load resource: 404`
  from the Flutter engine, and `GPU stall due to ReadPixels`. They are not failures.
- Do not set long test timeouts. A hang then wastes the heavy lock for 15 minutes. Keep 240 s or less.
- Look at the screenshots with your own eyes (the Read tool opens images). Passing assertions do not mean it looks right.

### Git

- Commit as the owner (git is already configured). Plain imperative messages ("Chat: group bubbles by sender").
  **No attribution trailers.** One branch per feature. `git merge --no-ff` into `preproduction` only when that
  branch's checks are green.
- Do not run `dart format` over existing files: the repo is not formatted with the current formatter and it rewrites
  whole files. Format only files you wrote. `cargo fmt --all` is fine and required.
- Update the V3 status table at the end of [V3_PLAN.md](V3_PLAN.md) on each merge.

### Using sub-agents (the owner asked for a "swarm of haiku agents")

The earlier work used small, cheap agents in parallel, each in its own worktree, with the rules in
[V3_AGENT_RULES.md](V3_AGENT_RULES.md) (copy of the brief used earlier; adjust the paths and the lock file).
What was learned:

- Give each agent one branch, one worktree, one slot, a precise list of files it may touch, and acceptance criteria.
- They tend to end their turn while a long build is still queued. Tell them to wait in a foreground loop
  (`until grep -q "all selected stages passed\|FAILED\|exit=" LOG; do sleep 20; done`, in chunks under 9
  minutes) and never to end the turn while a run is queued or running.
- **Do not trust an agent's report.** Re-read the diff, re-run the checks, look at the screenshots. Agents have, for
  example, deleted a build script by accident, run `dart format` over the repo, and blamed "a base bug" for what was
  a bug in their own spec.
- Put the heavy-run budget in the brief (two locked runs per branch), because the queue is the bottleneck.
- Stop them from editing each other's files; shared files get the smallest possible edit, reported.

## 11. Pitfalls found so far

1. **Long-press in Playwright** needs a hold of 1000 ms or more because of the 200 ms click debounce (section 10).
   `menus.spec.ts` holds 500 ms and gets a tap that opens the chat instead of the menu.
2. **`menus.spec.ts` uses the old chat creation flow** ("Their username" then "Start chat"). After `new-message`
   merges, it must use `addPerson` and send the first message.
3. **`menus.spec.ts` has a 900 s test timeout.** In the last run one persona's sign-up hung (a `400` on the code step) and the
   whole test sat for 15 minutes before failing. Use short timeouts, and investigate a sign-up that returns `400`
   before blaming the feature.
4. **Hidden-character fields lose their accessible name** (the To: field, fixed on `feature/new-message`).
5. **Branches cut before `shell-home` merged** (`push-client`, `shell-media`) have older UI text in specs ("Start a group", "New
   chat"). After merging `preproduction` into them, check the specs match the UI.
6. The **iphone-media** and **receipts** specs failed in one run on a branch with an older UI; they pass on branches that include the
   current Chats home. If they fail on yours, compare against `preproduction` before changing anything.
7. `Image.memory(cacheWidth)` can fail on Safari and HEIC cannot be decoded by Flutter web: photos go through the
   browser-side redraw (`photo_prepare.dart`, `photo_encoder_web.dart`). Do not bypass it.
8. Merge conflicts in `app_state.dart` have been the same each time: keep **all** `part` lines and **all** debug
   helpers (`debugApplyLogEntry`, `debugActAs`, `debugApplyArchiveRow`, `debugSetLocalKey`,
   `debugApplyRemoteSettings`, `debugDirtySettingKeys`).
9. A new switch over `AttachmentKind` must handle `voice` as well as `audio` (voice-core added the case; the chat preview
   switch broke once because of it).
10. Clippy `items_after_test_module`: put new items above `mod tests`.
11. Rust crate changes go to the owner's review as well: keep `cargo fmt` and `clippy -D warnings` clean.

## 12. Deploying

Production is a home server running Docker (a Postgres container, the gateway container, a LiveKit SFU and an frp
client), reached through a VPS frp tunnel. **The owner's private addendum has the server details and access
rules.** If you were not given it, ask the owner for it before doing anything on the server. Never write a
password or token into the repo, a script, a log or this file. Pass the SSH password through an environment
variable at the moment of use (an `SSH_ASKPASS` helper that prints `$SSHPW`).

The routine (proven in V2, see the "Production" section of [V2_PLAN.md](V2_PLAN.md)):

1. Merge `preproduction` into `main` locally. Do not push unless the owner asks.
2. On the server, take a database dump, copy the compose and env files, tag the running gateway image (for example
   `pre-v3`) and copy the web directory. Take a second dump immediately before cutover.
3. **V3 adds migration `0006_push.sql`.** Rehearse it first on a throwaway restore of the dump: all migrations apply, the
   new gateway starts, row counts match. In production the migration runs on gateway start; row counts before and
   after must be identical.
4. Build the new gateway image on the server (the Dockerfile is `crates/yap-server/Dockerfile`), recreate **only the
   gateway container**, then sync the new web files **in place** into the bind-mounted web directory (do not rename the
   directory). SELinux is enforcing: bind mounts need `:z`.
5. Verify: files served are byte-identical to the build, the app boots in a browser with no request to any other host
   and no console errors, `GET /api/v1/push/config` answers, `GET /api/v1/calls/config` still answers 401
   unauthenticated, the gateway sends `Cache-Control: no-cache` on app files, and calls still work.
6. **Desktop Web Push needs outbound HTTPS from the gateway container** to the browser vendors' push services
   (Mozilla, Google, Apple). Check the container can resolve and reach them. Native push stays off until the owner sets
   `YAP_FCM_PROJECT_ID` and `YAP_FCM_SERVICE_ACCOUNT_FILE` (both, see [PUSH.md](PUSH.md)).
7. Back up `YAP_SERVER_SECRET` as before. Losing it loses logins and the push key.
8. Production cannot be sign-up smoke tested (a real email code is required). The smoke test is read-only. Write
   down what you did and did not verify, as V2_PLAN does.
9. Rolling back: retag the previous image, restore the compose and env copies and the web copy. Migration `0006` only
   adds tables, so the old gateway runs on the new schema.

## 13. Hard rules

- Do not `git push`, force anything, or rewrite published history. Do not `git reset --hard` or delete work you did not make.
- No `Co-Authored-By` or any AI attribution in commits or pull requests.
- No secrets in files. No third-party hosts contacted from the web app (the content security policy only allows our own
  origin). No analytics. The server must not log usernames, conversation ids, push endpoints, tokens or message content.
- SSH only to deploy and only as the owner has allowed in the private addendum. Do not touch the owner's other stacks
  (the game tunnel client, the VPS frp server, the `mysql-doctors` container, media or file-sharing services).
- Never `docker system prune` or `docker volume prune`. Remove only containers named for your own slot.
- Do not weaken or delete tests. Do not lower a lint rule to get green.
- Messages and attachments stay end-to-end encrypted. Anything new that a server, a push service or a proxy can learn
  goes into [THREAT_MODEL.md](THREAT_MODEL.md).

## 14. Open decisions and things nobody could test

For the owner (put them in your final report):

- **Plain Block keeps the chat in the list** (only "Block and delete" hides it). Unconfirmed.
- **New message errors:** the sheet shows one message for a network failure ("Couldn't check that name right now...") and
  one for the person's own name ("That's your own username."). The spec said one neutral message for everything.
- **Delete chat** wording: the swipe panel says "Delete" or "Leave", the menu says "Delete chat" or "Leave group".
- **Native push** needs the owner's Firebase project, an Apple APNs key and the server env vars ([PUSH.md](PUSH.md)).
- **The frp server on the VPS logs client IPs** (log level info). Setting it to `warn` needs a restart that drops the owner's game
  tunnels, so it was left for the owner.
- The voice recording indicator in the typing frames (optional stretch) and send and receive sounds were not built.

Never tested in this environment: a real iPhone and iOS Safari (the `webkit` stage is Linux WebKit), real microphones
and speakers, the native recorder and player, Wake Lock, WebM durations in Chrome, native push, and the iOS, Android,
macOS and Windows builds. Mark these "unverified" in your reports. The owner's phone is the final check for photos,
videos, voice and the feel of the new design.

## 15. Definition of done

- Every item in section 3 is done, or the report says exactly why it is not.
- `scripts/check.sh lint rust server wasm app web e2e` green on `preproduction`, plus `webkit` and `calls`.
- Screenshots reviewed (phone and desktop, light and dark, large text, reduced motion) and the good ones copied to
  `docs/img/design-v3/`.
- Docs true: DESIGN_SYSTEM, THREAT_MODEL, PUSH, V3_PLAN status table, and a short "what shipped" note per feature.
- `main` updated, production deployed with backups, rehearsed migration and a written verification record.
- A final report to the owner: what was built, what was verified and how, what is unverified, decisions that are theirs.
