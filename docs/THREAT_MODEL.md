# Threat model (v1, draft)

## The server cannot see

- Message content and live-typing content (end-to-end encrypted).
- Passwords (OPAQUE: the server never receives them).
- Email addresses (only a keyed hash is stored).
- Message timestamps and senders (stored log keeps conversation id, sequence number, ciphertext only).
- **Call media, in any form.** Audio, video and screen share are encrypted by the clients with keys from the MLS group. The SFU and the gateway only forward or relay the ciphertext, and they never hold the keys.

## The server necessarily knows

- Usernames, and which accounts have accepted contact with each other.
- **Who has blocked whom.** A block is stored as a pair of account ids (and is removed when either account is deleted). The server therefore knows a person's full block list, though not when each block was made. The blocked person is not told they were blocked: a waiting request from them is declined, which looks like any other decline.
- Each account's privacy flags (`allow_requests`, `allow_groups`: `everyone` or `nobody`). They are stored in plain text because the server must enforce them.
- The size and version number of each account's synced settings (their content is sealed by the client under the history key, so the server cannot read it).
- Which devices are connected at a given moment (held in RAM, never persisted).
- Message sizes and the order in which ciphertexts arrive.
- That an attachment exists, its size, its conversation and uploading account. Not its content, name, type or dimensions.
- If a sender turns link previews on: the web address they preview, at that moment (not the recipient, nothing stored). Off by default; see [MEDIA.md](MEDIA.md).
- IP addresses of connecting clients, transiently. They are not logged.
- **Calls** (only when enabled; see the Calls section of [API.md](API.md)). The gateway knows, for each token it issues, the account, the device id, the conversation and the call id, so it knows who is in which call with whom. It relays the signalling in clear to itself (the SDP and ICE candidates, which include the clients' own addresses), so it sees what the SFU sees. It can refuse or drop calls; it cannot decrypt them.
- **Calls at the SFU** (the LiveKit server, on the home server). It sees, per room: the room name (an HMAC, unlinkable to the conversation without the server secret), the identity of every participant (their device id), when each one connected, and the IP address each one connects from. Media reaches it through the VPS's frp relay, so for media it most likely sees the tunnel client's local address rather than the person's (not verified). The relay itself, on the VPS, sees each client's IP address and the size and timing of the encrypted media packets, as any relay would. It never sees content or keys. **Its log is a gap:** the frp server on that VPS logs each new connection with the client's IP address and the time at its default log level (seen on 2026-12-17: `get a user connection [ip:port]` lines in the system journal, which is kept on disk). A media connection to the call port leaves such a line until that server's `log.level` is raised to `warn`. It sees the size and timing of media packets and when they are sent. It never sees content or keys. Its config logs at `warn` only; the one line it writes for a rejected token shows the method, path and error, not the token or the identity. Nothing about participants is persisted.

## On the device

- **Keys and history** are sealed with ChaCha20-Poly1305 under a random key. On Linux, Windows,
  macOS, Android and iOS that key lives in the platform keystore. **On the web there is no
  hardware keystore**: the key sits in the browser's storage next to the data, which only
  protects against casual access to the disk, not against malicious scripts or someone using
  the unlocked browser.
- **Web fonts**: the web build bundles CanvasKit and a base font, and serves the fonts for emoji
  and every other script (728 small Noto files, fetched one slice at a time on demand) from our
  own server (`scripts/fetch-web-fonts.sh`), so the page never contacts a third party. The strict
  CSP blocks everything else, and the end-to-end tests assert no third-party request is made.
  Native apps use the system fonts.

- **App lock PIN**: a casual lock, not encryption. Its hash is Argon2id (19 MiB, 2 passes, `KDF_SLOW`
  in [CORE_API.md](CORE_API.md)) over the PIN and a random salt, so each offline guess by someone
  who copies this device's storage costs time. A 4 to 6 digit PIN still has little entropy: the
  Argon2 cost slows guessing, it does not make a short PIN strong. Hashes from the earlier build
  (HKDF) still open the lock and are replaced on the next correct unlock.

## Disappearing messages

- The timer is agreed in the encrypted chat (a control message). The server sees only the log
  entries it prunes: `POST .../prune` deletes entries every device has acknowledged, and the
  server cannot tell an expiring message from any other.
- Expired messages are deleted from every device that holds them, and their archive rows are
  deleted. The server cannot see when a message expired.
- A device that is not online keeps the message until it next runs, and a message that is already
  past its time is dropped when the device reads it.
- Expiry is not forensic deletion: a message already read, copied or screenshotted stays where it
  is. Attachment files stay on the server until the sender expires them (see MEDIA.md).

## Multiple devices

- **Who can add a device.** Only an already-approved device of the same account can add a new
  one to a conversation (an MLS commit the server cannot forge). The server also cannot read the
  history key: it is sealed to the new device's link key by the approving device.
- **What the server could still try.** It could hand the approving device a *different* key
  package or link key than the new device really published. That is why both devices show the
  same short code (a hash of both keys) and the person must compare them. If they differ, nothing
  is approved. This protects against a malicious server, not against a person who approves
  without looking, or who approves a device they did not set up.
- **What an approved device can do.** Read everything, including history: approve only devices
  you control.
- **The history archive** holds every message ever read, sealed under the account's history key
  (the server cannot read it), kept forever. The server sees its size and sequence numbers.
- **The recovery key** unlocks history and signs out every other device. Whoever has it (plus
  the password) can take over the account's history, so it must be kept private. It is shown
  once and cannot be recovered. After a recovery, old chats are read-only on the new device.
- **Removing a device** signs it out and stops delivery, but it remains a member of existing
  encrypted chats until another member removes it (the app does not yet do that). Do not rely on
  removal to lock out a stolen device that someone holds together with network access to the
  encrypted traffic.
- **The server learns** how many devices an account has, their names, and when they were
  approved (not when: no timestamps are stored).

## Calls (client side)

See [CALLS.md](CALLS.md) for the flow.

- **Ring and join messages are ordinary encrypted messages.** A call start, end, or a joiner's device id travels through the chat log as a normal encrypted message. The server sees a message of the same size and timing as any other, and cannot tell it from chat.
- **Device ids reach the SFU.** Each participant's LiveKit identity is its device id. A joiner also tells the chat its device id inside an encrypted message, so the other members can match it to a username. The SFU does not learn usernames.
- **Keys change with the group.** Every membership change advances the MLS epoch, and an open call moves to the key of the new epoch (installed before the sender switches to it). A device added to the group can join calls from then on; a removed device cannot derive the new key.
- **A removed member keeps hearing the call only until the next epoch change.** Its last key still decodes frames until the group's next commit. It has no way to get a newer key after that, and its app ends the call on that device.
- **The SFU can see who is speaking.** Frame encryption does not cover the audio-level header extension, so the SFU sees speaking activity. This follows from the design; the browser suite does not test it.
- **Browser state.** A call's keys live only in memory for the length of the call. Nothing about a call is written to local storage, and a ring is never stored.

## Photos and location data (sent by the person, before encryption)

- **The web app redraws each photo before it is sent.** The browser decodes the photo, draws it on a
  canvas and encodes it again: JPEG at quality 0.85, or PNG when the picture has transparency. That
  drops every metadata block (location, camera and lens, capture times, comments, embedded thumbnails)
  and applies the picture's orientation. Standard scales the long edge to 2560 px; Original keeps the
  size (on the web it is scaled down only above about 16 million pixels, the largest canvas Safari can
  make). Only the re-encoded copy is encrypted and uploaded.
- **HEIC, HEIF, AVIF and TIFF photos** are converted the same way, whatever the quality setting. A photo
  the browser cannot read is not sent: the app says so, and nothing is uploaded.
- **The native apps** remove metadata from JPEG, PNG, WebP and GIF files by their bytes (see
  `strip_metadata.dart`). They refuse HEIC, HEIF, AVIF and TIFF, whose metadata they cannot remove.
- **The setting "Remove location and camera details from photos" still applies** on the native apps.
  Off, JPEG, PNG and WebP are sent unchanged there. On the web they are sent unchanged only at Original
  quality with the setting off; a photo that must be converted (HEIC and the like) is always converted,
  and a photo is still scaled on Standard quality.
- **Videos are not changed.** Any location data a video holds is sent as it is.
- **Diagnostics stay on the device.** The Diagnostics screen (Settings, About) keeps the last 50 events
  in memory, with a short code and a short message: never message text, file names, usernames,
  conversation ids or keys. Nothing is sent to the server.

## Known limits

- **Web client**: the server delivers the JavaScript, so a compromised server could ship malicious code. Mitigations: strict CSP, self-hosted assets, published source.
- **File sizes**: attachments are not padded, so a file's size is visible to the server and to anyone watching the network.
- **Traffic analysis**: timing and size of live-typing frames can leak information. Frames are padded to size buckets; timing is batched at 200 ms.
- **Third parties**: the SMTP relay sees recipient addresses and send times of verification emails. Push services (v0.2) will see that a notification was sent, not its content.
- **Calls: device ids are stable.** The SFU identity is the device id, so the same device is recognisable across calls and rooms. Per-call pseudonyms would prevent that and are not implemented. Room names are still unlinkable to conversations.
- **Calls: removal is not instant.** A token is valid for 10 minutes and the SFU keeps an open connection until it ends. The gateway issues new tokens only to joined members, so a removed member cannot rejoin, but one already in a call stays there until the call ends.
- **Calls: group size** is limited to 10 by the SFU. That limit is not yet tested with an 11th join.
- **No audit**: this code has not been independently reviewed.
