# V3 plan: owner feedback, round 1

Status: draft for approval, 2026-12-17. Nothing here is implemented yet. The git flow is the same as V2
(`feature/*` into `preproduction` into `main`, then deploy), see [V2_PLAN.md](V2_PLAN.md).

## 1. What the code survey found

The ten requests were checked against the code first. Several things differ from what the screen suggests.

- **Photos on iPhone.** The attach button calls `FilePicker.pickFiles()` with no type filter, so an iPhone
  can hand over its original HEIC photo. The metadata stripper knows JPEG, PNG, WebP and GIF and passes
  anything else through untouched, so **a HEIC photo goes out with its location data**. Flutter's web image
  decoder does not read HEIC. The photo tile prints "Could not load this photo" for every failure that is
  not a plain server error, which hides the real reason.
- **Videos on iPhone.** The video card's `_download()` ends in `catch (_) {}`. If the fetch or the decrypt
  throws, nothing changes on screen and the button looks dead, which is what you describe. Photos and
  videos share the same fetch and decrypt path, and both hold the whole file in memory (downloaded copy,
  then decrypted copy), which an iPhone tab may refuse for a large video.
- **Block.** The server and the app state already support it (`block`, `unblock`, `blocks`). The only door
  is a typed-name dialog in Settings, Privacy. There is no Block button in a chat, on a message request or
  on a group member.
- **Delete.** There is no way to delete a chat or a message. The server has `leave`, `decline` and
  `DELETE /archive/{id}`, which is most of what a chat delete needs.
- **Mute.** A per-chat switch in the chat settings sheet. It stops the unread counter and call rings for
  that chat. The app has no sounds, banners, notifications or haptics at all, so there is little to mute yet.
- **Long-press** is used only on links. Home has two floating buttons (group, new chat). New chat is a
  dialog with one text field. New group is a separate screen.
- **Why it looks dated.** `DESIGN_SYSTEM.md` asks for "flat by default", "nothing bounces", "no springs",
  "no looping animation" and the system font. That was a deliberate calm-and-readable brief for V2. This
  round reverses part of it on purpose (section 3).

## 2. Requirements summary

| # | You asked for | Today | Done means |
|:--|:--|:--|:--|
| 1 | Photos show on iPhone | HEIC unfiltered, location data kept, generic error | Any iPhone photo displays on iPhone, desktop and Android. Location data is gone before it leaves the phone. A failure says why. |
| 2 | Videos download on iPhone | Tap fails silently | Tap shows progress and then plays inline, or says exactly why it cannot, and offers Save. |
| 3 | Modern look | Flat Material, system font | New design language (section 3), light and dark, signed off on screenshots and on your phone. |
| 4 | Voice messages, hold to record | None | Hold the mic to record, slide to cancel, slide up to lock, release to send. Plays on every platform, end-to-end encrypted. |
| 5 | Delete chats from the chat menu | None | Delete from the chat's menu and the chat list, with undo. |
| 6 | Hold a message or chat for options | Links only | One long-press menu (right-click on desktop) with copy, delete, mute, block and more. |
| 7 | A real Block button | Settings dialog only | Block from the chat menu, the chat list, a message request and a group member. Plain explanation before it happens. |
| 8 | New chat and group buttons out of the floating spot | Two floating buttons | A compose button in the Chats header (and the sidebar on wide screens). No floating buttons. |
| 9 | iMessage-style new chat | A dialog with one field | One "New message" sheet with a To: field of chips. Two or more people turns it into a group. |
| 10 | Polish | MVP feel | Motion, empty states, loading states, error states, haptics where the platform allows, all checked on a phone. |

Rules that hold across all of them: messages and attachments stay end-to-end encrypted, the server learns
nothing new beyond blob sizes, every control works with a keyboard and a screen reader, reduced-motion
and 200% text keep working, and old clients that have not reloaded must not break.

## 3. Design direction: glow means live

Yappitron's point is seeing words appear as they are typed. The look should come from that. One idea
carries the whole system: **anything live glows, anything at rest is calm.**

Live things get a soft accent glow and gentle motion: their typing preview, the speaking ring in a call,
the recording waveform, the send button when there is something to send, a new unread dot. Everything else
stays quiet. That gives the app a character, and it gives motion a job instead of decoration.

**What changes from the V2 system** (the doc will be rewritten to say so):

| Was | Becomes |
|:--|:--|
| Flat, shadows only on sheets | Layered: frosted top bar and composer over scrolling content, soft elevation on cards and menus |
| System font | One bundled variable typeface served from our own server (nothing third-party), larger and tighter titles |
| One flat accent | A living accent gradient used only for live things and your own bubbles |
| No springs, nothing bounces | Spring motion for press, lift, sheets and new bubbles, with reduced motion turning it all off |
| No looping animation on resting screens | Allowed for live things only (caret, dots, waveform, ring) |
| Plain bubbles | Grouped bubbles with a tail on the last one, 22 dp continuous corners, tight gaps inside a group |

**The signature: the ghost bubble.** When someone is typing in preview mode, their words appear in a
translucent bubble with a glowing caret, letters easing in. When they send, the ghost solidifies into the
real bubble with a small settle. In indicator mode it is three glowing dots. In off mode nothing shows.

**Other pieces:**

- **Chats header.** A large "Chats" title that collapses on scroll, a search field, filter chips (All,
  Unread, Groups, Requests), and the compose button at the top right. Rows get a gradient monogram avatar
  that rings with the glow while that person types.
- **Chat screen.** Day chips, grouped bubbles, an "N new messages" divider, a scroll-to-latest button, a
  pill composer that morphs mic to send, and a "+" popover for photo, camera and file.
- **Dark mode** is first-class: blue-black, not pure black, with lighter surfaces for higher layers.
- **Accent choice.** Six curated palettes in Settings, Appearance: Tidepool (today's teal made richer, the
  default), Dusk (indigo to violet), Citrus (coral to amber), Rose, Forest, Graphite. Each one is
  contrast-checked for white text on the bubble gradient, both ends.
- **Type.** Shortlist to try on your phone: Figtree, Plus Jakarta Sans, Onest. Subset to Latin and
  Latin-extended, under 150 KB. The existing mirrored fallbacks keep covering other scripts.
- **First impression.** A branded boot screen in plain CSS that appears instantly while the 12 MB app loads,
  so the first visit on a phone is not a blank page.
- **Empty states** drawn as small vector scenes, copy written plainly and passed through the humanizer skill.
- **Sound and haptics.** Haptic ticks on long-press, send and record start on native apps and Android web.
  iPhone web has no haptics API, so there it is visual only. Optional send and receive sounds, off by default.

**Process, using the design skills as before (no Stitch MCP):** `extract-design-md` baselines what exists,
`taste-design` generates the new `DESIGN.md` rules, `enhance-prompt` sharpens each screen brief,
`design-md` records the result, and `humanizer` runs over every string. The output is a rewritten
[DESIGN_SYSTEM.md](DESIGN_SYSTEM.md), then tokens, then components, then screens.

## 4. Feature designs

### 4.1 iPhone photos and videos (first, it is a bug)

Reproduce before guessing. Hypotheses, in the order I would test them:

1. **HEIC original.** Fix: restrict the picker to photos where the platform allows, and convert on the
   phone: decode with the browser (Safari reads HEIC), redraw to a canvas, export JPEG. That also removes
   all metadata and applies orientation, which closes the location leak for every format. Anything the
   browser cannot decode is refused with a clear message, not sent.
2. **Decode failure.** `Image.memory(cacheWidth: ...)` can fail on Safari. Retry without `cacheWidth`, then
   fall back to the browser's own `<img>` element, which decodes HEIC, AVIF and large JPEGs natively.
3. **Memory.** Default photos to "Standard" (long edge 2560 px, JPEG 85) with an "Original" option. For big
   videos, refuse over a limit with a message, and design a chunked blob format as a follow-up so playback
   can start before the whole file is in memory.
4. **Silent failure.** Every catch shows a specific reason (network, decrypt, unsupported format, too big),
   keeps a Retry, and writes a line to a new **Diagnostics** screen (Settings, About) with the last 50
   events and no content. You can copy it, which makes iPhone debugging a one-message round trip.
5. **Video specifics.** Confirm `playsinline`, the `video/quicktime` type for `.mov`, and a `canPlayType`
   check. iPhone HEVC video plays on Apple devices and not in Chrome, so where it cannot play the card says
   so and offers Save. Transcoding on send is out of scope for now.

**Test lane:** a WebKit run of the browser tests through Playwright's Docker image (`scripts/check.sh
webkit`), using iPhone device profiles. It is Linux WebKit, not iOS Safari, so it catches engine-level bugs
but cannot replace your phone. Fixtures: JPEG, PNG, WebP, HEIC, a 12 MP photo, MP4 and MOV.

#### What shipped (fix/iphone-media)

- **Photos are redrawn in the browser before sending.** JPEG at 0.85, or PNG when there is transparency.
  HEIC, HEIF, AVIF and TIFF are converted. Standard scales to 2560 px. A photo the browser cannot read is
  refused with a message and nothing is uploaded. The native apps refuse HEIC, HEIF, AVIF and TIFF.
- **Attach menu:** "Photo or video" (accepts HEIC and HEIF, so iPhone offers the photo library) and "File".
- **Photo display:** separate messages for network, decrypt, gone and format, each with Try again. Decoding
  falls back to the browser's own image element.
- **Videos:** progress while downloading. Over 150 MB, or a type the browser cannot play, is refused before
  download with Save. Playback failures give a reason and Save.
- **Diagnostics** (Settings, About): the last 50 events, with Copy and Clear. No content, names or ids.
- **Tests:** unit tests for the photo plan and error states, `e2e/tests/iphone-media.spec.ts` (Chromium and
  WebKit), and `scripts/check.sh webkit` (WebKit in Playwright's image, iPhone 14 profile, on the same
  gateway and Postgres as `e2e`). The WebKit run passes. It is Linux WebKit, not iOS Safari.
- **Not done:** the web video element has no native controls (our own bar is used), and HEVC in Chrome is
  only detected at playback. Videos are not transcoded.

### 4.2 Voice messages

- **Gesture.** The composer shows a mic when the field is empty and a send arrow when it has text. Hold
  250 ms to start. While held the composer becomes a recorder strip with a live waveform and a timer.
  Slide left to cancel (trash animation), slide up to lock for hands-free (Stop, Pause, Delete, Send, with
  a listen-back first). Release to send. Under 1 s is discarded, 5 min is the cap.
- **Accessibility.** Hold gestures exclude some people, so the mic is also a toggle: Enter or Space starts,
  again stops, and a visible Send button follows. A screen reader announces state and elapsed time.
- **Keep the screen awake** with the Wake Lock API while recording, or iOS suspends the tab.
- **Codec, the real risk.** Safari and Chrome record and play different formats. Option A: capture raw
  audio, encode Opus ourselves with a small WASM codec (about 200 KB, self-hosted), and decode the same way
  for playback through WebAudio. Identical behaviour on iPhone, Android, desktop and web, no dependence on
  `MediaRecorder`. Option B: use `MediaRecorder` (AAC in MP4 on Safari, Opus in WebM on Chrome) and accept
  that some recordings will not play on some devices. **I recommend A**, with a short spike first. If the
  codec will not build for WASM, fall back to B plus a player that says when it cannot decode.
  About 24 kbps, so roughly 0.2 MB a minute.
- **Protocol.** A voice message is an ordinary encrypted attachment with `kind: voice`, a duration and 64
  waveform peaks in the encrypted message. The server only sees a blob size. Old clients show it as a file.
  Server code does not change.
- **Player.** Play and pause, scrub on the waveform, 1x, 1.5x and 2x chip, an unplayed dot, and the next
  voice message plays on its own. Auto-download is on by default for voice (it is small) and has its own
  device rule under Chats and media.
- **Stretch, same milestone.** A recording indicator that follows the chat's typing mode: preview shows live
  level bars, indicator shows "recording a voice message", off shows nothing. It needs one new state in
  the signed typing frames in `yap-core`.

**Voice (what shipped, branch `feature/voice-core`, Phase A: no screens).**

- *Shipped:* the attachment fields of 10.2 (`kd`, `du`, `pk`), tolerant parsing and clamping; `app/lib/src/audio/` with the pure interfaces (`VoiceRecorder`, `VoicePlayer`, `VoiceClip`, `VoiceError`), the peak maths (`peaks.dart`), the recording format order (`pickRecorderMime`), the browser recorder and player (MediaRecorder, AnalyserNode, Wake Lock, an `<audio>` element on a blob URL) and the native ones (`record`: AAC in m4a, mono, 32 kbps, 44.1 kHz; `audioplayers` from bytes); state in `app_state_voice.dart` (`sendVoice`, `loadVoice`, `isPlayed`, `markPlayed`, `nextUnplayedVoice`), with the played set kept in the sealed conversation record.
- *Limits enforced:* at least 1 s, at most 5 minutes and 8 MB, checked before any request. The recorders stop at 5 minutes by themselves.
- *Contract additions:* `VoicePlayer.load` takes an optional `knownDuration` (Chrome writes WebM without a length, so the element reports infinity). A message's own played state counts as played.
- *Not in this milestone:* the composer gesture, the recorder strip and the player widget (Phase B).
- *Verified by tests:* peaks (short, long, silence, rounding), attachment JSON round trip and old-shape tolerance, limits, the format order for Safari-like and Chrome-like tables, the played rules, and `sendVoice` through the real core over FFI, including the e2e test against a gateway when it is run.
- *Unverified:* real microphones and speakers in any browser, iOS Safari recording and playback (the reason Option B needs a check on a phone), the native recorder and player on any device, the Wake Lock effect, and WebM durations in Chrome. None of these ran in this environment.
- *Phase B (shipped in V3 on `feature/polish`):* the composer's hold-to-record button, the recorder strip with the live waveform, timer, slide-to-cancel and slide-to-lock gestures, pause and listen-back, and the voice bubble player with waveform scrubbing, 1x/1.5x/2x speed, the unplayed dot and automatic playback of the next unplayed note. The "recording a voice message" typing indicator was not built (it needs a new state in the signed typing frames).

### 4.3 Menus, delete, mute and block

One component, `YapActionMenu`. On a phone a long-press lifts the target and blurs the rest, with a haptic
tick where available. On desktop it is a right-click menu at the cursor plus a "..." button on hover. The
keyboard opens it with the Menu key or Shift+F10, and screen readers get the same actions as custom
semantic actions.

| Target | Actions |
|:--|:--|
| A message | Copy text, Copy link, Copy or Save image, Select text, Delete for me, Delete for everyone (mine only), Seen by |
| A chat row | Mute (1 hour, 8 hours, 1 day, 1 week, always) or Unmute, Mark read or unread, Chat settings, Delete chat, Block (direct chats), Leave (groups) |
| The chat's "..." menu | The same, plus Group info in groups |
| A message request | Accept, Decline, Block |
| A group member | Message, Block, Remove (creator only) |

- **Delete chat** means delete for me. It removes the chat from all my devices (a marker in my synced
  settings), erases local history and my encrypted archive (`DELETE /archive/{id}`), and keeps the
  membership, so the other person can still reach me. A new message reopens the chat with only new
  messages. A toast says "Chat deleted. Undo" for 6 seconds before the erase commits. Direct chats offer
  "Delete and block". Groups say "Leave and delete".
- **Delete for me** on a message is a local tombstone in my sealed history. **Delete for everyone** sends
  an encrypted `retract` control message, removes the text and deletes the attachment blob. It cannot be
  forced on a modified or old client or against a screenshot, and the dialog says so.
- **Block** from every place in the table. A plain explanation first: they are not told, they cannot start
  chats with you or add you to groups, a request they sent is declined. The server already does that. New
  on the client: their messages are hidden in shared groups (reversible), they leave suggestions, and their
  calls do not ring. The Settings list and the typed-name dialog stay.
- **Mute** gets durations and a bell-slash on the row. Today it only stops counters and call rings.
  Making it silence OS notifications needs notifications to exist, see decision 7.
- **Copy and paste.** Copy works on web and native. Pasting an image from the clipboard into the composer
  is included.

### 4.4 New message

- **The sheet.** Full height on a phone, a panel on desktop, titled "New message". A **To:** field holds
  chips (avatar and name) that backspace removes. Under it: "Recent" people and "From your groups".
  Typing a username adds an "Add @name" row that asks the server whether that exact name exists. There is
  no browsing or prefix search of everyone.
- **One person is a direct chat**, with a note that they will see a request until they accept. **Two or
  more is a group**: the header shows an optional group name field and "3 of 10". The existing group screen
  goes away.
- **The chat opens when you send.** The sheet has the composer at the bottom. Opening it and closing it
  creates nothing.
- **Server.** One new route, `GET /api/v1/users/{username}`, authenticated, rate-limited, exact match.
  People who set "nobody can start chats with me" answer exactly like a missing name. The server already
  reveals whether a name exists at chat start, so this adds no new fact. It gets a line in
  [THREAT_MODEL.md](THREAT_MODEL.md).

### 4.5 Home shell

The two floating buttons go. The compose button sits at the top right of the Chats header. On wide screens
it sits at the top of the sidebar. Empty states carry their own call to action. Swipe actions on rows
(left: mute and delete, right: read and pin) arrive with the menu work since they share the same actions.

## 5. Milestones and order

| M | Branch | Contents | Needs | Deploy |
|:--|:--|:--|:--|:--|
| 0 | `fix/iphone-media` | Section 4.1 and the WebKit lane, Diagnostics screen | none | at once, it is a bug |
| 1 | `feature/design-v2` | Design rewrite, bundled font, tokens, accent palettes, boot screen, shared components (glass bar, avatar, bubble cluster, composer, sheet, skeleton) | none | with M2 |
| 2 | `feature/shell-v2` | Chats header and compose button, chat screen, composer, media cards, restyled calls and settings | M1 | with M1 |
| 3 | `feature/actions` | Menu component, delete chat and message, mute, block entry points, swipe actions | M1 | on its own |
| 4 | `feature/new-message` | To: sheet, suggestions, user-exists route, draft thread, group merge | M1, M3 | on its own |
| 5 | `feature/voice` | Codec spike (can start now), recorder and player, protocol, settings rule | spike: none, UI: M1 | on its own |
| 6 | `feature/polish` | Motion and haptics pass, accessibility audit, 200% text, performance on a phone, copy pass, docs | all | final |

M0 and the voice codec spike start in parallel, since neither touches the design. M1 is the long pole, so
M3, M4 and M5 build their logic on the old look and restyle once M1 lands. I would deploy M1 and M2
together so the app is never half in the new style.

## 6. How I will verify

- Every branch passes `scripts/check.sh` with its own `YAP_SLOT`, as in V2, plus the WebKit lane from M0.
- New browser tests per feature: HEIC and large photo, video download, long-press and right-click menus,
  delete with undo, block from each entry point, the To: sheet, a voice message round trip, and the
  hold gesture with pointer events.
- Screenshot matrix, reviewed by me: iPhone 390x844, a small Android 360x800, and 1280x800, in light and
  dark, at 100% and 200% text, with reduced motion on and off.
- Contrast is computed from the token values and stored in the design doc, as before.
- **What I cannot test here:** a real iPhone and iOS Safari (the WebKit lane is Linux WebKit), real
  microphones, and the native Android, iOS, macOS and Windows builds. Those stay marked unverified, and
  your phone is the final check for 1, 2, 4 and the feel of 3 and 10.

## 7. Open questions (answered in section 9)

1. **Checkpoint.** Design is subjective. I suggest one stop after M1 and M2 are on your phone, and no other
   pauses. Tell me if you want none or more.
2. **Delete for everyone** with the caveat in 4.3: yes or no. I recommend yes.
3. **Photo quality default:** Standard (2560 px) or Original. I recommend Standard with an Original option.
4. **Voice codec:** option A (our own Opus) or B (the browser's recorder). I recommend A after a spike.
5. **Accent:** keep Tidepool as the default, or start on another palette? The picker ships either way.
6. **iPhone details so I can reproduce 1 and 2:** iOS version, Safari or the home-screen app, whether the
   photo came from the library or the camera, and the rough size of the video.
7. **Notifications.** Mute only means something once there is something to mute. Web Push on iPhone works
   only for an app added to the Home Screen, and it needs a service worker and a server push route. I
   would make it a later milestone (M7). Should it be?
8. **Preview lane.** Everything I deploy goes straight to the live site, where you test. If you would
   rather test unfinished work apart from the live site, I would add a second URL; that needs a DNS name
   and a VPS Caddy block from you. Otherwise I keep deploying only finished milestones.

## 8. Extras worth considering (now in scope, see section 9)

| Idea | Why | Cost |
|:--|:--|:--|
| Invite links and QR codes (`/@name`) | There is no directory, so this is how people find each other | small, one route and one screen |
| Reactions and replies | Expected in a messenger, and the long-press menu is where they live | medium |
| Undo send for 5 seconds | Calms the new "delete for everyone" | small |
| Pinned chats | Rides on the menu work | small |
| Search inside a chat | Local only, history is on device | medium |
| Shared media gallery per chat | Natural once photos and voice look good | medium |
| Edit a sent message | Needs a control message like `retract` | medium |
| Web Push through the Home Screen app | Makes mute and calls real on iPhone | large |

## 9. Decisions and scope (owner approved on 2026-12-17, then went to sleep)

The owner said "implement it all", allowed a different palette, asked for push notifications and for the
extras in section 8. Choices made on their behalf:

| Question | Decision |
|:--|:--|
| 1. Checkpoint | None. Built unattended, reviewed on the phone afterwards. |
| 2. Delete for everyone | Yes, with the honest caveat in the dialog. |
| 3. Photo quality | Standard (2560 px, JPEG) by default, Original as an option. |
| 4. Voice codec | **Option B**, not A. Nobody can test a hand-built WASM Opus codec on a real iPhone overnight, and a recording that does not play is worse than a slightly different format per device. Recording uses the browser's recorder (MP4/AAC first, then WebM/Opus or Ogg/Opus) and the `record` package on native. The player checks what the device can decode and says so, with a Save button, when it cannot. |
| 5. Palette | The owner is open to a change. The default stays in the blue, green and near-black family but gets richer and more careful (see DESIGN_SYSTEM.md). Six palettes ship. |
| 6. iPhone details | Not available overnight. The fix covers every hypothesis in 4.1 and the Diagnostics screen records the real cause. |
| 7. Notifications | In scope. See 9.1. |
| 8. Preview site | No. Finished milestones go to the live site after a backup, same routine as V2. |

### 9.1 Notifications

- **Desktop browsers** get Web Push (a service worker, VAPID keys, an opt-in in Settings). **Phone browsers
  get none** while the app runs as a web page. The settings row is hidden there.
- **Native apps** (iOS and Android, from the stores) get push through FCM (iOS through APNs behind it). The
  Dart client and the server provider are built and unit-tested here. They cannot be verified without a
  Firebase project and Apple keys, which only the owner can create. `docs/PUSH.md` lists the exact steps.
- **Privacy rules.** A push carries no message text and no group name. The default shows "New message" and
  nothing else. An opt-in switch adds the sender's username. Web Push payloads are encrypted for the browser
  (RFC 8291), so the push service sees only that something arrived for that browser. Native pushes go
  through Google or Apple and reveal the same fact to them. Both are written down in THREAT_MODEL.md.
- **Mute.** The server cannot read the synced settings, so a device that mutes a chat uploads the chat id
  and an expiry for its own subscription. That leaks "this device muted this chat" to the server, which
  already knows who is in the chat. It is documented and the alternative (a notification that the browser
  forces us to show) is worse.
- A push is sent only when the recipient has no live connection, and one notification per chat replaces
  the last (tag), so a burst is one banner.

### 9.2 Extras in scope

Reactions and replies, undo send (5 s), pinned chats, search inside a chat, shared media gallery per chat,
edit a sent message (15 min window), invite links and QR codes (`/@name`). Web Push for desktop is in 9.1.

### 9.3 Build order actually used

Phase A (independent, parallel): iPhone media fix, design foundations, push server, message actions core
(retract, react, edit, reply), chat actions core (delete chat, mute, pin, block), user lookup route, voice
core. Phase B (after A is merged): the four shell branches (home, chat, settings and sign-in, calls), push
client, new-message sheet, voice UI. Phase C: action menus wired in, extras UI, polish, tests, docs, deploy.

## 10. Contracts (V3)

Every branch follows these. They are additive: a V2 client that has not reloaded must keep working.
What V2 does with an unknown control message (checked in `app_state_sync.dart`): a message with a `ctl`
it does not know is not added to the chat, is not counted as unread and is ignored. So every new control
kind below is invisible to a stale tab, and nothing shows up as a blank bubble. Voice messages and
replies are ordinary messages, so a stale tab shows the voice message as a file and ignores `rp`.

### 10.1 Control messages (inside the encrypted payload, same envelope as V2: `ctl` plus `cd`)

All of them refer to their target by the target's **server sequence number in the same conversation**
(`t`). The control message's sender is authenticated by MLS; a receiver only trusts it when it comes from
the person it says it does. Every handler is idempotent and order-independent, because a message can
arrive through the log and again through the archive. They are archived like `meta` and `timer`.

| `ctl` | `cd` | Rules |
|:--|:--|:--|
| `retract` | `{t: seq}` | Only the target's author may retract (control sender must equal the target's sender, else ignore). The target's text, attachments and previews are removed and the chat shows a small "Message deleted" line in its place. Remember retracted seqs so a target that arrives later is shown deleted. The author's device also deletes the blobs (`DELETE /api/v1/blobs/{id}`, best effort). |
| `react` | `{t: seq, e: "👍", on: true}` | One reaction per person per message. `e` is a single emoji (at most 16 UTF-16 units). `on: false` removes it. For one (target, reactor) pair the control with the highest sequence number wins. Reactions are not counted as unread and never notify. |
| `edit` | `{t: seq, b: "new text"}` | Only the target's author, only for a message without `ctl`, and only if `ts(edit) - ts(target) <= 900` seconds (15 minutes; `ts` is the sender's claimed time, so this is a courtesy limit, not a security one). The highest edit sequence number wins. The message shows "edited". Link previews are dropped on edit. Only the latest text is kept. |

**Replies** are ordinary messages whose payload carries `rp: {s: seq}` (the quoted message in the same
conversation, no copy of its text). The app draws the quote from its own copy and shows "Original message
not available" when it has none or the original was retracted.

**Undo send** is a button for 5 seconds after sending that sends a `retract`. No protocol of its own.

Receivers must cap `b` at the normal message length, ignore a `t` that is not a positive integer, and ignore
anything malformed (a peer's message is untrusted input).

### 10.2 Voice messages

A voice message is an ordinary message with one attachment whose JSON gains optional fields:
`kind: "voice"` (key `kd`), duration in milliseconds (key `du`, integer) and 64 waveform peaks (key `pk`,
a list of 64 integers 0 to 255). The attachment's `m` is the audio MIME type that was recorded
(`audio/mp4`, `audio/webm;codecs=opus`, `audio/ogg;codecs=opus`). `body` is empty. A voice attachment is at
most 5 minutes and 8 MB. Old clients show it as a file.

### 10.3 Synced chat state

Added in `app/lib/src/state/settings.dart` (already committed): `AppSettings.chatPrefs`, a map from
conversation id to `ChatPref` with `pin` (epoch ms), `mute` (epoch ms, `-1` until turned off), `del`
(delete-chat high-water sequence number) and `unread`. It travels in the sealed settings blob, so it
follows the person to every device. Also new there: `accent`, `photoQuality`, `notifyDesktop`,
`notifyShowSender`, `sounds`, `haptics`. `ChatSettings` (typing, receipts and timer overrides) stays on one
device as before; its old `muted` flag is migrated into `chatPrefs` and then ignored.

**Delete chat** means: set `del` to the chat's latest sequence number, erase local history, the stored
history for this chat (`DELETE /api/v1/archive/{id}`) and cached attachments, and hide the chat. Membership
stays, so the other person can still write. A message with a higher sequence number brings the chat back
with only newer messages. Other devices see the new `del` in the synced settings and erase the same way.
"Delete" on a message request is the existing decline. "Delete" on a group the person is in means leave,
then delete.

### 10.4 Server (additive, migration `0006_push.sql` only; `0007` is reserved)

- `POST /api/v1/conversations/{id}/messages` accepts an optional `"notify": true|false` (default false).
  A client sets it true for ordinary messages (text, photos, files, voice) and false for every control
  message. Only `notify: true` can cause a push.
- `GET /api/v1/users/{username}` (authenticated, rate limited) answers `200 {username}` for an exact
  match that may be contacted, otherwise `404 {error}` (same answer for a missing name and for someone who
  does not accept requests). Branch `feature/user-lookup`, no migration.
- Push (branch `feature/push-server`):
  - `GET /api/v1/push/config` returns `{web: {vapid_public}|null, fcm: bool}`.
  - `PUT /api/v1/push/subscription` with `{kind:"web", endpoint, p256dh, auth, show_sender, muted}` or
    `{kind:"fcm", token, platform:"ios"|"android", show_sender, muted}` returns 204. One row per device
    (upsert). `muted` is `{conversationId: expiryMs}` (`-1` = no end), at most 500 entries.
  - `DELETE /api/v1/push/subscription` returns 204. `PUT /api/v1/push/muted` `{muted:{...}}` returns 204.
  - Table `push_subscriptions (device_id PK -> devices ON DELETE CASCADE, account_id, kind, endpoint, p256dh,
    auth, show_sender, muted JSONB, created_at)`. The VAPID key pair is made on first start and stored in
    the database sealed under `YAP_SERVER_SECRET` (same way as the OPAQUE setup); no new env var.
  - When a `notify: true` message is posted, for every other joined member account (never the sender's own
    account) and each of its devices that has a subscription, has no live WebSocket, and has not muted the
    chat: send one push in the background (never delay or fail the post). A 404 or 410 from the push service,
    or `UNREGISTERED` from FCM, deletes the row. At most one push per device per chat every 3 seconds.
  - Payload: no text, no group name. Web: RFC 8291 `aes128gcm` JSON `{"t":"msg","c":"<conversation id>"}`
    plus `"f":"<sender username>"` only when `show_sender`. A call ring (`POST .../call`) sends
    `{"t":"call","c":...}` with a 30 second TTL and high urgency. The service worker's title is
    "Yappitron" and its body is "New message" or "Incoming call"; the notification tag is the conversation id.
  - Web Push is built from `p256` (ECDH and ES256 for VAPID), `hkdf`, `aes-gcm` and the existing
    `reqwest`. No OpenSSL, no `web-push` crate. FCM (HTTP v1, a service account's RS256 JWT for the OAuth
    token) is on only when `YAP_FCM_PROJECT_ID` and `YAP_FCM_SERVICE_ACCOUNT_FILE` are both set. Native
    pushes use a notification payload (title "Yappitron", body "New message") with the conversation id in
    `data`, collapse key = conversation id.
  - Logging: never log endpoints, tokens, usernames or conversation ids.

### 10.5 Web Push client (desktop browsers only)

`app/web/sw.js`: handles `push` and `notificationclick` and nothing else. **It must not have a `fetch`
handler** (that would bring back the stale-app bug fixed on 2026-12-17). The gateway already serves
`worker-src 'self' blob:`; the file is served with `no-cache` like the rest. Notifications are offered only
where the browser is a desktop one (`pointer: fine`, not a phone or tablet user agent); phone browsers never
see the setting. Native apps use `firebase_messaging` configured at build time from `--dart-define` values
(no config files), behind a conditional import so web, Linux tests and `flutter analyze` never load it, and
a no-op when unconfigured.

### 10.6 Design, copy, tests

- **Strings** live in `app/lib/src/ui/strings/<area>.dart`; a branch adds a new file or extends only its own
  area's file, never another area's. Copy is plain and human (humanizer skill).
- **Phase A branches change state, logic, server and tests only, with no screen widgets**, so the design
  work merges cleanly. Phase B restyles every screen once.
- **Tests:** new behaviour needs tests; existing tests are never weakened or deleted to get green.

## 11. Status

| Branch | What | Status |
|:--|:--|:--|
| `fix/iphone-media` | M0: HEIC and large photos, silent failures, Diagnostics, WebKit lane | merged; shipped to production on 2026-12-17 (web files only, from `release/m0-iphone-media`) |
| `feature/design-v2` | design system rewrite, tokens, font, palettes, shared widgets, boot screen | merged |
| `feature/push-server` | push tables, VAPID, Web Push and FCM senders, routes | merged |
| `feature/user-lookup` | `GET /users/{username}` | merged |
| `feature/messages-core` | retract, react, edit, reply, undo send (state only) | merged |
| `feature/chats-core` | delete chat, mute until, pin, mark unread, block state (state only) | merged |
| `feature/shell-settings` | settings, appearance, sign-in and sign-up, devices | merged |
| `feature/shell-calls` | call screens | merged |
| `feature/shell-home` | chats header, compose button, filters, rows, swipe actions | merged |
| `feature/voice-core` | recorder and player layers, voice attachment, wave peaks (no screens) | merged |
| `feature/push-client` | service worker, Web Push and FCM client, settings section | committed, not merged (6 commits, 15 behind preproduction). The desktop-browser spec `push.spec.ts` was still failing on its last run; the last two fixes are committed and were not re-run |
| `feature/shell-chat` | chat screen, composer, bubbles, ghost bubble | committed, not merged (4 commits, 15 behind). Lint and app tests passed on the branch; its final `web e2e` run never started |
| `feature/shell-media` | media cards, link cards, viewer, receipts | committed, not merged (5 commits, 15 behind). `media.spec.ts` failed on the last run; the later spec fixes are committed and were not re-run. The viewer gallery is not wired in the chat screen yet |
| `feature/new-message` | iMessage-style New message sheet | committed, not merged (2 commits, 9 behind). 28 widget tests pass. Four e2e specs failed because the To: field had no accessible name in the browser; fixed in `daaa81d` and not re-run. `new-message.spec.ts` never ran |
| `feature/action-menu` | long-press menu component, chat and people actions, delete for me | committed, not merged (3 commits, 9 behind). 546 app tests pass. `menus.spec.ts` fails, see "Where the work stopped" |
| later | message menu (needs shell-chat), voice UI, extras (search, gallery, invite links), polish, deploy | not started |

### Where the work stopped (2026-12-17, on the owner's request)

A full hand-off for a new agent, with the original request, the design decisions and the remaining work in order,
is [HANDOFF_V3.md](HANDOFF_V3.md).

Everything is committed on its own branch and every worktree is clean. Nothing from this list is deployed:
production runs the M0 web files only.

- **Merge order I would use:** `new-message`, then `action-menu`, `shell-chat`, `push-client`, `shell-media`.
  Each of those branches is behind `preproduction` and will need a merge from it (conflicts are likely in
  `app_state.dart` part lines, `ui_home_test.dart` and the e2e helpers).
- **Known e2e findings, not yet fixed in the branches:**
  - Flutter web with semantics on holds back `pointerdown` for 200 ms, so a mouse long-press in Playwright
    must be held for 1000 ms or more. `menus.spec.ts` holds 500 ms and gets a tap instead of the menu.
  - `menus.spec.ts` still starts chats with the old "Start chat" button, so it has to follow `new-message`
    (use `addPerson` and send the first message). Its 900 s test timeout hid a sign-up hang for 15 minutes;
    keep timeouts at 240 s or less.
  - A decoration label is dropped from the accessibility tree while the field text is not empty (the To:
    field holds a hidden character), so such a field needs an explicit `Semantics` label.
  - `push-client` and `shell-media` last locked runs failed in several older specs (chat, groups, receipts,
    media, iphone-media). Those branches were cut before `shell-home` merged, so their specs and the UI may not
    match; the cause was not diagnosed.
- **Decisions waiting for the owner:** plain Block keeps the chat in the list (only "Block and delete" hides
  it), because the chat menu has to offer Unblock; the New message sheet shows a separate message for a
  network failure and for the person's own name; the push client needs the Firebase and Apple setup in
  [PUSH.md](PUSH.md) before native push can be tested.
- **Never run in this environment:** real microphones, real iPhones, the native recorder and player, native push.

### Takeover progress (2026-12-19)

The five outstanding feature branches have been integrated in order into `feature/polish`, together with the new message menu, voice UI, chat search, shared media, profile links, camera capture, image paste and interface polish. This branch carries the complete feature implementation. The integration work preserves the encrypted message contracts and the existing WebSocket and archive paths.

- The baseline Rust and Flutter lint and unit suites passed. The baseline browser scenarios passed, while the native E2E suite exposed shared database fixtures. All 15 affected native tests passed against a fresh database. The E2E runner now isolates each native test file's database.
- The integrated Flutter suite passed 725 tests before the final accessibility and audio changes. Dedicated 200% text-scale checks now cover chat, home, new-message and settings layouts. The recording gesture tests cover hold/release, cancel, lock, pause, review, send and the five-minute cap.
- The browser run confirmed the first-message flow, iPhone-media fixes and rich-media cards. It also found accessibility-tree and keyboard issues corrected in subsequent commits. The final browser rebuild, server/WASM verification and the release checks are still in progress.
- Production preflight confirmed migration 0005 is applied and the existing gateway can resolve and complete TLS connections to the three browser push service hosts. The gateway, database and media stack have not been changed. Migration 0006 remains a release step.
