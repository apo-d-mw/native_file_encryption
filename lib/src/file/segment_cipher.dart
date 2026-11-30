import 'dart:typed_data';

/// AES-256-GCM with one key and caller-supplied nonces, no associated data. Used for the segments of the file
/// format, one instance per file.
abstract interface class SegmentCipher {
  /// Encrypts [plaintext] and returns `ciphertext | tag`.
  ///
  /// The returned list may be reused by the next call, so use it before calling again.
  Future<Uint8List> encrypt(Uint8List nonce, Uint8List plaintext);

  /// Decrypts `ciphertext | tag` and returns the plaintext.
  ///
  /// The returned list may be reused by the next call, so use it before calling again.
  Future<Uint8List> decrypt(Uint8List nonce, Uint8List ciphertextAndTag);

  /// Releases the key and buffers. The cipher can't be used afterwards.
  void dispose();
}
