import 'dart:convert';
import 'dart:math';

import 'package:cryptography/cryptography.dart';
import 'package:cryptography_flutter/cryptography_flutter.dart';
import 'package:flutter/foundation.dart';

import '../../file/file_encryption.dart';
import '../../file/file_format.dart';
import '../../file/segment_cipher.dart';
import '../encryption_adapter_interface.dart';
import '../secret_key.dart';

class MobileEncryptionAdapter extends EncryptionAdapterInterface {
  /// Largest payload accepted on Android.
  ///
  /// On Android, cryptography_flutter hands payloads to Java, whose heap is capped per app (256 MB on many devices).
  /// When the payload doesn't fit in the heap even once, the allocation fails before the plugin's error handling
  /// runs and the process dies (measured with 256 MiB on a 256 MB heap). From about 48 MiB up to at least 128 MiB,
  /// the plugin catches the `OutOfMemoryError` and the call fails cleanly. Refusing larger payloads up front turns
  /// the crash into an `EncryptionFailure`. See benchmark/README.md.
  @visibleForTesting
  static const int androidMaxLength = 128 * 1024 * 1024;

  final Uint8List _key;

  late final Cipher _cipher = FlutterAesGcm.with256bits(
    channelPolicy: const CryptographyChannelPolicy(
      minLength: 2000,
      maxLength: 1024 * 1024 * 1024, // 1GB limit instead of 100MB default
    ),
  );

  late final FileEncryption _files = createFileEncryption();

  int get _overhead => _cipher.nonceLength + _cipher.macAlgorithm.macLength;

  /// Throws [InvalidKeyError] if [key] isn't 32 bytes long.
  MobileEncryptionAdapter({required List<int> key}) : _key = checkedSecretKey(key);

  @override
  Future<Uint8List> encryptData(Uint8List data) async {
    _checkLength(data.length);
    final secretBox = await _cipher.encrypt(data, secretKey: SecretKeyData(_key));
    // concatenation() already returns a new Uint8List.
    return secretBox.concatenation();
  }

  /// Reads both formats: the chunked one segment by segment, without the Android size limit.
  @override
  Future<Uint8List> decryptData(Uint8List encryptedData) => _files.decryptData(encryptedData);

  Future<Uint8List> _decryptSingleBlock(Uint8List encryptedData) async {
    _checkLength(encryptedData.length - _overhead);
    // copy: false splits encryptedData into views instead of copying it.
    final secretBox = SecretBox.fromConcatenation(
      encryptedData,
      nonceLength: _cipher.nonceLength,
      macLength: _cipher.macAlgorithm.macLength,
      copy: false,
    );
    final decryptedData = await _cipher.decrypt(secretBox, secretKey: SecretKey(_key));
    // Both the platform channel and the pure-Dart fallback return a new Uint8List; copy only if that ever changes.
    return decryptedData is Uint8List ? decryptedData : Uint8List.fromList(decryptedData);
  }

  @override
  Future<String> encryptString(String plainText) async {
    // A UTF-16 code unit becomes at most 3 UTF-8 bytes, so only long strings need their exact UTF-8 length.
    if (plainText.length > androidMaxLength ~/ 3) _checkLength(utf8.encode(plainText).length);
    final secretBox = await _cipher.encryptString(plainText, secretKey: SecretKey(_key));
    return base64Encode(secretBox.concatenation());
  }

  @override
  Future<String> decryptString(String encryptedText) async {
    final combinedText = base64Decode(encryptedText);
    _checkLength(combinedText.length - _overhead);
    final secretBox = SecretBox.fromConcatenation(
      combinedText,
      nonceLength: _cipher.nonceLength,
      macLength: _cipher.macAlgorithm.macLength,
      copy: false,
    );
    return await _cipher.decryptString(secretBox, secretKey: SecretKey(_key));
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
      createSegmentCipher: (fileKey) => _MobileSegmentCipher(_cipher, fileKey),
      decryptInMemory: _decryptSingleBlock,
      maxInMemoryLength: defaultTargetPlatform == TargetPlatform.android ? androidMaxLength + _overhead : null,
      segmentSize: segmentSize,
      random: random,
    );
  }

  @visibleForTesting
  SegmentCipher createSegmentCipherForTesting(Uint8List fileKey) => _MobileSegmentCipher(_cipher, fileKey);

  void _checkLength(int length) {
    if (defaultTargetPlatform == TargetPlatform.android && length > androidMaxLength) {
      throw ArgumentError.value(
        length,
        'length',
        'Payloads over ${androidMaxLength ~/ (1024 * 1024)} MiB are not supported on Android: they exceed the app\'s '
            'Java heap',
      );
    }
  }
}

class _MobileSegmentCipher implements SegmentCipher {
  static const int _tagLength = 16;

  final Cipher _cipher;
  final SecretKeyData _key;

  _MobileSegmentCipher(this._cipher, Uint8List key) : _key = SecretKeyData(Uint8List.fromList(key));

  @override
  Future<Uint8List> encrypt(Uint8List nonce, Uint8List plaintext) async {
    final secretBox = await _cipher.encrypt(plaintext, secretKey: _key, nonce: nonce);
    return secretBox.concatenation(nonce: false);
  }

  @override
  Future<Uint8List> decrypt(Uint8List nonce, Uint8List ciphertextAndTag) async {
    final textLength = ciphertextAndTag.length - _tagLength;
    final secretBox = SecretBox(
      Uint8List.sublistView(ciphertextAndTag, 0, textLength),
      nonce: nonce,
      mac: Mac(Uint8List.sublistView(ciphertextAndTag, textLength)),
    );
    final plaintext = await _cipher.decrypt(secretBox, secretKey: _key);
    return plaintext is Uint8List ? plaintext : Uint8List.fromList(plaintext);
  }

  @override
  void dispose() => _key.destroy();
}
