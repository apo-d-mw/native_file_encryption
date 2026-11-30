import 'dart:convert';
import 'dart:math';

import 'package:flutter/foundation.dart';

import '../../file/file_encryption.dart';
import '../../file/file_format.dart';
import '../../file/segment_cipher.dart';
import '../../wipe.dart';
import '../encryption_adapter_interface.dart';
import 'aes_native.dart';
import '../secret_key.dart';
import 'encryption_worker.dart';
import 'native_aes_context_factory.dart';
import 'native_buffer.dart';

/// Windows-specific encryption adapter using native AES-GCM implementation.
///
/// This implementation provides:
/// - AES-256-GCM encryption with hardware acceleration (when available)
/// - 96-bit (12 bytes) nonce/IV
/// - 128-bit (16 bytes) authentication tag
/// - Automatic fallback to software implementation if hardware acceleration unavailable
///
/// Format: [nonce(12) | cipherText | tag(16)]
class WindowsEncryptionAdapter extends EncryptionAdapterInterface {
  /// Payloads up to this size are processed on the calling isolate; larger ones on the shared [EncryptionWorker].
  ///
  /// Measured on an i7-12800H: encrypting 64 KiB inline takes about 12 µs, less than the worker round trip alone
  /// (about 33 µs) and far below a 16 ms frame. At 256 KiB it takes about 116 µs, which would start to block the UI
  /// for longer than the hop costs.
  @visibleForTesting
  static const int inlineMaxLength = 64 * 1024;

  static const int _nonceLength = 12; // 96 bits
  static const int _tagLength = 16; // 128 bits

  final Uint8List _key;
  final NativeAesContextFactory _contextFactory;
  final Random _random = Random.secure();

  late final FileEncryption _files = createFileEncryption();

  /// Throws [InvalidKeyError] if [key] isn't 32 bytes long.
  WindowsEncryptionAdapter({required List<int> key, NativeAesContextFactory? contextFactory})
    : _key = checkedSecretKey(key),
      _contextFactory = contextFactory ?? const NativeAesContextFactory();

  @override
  Future<Uint8List> encryptData(Uint8List data) async {
    // The data is copied once, into a native buffer already laid out as `nonce | plaintext | tag`, and encrypted in
    // place there. The worker receives only the buffer's address.
    final buffer = NativeBuffer.allocate(_nonceLength + data.length + _tagLength);
    try {
      buffer.bytes.setAll(0, _generateNonce());
      if (data.length <= inlineMaxLength) {
        buffer.bytes.setAll(_nonceLength, data);
        _encrypt(_contextFactory, _key, buffer);
      } else {
        await buffer.copyFromInSlices(data, offset: _nonceLength);
        await EncryptionWorker.run(_encryptTask(_contextFactory, _key, buffer));
      }
    } catch (_) {
      buffer.free();
      rethrow;
    }
    return buffer.toUint8List();
  }

  /// Reads both formats: the chunked one segment by segment.
  @override
  Future<Uint8List> decryptData(Uint8List encryptedData) => _files.decryptData(encryptedData);

  Future<Uint8List> _decryptSingleBlock(Uint8List encryptedData) async {
    if (encryptedData.length < _nonceLength + _tagLength) {
      throw ArgumentError(
        'Invalid encrypted data: minimum length is ${_nonceLength + _tagLength} bytes, '
        'got ${encryptedData.length} bytes',
      );
    }
    final plaintextLength = encryptedData.length - _nonceLength - _tagLength;
    final buffer = NativeBuffer.allocate(encryptedData.length);
    try {
      if (plaintextLength <= inlineMaxLength) {
        buffer.bytes.setAll(0, encryptedData);
        _decrypt(_contextFactory, _key, buffer);
      } else {
        await buffer.copyFromInSlices(encryptedData);
        await EncryptionWorker.run(_decryptTask(_contextFactory, _key, buffer));
      }
    } catch (_) {
      buffer.free();
      rethrow;
    }
    return buffer.toUint8List(offset: _nonceLength, length: plaintextLength);
  }

  @override
  Future<String> encryptString(String plainText) async {
    final data = Uint8List.fromList(utf8.encode(plainText));
    final encrypted = await encryptData(data);
    return base64Encode(encrypted);
  }

  @override
  Future<String> decryptString(String encryptedText) async {
    final encryptedData = base64Decode(encryptedText);
    final decrypted = await _decryptSingleBlock(encryptedData);
    return utf8.decode(decrypted);
  }

  @override
  Future<void> encryptFile(String source, String destination) => _files.encryptFile(source, destination);

  @override
  Future<void> decryptFile(String source, String destination) => _files.decryptFile(source, destination);

  @override
  Future<void> encryptDataToFile(Uint8List data, String destination) => _files.encryptDataToFile(data, destination);

  @override
  Future<Uint8List> decryptFileToData(String source) => _files.decryptFileToData(source);

  /// Creates the [FileEncryption] behind [encryptFile] and [decryptFile]. Tests pass a small [segmentSize] and a
  /// predictable [random].
  @visibleForTesting
  FileEncryption createFileEncryption({int segmentSize = FileFormat.defaultSegmentSize, Random? random}) {
    return FileEncryption(
      key: _key,
      createSegmentCipher: (fileKey) => _WindowsSegmentCipher(_contextFactory.create(fileKey)),
      decryptInMemory: _decryptSingleBlock,
      segmentSize: segmentSize,
      random: random,
    );
  }

  /// Generates a cryptographically secure random nonce.
  Uint8List _generateNonce() {
    final nonce = Uint8List(_nonceLength);
    for (int i = 0; i < _nonceLength; i++) {
      nonce[i] = _random.nextInt(256);
    }
    return nonce;
  }

  // The *Task methods build the closures sent to the worker. Being static, they capture only their arguments.
  static void Function() _encryptTask(NativeAesContextFactory contextFactory, Uint8List key, NativeBuffer buffer) {
    return () => _encrypt(contextFactory, key, buffer);
  }

  static void Function() _decryptTask(NativeAesContextFactory contextFactory, Uint8List key, NativeBuffer buffer) {
    return () => _decrypt(contextFactory, key, buffer);
  }

  static void _encrypt(NativeAesContextFactory contextFactory, Uint8List key, NativeBuffer buffer) {
    final aesContext = contextFactory.create(key);
    try {
      aesContext.encryptInPlace(buffer);
    } finally {
      aesContext.dispose();
    }
  }

  static void _decrypt(NativeAesContextFactory contextFactory, Uint8List key, NativeBuffer buffer) {
    final aesContext = contextFactory.create(key);
    try {
      aesContext.decryptInPlace(buffer);
    } finally {
      aesContext.dispose();
    }
  }
}

/// Encrypts segments on the calling isolate, in one native buffer reused for every segment of a file.
///
/// A 1 MiB segment takes well under a millisecond with CNG, less than the worker round trip and copies would add.
/// Results are copied into a Dart buffer, because `RandomAccessFile.writeFrom` is about 3× slower from native memory
/// than from a Dart list, while the copy costs about 0.01 ms per MiB.
class _WindowsSegmentCipher implements SegmentCipher {
  final AesContext _context;
  NativeBuffer? _buffer;
  Uint8List _output = Uint8List(0);

  _WindowsSegmentCipher(this._context);

  @override
  Future<Uint8List> encrypt(Uint8List nonce, Uint8List plaintext) async {
    final buffer = _load(nonce, plaintext, AesContext.tagLength);
    _context.encryptInPlace(buffer);
    return _copyOut(buffer, buffer.length - AesContext.nonceLength);
  }

  @override
  Future<Uint8List> decrypt(Uint8List nonce, Uint8List ciphertextAndTag) async {
    final buffer = _load(nonce, ciphertextAndTag, 0);
    _context.decryptInPlace(buffer);
    return _copyOut(buffer, buffer.length - AesContext.nonceLength - AesContext.tagLength);
  }

  @override
  void dispose() {
    _context.dispose();
    _buffer?.free();
    _buffer = null;
    wipe(_output);
  }

  /// Returns a view of the shared buffer holding `nonce | data | spare bytes`.
  NativeBuffer _load(Uint8List nonce, Uint8List data, int spare) {
    final length = nonce.length + data.length + spare;
    var buffer = _buffer;
    if (buffer == null || buffer.length < length) {
      buffer?.free();
      buffer = _buffer = NativeBuffer.allocate(length);
    }
    final view = NativeBuffer(buffer.address, length);
    view.bytes
      ..setAll(0, nonce)
      ..setAll(nonce.length, data);
    return view;
  }

  /// Copies [length] bytes after the nonce into the reused Dart output buffer.
  Uint8List _copyOut(NativeBuffer buffer, int length) {
    if (_output.length < length) {
      wipe(_output);
      _output = Uint8List(length);
    }
    final bytes = buffer.bytes;
    return Uint8List.sublistView(_output, 0, length)..setRange(0, length, bytes, AesContext.nonceLength);
  }
}
