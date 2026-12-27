// The WebSocket connection: live messages, welcomes and the live-typing relay. Reconnects with
// backoff; after every (re)connect the server replays anything not yet acknowledged.

import 'dart:async';
import 'dart:convert';

import 'package:web_socket_channel/web_socket_channel.dart';

enum RealtimeStatus { connecting, online, offline }

class Realtime {
  Realtime(this._uri, this._token);

  final Uri _uri;
  final String _token;

  static const _connectTimeout = Duration(seconds: 15);
  static const _pingInterval = Duration(seconds: 25);
  static const _pongDeadline = Duration(seconds: 10);

  final _events = StreamController<Map<String, dynamic>>.broadcast();
  final _status = StreamController<RealtimeStatus>.broadcast();
  WebSocketChannel? _channel;
  bool _authed = false;
  bool _closed = false;
  bool _suspended = false;
  int _attempt = 0;
  Timer? _retry;
  Timer? _heartbeat;
  Timer? _pongTimeout;

  /// Server events: msg, welcome, member, typing.
  Stream<Map<String, dynamic>> get events => _events.stream;
  Stream<RealtimeStatus> get status => _status.stream;

  void start() => _connect();

  /// Disconnects cleanly while the mobile app is in the background so the server immediately
  /// treats this device as offline and delivers push notifications.
  void suspend() {
    if (_closed || _suspended) return;
    _suspended = true;
    final wasAuthed = _authed;
    _authed = false;
    _retry?.cancel();
    _retry = null;
    _heartbeat?.cancel();
    _heartbeat = null;
    _pongTimeout?.cancel();
    _pongTimeout = null;
    final ch = _channel;
    _channel = null;
    if (ch != null) {
      if (wasAuthed) {
        try {
          ch.sink.add(jsonEncode({'t': 'bg'}));
        } catch (_) {}
      }
      unawaited(ch.sink.close().catchError((Object _) {}));
    }
    if (!_status.isClosed) _status.add(RealtimeStatus.offline);
  }

  /// Reconnects immediately when the mobile app returns to the foreground.
  void resume() {
    if (_closed || !_suspended) return;
    _suspended = false;
    _attempt = 0;
    _connect();
  }

  Future<void> _connect() async {
    if (_closed || _suspended) return;
    if (!_status.isClosed) _status.add(RealtimeStatus.connecting);
    WebSocketChannel? channel;
    try {
      _authed = false;
      channel = WebSocketChannel.connect(_uri);
      _channel = channel;
      await channel.ready.timeout(_connectTimeout);
      if (_closed || _suspended || !identical(_channel, channel)) {
        unawaited(channel.sink.close().catchError((Object _) {}));
        return;
      }
      channel.sink.add(jsonEncode({'t': 'auth', 'token': _token}));
      _authed = true;
      var ready = false;
      final activeChannel = channel;
      channel.stream.listen(
        (data) {
          if (_closed || _suspended || !identical(_channel, activeChannel)) return;
          final Map<String, dynamic> v;
          try {
            if (data is! String) return;
            final decoded = jsonDecode(data);
            if (decoded is! Map<String, dynamic>) return;
            v = decoded;
          } catch (_) {
            return;
          }
          // Any valid server frame proves the connection is alive.
          _pongTimeout?.cancel();
          _pongTimeout = null;
          if (v['t'] == 'ready') {
            ready = true;
            _attempt = 0;
            if (!_status.isClosed) _status.add(RealtimeStatus.online);
            return;
          }
          if (v['t'] != 'pong' && !_events.isClosed) _events.add(v);
        },
        onDone: () => _lost(activeChannel, ready),
        onError: (_) => _lost(activeChannel, ready),
        cancelOnError: true,
      );
      _heartbeat?.cancel();
      _heartbeat = Timer.periodic(_pingInterval, (_) {
        if (_closed || _suspended || !identical(_channel, activeChannel)) return;
        _send({'t': 'ping'});
        _pongTimeout?.cancel();
        _pongTimeout = Timer(_pongDeadline, () {
          if (_closed || _suspended || !identical(_channel, activeChannel)) return;
          unawaited(activeChannel.sink.close().catchError((Object _) {}));
          _lost(activeChannel, ready);
        });
      });
    } catch (_) {
      _lost(channel, false);
    }
  }

  void _lost(WebSocketChannel? channel, bool wasReady) {
    if (channel != null && _channel != null && !identical(_channel, channel)) return;
    _authed = false;
    _heartbeat?.cancel();
    _heartbeat = null;
    _pongTimeout?.cancel();
    _pongTimeout = null;
    final prev = _channel;
    _channel = null;
    if (prev != null) unawaited(prev.sink.close().catchError((Object _) {}));
    if (_closed || _suspended) return;
    if (!_status.isClosed) _status.add(RealtimeStatus.offline);
    final seconds = [1, 2, 4, 8, 15, 30][_attempt.clamp(0, 5)];
    _attempt++;
    _retry?.cancel();
    _retry = Timer(Duration(seconds: seconds), _connect);
  }

  void _send(Map<String, dynamic> v) {
    if (!_authed) return;
    try {
      _channel?.sink.add(jsonEncode(v));
    } catch (_) {}
  }

  void sendTyping(String conversation, String frameB64) =>
      _send({'t': 'typing', 'c': conversation, 'f': frameB64});

  void sendAck(String conversation, int seq) => _send({'t': 'ack', 'c': conversation, 'seq': seq});

  Future<void> close() async {
    _closed = true;
    _authed = false;
    _retry?.cancel();
    _retry = null;
    _heartbeat?.cancel();
    _heartbeat = null;
    _pongTimeout?.cancel();
    _pongTimeout = null;
    final ch = _channel;
    _channel = null;
    if (ch != null) {
      try {
        await ch.sink.close();
      } catch (_) {}
    }
    await _events.close();
    await _status.close();
  }
}
