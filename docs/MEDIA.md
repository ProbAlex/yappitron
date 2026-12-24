# Photos, videos, files and link previews

Everything here keeps the rule of the whole project: **the server must not be able to read
what people send.** Two mechanisms: encrypted attachments, and sender-built link previews.

## Attachments

1. The sender's app encrypts each file on the device under a fresh random 32-byte key
   (`yap_core::blob`, ChaCha20-Poly1305 in 64 KiB chunks, STREAM-style nonces, so a file cannot
   be truncated, reordered or extended without detection).
2. It uploads only the ciphertext: `PUT /api/v1/conversations/{id}/blobs`. The server stores it
   under a random id and returns that id.
3. The message, which is MLS-encrypted like any other, carries `{id, key, name, type, size,
   width, height}`. Only the two people in the chat (and their devices) get the key.
4. The recipient downloads `GET /api/v1/blobs/{id}`, decrypts with the key from the message, and
   shows it. A changed or corrupted file fails to open instead of being displayed.

The message payload becomes `{"v":2, "ts", "body", "att":[...], "pv":[...]}`; v1 messages (text
only) keep working, and unknown fields are ignored.

**What the server can see:** that a file of N bytes exists, which conversation it belongs to,
and which account uploaded it. **What it cannot see:** the content, the file name, the type, the
dimensions, or any timestamp (none is stored).

**History and new devices.** Attachment details (including the key) are part of the message
record, so they flow into the encrypted history archive like text does: a device added later can
open files sent before it existed, as long as the file is still on the server.

**Storage.** Files live on disk under `YAP_BLOB_DIR` (production: a dataset on the NAS), not in
Postgres. The database holds a small row per file (conversation, uploader, size).

**Limits** (server-enforced, configurable): 100 MB per file (`YAP_MAX_BLOB_MB`), 20 GB per
account (`YAP_BLOB_QUOTA_GB`), 120 uploads per 10 minutes per account. Until the other person
accepts a message request, the sender may upload at most 5 files; nothing can be uploaded to a
declined conversation. Only joined members can upload, members can download, and only the
uploader can delete. An unknown file and a file you may not see give the same answer.

**Display.** Each attachment is shown by its kind, which is decided from its **file name** (the
last extension), never from the sender's claimed type alone. `evil.md.exe` is an executable and
is shown as a file. The sender's type only helps for names with no extension at all, and then
only for images, video and `text/*`. Everything is checked against its bytes before it is shown.

| Kind | How it is shown |
|---|---|
| Photo (png, jpg, gif, webp, bmp, avif, heic) | Inline. Single photo, or a grid. Tap opens a viewer. |
| Video (mp4, m4v, webm, mov, mkv, avi, ogv) | Inline player with a poster frame. Plays only when asked. |
| Markdown (`.md`, `.markdown`) | A preview card with a scrolling pane, and a full-screen reader. |
| Text (txt, log, json, csv, code and config names) | Monospace preview in the same kind of card. |
| Voice message (audio attachment with `kd: "voice"`, `du` and `pk`) | A voice bubble: play/pause, waveform scrubbing, 1x/1.5x/2x speed, an unplayed dot, and auto-play of the next unplayed voice message. |
| Anything else (including SVG, PDF, audio, archives) | A file card: icon, name, size. Tap saves it. |

**What loads by itself** is a device setting (not synced; see `DeviceSettings` in
`app/lib/src/state/settings_device.dart`). Defaults: photos up to 25 MB load by themselves; videos
do not; other files, and text and Markdown previews, up to 10 MB do. Anything over the rule shows
a card "Tap to download (4.2 MB)"; a tap loads it. A video that is downloaded still waits for a tap
to play. Nothing is ever played by itself. The rules are shown in Settings, Chats and media.

**Photos.** The frame is reserved from the stored width and height before the bytes arrive, so the
list does not jump. A single photo is at most `min(75% of the chat column, 420 dp)` wide, is never
drawn larger than its own pixel size, and is capped at 520 dp tall (the width gives way, the
picture is not cropped). Without a stored size the frame is 4:3. Two photos sit side by side,
three are one large and two small, four or more are a 2x2 grid, and a fifth or sixth photo shows
as a "+N" count on the fourth tile. A message can carry several photos at once (the picker allows several files); they go out as
one message and show as the grid. Photos are decoded at the size they are drawn (times the
screen density), so a huge original does not cost its full size in memory on screen. The viewer
decodes at about twice the screen width.

**Photo metadata.** With "Remove location and camera details from photos" on (the default), the
sender's app removes metadata from a photo before encrypting it (`app/lib/src/state/strip_metadata.dart`,
pure Dart, bytes in and bytes out, nothing re-encoded, so the pixels and the size stay):

- JPEG: EXIF (GPS, camera, times, thumbnail) and XMP are dropped; comments and other application
  segments too. The ICC colour profile (APP2), the JFIF header (APP0) and the Adobe marker (APP14,
  which CMYK files need for their colours) are kept. The EXIF orientation is kept: when it is not 1,
  a minimal EXIF block with only that tag is written.
- PNG: text (tEXt, zTXt, iTXt), EXIF (eXIf) and time chunks are dropped; the colour chunks and
  animation chunks stay. An EXIF orientation in a PNG is dropped (the app does not use it).
- WebP: EXIF is cut to the orientation tag, XMP is dropped, and the VP8X flags and sizes are fixed.
- GIF: comments and application extensions other than the NETSCAPE loop count are dropped.
- Anything else, including every video, is sent unchanged. **Videos are not stripped yet**: their
  location and device data go out as they are. Unreadable photos are sent unchanged too.

A photo that changed is measured again, so its stored width and height stay right. The setting is
device-independent (synced with the other settings) and only changes what this person sends.

**Viewer.** Full screen. Pinch to zoom, double-tap to zoom in around the tapped point (double-tap
again to return), swipe to move between the photos of the message (arrow keys and buttons on a wide
window). When a photo is zoomed in, swiping pans it instead of turning the page. Save and close are
in the top bar; Escape closes.

**Disappearing messages.** When a timer is on, the sender's app removes the attachments it sent
(`DELETE /api/v1/blobs/{id}`, uploader only) as the message expires. Receivers only drop their cached
copy: the API has no way for a receiver to delete a file it did not upload. So an encrypted file
stays on the server until the sender's device has expired it (or the conversation is deleted, or
the account is deleted). If the sender never comes back, the file stays. Nothing else about it is kept.

**Video.** Nothing plays by itself, and nothing plays with sound until the person taps play. The
frame is 16:9 until the video is known. Controls: play and pause, a seek bar with the time, mute,
and full screen (the same controller, in a full-screen dialog). The decrypted bytes are kept only
while the video is loaded: on the web they become a `Blob` read through a `blob:` URL (revoked on
release); on the phone and desktop platforms that play inline they are written to a temporary
folder that is deleted when the video is released. Names from messages are reduced to their last
path part before they touch the disk.

**Text and Markdown.** With "Format Markdown files" off (Settings, Chats), a `.md` file is shown as plain text, like
a `.txt` file. The first 200 KB of a file is shown, and the card says so when the file is
longer. A file is shown as text only if its bytes are text: a NUL byte, or bytes that are not
valid UTF-8, means it is shown as a plain file. The cut never splits a character. JSON is
pretty-printed when the whole file is shown and parses. Plain text is selectable and scrolls
sideways for long lines. Monospace text uses Liberation Mono (SIL Open Font License), bundled with
the app, so the web build never fetches a font from elsewhere. Markdown uses GitHub-style rules: headings, lists, task lists, code
blocks (monospace, scroll sideways), tables, block quotes, and links. A link opens only after the
confirmation sheet shows its real address (unless "Ask before opening links" is off in settings),
and only if it is a web address (http or https, no credentials). Pictures inside Markdown are never fetched: they show as a placeholder with the
host name, so the other site cannot learn who is reading. A Markdown card is at most 320 dp tall on a
phone and 420 dp on a wide window, with a soft fade at its bottom when more is below. A short
plain-text file gets a card only as tall as its lines.

**Files.** Icon by kind, the name (shortened in the middle when it does not fit, so the extension
stays visible), the size, and a tap to save.

## Links

- Links in messages are tappable (http and https only; links containing credentials are
  ignored). Tapping shows the real destination and asks before opening.
- **Link previews** (the card with title, summary and picture) are **off by default**. The server
  cannot read messages, so it cannot find links itself. When the sender turns the setting on, the
  sender's app asks the gateway to fetch the page (`POST /api/v1/link-preview`), builds the card,
  and sends it inside the encrypted message. The card's picture is uploaded as an encrypted
  attachment, so the recipient loads it from our server.

  What this costs: **the server sees the address being previewed** (not who it goes to, and it
  stores and logs nothing). What it buys: the recipient never contacts the website, so the site
  cannot learn their address or that they read the message. The app explains this before the
  setting can be turned on. The server side can be disabled with `YAP_LINK_PREVIEWS=off`.
- **The fetcher is hardened against server-side request forgery**, since it fetches addresses
  chosen by strangers: only http/https on ports 80/443, no credentials, names resolved by our own
  resolver that drops every non-public address (private ranges, loopback, link-local, cloud
  metadata, carrier NAT, IPv6 unique-local, NAT64/6to4), IP literals checked directly (including
  decimal/hex/octal spellings), every redirect re-checked (3 at most), 6 s timeout, 512 KB page
  and 600 KB picture caps, HTML only, no SVG pictures, no cookies or credentials sent, 30
  previews per 10 minutes per account. Tests cover each of these, including that the real
  fetcher refuses a live server on localhost and the LAN address of the NAS.
- Preview text is displayed as text, never interpreted as markup.
- **Display.** A link in a message is tappable and its domain is bold, so the place it goes is
  easy to see. A card (picture, site name with a globe icon, title on at most two lines, one line
  of description) is shown as its own block under the text, on the same side as the message. Tap
  opens the link after the confirmation. Long press copies the link. While the sender's app is
  building a card, a small chip above the composer shows the site, with a button to send the
  message without the card. Pictures in cards are the encrypted copies on our server, shown at
  their own size, so nothing is fetched from the linked site.

## Platform support

| Platform | Photos, Markdown, text, files | Video |
|---|---|---|
| Web (tested in Chromium) | yes | inline, from a `blob:` URL |
| Android, iOS, macOS | yes (code written, not built on the dev machine) | inline, through `video_player` |
| Linux, Windows | yes | **not inline.** `video_player` has no implementation there, so the play button saves the video to a temporary file and opens it in the system's video player. The file stays in the temporary folder until the system clears it. |

Limitation on Linux and Windows: the video card looks the same, but the video plays in another
program, not in the chat.

Verified on the dev machine: the web build, in Chromium at phone 390x844 and desktop 1280x800
(end-to-end spec and screenshots), and the unit and widget tests (Dart VM, no browser). The Linux
desktop build was not run. Android, iOS, macOS and Windows are written but not built here.

## Tests

- `app/test/media/`: classification (including `evil.md.exe`), text preview truncation and the
  binary guard, image frame maths at several widths, grid layouts for 1 to 6 photos, middle
  shortening of names, the Markdown pane's height cap and scrolling, link card and its tap and
  copy behaviour.
- `e2e/tests/media.spec.ts`: Alice sends a photo, a video, a Markdown file, a text file and a
  message with a link (her previews are on, and the page is served from a loopback test server);
  Bob sees each one through the accessibility tree, plays the video, and screenshots are saved to
  `e2e/screenshots/` (git-ignored) at 390x844 and 1280x800. The test fixtures are in
  `e2e/fixtures/`. The WebM was recorded from a canvas in Chromium (no ffmpeg with the needed
  input formats is installed here).

## Not built yet

Inline playback for ordinary audio files, image thumbnails in the message (the full photo is
downloaded and then decoded at the displayed size), streaming upload/download for very large
files (the file format already supports it), drag and drop, caption editing after sending,
deleting a single sent file from a multi-file message, cleanup of files whose message failed to
send after a crash, and deleting files when an account is removed.

Chosen and pasted files stage on the message bar before sending (paste is web-only). On the web,
pasting images, GIFs, videos and arbitrary files works through the browser clipboard; the file's
MIME type and bytes decide its kind and safe name when the clipboard gives none. Native camera
capture and gallery/file pickers are wired for the platforms described in the table above.
