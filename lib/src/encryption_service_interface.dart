import 'dart:typed_data';

import 'encryption_result.dart';

/// AES-256-GCM encryption and decryption, in two formats.
///
/// **Single-block format:** `nonce | ciphertext | tag`, the whole payload encrypted in one piece.
/// - Written by [encryptData] and [encryptString].
/// - Read by [decryptData], [decryptString], [decryptFile] and [decryptFileToData].
/// - The payload has to fit in memory several times over, which limits its size (on Android to about 40 MiB).
///
/// **Chunked format:** encrypted 1 MiB at a time, so memory use doesn't grow with the size. Compatible with Google
/// Tink's AES-GCM-HKDF streaming encryption; see doc/file_format.md.
/// - Written by [encryptFile] and [encryptDataToFile].
/// - Read by [decryptData], [decryptFile] and [decryptFileToData].
///
/// [decryptData], [decryptFile] and [decryptFileToData] detect the format, so they read data in either format. Use
/// them for every encrypted payload you read, and your app keeps working whichever format it was written in.
abstract interface class EncryptionServiceInterface {
  /// Single-block format: encrypts a string and returns the encrypted result as a base64 string.
  ///
  /// **IMPORTANT:** Output is base64-encoded. Use [decryptString] to decrypt.
  ///
  /// [plainText] - The string to encrypt
  ///
  /// Returns the encrypted string in base64 format as an [EncryptionSuccess], or an [EncryptionFailure] carrying
  /// the error if encryption fails
  Future<EncryptionResult<String>> encryptString(String plainText);

  /// Single-block format: decrypts a base64 encrypted string back to plain text.
  ///
  /// **IMPORTANT:** Input must be base64-encoded string from [encryptString].
  ///
  /// [encryptedText] - The base64 encrypted string to decrypt
  ///
  /// Returns the original plain text as an [EncryptionSuccess], or an [EncryptionFailure] carrying the error if
  /// decryption fails
  Future<EncryptionResult<String>> decryptString(String encryptedText);

  /// Single-block format: encrypts raw bytes (e.g., file content, binary data).
  ///
  /// The output can be decrypted with [decryptData], or, once saved to a file, with [decryptFile] or
  /// [decryptFileToData]. For large payloads, use [encryptDataToFile] or [encryptFile] instead.
  ///
  /// [data] - The bytes to encrypt. Don't modify it until the returned future completes: large inputs may be read
  /// in several steps.
  ///
  /// Returns the encrypted bytes as an [EncryptionSuccess], or an [EncryptionFailure] carrying the error if
  /// encryption fails
  Future<EncryptionResult<Uint8List>> encryptData(Uint8List data);

  /// Either format: decrypts encrypted bytes back to original bytes.
  ///
  /// Chunked data (from [encryptFile] or [encryptDataToFile]) is decrypted segment by segment, so it needs memory
  /// for the input and the plaintext only, and the single-block size limits don't apply. Single-block data (the
  /// output of [encryptData]) is decrypted in one piece. No plaintext is returned unless all of it is authenticated.
  ///
  /// [encryptedData] - The encrypted bytes to decrypt. Don't modify it until the returned future completes: large
  /// inputs may be read in several steps.
  ///
  /// Returns the decrypted bytes as an [EncryptionSuccess], or an [EncryptionFailure] carrying the error if
  /// decryption fails
  Future<EncryptionResult<Uint8List>> decryptData(Uint8List encryptedData);

  /// Chunked format: encrypts the file at [source] into a new file at [destination].
  ///
  /// The file is processed 1 MiB at a time, so memory use doesn't grow with the file size. The output is written to
  /// a temporary file next to [destination] and renamed when complete: on failure, [destination] is left as it was.
  /// An existing [destination] is replaced. [source] and [destination] must be different files.
  ///
  /// The output can be decrypted with [decryptFile] or [decryptFileToData], or, once read into memory, with
  /// [decryptData].
  ///
  /// Returns an [EncryptionSuccess] once [destination] is complete, or an [EncryptionFailure] carrying the error.
  Future<EncryptionResult<void>> encryptFile(String source, String destination);

  /// Either format: decrypts the file at [source] into a new file at [destination].
  ///
  /// Chunked files (from [encryptFile] or [encryptDataToFile]) are processed 1 MiB at a time. Single-block files
  /// (the output of [encryptData]) are decrypted in one piece, with the same size limits as [decryptData]. The
  /// plaintext is written to a temporary file next to [destination] and renamed only once the whole file is
  /// authenticated: on failure, no plaintext is left behind and [destination] is left as it was. An existing
  /// [destination] is replaced. [source] and [destination] must be different files.
  ///
  /// Returns an [EncryptionSuccess] once [destination] is complete, or an [EncryptionFailure] carrying the error.
  Future<EncryptionResult<void>> decryptFile(String source, String destination);

  /// Chunked format: encrypts [data] into a new file at [destination].
  ///
  /// Use it to save data that is already in memory without writing a plaintext file first. Memory use doesn't grow
  /// beyond [data] itself, which is encrypted 1 MiB at a time. Don't modify [data] until the returned future
  /// completes. [destination] is written like in [encryptFile]: complete or not at all, replacing an existing file.
  ///
  /// The output can be decrypted with [decryptFile] or [decryptFileToData], or, once read into memory, with
  /// [decryptData].
  ///
  /// Returns an [EncryptionSuccess] once [destination] is complete, or an [EncryptionFailure] carrying the error.
  Future<EncryptionResult<void>> encryptDataToFile(Uint8List data, String destination);

  /// Either format: decrypts the file at [source] and returns its plaintext, without writing a plaintext file.
  ///
  /// Chunked files (from [encryptFile] or [encryptDataToFile]) need memory for the plaintext plus a few MiB, so
  /// they can be much larger than single-block data. Single-block files (the output of [encryptData])
  /// are decrypted in one piece, with the same size limits as [decryptData]. No plaintext is returned unless the
  /// whole file is authenticated.
  ///
  /// Returns the plaintext as an [EncryptionSuccess], or an [EncryptionFailure] carrying the error.
  Future<EncryptionResult<Uint8List>> decryptFileToData(String source);
}
