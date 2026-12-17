# Calls

Voice and video calls (1:1 and groups of up to 10), with screen sharing. Media goes through a
self-hosted LiveKit SFU, and every frame is encrypted by the clients with a key from the chat's MLS
group. The SFU forwards ciphertext and never holds a key. The server side and the verified LiveKit
behaviour are in [spikes/calls.md](spikes/calls.md) and [API.md](API.md#calls-livekit-sfu-only-when-yap_callson).

## How a call works

1. **Start.** Someone presses the voice or video button in a chat. The app picks a random call id
   (16 bytes, base64url) and asks the gateway for a join token with it. Everyone who joins with the
   same id is in the same room. The gateway never sees the id in plain text as a conversation fact;
   the room name is an HMAC of the conversation and the id, with a server secret.
2. **Connect.** The app connects to LiveKit on its own origin (`/rtc`, relayed by the gateway) and
   installs the call key before joining (below). The camera and microphone start as set in
   Settings (`callsStartWithCamera`, `callsStartWithMic`); a video call starts with the camera on.
3. **Ring.** The starter sends an ordinary encrypted chat message with a control payload
   (`{ctl:'call', cd:{id, e:'start'}}`). Chat members who are online get it live and see a banner
   with Join and Decline. A ring is ignored when it is older than 60 s, when it arrives while
   catching up on history, when the chat is muted, when the chat is not accepted yet, or when the
   device is already in a call. The starter also leaves one visible line in the chat ("Alex started
   a call"). The starter's `end` message clears the ring.
4. **Hello.** Each joiner sends `{ctl:'call', cd:{id, e:'hello', dev}}`, where `dev` is the device id
   LiveKit knows it by. MLS authenticates the sender, so the others learn "this LiveKit identity is
   Alex's laptop" and can show a name. Without it, a participant would show as "Participant".
5. **Leave.** A participant who leaves closes its connection. The starter's leave also sends `end`.

Control messages are never shown as bubbles, never counted as unread, never in the chat list
preview and never archived (the same rules as receipts). They are normal encrypted messages on the
server, so the server cannot tell them from chat.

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
| Chat content of a ring or hello | Ciphertext only, like any message | No |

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

Calls are **staged but off** on the production home server. The SFU runs and the gateway is
configured for it, but the media ports are not reachable from the internet yet, so turning the
switch on now would show a call button that cannot connect.

Done on the home server, in the same compose file as the gateway:

- A `yappitron-livekit` service (`livekit/livekit-server:v1.14.0`, config from `deploy/home/livekit/livekit.yaml`).
  Its signalling port is only on the compose network. Its media ports, 7881/tcp and 7882/udp, are
  published on loopback only, for a tunnel client on the same host to reach.
- The SFU reads its own env file with just its key pair and `NODE_IP` (the VPS address). It does not
  get the gateway's env file, so it never sees the server secret, SMTP or database settings.
- The key pair is also in the gateway's env file, with `YAP_CALLS=off` and `YAP_LIVEKIT_INTERNAL`.
- Rehearsed on a throwaway gateway and database: with `YAP_CALLS=on` the gateway starts and joins
  the SFU's network, and a secret under 32 characters is refused at startup.
- Caddy in front of the gateway forwards the whole host, so `/rtc` needs no change there.

What is left, and cannot be done from the home server:

1. **VPS:** let the frp server expose remote ports 7881 (tcp) and 7882 (udp), and open both in the
   VPS firewall and in any cloud-level ingress rules.
2. **Tunnel client on the home server:** a frp client with the two proxies from the example above,
   pointing at `127.0.0.1:7881` and `127.0.0.1:7882`. Either add them to the existing client or run a
   separate one for this stack.
3. **Check from outside:** `7881/tcp` on the VPS should accept a connection, and a test call between
   two accounts on different networks should show video both ways.
4. **Switch on:** set `YAP_CALLS=on` in the gateway's env file and recreate only the gateway
   (`docker compose up -d --no-deps yappitron-gateway`). Switching off again is the same edit.

To undo the staging: restore the compose and env copies named `*.pre-calls-<timestamp>` next to the
originals, remove the `yappitron-livekit` container and its env file.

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

- **Groups of three in the browser suite are not run.** The client has no group creation yet
  (feature/groups); the group grid is covered by widget tests at both sizes.
- **The wrong-key case is not automated in the browser.** It needs a test hook that installs a wrong
  key on one side. The spike verified it (a wrong key forwards bytes, decodes no frames).
- A participant who is removed keeps hearing the call until the next epoch change (see above).
- Calls are not recorded, and nothing about them is persisted on the server.
