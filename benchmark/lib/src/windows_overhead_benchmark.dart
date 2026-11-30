import 'dart:async';
import 'dart:ffi' as ffi;
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:ffi/ffi.dart';
import 'package:native_file_encryption/native_file_encryption.dart';

import 'benchmark_report.dart';

/// Breaks the fixed cost of one Windows `encryptData` call into its parts, to choose the design for plan item 2
/// (long-lived context, worker isolate, `BCRYPT_AES_GCM_ALG_HANDLE`, inline small payloads).
///
/// It calls `native_file_encryption.dll` and `bcrypt.dll` directly through its own FFI bindings, so it measures the
/// building blocks without changing the package. Windows only.
class WindowsOverheadBenchmark {
  static const int _iterations = 500;
  static const int _warmups = 50;

  /// `BCRYPT_AES_GCM_ALG_HANDLE` from bcrypt.h: a pseudo-handle, available from Windows 10, that needs no
  /// `BCryptOpenAlgorithmProvider`.
  static const int _aesGcmPseudoHandle = 0x000001e1;

  static const List<int> _inlineSizes = [1 * kib, 4 * kib, 16 * kib, 64 * kib, 256 * kib, 1 * mib];

  final Uint8List _key = Uint8List.fromList(List<int>.generate(32, (i) => i * 7 + 3));
  final _Dll _dll = _Dll();
  final _BCrypt _bcrypt = _BCrypt();

  Future<String> run() async {
    final rows = <(String, _Timing)>[];
    final payload = Uint8List(1 * kib);

    final service = EncryptionService(secretKey: _key);
    rows.add((
      'Full `encryptData` call, current package (1 KiB)',
      await _timeAsync(() => service.encryptData(payload)),
    ));
    rows.add(('`Isolate.run` with an empty closure', await _timeIsolateRunEmpty()));
    rows.add(('`Isolate.run`, 1 KiB in and out', await _timeIsolateRunEcho(payload)));
    final worker = await _EchoWorker.spawn();
    rows.add(('Long-lived worker isolate, 1 KiB round trip', await _timeAsync(() => worker.echo(payload))));
    worker.close();

    rows.add(('`DynamicLibrary.open` + 4 lookups', _timeSync(() => _Dll())));
    rows.add(('`aes_gcm_init` + `aes_gcm_free` (provider + key)', _timeSync(_dllInitFree)));
    rows.add(('Open + set GCM + close provider (bcrypt direct)', _timeSync(_bcryptProvider)));
    rows.add(('Import + destroy key on opened provider', _timeKeyOnOpenedProvider()));
    rows.add(('Import + destroy key on pseudo-handle', _timeSync(_bcryptPseudoKey)));

    for (final size in _inlineSizes) {
      rows.add(('Encrypt ${formatSize(size)}, reused context, inline + copies', _timeInlineEncrypt(size)));
    }

    final buffer = StringBuffer()
      ..writeln('### Windows per-call overhead')
      ..writeln()
      ..writeln('- Platform: ${Platform.operatingSystemVersion}, ${Platform.numberOfProcessors} logical cores')
      ..writeln('- $_iterations timed iterations after $_warmups warm-ups; times in µs')
      ..writeln()
      ..writeln('| Step | Median µs | Min µs |')
      ..writeln('| --- | ---: | ---: |');
    for (final (name, timing) in rows) {
      buffer.writeln('| $name | ${timing.median} | ${timing.min} |');
    }
    return buffer.toString();
  }

  // Isolate.run closures live in their own static scope so they capture nothing that can't be sent.
  static Future<_Timing> _timeIsolateRunEmpty() => _timeAsync(() => Isolate.run(() => 0));

  static Future<_Timing> _timeIsolateRunEcho(Uint8List payload) => _timeAsync(() => Isolate.run(() => payload));

  void _dllInitFree() {
    final keyPtr = malloc<ffi.Uint8>(32);
    keyPtr.asTypedList(32).setAll(0, _key);
    final ctx = _dll.init(keyPtr, 32);
    malloc.free(keyPtr);
    if (ctx == ffi.nullptr) throw StateError('aes_gcm_init failed');
    _dll.free(ctx);
  }

  void _bcryptProvider() {
    final provider = _bcrypt.openGcmProvider();
    _bcrypt.closeProvider(provider);
  }

  _Timing _timeKeyOnOpenedProvider() {
    final provider = _bcrypt.openGcmProvider();
    try {
      return _timeSync(() => _bcrypt.destroyKey(_bcrypt.importKey(provider, _key)));
    } finally {
      _bcrypt.closeProvider(provider);
    }
  }

  void _bcryptPseudoKey() {
    _bcrypt.destroyKey(_bcrypt.importKey(ffi.Pointer<ffi.Void>.fromAddress(_aesGcmPseudoHandle), _key));
  }

  /// Mirrors what the package does inside the isolate today, minus the isolate and the context setup: malloc, copy
  /// in, encrypt, copy out.
  _Timing _timeInlineEncrypt(int size) {
    final keyPtr = malloc<ffi.Uint8>(32);
    keyPtr.asTypedList(32).setAll(0, _key);
    final ctx = _dll.init(keyPtr, 32);
    malloc.free(keyPtr);
    if (ctx == ffi.nullptr) throw StateError('aes_gcm_init failed');

    final plaintext = Uint8List(size);
    final nonce = Uint8List(12);
    try {
      return _timeSync(() {
        final inPtr = malloc<ffi.Uint8>(size);
        final noncePtr = malloc<ffi.Uint8>(12);
        final outPtr = malloc<ffi.Uint8>(size);
        final outLenPtr = malloc<ffi.Size>();
        final tagPtr = malloc<ffi.Uint8>(16);
        try {
          inPtr.asTypedList(size).setAll(0, plaintext);
          noncePtr.asTypedList(12).setAll(0, nonce);
          outLenPtr.value = size;
          final status = _dll.encrypt(ctx, inPtr, size, noncePtr, 12, ffi.nullptr, 0, outPtr, outLenPtr, tagPtr, 16);
          if (status != 0) throw StateError('aes_gcm_encrypt returned $status');
          Uint8List.fromList(outPtr.asTypedList(outLenPtr.value));
        } finally {
          malloc
            ..free(inPtr)
            ..free(noncePtr)
            ..free(outPtr)
            ..free(outLenPtr)
            ..free(tagPtr);
        }
      }, iterations: size >= 256 * kib ? 100 : _iterations);
    } finally {
      _dll.free(ctx);
    }
  }

  static _Timing _timeSync(void Function() op, {int iterations = _iterations}) {
    for (var i = 0; i < _warmups; i++) {
      op();
    }
    final timings = <int>[];
    final stopwatch = Stopwatch();
    for (var i = 0; i < iterations; i++) {
      stopwatch
        ..reset()
        ..start();
      op();
      stopwatch.stop();
      timings.add(stopwatch.elapsedMicroseconds);
    }
    return _Timing.of(timings);
  }

  static Future<_Timing> _timeAsync(Future<Object?> Function() op) async {
    for (var i = 0; i < _warmups; i++) {
      await op();
    }
    final timings = <int>[];
    final stopwatch = Stopwatch();
    for (var i = 0; i < _iterations; i++) {
      stopwatch
        ..reset()
        ..start();
      await op();
      stopwatch.stop();
      timings.add(stopwatch.elapsedMicroseconds);
    }
    return _Timing.of(timings);
  }
}

class _Timing {
  final int median;
  final int min;

  _Timing(this.median, this.min);

  factory _Timing.of(List<int> timings) {
    timings.sort();
    return _Timing(timings[timings.length ~/ 2], timings.first);
  }
}

/// A long-lived isolate that sends every message straight back, to measure the hop without the spawn.
class _EchoWorker {
  final Isolate _isolate;
  final SendPort _sendPort;
  final ReceivePort _replies;
  final StreamIterator<Object?> _replyIterator;

  _EchoWorker._(this._isolate, this._sendPort, this._replies, this._replyIterator);

  static Future<_EchoWorker> spawn() async {
    final replies = ReceivePort();
    final iterator = StreamIterator<Object?>(replies);
    final isolate = await Isolate.spawn(_main, replies.sendPort);
    // The worker's first message is its SendPort.
    if (!await iterator.moveNext()) throw StateError('Echo worker stopped');
    final sendPort = iterator.current;
    if (sendPort is! SendPort) throw StateError('Echo worker sent $sendPort instead of a SendPort');
    return _EchoWorker._(isolate, sendPort, replies, iterator);
  }

  Future<Object?> echo(Uint8List data) async {
    _sendPort.send(data);
    if (!await _replyIterator.moveNext()) throw StateError('Echo worker stopped');
    return _replyIterator.current;
  }

  void close() {
    _replies.close();
    _isolate.kill();
  }

  static void _main(SendPort replyTo) {
    final requests = ReceivePort();
    replyTo.send(requests.sendPort);
    requests.listen(replyTo.send);
  }
}

typedef _InitNative = ffi.Pointer<ffi.Void> Function(ffi.Pointer<ffi.Uint8>, ffi.Size);
typedef _InitDart = ffi.Pointer<ffi.Void> Function(ffi.Pointer<ffi.Uint8>, int);
typedef _FreeNative = ffi.Void Function(ffi.Pointer<ffi.Void>);
typedef _FreeDart = void Function(ffi.Pointer<ffi.Void>);
typedef _EncryptNative = ffi.Int32 Function(
  ffi.Pointer<ffi.Void>,
  ffi.Pointer<ffi.Uint8>,
  ffi.Size,
  ffi.Pointer<ffi.Uint8>,
  ffi.Size,
  ffi.Pointer<ffi.Uint8>,
  ffi.Size,
  ffi.Pointer<ffi.Uint8>,
  ffi.Pointer<ffi.Size>,
  ffi.Pointer<ffi.Uint8>,
  ffi.Size,
);
typedef _EncryptDart = int Function(
  ffi.Pointer<ffi.Void>,
  ffi.Pointer<ffi.Uint8>,
  int,
  ffi.Pointer<ffi.Uint8>,
  int,
  ffi.Pointer<ffi.Uint8>,
  int,
  ffi.Pointer<ffi.Uint8>,
  ffi.Pointer<ffi.Size>,
  ffi.Pointer<ffi.Uint8>,
  int,
);

class _Dll {
  late final ffi.DynamicLibrary _lib = ffi.DynamicLibrary.open('native_file_encryption.dll');
  late final _InitDart init = _lib.lookupFunction<_InitNative, _InitDart>('aes_gcm_init');
  late final _FreeDart free = _lib.lookupFunction<_FreeNative, _FreeDart>('aes_gcm_free');
  late final _EncryptDart encrypt = _lib.lookupFunction<_EncryptNative, _EncryptDart>('aes_gcm_encrypt');
  // Looked up only so that constructing a _Dll does the same 4 lookups as AesNative; never called here.
  late final ffi.Pointer<ffi.Void> decrypt = _lib.lookup<ffi.Void>('aes_gcm_decrypt');

  _Dll() {
    // Resolve everything now, so constructing a _Dll costs what AesNative's constructor costs.
    init;
    free;
    encrypt;
    decrypt;
  }
}

typedef _OpenNative = ffi.Int32 Function(
  ffi.Pointer<ffi.Pointer<ffi.Void>>,
  ffi.Pointer<Utf16>,
  ffi.Pointer<Utf16>,
  ffi.Uint32,
);
typedef _OpenDart = int Function(ffi.Pointer<ffi.Pointer<ffi.Void>>, ffi.Pointer<Utf16>, ffi.Pointer<Utf16>, int);
typedef _SetPropertyNative = ffi.Int32 Function(
  ffi.Pointer<ffi.Void>,
  ffi.Pointer<Utf16>,
  ffi.Pointer<ffi.Uint8>,
  ffi.Uint32,
  ffi.Uint32,
);
typedef _SetPropertyDart = int Function(ffi.Pointer<ffi.Void>, ffi.Pointer<Utf16>, ffi.Pointer<ffi.Uint8>, int, int);
typedef _CloseNative = ffi.Int32 Function(ffi.Pointer<ffi.Void>, ffi.Uint32);
typedef _CloseDart = int Function(ffi.Pointer<ffi.Void>, int);
typedef _GenerateKeyNative = ffi.Int32 Function(
  ffi.Pointer<ffi.Void>,
  ffi.Pointer<ffi.Pointer<ffi.Void>>,
  ffi.Pointer<ffi.Uint8>,
  ffi.Uint32,
  ffi.Pointer<ffi.Uint8>,
  ffi.Uint32,
  ffi.Uint32,
);
typedef _GenerateKeyDart = int Function(
  ffi.Pointer<ffi.Void>,
  ffi.Pointer<ffi.Pointer<ffi.Void>>,
  ffi.Pointer<ffi.Uint8>,
  int,
  ffi.Pointer<ffi.Uint8>,
  int,
  int,
);
typedef _DestroyKeyNative = ffi.Int32 Function(ffi.Pointer<ffi.Void>);
typedef _DestroyKeyDart = int Function(ffi.Pointer<ffi.Void>);

class _BCrypt {
  final ffi.DynamicLibrary _lib = ffi.DynamicLibrary.open('bcrypt.dll');
  late final _OpenDart _open = _lib.lookupFunction<_OpenNative, _OpenDart>('BCryptOpenAlgorithmProvider');
  late final _SetPropertyDart _setProperty = _lib.lookupFunction<_SetPropertyNative, _SetPropertyDart>(
    'BCryptSetProperty',
  );
  late final _CloseDart _close = _lib.lookupFunction<_CloseNative, _CloseDart>('BCryptCloseAlgorithmProvider');
  late final _GenerateKeyDart _generateKey = _lib.lookupFunction<_GenerateKeyNative, _GenerateKeyDart>(
    'BCryptGenerateSymmetricKey',
  );
  late final _DestroyKeyDart _destroyKey = _lib.lookupFunction<_DestroyKeyNative, _DestroyKeyDart>('BCryptDestroyKey');

  final ffi.Pointer<Utf16> _aes = 'AES'.toNativeUtf16();
  final ffi.Pointer<Utf16> _chainingMode = 'ChainingMode'.toNativeUtf16();
  final ffi.Pointer<Utf16> _gcm = 'ChainingModeGCM'.toNativeUtf16();

  ffi.Pointer<ffi.Void> openGcmProvider() {
    final handle = malloc<ffi.Pointer<ffi.Void>>();
    try {
      _check(_open(handle, _aes, ffi.nullptr, 0), 'BCryptOpenAlgorithmProvider');
      final provider = handle.value;
      // sizeof(BCRYPT_CHAIN_MODE_GCM) in C: UTF-16 code units including the terminator, in bytes.
      final gcmBytes = ('ChainingModeGCM'.length + 1) * 2;
      _check(_setProperty(provider, _chainingMode, _gcm.cast(), gcmBytes, 0), 'BCryptSetProperty');
      return provider;
    } finally {
      malloc.free(handle);
    }
  }

  void closeProvider(ffi.Pointer<ffi.Void> provider) => _close(provider, 0);

  ffi.Pointer<ffi.Void> importKey(ffi.Pointer<ffi.Void> provider, Uint8List key) {
    final handle = malloc<ffi.Pointer<ffi.Void>>();
    final secret = malloc<ffi.Uint8>(key.length);
    try {
      secret.asTypedList(key.length).setAll(0, key);
      _check(_generateKey(provider, handle, ffi.nullptr, 0, secret, key.length, 0), 'BCryptGenerateSymmetricKey');
      return handle.value;
    } finally {
      malloc
        ..free(handle)
        ..free(secret);
    }
  }

  void destroyKey(ffi.Pointer<ffi.Void> key) => _destroyKey(key);

  static void _check(int status, String function) {
    if (status != 0) {
      throw StateError('$function returned NTSTATUS 0x${(status & 0xffffffff).toRadixString(16)}');
    }
  }
}
