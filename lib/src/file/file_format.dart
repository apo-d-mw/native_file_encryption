import 'dart:math';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';
import 'package:cryptography/dart.dart';

/// Constants and helpers for the file format of `encryptFile`/`decryptFile`, version 1. See doc/file_format.md.
///
/// From byte [prefixLength] on, a file is a ciphertext of Tink's AES-GCM-HKDF streaming AEAD (HKDF-SHA256, 32-byte
/// derived key, first segment offset 0), with the prefix as associated data.
abstract final class FileFormat {
  static const List<int> magic = [0x4E, 0x46, 0x45, 0x53]; // 'NFES'
  static const int version = 1;

  /// Magic, version and segment size.
  static const int prefixLength = 9;

  /// Tink's header: its own length (one byte), salt and nonce prefix.
  static const int tinkHeaderLength = 1 + saltLength + noncePrefixLength;
  static const int headerLength = prefixLength + tinkHeaderLength;

  static const int saltLength = 32;
  static const int noncePrefixLength = 7;
  static const int nonceLength = 12;
  static const int tagLength = 16;
  static const int keyLength = 32;

  /// Ciphertext bytes per full segment, as written by the package.
  static const int defaultSegmentSize = 1024 * 1024;
  static const int minSegmentSize = 4 * 1024;

  /// Caps how much memory a crafted file can make the reader allocate.
  static const int maxSegmentSize = 16 * 1024 * 1024;

  /// Segment indices are stored as uint32 in the nonce.
  static const int maxSegmentIndex = 0xFFFFFFFF;

  static const DartHkdf _hkdf = DartHkdf(hmac: DartHmac(DartSha256()), outputLength: keyLength);

  /// Ciphertext bytes (including the tag) of a full segment at [index]. Tink counts its header as part of segment 0.
  static int segmentLength(int segmentSize, int index) => index == 0 ? segmentSize - tinkHeaderLength : segmentSize;

  /// Plaintext bytes of a full segment at [index].
  static int segmentPlaintextLength(int segmentSize, int index) => segmentLength(segmentSize, index) - tagLength;

  /// Plaintext length of a file whose segments take [bodyLength] bytes. Assumes a well-formed file: decryption
  /// rejects the others.
  static int plaintextLength(int segmentSize, int bodyLength) {
    var plaintext = 0;
    var remaining = bodyLength;
    for (var index = 0; remaining > segmentLength(segmentSize, index); index++) {
      plaintext += segmentPlaintextLength(segmentSize, index);
      remaining -= segmentLength(segmentSize, index);
    }
    return plaintext + max(0, remaining - tagLength);
  }

  static Uint8List buildHeader(int segmentSize, Uint8List salt, Uint8List noncePrefix) {
    assert(salt.length == saltLength && noncePrefix.length == noncePrefixLength);
    return Uint8List(headerLength)
      ..setAll(0, magic)
      ..[4] = version
      ..buffer.asByteData().setUint32(5, segmentSize)
      ..[prefixLength] = tinkHeaderLength
      ..setAll(prefixLength + 1, salt)
      ..setAll(prefixLength + 1 + saltLength, noncePrefix);
  }

  /// Whether [bytes] starts with the magic, whatever the version.
  static bool hasMagic(Uint8List bytes) {
    if (bytes.length < magic.length) return false;
    for (var i = 0; i < magic.length; i++) {
      if (bytes[i] != magic[i]) return false;
    }
    return true;
  }

  /// Returns the segment size if [bytes] (the start of a file) identifies a version 1 file, or null otherwise. Needs
  /// at least [prefixLength] + 1 bytes to say yes.
  static int? parseSegmentSize(Uint8List bytes) {
    if (bytes.length <= prefixLength || !hasMagic(bytes) || bytes[4] != version) return null;
    final segmentSize = ByteData.sublistView(bytes).getUint32(5);
    if (segmentSize < minSegmentSize || segmentSize > maxSegmentSize) return null;
    if (bytes[prefixLength] != tinkHeaderLength) return null;
    return segmentSize;
  }

  /// `HKDF-SHA256(ikm = key, salt = salt, info = prefix)`.
  static Future<Uint8List> deriveFileKey(Uint8List key, Uint8List salt, Uint8List prefix) async {
    final derived = await _hkdf.deriveKey(secretKey: SecretKeyData(key), nonce: salt, info: prefix);
    return Uint8List.fromList(derived.bytes);
  }

  /// `nonce prefix (7) | index as uint32 (4) | last (1)`.
  static Uint8List segmentNonce(Uint8List noncePrefix, int index, {required bool last}) {
    if (index > maxSegmentIndex) throw ArgumentError.value(index, 'index', 'Too many segments');
    return Uint8List(nonceLength)
      ..setAll(0, noncePrefix)
      ..buffer.asByteData().setUint32(noncePrefixLength, index)
      ..[nonceLength - 1] = last ? 1 : 0;
  }
}
