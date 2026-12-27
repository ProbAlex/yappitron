// Native platforms: the Rust core is a shared library reached through a two-function C ABI
// (crates/yap-ffi). Synchronous MLS calls run directly via FFI on the caller's isolate; heavy
// async crypto (blob seal/open, vault seal/open, Argon2id PIN KDF, OPAQUE) is offloaded to a
// lazily spawned persistent worker Isolate using TransferableTypedData so UI frames stay smooth.

import 'dart:async';
import 'dart:ffi';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:ffi/ffi.dart';

import 'backend.dart';

typedef _CallC = Pointer<Uint8> Function(Pointer<Uint8>, IntPtr, Pointer<IntPtr>);
typedef _CallDart = Pointer<Uint8> Function(Pointer<Uint8>, int, Pointer<IntPtr>);
typedef _FreeC = Void Function(Pointer<Uint8>, IntPtr);
typedef _FreeDart = void Function(Pointer<Uint8>, int);

Uint8List _invokeFfi(_CallDart callFn, _FreeDart freeFn, Uint8List request) {
  final req = malloc<Uint8>(request.isEmpty ? 1 : request.length);
  final outLen = malloc<IntPtr>();
  try {
    req.asTypedList(request.length).setAll(0, request);
    final ptr = callFn(req, request.length, outLen);
    final len = outLen.value;
    final copy = Uint8List.fromList(ptr.asTypedList(len));
    freeFn(ptr, len);
    return copy;
  } finally {
    malloc.free(req);
    malloc.free(outLen);
  }
}

void _workerEntry(List<Object?> init) {
  final replyPort = init[0] as SendPort;
  final overridePath = init[1] as String?;
  final _CallDart callFn;
  final _FreeDart freeFn;
  try {
    final lib = _openLibrary(overridePath);
    callFn = lib.lookupFunction<_CallC, _CallDart>('yap_call');
    freeFn = lib.lookupFunction<_FreeC, _FreeDart>('yap_free');
  } catch (e) {
    replyPort.send(<Object?>['init_err', '$e']);
    return;
  }

  final inbox = ReceivePort();
  replyPort.send(<Object?>['ready', inbox.sendPort]);

  inbox.listen((Object? message) {
    if (message == null) {
      inbox.close();
      return;
    }
    final list = message as List<Object?>;
    final id = list[0] as int;
    final data = list[1] as TransferableTypedData;
    try {
      final request = data.materialize().asUint8List();
      final response = _invokeFfi(callFn, freeFn, request);
      replyPort.send(<Object?>[id, TransferableTypedData.fromList([response]), null]);
    } catch (e) {
      replyPort.send(<Object?>[id, null, '$e']);
    }
  });
}

class NativeBackend implements DisposableCoreBackend {
  NativeBackend._(DynamicLibrary lib, [this._overridePath])
      : _call = lib.lookupFunction<_CallC, _CallDart>('yap_call'),
        _free = lib.lookupFunction<_FreeC, _FreeDart>('yap_free');

  static final bool _inFlutterTest = Platform.environment['FLUTTER_TEST'] == 'true';

  /// Inside `testWidgets` (FakeAsync), OS ReceivePort messages from a real Isolate cannot
  /// advance FakeAsync clocks/microtasks during `tester.pump()`. Production builds never set
  /// `FLUTTER_TEST`, and plain `test()` runs outside FakeAsync, so both use the worker Isolate.
  static bool _isInFakeAsyncZone() {
    if (!_inFlutterTest) return false;
    final probe = Timer(Duration.zero, () {});
    final isFake = probe.runtimeType.toString().contains('Fake');
    probe.cancel();
    return isFake;
  }

  final _CallDart _call;
  final _FreeDart _free;
  final String? _overridePath;

  Isolate? _worker;
  ReceivePort? _responses;
  ReceivePort? _exitPort;
  SendPort? _workerPort;
  Future<SendPort?>? _spawning;
  Completer<SendPort?>? _readyCompleter;
  bool _workerUnavailable = false;
  bool _disposed = false;

  /// True once the persistent worker Isolate has spawned and is actively handling [callAsync].
  bool get isWorkerRunning => _workerPort != null;
  int _nextId = 0;
  final Map<int, ({Completer<Uint8List> completer, Uint8List request})> _pending = {};

  @override
  Uint8List call(Uint8List request) => _invokeFfi(_call, _free, request);

  @override
  Future<Uint8List> callAsync(Uint8List request) async {
    if (_disposed || _workerUnavailable || _isInFakeAsyncZone()) {
      return call(request);
    }
    final port = await _ensureWorker();
    if (port == null || _disposed) {
      return call(request);
    }
    final id = ++_nextId;
    final completer = Completer<Uint8List>();
    _pending[id] = (completer: completer, request: request);
    try {
      port.send(<Object?>[id, TransferableTypedData.fromList([request])]);
    } catch (_) {
      _pending.remove(id);
      _teardownWorker(markUnavailable: true);
      return call(request);
    }
    return completer.future;
  }

  Future<SendPort?> _ensureWorker() {
    if (_workerPort != null) return Future.value(_workerPort);
    if (_workerUnavailable || _disposed) return Future.value(null);
    return _spawning ??= _spawnWorker();
  }

  Future<SendPort?> _spawnWorker() async {
    final responses = ReceivePort();
    final exitPort = ReceivePort();
    final ready = Completer<SendPort?>();
    _responses = responses;
    _exitPort = exitPort;
    _readyCompleter = ready;

    responses.listen(_handleWorkerMessage);
    exitPort.listen((_) {
      _onWorkerExited();
    });

    try {
      final spawned = await Isolate.spawn<List<Object?>>(
        _workerEntry,
        <Object?>[responses.sendPort, _overridePath],
        onExit: exitPort.sendPort,
        onError: exitPort.sendPort,
        debugName: 'yap_ffi_worker',
      );
      if (_disposed) {
        spawned.kill(priority: Isolate.immediate);
        responses.close();
        exitPort.close();
        _teardownWorker(markUnavailable: true);
        return null;
      }
      _worker = spawned;
      final port = await ready.future.timeout(
        const Duration(seconds: 5),
        onTimeout: () => null,
      );
      if (port == null || _disposed) {
        _teardownWorker(markUnavailable: true);
        return null;
      }
      _workerPort = port;
      return port;
    } catch (_) {
      _teardownWorker(markUnavailable: true);
      return null;
    } finally {
      _spawning = null;
      _readyCompleter = null;
    }
  }

  void _handleWorkerMessage(Object? message) {
    if (message is! List<Object?> || message.length < 2) return;
    final head = message[0];
    if (head == 'ready') {
      final port = message[1] as SendPort;
      if (_readyCompleter != null && !_readyCompleter!.isCompleted) {
        _readyCompleter!.complete(port);
      }
      return;
    }
    if (head == 'init_err') {
      if (_readyCompleter != null && !_readyCompleter!.isCompleted) {
        _readyCompleter!.complete(null);
      }
      return;
    }
    if (head is int) {
      final entry = _pending.remove(head);
      if (entry == null) return;
      final payload = message[1];
      final err = message.length > 2 ? message[2] : null;
      if (payload is TransferableTypedData) {
        entry.completer.complete(payload.materialize().asUint8List());
      } else if (err != null) {
        // Fallback to synchronous call if the worker hit an unexpected marshalling issue.
        try {
          entry.completer.complete(call(entry.request));
        } catch (e, st) {
          entry.completer.completeError(e, st);
        }
      } else {
        entry.completer.complete(call(entry.request));
      }
    }
  }

  void _onWorkerExited() {
    if (_readyCompleter != null && !_readyCompleter!.isCompleted) {
      _readyCompleter!.complete(null);
    }
    final remaining = Map<int, ({Completer<Uint8List> completer, Uint8List request})>.of(_pending);
    _pending.clear();
    _teardownWorker(markUnavailable: !_disposed);
    for (final entry in remaining.values) {
      if (entry.completer.isCompleted) continue;
      try {
        entry.completer.complete(call(entry.request));
      } catch (e, st) {
        entry.completer.completeError(e, st);
      }
    }
  }

  void _teardownWorker({required bool markUnavailable}) {
    if (markUnavailable) _workerUnavailable = true;
    final port = _workerPort;
    _workerPort = null;
    try {
      port?.send(null);
    } catch (_) {}
    _responses?.close();
    _responses = null;
    _exitPort?.close();
    _exitPort = null;
    final iso = _worker;
    _worker = null;
    iso?.kill(priority: Isolate.immediate);
  }

  /// Shut down the persistent worker isolate cleanly.
  @override
  void dispose() {
    _disposed = true;
    final ready = _readyCompleter;
    if (ready != null && !ready.isCompleted) {
      ready.complete(null);
    }
    final remaining = Map<int, ({Completer<Uint8List> completer, Uint8List request})>.of(_pending);
    _pending.clear();
    _teardownWorker(markUnavailable: true);
    for (final entry in remaining.values) {
      if (!entry.completer.isCompleted) {
        entry.completer.completeError(StateError('NativeBackend disposed'));
      }
    }
  }
}

DynamicLibrary _openLibrary([String? overridePath]) {
  // Tests and development can point at a specific build.
  final override = overridePath ?? Platform.environment['YAP_NATIVE_LIB'];
  if (override != null && override.isNotEmpty) return DynamicLibrary.open(override);
  if (Platform.isIOS) return DynamicLibrary.process(); // statically linked
  if (Platform.isMacOS) return DynamicLibrary.open('libyap_ffi.dylib');
  if (Platform.isWindows) return DynamicLibrary.open('yap_ffi.dll');
  return DynamicLibrary.open('libyap_ffi.so'); // Linux, Android
}

Future<CoreBackend> openBackend() async {
  final override = Platform.environment['YAP_NATIVE_LIB'];
  return NativeBackend._(_openLibrary(override), override);
}
