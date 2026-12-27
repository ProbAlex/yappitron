// REST client for the Yappitron server (see docs/API.md). Binary fields are base64url without
// padding. No logging of requests or responses.

import 'dart:convert';
import 'dart:typed_data';

import 'package:http/http.dart' as http;

String b64e(List<int> bytes) => base64Url.encode(bytes).replaceAll('=', '');

Uint8List b64d(String s) => base64Url.decode(base64Url.normalize(s));

class ApiException implements Exception {
  ApiException(this.status, this.message, {this.cause});
  final int status;
  final String message;

  /// The underlying network error, for diagnostics (never shown to people).
  final Object? cause;

  bool get isUnauthorized => status == 401;

  @override
  String toString() => message;
}

class DeviceDto {
  DeviceDto({required this.id, required this.name, required this.status, required this.current});
  final String id;
  final String name;
  final String status;
  final bool current;
}

class PendingDeviceDto {
  PendingDeviceDto({required this.id, required this.name, required this.linkPub});
  final String id;
  final String name;
  final Uint8List linkPub;
}

class WelcomeDto {
  WelcomeDto({required this.id, required this.conversationId, required this.joinSeq, required this.data});
  final int id;
  final String conversationId;
  final int joinSeq;
  final Uint8List data;
}

class LogEntryDto {
  LogEntryDto({required this.seq, required this.kind, required this.data});
  final int seq;
  final int kind;
  final Uint8List data;
}

class ConversationDto {
  ConversationDto({
    required this.id,
    required this.state,
    required this.lastSeq,
    required this.members,
    this.kind = 'dm',
    this.creator,
  });
  final String id;
  final String state;
  final int lastSeq;
  final List<({String username, String state})> members;

  /// `dm` or `group`.
  final String kind;

  /// The creator's username (null for direct chats, and for groups whose creator deleted their
  /// account).
  final String? creator;
}

class LinkPreviewDto {
  LinkPreviewDto({required this.url, this.title, this.description, this.site, this.imageMime, this.imageBytes});
  final String url;
  final String? title;
  final String? description;
  final String? site;
  final String? imageMime;
  final Uint8List? imageBytes;
}

/// The result of a settings write: saved (with the new version), or refused because the copy on
/// the server is newer (its version and sealed data are handed back so this device can merge).
sealed class SettingsWrite {
  const SettingsWrite();
}

class SettingsSaved extends SettingsWrite {
  const SettingsSaved(this.version);
  final int version;
}

class SettingsConflict extends SettingsWrite {
  const SettingsConflict({required this.version, this.data});
  final int version;
  final Uint8List? data;
}

/// The result of fetching an account's encrypted avatar blob.
sealed class AvatarDownload {
  const AvatarDownload();
}

final class AvatarDownloaded extends AvatarDownload {
  const AvatarDownloaded({required this.version, required this.bytes, this.etag});
  final int version;
  final Uint8List bytes;
  final String? etag;
}

final class AvatarNotModified extends AvatarDownload {
  const AvatarNotModified({required this.version});
  final int version;
}

final class AvatarNotFound extends AvatarDownload {
  const AvatarNotFound();
}

class ApiClient {
  ApiClient(String baseUrl, {http.Client? client})
      : base = Uri.parse(baseUrl.endsWith('/') ? baseUrl.substring(0, baseUrl.length - 1) : baseUrl),
        _http = client ?? http.Client();

  final Uri base;
  final http.Client _http;

  /// Session token once logged in.
  String? token;

  /// The OPAQUE server identifier: the host the client actually talks to.
  String get serverId => base.host;

  Uri get webSocketUri => base.replace(
        scheme: base.scheme == 'https' ? 'wss' : 'ws',
        path: '/ws',
      );

  /// [retryOnConnectionError]: repeat once if the connection dies before any reply. Only for
  /// requests that are harmless to repeat. HTTP keep-alive can hand us a socket the server has
  /// just closed (a "Broken pipe"), and a retry opens a fresh one.
  Future<Map<String, dynamic>> _send(
    String method,
    String path, [
    Object? body,
    bool? retryOnConnectionError,
    Duration? timeout,
  ]) async {
    final retry = retryOnConnectionError ?? (method == 'GET' || method == 'PUT' || method == 'DELETE');
    try {
      return await _sendOnce(method, path, body, timeout: timeout);
    } on ApiException catch (e) {
      if (retry && e.status == 0 && e.cause != null) return _sendOnce(method, path, body, timeout: timeout);
      rethrow;
    }
  }

  Future<Map<String, dynamic>> _sendOnce(String method, String path, Object? body, {Duration? timeout}) async {
    final r = await _sendRaw(method, path, body, timeout: timeout);
    if (r.status >= 400) {
      throw ApiException(r.status, (r.json['error'] as String?) ?? 'Request failed (${r.status})');
    }
    return r.json;
  }

  static const _defaultTimeout = Duration(seconds: 30);
  static const _blobTimeout = Duration(seconds: 120);

  /// One request. Does not throw for HTTP error statuses (the caller reads the body); only a
  /// connection failure throws.
  Future<({int status, Map<String, dynamic> json})> _sendRaw(
    String method,
    String path,
    Object? body, {
    Duration? timeout,
  }) async {
    final limit = timeout ?? _defaultTimeout;
    final request = http.Request(method, base.replace(path: path.split('?').first, query: path.contains('?') ? path.split('?').last : null));
    request.headers['content-type'] = 'application/json';
    if (token != null) request.headers['authorization'] = 'Bearer $token';
    if (body != null) request.body = jsonEncode(body);
    final int status;
    final String text;
    try {
      final streamed = await _http.send(request).timeout(limit);
      status = streamed.statusCode;
      text = await streamed.stream.bytesToString().timeout(limit);
    } catch (e) {
      throw ApiException(0, 'Cannot reach the server', cause: e);
    }
    Map<String, dynamic> json = const {};
    if (text.isNotEmpty) {
      try {
        json = jsonDecode(text) as Map<String, dynamic>;
      } catch (_) {}
    }
    return (status: status, json: json);
  }

  // ----- attachments (encrypted files; see docs/MEDIA.md) -----

  /// Upload an already-encrypted file into a conversation. Returns the blob id.
  Future<String> uploadBlob(String conversationId, Uint8List sealed) async {
    for (var attempt = 0;; attempt++) {
      final request = http.Request('PUT', base.replace(path: '/api/v1/conversations/$conversationId/blobs'))
        ..bodyBytes = sealed;
      request.headers['content-type'] = 'application/octet-stream';
      if (token != null) request.headers['authorization'] = 'Bearer $token';
      final int status;
      final String text;
      try {
        final streamed = await _http.send(request).timeout(_blobTimeout);
        status = streamed.statusCode;
        text = await streamed.stream.bytesToString().timeout(_blobTimeout);
      } catch (e) {
        if (attempt == 0) continue; // stale keep-alive socket: retry once
        throw ApiException(0, 'Cannot reach the server', cause: e);
      }
      Map<String, dynamic> json = const {};
      try {
        json = jsonDecode(text) as Map<String, dynamic>;
      } catch (_) {}
      if (status >= 400) {
        throw ApiException(status, (json['error'] as String?) ?? 'Upload failed ($status)');
      }
      return json['id'] as String;
    }
  }

  /// Download an encrypted file (still encrypted).
  Future<Uint8List> downloadBlob(String id) async {
    for (var attempt = 0;; attempt++) {
      final request = http.Request('GET', base.replace(path: '/api/v1/blobs/$id'));
      if (token != null) request.headers['authorization'] = 'Bearer $token';
      try {
        final streamed = await _http.send(request).timeout(_blobTimeout);
        final bytes = await streamed.stream.toBytes().timeout(_blobTimeout);
        if (streamed.statusCode >= 400) {
          throw ApiException(streamed.statusCode, streamed.statusCode == 404 ? 'This file is no longer available' : 'Download failed (${streamed.statusCode})');
        }
        return bytes;
      } on ApiException {
        rethrow;
      } catch (e) {
        if (attempt == 0) continue; // a stale keep-alive connection: retry once
        throw ApiException(0, 'Cannot reach the server', cause: e);
      }
    }
  }

  Future<void> deleteBlob(String id) => _send('DELETE', '/api/v1/blobs/$id');

  // ----- encrypted profile avatars -----

  /// Upload this account's already-encrypted avatar blob. Returns the new monotonic server version.
  Future<int> putAvatar(Uint8List sealed) async {
    for (var attempt = 0;; attempt++) {
      final request = http.Request('PUT', base.replace(path: '/api/v1/account/avatar'))
        ..bodyBytes = sealed;
      request.headers['content-type'] = 'application/octet-stream';
      if (token != null) request.headers['authorization'] = 'Bearer $token';
      final int status;
      final String text;
      try {
        final streamed = await _http.send(request).timeout(_blobTimeout);
        status = streamed.statusCode;
        text = await streamed.stream.bytesToString().timeout(_blobTimeout);
      } catch (e) {
        if (attempt == 0) continue; // stale keep-alive socket: retry once
        throw ApiException(0, 'Cannot reach the server', cause: e);
      }
      Map<String, dynamic> json = const {};
      if (text.isNotEmpty) {
        try {
          json = jsonDecode(text) as Map<String, dynamic>;
        } catch (_) {}
      }
      if (status >= 400) {
        throw ApiException(status, (json['error'] as String?) ?? 'Avatar upload failed ($status)');
      }
      final version = json['version'];
      if (version is! int || version <= 0) {
        throw ApiException(status, 'Invalid avatar version from server');
      }
      return version;
    }
  }

  /// Remove this account's encrypted avatar blob from the server. Returns the server version (or 0).
  Future<int> deleteAvatar() async {
    final r = await _send('DELETE', '/api/v1/account/avatar');
    return (r['version'] as int?) ?? 0;
  }

  /// Download [username]'s encrypted avatar blob (still ciphertext). Supports conditional GET via
  /// [ifNoneMatch].
  Future<AvatarDownload> downloadAvatar(String username, {String? ifNoneMatch}) async {
    final path = '/api/v1/users/${Uri.encodeComponent(username)}/avatar';
    for (var attempt = 0;; attempt++) {
      final request = http.Request('GET', base.replace(path: path));
      if (token != null) request.headers['authorization'] = 'Bearer $token';
      if (ifNoneMatch != null && ifNoneMatch.isNotEmpty) {
        request.headers['if-none-match'] = ifNoneMatch;
      }
      try {
        final streamed = await _http.send(request).timeout(_blobTimeout);
        final status = streamed.statusCode;
        final version = int.tryParse(streamed.headers['x-avatar-version'] ?? '') ?? 0;
        if (status == 404) {
          await streamed.stream.drain<void>().timeout(_defaultTimeout);
          return const AvatarNotFound();
        }
        if (status == 304) {
          await streamed.stream.drain<void>().timeout(_defaultTimeout);
          return AvatarNotModified(version: version);
        }
        final bytes = await streamed.stream.toBytes().timeout(_blobTimeout);
        if (status >= 400) {
          throw ApiException(status, 'Avatar download failed ($status)');
        }
        return AvatarDownloaded(
          version: version,
          bytes: bytes,
          etag: streamed.headers['etag'],
        );
      } on ApiException {
        rethrow;
      } catch (e) {
        if (attempt == 0) continue; // stale keep-alive socket: retry once
        throw ApiException(0, 'Cannot reach the server', cause: e);
      }
    }
  }

  // ----- link previews -----

  /// Ask the gateway to fetch a page for a link-preview card. The gateway sees the address (and
  /// nothing about who it is for); see docs/MEDIA.md. Throws [ApiException] with a plain reason.
  Future<LinkPreviewDto> linkPreview(String url) async {
    final r = await _send('POST', '/api/v1/link-preview', {'url': url}, false);
    final img = r['image'];
    return LinkPreviewDto(
      url: r['url'] as String,
      title: r['title'] as String?,
      description: r['description'] as String?,
      site: r['site'] as String?,
      imageMime: img is Map ? img['mime'] as String : null,
      imageBytes: img is Map ? b64d(img['data'] as String) : null,
    );
  }

  // ----- signup / login / reset -----

  Future<void> requestCode(String purpose, String email) =>
      _send('POST', '/api/v1/$purpose/request-code', {'email': email});

  Future<String> verifyCode(String purpose, String email, String code) async =>
      (await _send('POST', '/api/v1/$purpose/verify-code', {'email': email, 'code': code}))['ticket'] as String;

  Future<Uint8List> registrationStart(String purpose, String ticket, Uint8List request, {String? username}) async {
    final r = await _send('POST', '/api/v1/$purpose/start', {
      'ticket': ticket,
      'request': b64e(request),
      'username': ?username,
    });
    return b64d(r['response'] as String);
  }

  Future<void> registrationFinish(String purpose, String ticket, Uint8List upload, {String? username}) =>
      _send('POST', '/api/v1/$purpose/finish', {
        'ticket': ticket,
        'upload': b64e(upload),
        'username': ?username,
      });

  /// Password reset: like registration, but the server also tells us the account's username
  /// (the OPAQUE client identifier), since the user only proved ownership of the email.
  Future<({Uint8List response, String username})> resetStart(String ticket, Uint8List request) async {
    final r = await _send('POST', '/api/v1/reset/start', {'ticket': ticket, 'request': b64e(request)});
    return (response: b64d(r['response'] as String), username: r['username'] as String);
  }

  Future<({String loginId, Uint8List response})> loginStart(String username, Uint8List request) async {
    final r = await _send('POST', '/api/v1/login/start', {'username': username, 'request': b64e(request)});
    return (loginId: r['login_id'] as String, response: b64d(r['response'] as String));
  }

  Future<String> loginFinish(String loginId, Uint8List finalization) async {
    final r = await _send('POST', '/api/v1/login/finish', {'login_id': loginId, 'finalization': b64e(finalization)});
    return r['session_token'] as String;
  }

  Future<String> me({Duration? timeout, bool? retry}) async =>
      (await _send('GET', '/api/v1/me', null, retry, timeout))['username'] as String;

  /// Revoke the current session on the server and close this device's WebSocket.
  Future<void> logout() => _send('POST', '/api/v1/logout', null, false);

  /// Submit a voluntary moderation report (see crates/yap-server/src/moderation.rs).
  Future<String> submitReport({
    required String reason,
    String? targetUsername,
    String? conversationId,
    int? messageSeq,
    String? details,
    String? excerpt,
  }) async {
    final r = await _send(
      'POST',
      '/api/v1/reports',
      {
        'reason': reason,
        if (targetUsername != null && targetUsername.isNotEmpty) 'target_username': targetUsername,
        if (conversationId != null && conversationId.isNotEmpty) 'conversation_id': conversationId,
        'message_seq': ?messageSeq,
        if (details != null && details.isNotEmpty) 'details': details,
        if (excerpt != null && excerpt.isNotEmpty) 'excerpt': excerpt,
      },
      false,
    );
    return (r['id'] as String?) ?? '';
  }

  // ----- devices -----

  /// Register this installation. The account's first device is `approved` straight away; later
  /// ones are `pending` until an approved device lets them in.
  Future<({String id, String status})> createDevice(String name) async {
    final r = await _send('POST', '/api/v1/devices', {'name': name});
    return (id: r['device_id'] as String, status: r['status'] as String);
  }

  /// Bind this session to the device this installation already has. Returns its status.
  Future<String> attachDevice(String deviceId) async =>
      (await _send('POST', '/api/v1/devices/attach', {'device_id': deviceId}))['status'] as String;

  Future<String> deviceStatus() async => (await _send('GET', '/api/v1/devices/me'))['status'] as String;

  Future<List<DeviceDto>> devices() async {
    final r = await _send('GET', '/api/v1/devices');
    return [
      for (final d in (r['devices'] as List).cast<Map<String, dynamic>>())
        DeviceDto(
            id: d['id'] as String,
            name: d['name'] as String,
            status: d['status'] as String,
            current: d['current'] as bool),
    ];
  }

  /// A pending device announces itself, with the key approvers should seal secrets to.
  Future<void> linkRequest(Uint8List linkPublic) =>
      _send('POST', '/api/v1/devices/me/link-request', {'link_pub': b64e(linkPublic)});

  Future<List<PendingDeviceDto>> pendingDevices() async {
    final r = await _send('GET', '/api/v1/devices/pending');
    return [
      for (final d in (r['pending'] as List).cast<Map<String, dynamic>>())
        PendingDeviceDto(id: d['device_id'] as String, name: d['name'] as String, linkPub: b64d(d['link_pub'] as String)),
    ];
  }

  /// One key package of another device of the same account (handed out once).
  Future<Uint8List> takeDeviceKeyPackage(String deviceId) async =>
      b64d((await _send('POST', '/api/v1/devices/$deviceId/key-package'))['key_package'] as String);

  Future<void> approveDevice(String deviceId, Uint8List bundle) =>
      _send('POST', '/api/v1/devices/$deviceId/approve', {'bundle': b64e(bundle)});

  /// Secrets an approving device sealed to this one, or null if none are waiting.
  Future<Uint8List?> bundle() async {
    try {
      return b64d((await _send('GET', '/api/v1/devices/me/bundle'))['bundle'] as String);
    } on ApiException catch (e) {
      if (e.status == 404) return null;
      rethrow;
    }
  }

  Future<void> deleteBundle() => _send('DELETE', '/api/v1/devices/me/bundle');

  Future<void> revokeDevice(String deviceId) => _send('POST', '/api/v1/devices/$deviceId/revoke');

  /// Add devices to an existing conversation with an MLS commit (for existing members) and one
  /// Welcome (for the new devices). A 409 "conversation changed" means someone else committed
  /// first: catch up and try again. Returns the commit's sequence number.
  Future<int> addDevices(String conversation,
          {required Uint8List commit,
          required Uint8List welcome,
          required List<String> recipients,
          required int baseSeq}) async =>
      (await _send('POST', '/api/v1/conversations/$conversation/devices', {
        'commit': b64e(commit),
        'welcome': b64e(welcome),
        'recipients': recipients,
        'base_seq': baseSeq,
      }))['seq'] as int;

  // ----- history archive and recovery -----

  Future<void> putArchive(String conversation, List<({int seq, Uint8List data})> entries) =>
      _send('PUT', '/api/v1/archive/$conversation', {
        'entries': [for (final e in entries) {'seq': e.seq, 'data': b64e(e.data)}],
      });

  Future<List<({int seq, Uint8List data})>> archive(String conversation, int after) async {
    final r = await _send('GET', '/api/v1/archive/$conversation?after=$after&limit=200');
    return [
      for (final e in (r['entries'] as List).cast<Map<String, dynamic>>())
        (seq: e['seq'] as int, data: b64d(e['data'] as String)),
    ];
  }

  /// Store the history key wrapped under the recovery key. Without [replace] this only creates
  /// the keys (409 if they already exist); with it, an existing recovery key is replaced.
  Future<void> putAccountKeys(
          {required Uint8List wrappedHistoryKey, required Uint8List recoveryAuth, bool replace = false}) =>
      _send('PUT', '/api/v1/account/keys', {
        'wrapped_hist_key': b64e(wrappedHistoryKey),
        'recovery_auth': b64e(recoveryAuth),
        'replace': replace,
      });

  /// The history key wrapped under the recovery key, or null if the account has none yet.
  Future<Uint8List?> accountKeys() async {
    try {
      return b64d((await _send('GET', '/api/v1/account/keys'))['wrapped_hist_key'] as String);
    } on ApiException catch (e) {
      if (e.status == 404) return null;
      rethrow;
    }
  }

  /// Prove possession of the recovery key. On success this device becomes the account's only
  /// approved device and the wrapped history key comes back.
  Future<Uint8List> recover(Uint8List recoveryAuth) async =>
      b64d((await _send('POST', '/api/v1/devices/me/recover', {'recovery_auth': b64e(recoveryAuth)}))['wrapped_hist_key'] as String);

  Future<void> putKeyPackages(List<Uint8List> packages) =>
      _send('PUT', '/api/v1/devices/me/key-packages', {'key_packages': packages.map(b64e).toList()});

  Future<int> keyPackageCount() async =>
      (await _send('GET', '/api/v1/devices/me/key-packages/count'))['count'] as int;

  /// One key package per device of [username], each handed out exactly once.
  Future<List<({String deviceId, Uint8List keyPackage})>> takeKeyPackages(String username) async {
    // Taking a package is safe to repeat (a spare one is merely used up).
    final r = await _send('POST', '/api/v1/users/${Uri.encodeComponent(username)}/key-packages', null, true);
    return [
      for (final d in (r['devices'] as List).cast<Map<String, dynamic>>())
        (deviceId: d['device_id'] as String, keyPackage: b64d(d['key_package'] as String)),
    ];
  }

  // ----- conversations -----

  Future<void> createConversation({
    required String id,
    required String member,
    required Uint8List welcome,
    required List<String> recipients,
  }) =>
      _send('POST', '/api/v1/conversations',
          {'id': id, 'member': member, 'welcome': b64e(welcome), 'recipients': recipients});

  /// A group of 2 to 9 other people (see docs/API.md). The welcome goes to every recipient device.
  Future<void> createGroup({
    required String id,
    required List<String> members,
    required Uint8List welcome,
    required List<String> recipients,
  }) =>
      _send('POST', '/api/v1/conversations',
          {'id': id, 'members': members, 'welcome': b64e(welcome), 'recipients': recipients});

  /// Add one account to a group with an MLS commit. Returns the commit's sequence number. A 409
  /// "conversation changed" means catch up and retry.
  Future<int> addMember(String conversation,
          {required String username,
          required Uint8List commit,
          required Uint8List welcome,
          required List<String> recipients,
          required int baseSeq}) async =>
      (await _send('POST', '/api/v1/conversations/$conversation/members', {
        'username': username,
        'commit': b64e(commit),
        'welcome': b64e(welcome),
        'recipients': recipients,
        'base_seq': baseSeq,
      }))['seq'] as int;

  /// Remove a departed (or, for the creator, any) member with an MLS Remove commit. 409 "already
  /// removed" means someone else finished it already.
  Future<int> removeMember(String conversation,
          {required String username, required Uint8List commit, required int baseSeq}) async =>
      (await _send('POST', '/api/v1/conversations/$conversation/members/${Uri.encodeComponent(username)}/remove', {
        'commit': b64e(commit),
        'base_seq': baseSeq,
      }))['seq'] as int;

  /// Leave a group (its state becomes `left` for everyone).
  Future<void> leave(String conversation) => _send('POST', '/api/v1/conversations/$conversation/leave');

  Future<List<ConversationDto>> conversations() async {
    final r = await _send('GET', '/api/v1/conversations');
    return [
      for (final c in (r['conversations'] as List).cast<Map<String, dynamic>>())
        ConversationDto(
          id: c['id'] as String,
          state: c['state'] as String,
          lastSeq: c['last_seq'] as int,
          kind: (c['kind'] as String?) ?? 'dm',
          creator: c['creator'] as String?,
          members: [
            for (final m in (c['members'] as List).cast<Map<String, dynamic>>())
              (username: m['username'] as String, state: m['state'] as String),
          ],
        ),
    ];
  }

  Future<void> accept(String id) => _send('POST', '/api/v1/conversations/$id/accept');

  Future<void> decline(String id) => _send('POST', '/api/v1/conversations/$id/decline');

  // ----- calls (only when the server runs them; see docs/API.md) -----

  /// `{enabled, max_participants}`. A 404 means calls are off on this server.
  Future<Map<String, dynamic>> callsConfig() => _send('GET', '/api/v1/calls/config');

  /// A join token for one call. Everyone who uses the same [callId] is in the same room.
  Future<({String token, String url})> callToken(String conversationId, String callId, {bool video = false}) async {
    final j = await _send('POST', '/api/v1/conversations/$conversationId/call', {
      'call_id': callId,
      if (video) 'video': true,
    });
    return (token: j['token'] as String, url: j['url'] as String);
  }

  /// Alias for [callToken] matching `POST /api/v1/conversations/{id}/call`.
  Future<({String token, String url})> startCall(String conversationId, String callId, {bool video = false}) =>
      callToken(conversationId, callId, video: video);

  /// Dismiss a ringing call on offline devices (`POST /api/v1/conversations/{id}/call/cancel`).
  Future<void> cancelCall(String conversationId, String callId) =>
      _send('POST', '/api/v1/conversations/$conversationId/call/cancel', {'call_id': callId});

  /// The call id of the active call in [conversationId], or null when the SFU answered and no
  /// call is active. A 502 means the gateway could not check with the SFU; callers must not treat
  /// that as "no call".
  Future<String?> callActive(String conversationId) async {
    final j = await _send('GET', '/api/v1/conversations/$conversationId/call/active');
    final id = j['call_id'];
    return id is String && id.isNotEmpty ? id : null;
  }

  /// [notify]: the server may push to the other people's devices. Only ordinary messages set it.
  /// [baseSeq]: when set, the server verifies the conversation has not advanced past [baseSeq]
  /// (or returns 409 "conversation changed" so the sender catches up and re-encrypts under the new epoch).
  Future<int> postMessage(
    String id,
    int kind,
    Uint8List data, {
    bool notify = false,
    int? baseSeq,
  }) async =>
      (await _send('POST', '/api/v1/conversations/$id/messages', {
        'kind': kind,
        'data': b64e(data),
        if (notify) 'notify': true,
        'base_seq': ?baseSeq,
      }))['seq'] as int;

  Future<List<LogEntryDto>> messages(String id, int after) async {
    final r = await _send('GET', '/api/v1/conversations/$id/messages?after=$after&limit=200');
    return [
      for (final m in (r['messages'] as List).cast<Map<String, dynamic>>())
        LogEntryDto(seq: m['seq'] as int, kind: m['kind'] as int, data: b64d(m['data'] as String)),
    ];
  }

  Future<void> ack(String id, int seq) => _send('POST', '/api/v1/conversations/$id/ack', {'seq': seq});

  Future<List<WelcomeDto>> welcomes() async {
    final r = await _send('GET', '/api/v1/welcomes');
    return [
      for (final w in (r['welcomes'] as List).cast<Map<String, dynamic>>())
        WelcomeDto(
          id: w['id'] as int,
          conversationId: w['conversation_id'] as String,
          joinSeq: w['join_seq'] as int,
          data: b64d(w['data'] as String),
        ),
    ];
  }

  Future<void> deleteWelcome(int id) => _send('DELETE', '/api/v1/welcomes/$id');

  // ----- privacy, blocks, synced settings, account (see docs/API.md) -----

  Future<({String allowRequests, String allowGroups})> getPrivacy() async {
    final r = await _send('GET', '/api/v1/account/privacy');
    return (allowRequests: r['allow_requests'] as String, allowGroups: r['allow_groups'] as String);
  }

  /// Values are `everyone` or `nobody`. The server refuses anything else with `400`.
  Future<void> putPrivacy({required String allowRequests, required String allowGroups}) =>
      _send('PUT', '/api/v1/account/privacy', {'allow_requests': allowRequests, 'allow_groups': allowGroups});

  Future<List<String>> blocks() async {
    final r = await _send('GET', '/api/v1/blocks');
    return [for (final u in (r['blocked'] as List).cast<String>()) u];
  }

  /// Idempotent. Also declines any request this account is waiting on from [username].
  Future<void> block(String username) => _send('PUT', '/api/v1/blocks/${Uri.encodeComponent(username)}');

  Future<void> unblock(String username) => _send('DELETE', '/api/v1/blocks/${Uri.encodeComponent(username)}');

  /// Whether [username] (an exact match) can be contacted by this account. Returns the canonical
  /// name, or null on a 404: a missing name, one that does not take this contact, one that has
  /// blocked this account, or this account itself. [forGroup] asks about group invitations.
  Future<String?> lookupUser(String username, {bool forGroup = false}) async {
    final query = forGroup ? '?for=group' : '';
    try {
      final r = await _send('GET', '/api/v1/users/${Uri.encodeComponent(username)}$query');
      return r['username'] as String;
    } on ApiException catch (e) {
      if (e.status == 404) return null;
      rethrow;
    }
  }

  /// The synced settings: `data` is the sealed blob, or null with version 0 when none is stored.
  Future<({int version, Uint8List? data})> getSettings() async {
    final r = await _send('GET', '/api/v1/account/settings');
    final d = r['data'];
    return (version: r['version'] as int, data: d is String ? b64d(d) : null);
  }

  /// Writes [data] if [version] is still the stored one. A stale version is not an error: it comes
  /// back as [SettingsConflict] with the current copy (HTTP 409). Other failures throw.
  Future<SettingsWrite> putSettings({required int version, required Uint8List data}) async {
    final body = {'version': version, 'data': b64e(data)};
    ({int status, Map<String, dynamic> json}) r;
    try {
      r = await _sendRaw('PUT', '/api/v1/account/settings', body);
    } on ApiException catch (e) {
      if (e.status == 0 && e.cause != null) {
        r = await _sendRaw('PUT', '/api/v1/account/settings', body);
      } else {
        rethrow;
      }
    }
    final status = r.status;
    final json = r.json;
    if (status == 409) {
      final d = json['data'];
      return SettingsConflict(version: json['version'] as int, data: d is String ? b64d(d) : null);
    }
    if (status >= 400) {
      throw ApiException(status, (json['error'] as String?) ?? 'Request failed ($status)');
    }
    return SettingsSaved(json['version'] as int);
  }

  /// Deletes the account. [typedUsername] must be this account's name (the server checks).
  /// Not retried: a repeat after a lost reply would only fail with 401.
  Future<void> deleteAccount(String typedUsername) =>
      _send('DELETE', '/api/v1/account', {'username': typedUsername}, false);

  /// Disappearing messages: drop application messages up to [uptoSeq] that every member has
  /// acknowledged. Commits are never dropped.
  Future<void> prune(String conversation, int uptoSeq) =>
      _send('POST', '/api/v1/conversations/$conversation/prune', {'upto_seq': uptoSeq});

  /// Remove this account's own archive entries for [seqs] (1 to 500 per call).
  Future<void> deleteArchive(String conversation, List<int> seqs) =>
      _send('DELETE', '/api/v1/archive/$conversation', {'seqs': seqs});

  /// Remove ALL of this account's archive entries for [conversation] in one call.
  Future<void> deleteArchiveAll(String conversation) =>
      _send('DELETE', '/api/v1/archive/$conversation', {'all': true});

  // ----- push notifications (docs/PUSH.md; the server side is crates/yap-server/src/push) -----

  /// The public VAPID key (web) and whether native push / APNs VoIP are on:
  /// `{web: {vapid_public}|null, fcm: bool, apns_voip: bool}`.
  Future<Map<String, dynamic>> pushConfig() => _send('GET', '/api/v1/push/config');

  /// This device's subscription, replacing any earlier one. [body] is built by pushSubscriptionBody.
  Future<void> putPushSubscription(Map<String, Object?> body) => _send('PUT', '/api/v1/push/subscription', body);

  Future<void> deletePushSubscription() => _send('DELETE', '/api/v1/push/subscription');

  /// Register or update this iOS device's PushKit VoIP token (`PUT /api/v1/push/voip`).
  Future<void> putVoipPush({
    required String token,
    required bool sandbox,
    required bool showSender,
    Map<String, int>? muted,
  }) =>
      _send('PUT', '/api/v1/push/voip', {
        'token': token,
        'sandbox': sandbox,
        'show_sender': showSender,
        'muted': ?muted,
      });

  /// Remove this iOS device's PushKit VoIP token (`DELETE /api/v1/push/voip`).
  Future<void> deleteVoipPush() => _send('DELETE', '/api/v1/push/voip');

  /// This device's muted chats: conversation id to the mute's end (epoch ms), or -1 for until off.
  Future<void> putPushMuted(Map<String, int> muted) => _send('PUT', '/api/v1/push/muted', {'muted': muted});

  void close() => _http.close();
}
