# Server API (v1: accounts, devices, messaging)

JSON over HTTPS. Binary fields are base64url (no padding). Errors are `{"error": "<message>"}`.
Rate limits return `429`. Password flows use OPAQUE (RFC 9807); the password never leaves the
client. Clients must lowercase/validate the username (`yap_proto::username::canonicalize`)
**before** using it as the OPAQUE client identifier. The OPAQUE server identifier is the
service domain, and the context string is `yappitron-v1`.

## Signup (email, then username + password)

| Step | Request | Response |
|---|---|---|
| 1 | `POST /api/v1/signup/request-code` `{email}` | `202` always (no account enumeration) |
| 2 | `POST /api/v1/signup/verify-code` `{email, code}` | `{ticket}` (valid 30 min, single use) |
| 3 | `POST /api/v1/signup/start` `{ticket, username, request}` | `{response}` (409 if username taken) |
| 4 | `POST /api/v1/signup/finish` `{ticket, username, upload}` | `201` |

`request` is the OPAQUE registration request, `upload` the client's finish message.
Codes are 6 digits, valid 10 minutes, and lock after 5 wrong attempts.

## Login

| Step | Request | Response |
|---|---|---|
| 1 | `POST /api/v1/login/start` `{username, request}` | `{login_id, response}` |
| 2 | `POST /api/v1/login/finish` `{login_id, finalization}` | `{session_token}` or `401` |

An unknown username gets a normal-looking `response`; the client simply fails to finish, so a
wrong password and a missing account are indistinguishable. `login_id` is single use and valid
for 2 minutes. Send the token as `Authorization: Bearer <token>`; sessions last 30 days.

## Password reset

Same shape as signup using `/api/v1/reset/{request-code,verify-code,start,finish}` (no `username`
field; the account is found through the verified email). `finish` returns `204` and signs out
every existing session. Encryption keys are unaffected.

## Devices and key packages

Every installation is a **device** and its own MLS member. After login the client registers a
device (first run) or attaches to the one it already has (later logins). A device is `approved`
(reads and sends), `pending` (waiting to be approved) or `revoked`. The **first device of an
account is approved automatically**; every later one starts `pending` and must be approved by an
approved device (see "Multiple devices"). Chat endpoints need a session bound to an *approved*
device (`403` otherwise); a pending device may only manage its key packages, ask to be approved,
and read its own status.

| Request | Response |
|---|---|
| `POST /api/v1/devices` `{name}` | `201 {device_id, status}`; binds this session |
| `POST /api/v1/devices/attach` `{device_id}` | `{device_id, status}`; `403` if the device was removed |
| `PUT /api/v1/devices/me/key-packages` `{key_packages:[b64]}` | `204` (max 100 per call, 200 stored) |
| `GET /api/v1/devices/me/key-packages/count` | `{count}` |
| `POST /api/v1/users/{username}/key-packages` | `{username, devices:[{device_id, key_package}]}` |

Taking key packages is limited to 120 calls per caller per hour (each call hands out one package
per device of the person asked for).

The last call hands out one key package from each of that user's devices, **exactly once**
(never the caller's own device). Use your own username to get your other devices.

## Multiple devices

Approving a new device is done by one of the account's approved devices, and the server never
holds a key that decrypts anything:

1. The new device (pending) publishes an X25519 *link key*: `POST /devices/me/link-request`.
   Both devices show a short **fingerprint** (a hash of the new device's MLS signature key and
   its link key). The person confirms the two screens match, which defeats a server that swapped
   either key.
2. The approving device adds the new device to **every conversation** (`POST
   /conversations/{id}/devices`, an MLS commit only an existing member can create) and then
   `POST /devices/{id}/approve` with a **bundle**: the account's history key sealed to the link
   key.
3. The new device collects the bundle, opens it, joins its Welcomes and imports the history
   archive.

| Request | Response |
|---|---|
| `GET /api/v1/devices` | `{devices:[{id,name,status,current}]}` (not revoked) |
| `GET /api/v1/devices/me` | `{device_id, status}` (works while pending) |
| `POST /api/v1/devices/me/link-request` `{link_pub}` | `204` (pending only; tells approved devices) |
| `GET /api/v1/devices/pending` | `{pending:[{device_id,name,link_pub}]}` (approved only) |
| `POST /api/v1/devices/{id}/key-package` | `{key_package}`: one package of another device of the SAME account (pending or approved) |
| `POST /api/v1/devices/{id}/approve` `{bundle}` | `204`; the device becomes approved |
| `GET` / `DELETE /api/v1/devices/me/bundle` | the sealed bundle, picked up once |
| `POST /api/v1/devices/{id}/revoke` | `204`; signs the device out, deletes its keys, memberships and sessions. The last approved device cannot be removed (`409`) |
| `POST /api/v1/conversations/{id}/devices` `{commit, welcome, recipients, base_seq}` | `{seq}`. `409 "conversation changed"` if another commit landed after `base_seq` (catch up and retry); `409 "already a member"` |

Pending devices are never handed out to people starting conversations, and cannot be added to a
conversation by anyone but an approved device of their own account.

## History archive and recovery

MLS forward secrecy means a new device cannot decrypt old messages. So every device also seals
each message it reads under the account's **history key** (never sent to the server) and uploads
it; a new device downloads the entries and decrypts them with the key from its bundle.

| Request | Response |
|---|---|
| `PUT /api/v1/archive/{conversation}` `{entries:[{seq,data}]}` | `204`; per account, duplicates ignored, max 100 per call |
| `GET /api/v1/archive/{conversation}?after=&limit=` | `{entries:[{seq,data}]}` |
| `DELETE /api/v1/archive/{conversation}` `{seqs:[n]}` | `204`; deletes only the caller's own entries for those seqs; 1-500 per call, `400` otherwise |
| `PUT /api/v1/account/keys` `{wrapped_hist_key, recovery_auth}` | `204`; the history key sealed under the **recovery key**, plus a token derived from it (only its hash is stored) |
| `GET /api/v1/account/keys` | `{wrapped_hist_key}` |
| `POST /api/v1/devices/me/recover` `{recovery_auth}` | `{wrapped_hist_key, revoked_devices}`. "I lost every device": makes THIS device the only approved device and signs out the rest. `403` for a wrong key; 5 tries per hour |

After a recovery the device is not a member of the account's existing encryption groups. Those
conversations stay readable (from the archive) but read-only; talking again means starting a new
conversation.

## Conversations and message requests

A conversation id is also the MLS group id (a UUID). It is either a **direct chat** (`kind: dm`,
two people) or a **group** (`kind: group`, up to 10 accounts, counting the creator). To start one
the creator takes key packages (every approved device of the people being added, and their own
other devices), builds the MLS group and a single Welcome, and posts it. Everyone added sees a
**message request** (`state: invited`) until they accept.

| Request | Response |
|---|---|
| `POST /api/v1/conversations` `{id, member, welcome, recipients}` | `201`: a direct chat (`kind: dm`) |
| `POST /api/v1/conversations` `{id, members:[username...], welcome, recipients}` | `201`: a group (`kind: group`) |
| `GET /api/v1/conversations` | `{conversations:[{id, state, kind, creator, last_seq, members:[{username,state}]}]}` |
| `POST /api/v1/conversations/{id}/accept` | `204` |
| `POST /api/v1/conversations/{id}/decline` | `204`; removes the request and its Welcomes |
| `POST /api/v1/conversations/{id}/leave` | `204`; see "Groups" |
| `POST /api/v1/conversations/{id}/members` `{username, commit, welcome, recipients, base_seq}` | `{seq}`; see "Groups" |
| `POST /api/v1/conversations/{id}/members/{username}/remove` `{commit, base_seq}` | `{seq}`; see "Groups" |
| `POST /api/v1/conversations/{id}/messages` `{kind, data, notify?}` | `{seq}` (`kind`: 0 commit, 1 message; `notify: true` allows a push for an ordinary message, default false) |
| `GET /api/v1/conversations/{id}/messages?after=&limit=` | `{messages:[{seq,kind,data}]}` |
| `POST /api/v1/conversations/{id}/ack` `{seq}` | `204` |
| `POST /api/v1/conversations/{id}/prune` `{upto_seq}` | `204`; disappearing messages, see below |
| `GET /api/v1/welcomes` | `{welcomes:[{id,conversation_id,join_seq,data}]}` |
| `DELETE /api/v1/welcomes/{id}` | `204` (after joining locally) |

Create (both shapes):

- Only ordinary messages may set `notify: true`; control messages never do. The server pushes only
  when the recipient has no live connection, has not muted the chat and has a subscription (see
  [PUSH.md](PUSH.md)).


- `member` (direct chat) or `members` (group, 2 to 9 other usernames, each once; yourself or an
  unknown username is refused). Send exactly one of the two: `400` otherwise.
- `recipients`: 1 to 100 approved devices. Each is one of the caller's other devices or a device of
  one of the people named, and every person named needs at least one. All recipients get the same
  Welcome.
- `kind` is `dm` or `group`; `creator` is the creator's username (`null` for direct chats and
  for groups whose creator has since deleted their account). The creator is `joined`; everyone else
  is `invited`.
- `403 "this person can't be added"` if someone named has set `allow_requests` (direct chat) or
  `allow_groups` (group) to `nobody`, or has blocked the caller. The same text for both reasons.
- Rate limit: 20 creations per account per hour.

Member states (`members[].state`, also in the `member` push): `joined`, `invited`, `declined`,
`left`, `removed`. The conversation list only shows yours if it is `joined` or `invited`.

- Until someone else has joined, the creator may send at most 5 messages, and live typing is not
  relayed. Once any other person has joined, the limit no longer applies.
- After a decline, the sender may not post. A direct chat is over when the other person declined,
  left or was removed. A group is over only when *every* other member declined, left or was removed.
  One decline in a group does not block the rest of it.
- Messages from a sender that is not `joined` are refused (`403`).
- The server assigns a gapless per-conversation sequence number and stores only
  `(conversation, seq, kind, ciphertext)`: **no sender and no timestamp**. Clients put the real
  time inside the encrypted payload. A sender does not receive its own message back; MLS also
  cannot decrypt a sender's own ciphertext, so the sender keeps the plaintext locally.

### Groups: membership changes

Membership changes are MLS commits in the log (kind 0), so they follow the same ordering rule as
adding devices: `base_seq` is the last sequence number the caller has applied. If a commit landed
after it, the request gets `409 "conversation changed; sync and retry"`: catch up (fetch messages,
apply the commits) and build the commit again. Anything else in the log does not matter (it does
not change the group). `409` conflicts are checked in this order: already in the state asked for,
then the base sequence. The caller must be `joined`.

- **Add** (`POST .../members`): any joined member adds one account. The account becomes `invited`
  (a `left`, `declined` or `removed` account is invited again). Its approved devices (`recipients`)
  each get a Welcome with `join_seq` = the commit's seq. Responses: `409 "already a member"`,
  `409 "this group is full"` (10 accounts joined or invited), `404` for a direct chat or unknown
  username, `403 "this person can't be added"`, `400` if a recipient is not an approved device of
  that person. Rate limit: 120 per account per hour. The commit goes to the members who were there
  (as `msg` kind 0), each new device gets `welcome`, and everyone there gets
  `member {s: "invited"}`.
- **Remove** (`POST .../members/{username}/remove`): the target becomes `removed`, its devices lose
  their cursors and Welcomes, and the commit is logged. Allowed when the caller is the creator
  (anyone, in any state), or any joined member when the target is `left` or `declined` (finishing
  its exit). `409 "already removed"` if it is already done (checked before anything else, so the
  second finisher learns it is over), `403` otherwise, `400` for yourself (use `leave`), `404`
  for someone who is not in the group. The remaining members get the commit; everyone, including the
  removed account's devices, gets `member {s: "removed"}`.
- **Leave** (`POST .../leave`): the caller's state becomes `left` (from `joined` or `invited`); its
  devices lose their cursors and Welcomes; everyone else gets `member {s: "left"}`. A creator can
  leave too. `404` if the caller is not in it. Their MLS leaves stay in the group until a remaining
  member removes them: clients do this when they see the event, and on start for any member shown
  as `left` or `declined`. Races resolve through `base_seq` and the `409`s above.
- **Decline** works the same as for direct chats and sends `member {s: "declined"}`.

## Privacy, blocks, settings and account

| Request | Response |
|---|---|
| `GET /api/v1/account/privacy` | `{allow_requests, allow_groups}`, each `everyone` or `nobody` |
| `PUT /api/v1/account/privacy` `{allow_requests, allow_groups}` | `204`; any other value is `400`. A new request (`allow_requests`) or group invitation (`allow_groups`) toward an account set to `nobody` is refused with `403 "this person can't be added"`, the same answer as for a block |
| `GET /api/v1/blocks` | `{blocked:[username]}` |
| `PUT /api/v1/blocks/{username}` | `204`, idempotent. `404` unknown user, `400` yourself or more than 500 blocks. Also declines every request you are waiting on from that account, exactly as `decline` does (the other side sees `declined`, the same as a decline) |
| `DELETE /api/v1/blocks/{username}` | `204`; `404` unknown user |
| `GET /api/v1/account/settings` | `{version, data}`; `data` is base64url, `null` with version 0 when nothing is stored |
| `PUT /api/v1/account/settings` `{version, data}` | `{version}` (the stored version plus one). `version` must be the one the client last saw, else `409 {"error":"settings changed","version":<current>,"data":<current>}`. `413` over 64 KB, `400` for bad or empty data |
| `DELETE /api/v1/account` `{username}` | `204`. `400 "type your username to confirm"` unless it is this account's own name (case does not matter); 3 attempts per hour |

- **Settings** are sealed by the client under the history key: the server keeps the ciphertext and
  a version, nothing else. Two devices writing at once cannot both win: the second one gets `409`.
- **Account deletion** removes the attachment files from disk first, then the account. Its
  sessions, devices, key packages, archive, blocks, settings and memberships go with it. Every
  other member of its conversations gets a live `member` `left` event, the account's live
  connections are closed, and a conversation that nobody is in any more is removed.
- **Prune** deletes application messages (kind 1) with `seq <= upto_seq` that every device cursor
  of the conversation has passed. Commits (kind 0) are never deleted, and nothing is deleted while
  any member is still a pending request, nor when no device has acknowledged anything. `403`
  unless the caller is a joined member.

## WebSocket (`/ws`)

JSON text frames. The first frame must be `{"t":"auth","token":"<session token>"}` within 5
seconds, from a session bound to a device (a pending device may connect to hear that it was
approved; it receives no conversation data).

| Direction | Frame |
|---|---|
| client -> server | `{"t":"typing","c":conv,"f":b64}`, `{"t":"ack","c":conv,"seq":n}`, `{"t":"ping"}` |
| server -> client | `{"t":"ready"}`, `{"t":"synced"}`, `{"t":"link_request","device_id","name"}`, `{"t":"approved"}`, `{"t":"revoked"}`, `{"t":"devices_changed"}`, `{"t":"msg","c","seq","k","d"}`, `{"t":"welcome","id","c","join_seq","d"}`, `{"t":"member","c","u","s"}` (`s` is `joined`, `invited`, `declined`, `left` or `removed`), `{"t":"typing","c","f"}`, `{"t":"pong"}` |

After `ready` the server replays everything the device has not acknowledged (welcomes and log
entries), then sends `synced`; everything after that is live. The replay can include the
device's own messages (a sender's cursor is not advanced past messages it has not acknowledged);
the core reports those as `own message` and clients skip them. Clients de-duplicate by sequence number and, if they see a gap, refetch over REST.
**Typing frames** are opaque ciphertext (version 2: signed by the sender's device, see
`docs/CORE_API.md`) relayed from RAM to the *joined* members' live connections, never to invited
ones: never stored, at most 20 per second per connection, at most 4 KB. They are dropped unless
the sender is a joined member of the conversation (so nothing goes out while a request is pending).
A `member` push is sent when a membership state changes; the devices of a member that left or was
removed stop receiving everything at once.

## Attachments and link previews

See [MEDIA.md](MEDIA.md) for the design.

- `PUT /api/v1/conversations/{id}/blobs` (raw encrypted bytes, `Content-Length` honest or not;
  the server enforces the cap while reading) -> `{id, size}`. 404 if attachments are off,
  403 if not a joined member / declined / over the pre-acceptance limit, 413 if too large or the
  account's quota is reached, 429 if uploading too fast.
- `GET /api/v1/blobs/{id}` -> the encrypted bytes. 404 for an unknown file *and* for one you may
  not see.
- `DELETE /api/v1/blobs/{id}` -> 204; only the uploader.
- `POST /api/v1/link-preview` `{url}` -> `{url, title, description, site, image?: {mime, data}}`
  (`data` base64url). 400 with a plain reason if the page cannot be previewed; 404 if disabled.

## Push notifications

Rules and payloads are in [PUSH.md](PUSH.md); what the push service learns is in
[THREAT_MODEL.md](THREAT_MODEL.md#push-notifications). Every route needs a session
(`401` without one).

| Request | Response |
|---|---|
| `GET /api/v1/push/config` | `{web: {vapid_public}, fcm: bool, apns_voip: bool}` (the VAPID key is generated on first start and sealed in the database under `YAP_SERVER_SECRET`) |
| `PUT /api/v1/push/subscription` `{kind:"web", endpoint, p256dh, auth, show_sender, muted}` | `204`; one subscription per device (upsert) |
| `PUT /api/v1/push/subscription` `{kind:"fcm", token, platform:"ios"\|"android", show_sender, muted}` | `204` (requires `YAP_FCM_PROJECT_ID` and `YAP_FCM_SERVICE_ACCOUNT_FILE` on the gateway) |
| `DELETE /api/v1/push/subscription` | `204` |
| `PUT /api/v1/push/voip` `{token, sandbox?, show_sender?}` | `204`; registers an iOS PushKit VoIP token for direct APNs HTTP/2 incoming calls (requires `YAP_APNS_*`) |
| `DELETE /api/v1/push/voip` | `204` |
| `PUT /api/v1/push/muted` `{muted:{conversationId: expiryMs}}` | `204`; `-1` means until turned off, at most 500 entries |

Web Push endpoints must be `https` and public (unless the development-only
`YAP_DEV_PUSH_ALLOW_HTTP=1` is set). A `404` or `410` from a browser push service, or
`UNREGISTERED` from FCM, removes the subscription. The VAPID key pair is lost if
`YAP_SERVER_SECRET` is lost, and every browser then has to subscribe again.

## Calls (LiveKit SFU, only when `YAP_CALLS=on`)

Group calls use a self-hosted LiveKit SFU that forwards media the clients have encrypted with keys
from their MLS group. The gateway mints the join tokens and proxies the SFU's signalling on its own
origin, so the web app's `connect-src 'self'` holds. Media goes straight to the SFU's UDP and TCP
ports. Operator setup: [deploy/home/README.md](../deploy/home/README.md). The verified LiveKit
behaviour: [CALLS.md](CALLS.md) ("Spike results").

- `GET /api/v1/calls/config` -> `{enabled, max_participants: 10}` (needs a session).
- `POST /api/v1/conversations/{id}/call` with `{call_id, video?}` -> `{token, room, identity, url}`.
  - `video` is an optional boolean (default `false`) carried into native incoming-call notifications so Lock Screen CallKit / Android `CallStyle` displays audio vs. video.
- `POST /api/v1/conversations/{id}/call/cancel` with `{call_id}` -> `204` (sends a silent/data `call_cancel` push so ringing devices stop immediately if the caller hangs up before anyone answers).
  - `call_id` is 16 to 32 random bytes, base64url. The caller picks it and the members share it
    inside the encrypted conversation. The gateway sees the random id in this token request, but
    it is never stored in the database.
  - `room` = base64url(HMAC-SHA256(a key derived from the server secret, conversation id || call_id)).
    Every member who uses the same `call_id` gets the same room. The SFU never sees a conversation
    id, and a room name cannot be linked to a conversation without the server secret.
  - `identity` = the caller's device id. `token` is an HS256 LiveKit access token: `iss` is
    `YAP_LIVEKIT_KEY`, `sub` is the identity, `nbf` now minus 10 s, `exp` now plus 10 min, and the
    grant is `video: {room, roomJoin: true, canPublish: true, canSubscribe: true,
    canPublishData: false}`. The token also carries `roomConfig: {name: room, metadata:
    "v1:<conversation tag>:<call_id>"}`, where the conversation tag is an HMAC of the conversation
    id under the LiveKit secret, so the SFU can store opaque room metadata without seeing the
    conversation id. No participant name or personal metadata is sent.
  - `url` is `"/"`, the origin root. The LiveKit SDK appends `/rtc/v1` (or `/rtc`) itself, so
    `"/rtc"` would make it request `/rtc/rtc/v1`.
  - 404 when calls are off. 401 without a session. 403 for a pending (unapproved) device, for a
    device that is not an MLS member of the conversation, and for an account that is only invited
    or has left. 400 for a bad body or `call_id`. 429 after 60 tokens per account per hour.
  - Room size is enforced by the SFU (`room.max_participants: 10`). That setting is not yet tested
    with an 11th join.
- `GET /rtc` and `GET /rtc/v1` (WebSocket), `GET /rtc/validate` and `GET /rtc/v1/validate`: the
  SFU's signalling, relayed to the same path upstream with the query string unchanged. The
  gateway does not read the token: web clients send it in the `access_token` query parameter,
  native clients as `Authorization: Bearer <token>`, and both are forwarded unchanged. A rejected upgrade or validation keeps the SFU's status and
  body (for example 401 or 403). Messages and frames are capped at 1 MiB. 404 when calls are off.
  `/rtc/v1` is the path the v1 SDK tries first.
- `GET /api/v1/conversations/{id}/call/active` -> `{call_id: "<id>"}` when a LiveKit room tagged
  for this conversation currently has participants, `{call_id: null}` when the SFU answered and none
  is active. It lets a device that left or missed the ring rejoin the same call instead of starting
  a second room. Needs a session and joined membership (`401` without one, `404` when calls are off,
  `403` for a non-member or unjoined device, `429` after 120 lookups per account per hour, `502`
  when the SFU cannot be reached; a `502` is never reported as "no active call"). The gateway
  queries LiveKit's `RoomService/ListRooms` with a 60-second token granted only `roomList`.
- Nothing about calls is persisted in the database. The token counters and mute/ring rate limits are
  in memory; active rooms are discovered from the SFU's room list (which keeps a room for the
  configured departure timeout after the last participant leaves, but empty rooms are ignored).

## Moderation, session logout, and legal / discovery routes

- `POST /api/v1/logout` -> `204` (revokes the current session token and closes its WebSocket).
- `POST /api/v1/reports` `{reason, target_username?, conversation_id?, message_seq?, details?, excerpt?}` -> `201 {id}` (rate-limited to 20 per account per hour; reasons: `harassment`, `hate`, `spam`, `ncii`, `csae`, `threats`, `other`). Atomically records a moderation report and event for 24-hour review. Blocking a user (`PUT /api/v1/blocks/{username}`) also atomically records an idempotent developer moderation event. Suspended accounts (`accounts.suspended_at IS NOT NULL`) receive `403`.
- `GET /privacy`, `GET /terms`, `GET /support`, `GET /delete-account`, `GET /child-safety` -> public HTML pages (no third-party assets or scripts).
- `GET /.well-known/apple-app-site-association`, `GET /.well-known/assetlinks.json` -> Universal Links and Android App Links JSON (populated when `YAP_APPLE_TEAM_ID` / `YAP_ANDROID_SHA256` are set).

## Other

- `GET /api/v1/me` -> `{username}` (needs a session)
- `GET /healthz` -> `ok`

## What the server stores

Per account: id, username, an HMAC of the email, the OPAQUE record, the two privacy flags, the list of accounts it has blocked (pairs of account ids: the server knows who blocked whom), and its synced settings as ciphertext with a version number. Per device: a label and
its pending key packages. Per conversation: members and the encrypted log. Per attachment: a random id, its conversation, the uploading account and its size (the encrypted file itself is on disk). No plaintext email,
no IP address, no creation/login/message timestamps, no message sender. Calls add nothing to this list: no call is recorded. See [THREAT_MODEL.md](THREAT_MODEL.md).
