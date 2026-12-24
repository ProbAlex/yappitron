# Calls

Voice and video calls (1:1 and groups of up to 10), with screen sharing. Media goes through a
self-hosted LiveKit SFU, and every frame is encrypted by the clients with a key from the chat's MLS
group. The SFU forwards ciphertext and never holds a key. The server side is in
[API.md](API.md#calls-livekit-sfu-only-when-yap_callson); the LiveKit v1.14 behaviour verified in the
call spike is summarised under "Spike results" below.

## How a call works

1. **Start.** Someone presses the voice or video button in a chat. The app picks a random call id
   (16 bytes, base64url) and asks the gateway for a join token with it. Everyone who joins with the
   same id is in the same room. The gateway sees the random id in that token request and does not
   store it; the room name is an HMAC of the conversation and the id, with a server secret.
2. **Connect.** The app connects to LiveKit on its own origin (`/rtc`, relayed by the gateway) and
   installs the call key before joining (below). The camera and microphone start as set in
   Settings (`callsStartWithCamera`, `callsStartWithMic`); a video call starts with the camera on.
3. **Ring.** The starter sends an ordinary encrypted chat message with a control payload
   (`{ctl:'call', cd:{id, e:'start'}}`). Chat members who are online get it live and see a banner
   with Accept and Decline. A ring is ignored when it is older than 60 s, when it arrives while
   catching up on history, when the chat is muted, when the chat is not accepted yet, or when the
   device is already in a call. The starter also leaves one visible line in the chat ("Alex started
   a call"). The last participant's `end` message clears the ring.
4. **Hello.** Each joiner sends `{ctl:'call', cd:{id, e:'hello', dev}}`, where `dev` is the device id
   LiveKit knows it by. MLS authenticates the sender, so the others learn "this LiveKit identity is
   Alex's laptop" and can show a name. Without it, a participant would show as "Participant".
5. **Leave and rejoin.** A device that leaves while other people remain in the call sends `{ctl:'call', cd:{id, e:'leave', dev}}` and does not end the call; only the last remaining device sends `end`. While the SFU room has participants, the chat header shows **Join call** (and the app can discover the call with `GET /api/v1/conversations/{id}/call/active`; the gateway lists the SFU's tagged rooms and returns only `{call_id: <id>|null}`). Pressing start while a call is ongoing joins that call's existing room instead of creating a second one. If the lookup fails, the app refuses to start a new call rather than splitting people into two rooms.

Control messages are never shown as bubbles, never counted as unread, never in the chat list
preview and never archived (the same rules as receipts). They are encrypted and posted without
`notify`, like other control messages, so the gateway can tell them apart from ordinary chat
messages but cannot tell one control from another.

## End-to-end encryption

- **One key per MLS epoch, shared by the call.** `key = convExportSecret(group, "yappitron call v1",
  call_id, 32)` at the group's current epoch. Every member derives the same key; a device that was
  removed from the group cannot derive the next one (`convExportSecret` fails), and a call id
  separates calls in the same epoch.
- **Key slot = epoch % 16**, LiveKit's ring size. Each frame names its slot, so frames sent just
  before a change still decode while their key is installed.
- **Rotation order.** When a device sees the group's epoch move on during a call (someone joined,
  left or was removed; the app checks after every state change), it derives the new key and
  installs it at its slot on the receive side at once. Only after a grace period (2 s) does it
  switch its own sending to that slot. Peers process the same log entry at about the same time, so
  by then they hold the key. The grace period is the only coordination: there is no acknowledgement
  channel (the token cannot publish data). If a peer is slow, it sees a short gap, not wrong media.
- **Removed member.** Its last key still decodes frames for as long as it is in the call and has
  not seen the next epoch. At the next epoch it cannot derive the key, so it stops being able to
  decode, and the app ends the call on that device with "You are no longer in this chat". It is
  not stopped from receiving ciphertext at the SFU until it leaves; the gateway issues no new
  token to a removed member.
- The key is never sent to a server, never put in a token request and never logged.

Tests: `app/test/calls_keys_test.dart` (three members derive the same key; a removed member cannot
derive the next one) and `app/test/calls_state_test.dart` (install before switch, the key a receiver
installs equals the sender's, a removed device ends its call). The browser suite checks that the
frame-encryption worker is in use on both sides.

## What the server and the SFU see

| | Gateway | SFU (home server) |
|---|---|---|
| Who calls whom, when | Yes: each token issued, with the account, device, conversation and call id | Participant identities (device ids), connect times, IP addresses |
| Media content | No | No (ciphertext only) |
| Keys | No | No |
| Who is speaking, when | No | Yes: the audio-level header extension is not encrypted by frame encryption (design reading, not verified in a test) |
| Room names | HMAC, unlinkable without the server secret | Same |
| Chat content of a ring or hello | Ciphertext only, like any control message | No |

Device ids are stable, so the same device is recognisable across calls. See
[THREAT_MODEL.md](THREAT_MODEL.md).

## Platforms

| Platform | Status | What was checked |
|---|---|---|
| Web (Chromium) | **VERIFIED** | Ring, join, 1:1 video and audio both ways, encrypted frames decoded, mute, screen share, hang up (`calls.spec.ts`) |
| Web on a phone (Android Chrome, iOS Safari) | Voice and video use the same code as the desktop browser, and the call screen was checked at phone size in Chromium. **UNVERIFIED on a real phone.** Phone browsers cannot capture a screen, so the app leaves the Share screen button out there (checked in `calls.spec.ts` by removing `getDisplayMedia`). Calls only ring while the page is open: there is no push yet |
| Linux desktop | **VERIFIED** build (`flutter build linux --debug`) and the spike's X11 run (camera, microphone, screen share with a native sender, E2EE). The app's own screen-share picker on Linux is **UNVERIFIED** |
| Linux, Wayland (portal) | **UNVERIFIED**: the dev desktop is Wayland; the spike only ran on X11 |
| Windows | **UNVERIFIED**: nothing added beyond the plugin (flutter_webrtc uses its own picker). Not built |
| Android | **UNVERIFIED**: manifest permissions and the `mediaProjection` service (`flutter_background` 1.3.1) are written from its README; capture order follows livekit_client's example. No SDK here, not built |
| iOS | **UNVERIFIED**: usage strings, background audio, App Group entitlement and the broadcast extension sources (`app/ios/broadcast_extension/`). Not built, no Xcode target (see below) |
| macOS | **UNVERIFIED**: sandbox entitlements (camera, microphone, network client). macOS asks for screen recording at runtime, with no entitlement. Not built |

## Running the SFU

- **Tests and local work:** `YAP_E2E_CALLS=1 e2e/run.sh` starts a loopback LiveKit (`livekit/livekit-server:v1.14.0`)
  with fresh keys, on this checkout's slot ports, and turns calls on in the gateway.
- **Home server:** the same server runs from `deploy/home` (`YAP_CALLS=on`, `YAP_LIVEKIT_URL`,
  `YAP_LIVEKIT_KEY`, `YAP_LIVEKIT_SECRET`). Its config is `deploy/home/livekit/livekit.yaml`
  (`log_level: warn`, `room.max_participants: 10`). See [deploy/home/README.md](../deploy/home/README.md).

### Production state (2026-12-17)

Calls are **on** in production (`YAP_CALLS=on` in the gateway's env file).

- **SFU:** a `yappitron-livekit` service (`livekit/livekit-server:v1.14.0`, config from
  `deploy/home/livekit/livekit.yaml`) in the same compose file as the gateway. Its signalling port is
  only on the compose network, and the gateway proxies it at `/rtc`. Caddy in front of the gateway
  forwards the whole host, so `/rtc` needed no change there.
- **Media port:** 27020, TCP and UDP, instead of 7881 and 7882. The VPS firewall and the cloud rules
  in front of it already allowed that range for both protocols, and frp had no use for 27020. Opening
  7881 and 7882 would have needed a change in the cloud console. The SFU's `udp_port` and `tcp_port`
  are both 27020 (the advertised port must equal the bound one), published on loopback only.
  If a game server ever needs 27020 on the VPS, move both numbers together.
- **Tunnel:** a `yappitron-frpc` service (`fatedier/frpc:v0.71.0`, host network) maps the VPS's 27020
  (tcp and udp) to the SFU. It is a separate client from the game stack's, which was left alone. Its
  connection settings were copied on the server from that client's config; its own proxies are
  `yappitron-livekit-tcp` and `yappitron-livekit-udp`. `NODE_IP` for the SFU is the VPS address.
- **Secrets:** the SFU reads its own env file with only its key pair and `NODE_IP`, so it never sees the
  gateway's server secret, SMTP or database settings. The same key pair is in the gateway's env file.

What was checked: the browser call specs (`calls.spec.ts`: 1:1 video both ways with encrypted frames,
mute, screen share, hang up, phone-sized screen, a three-person group call) ran from a developer
machine against a throwaway gateway on the home server that used this SFU. Media crossed the internet
through the VPS tunnel, so the port, the tunnel and the SFU were exercised together. Calls were also
rehearsed with `YAP_CALLS=on` on a restored copy of the production database.

What was not checked: a call between real accounts on the production gateway, a real phone on a mobile
network, and call quality under packet loss (UDP through frp travels over a TCP tunnel, so loss costs
more than on a direct connection; TCP candidates on the same port are the fallback).

Known privacy gap: the frp server on the VPS logs each new connection (client IP and time) at its
default log level, and the journal there is kept on disk. Call media connections to port 27020 are
logged the same way. Setting `log.level = "warn"` in the frp server's config removes the lines, but it
needs a restart of that server, which briefly drops every tunnel it carries (the game servers too), so
it was left for the owner to do. See [THREAT_MODEL.md](THREAT_MODEL.md).

To switch calls off again, set `YAP_CALLS=off` and recreate only the gateway. To undo the setup,
restore the compose and env copies named `*.pre-calls-*` and `*.pre-enable-calls-*` next to the
originals, remove the `yappitron-livekit` and `yappitron-frpc` containers and their config files.

## Building

- The web build needs `app/web/e2ee.worker.dart.js`, compiled from the same livekit_client as the
  app by `app/tool/build_worker.sh` (run it after `flutter pub get`). The justfile, `scripts/check.sh`
  and CI do this. The file is generated and git-ignored.
- `livekit_client` is pinned to 2.15.0 and `flutter_webrtc` to 1.7.0 (the pair the spike verified).
- Linux: `app/linux/CMakeLists.txt` has `-Wno-error=unused-but-set-global` for flutter_webrtc 1.7.0.

## Manual steps for iOS (Xcode)

These cannot be scripted, and were not done on a Mac:

1. Open `app/ios/Runner.xcworkspace`. Add a **Broadcast Upload Extension** target named
   `BroadcastExtension`, bundle id `app.yappitron.ios.BroadcastExtension`.
2. Replace its generated sources with the files in `app/ios/broadcast_extension/` (`SampleHandler.swift`
   and friends) and its `Info.plist` and `BroadcastExtension.entitlements`.
3. Add the **App Groups** capability with `group.app.yappitron.ios` to both the `Runner` and the
   `BroadcastExtension` targets. Use `app/ios/Runner/Runner.entitlements` for `Runner`.
4. Check that `RTCAppGroupIdentifier` and `RTCScreenSharingExtension` in `Info.plist` match the
   group and extension bundle ids.

## Known limits and gaps

- **The wrong-key case is not automated in the browser.** It needs a test hook that installs a wrong
  key on one side. The spike verified it (a wrong key forwards bytes, decodes no frames).
- A participant who is removed keeps hearing the call until the next epoch change (see above).
- Calls are not recorded, and nothing about them is persisted on the server.


## Spike results (2026-12-17, kept from the calls spike)

The spike proved the stack before the real feature was written:

- **LiveKit v1.14.0 self-hosted**: runs in Docker, signalling on 7880, media on UDP/TCP, tokens
  signed with an HS256 key pair.
- **End-to-end encryption on web and Linux**: `livekit_client` 2.15.0 with a shared key provider,
  one key per MLS epoch; frames decrypt between two clients and fail with a wrong key.
- **Flutter web camera, microphone and screen share**: verified in Chromium (signalling through
  the gateway's WebSocket relay, media through the SFU).
- **Linux desktop**: partial; the app built and the spike ran on X11 with a camera, microphone and
  native screen-share sender. The app's own Linux screen picker is unverified.
- **Android, iOS, macOS**: snippets only, not built (see the Platforms table above).
- **Deployment networking**: the VPS forwards the LiveKit media port over frp to the home server;
  UDP through frp travels over a TCP tunnel.
