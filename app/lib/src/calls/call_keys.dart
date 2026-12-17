// Call keys and call ids: pure functions, no network and no media.
//
// Every call is encrypted with one key per MLS epoch. The key is exported from the conversation's
// group state (identical for every member, unobtainable for anyone removed from the group) and
// bound to the call id, so two calls in the same epoch use different keys.

import 'dart:convert';
import 'dart:typed_data';

import '../core/yap_core.dart';
import '../data/local_store.dart';

/// Label of the MLS exporter for call keys. Changing it changes every call key.
const callKeyLabel = 'yappitron call v1';

/// Bytes of a call key (AES-256 in LiveKit's frame encryption).
const callKeyLength = 32;

/// LiveKit's key ring holds 16 slots; a key lives at `epoch % 16`.
const callKeyRingSize = 16;

/// The 16 to 32 bytes the server accepts as a call id, as base64url without padding.
const callIdMinBytes = 16;
const callIdMaxBytes = 32;

/// Key ring slot for an MLS epoch.
int callKeyIndex(int epoch) => epoch % callKeyRingSize;

/// A new random call id (16 bytes, base64url without padding).
String newCallId() => encodeCallId(randomBytes(callIdMinBytes));

String encodeCallId(Uint8List bytes) => base64Url.encode(bytes).replaceAll('=', '');

/// The raw bytes of a call id, or null when it is malformed (a peer's message is untrusted input).
Uint8List? decodeCallId(Object? id) {
  if (id is! String || id.isEmpty || id.length > 64) return null;
  try {
    final bytes = base64Url.decode(base64Url.normalize(id));
    if (bytes.length < callIdMinBytes || bytes.length > callIdMaxBytes) return null;
    return Uint8List.fromList(bytes);
  } on FormatException {
    return null;
  }
}

/// The 32-byte key for [epoch] of the group [groupId] (a conversation's UUID bytes) and [callId].
/// Throws [CoreException] when this device is no longer a member of the group.
Uint8List deriveCallKey(YapCore core, int device, Uint8List groupId, Uint8List callId) =>
    core.convExportSecret(device, groupId, callKeyLabel, callId, callKeyLength);
