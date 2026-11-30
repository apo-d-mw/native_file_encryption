import 'dart:typed_data';

/// Interface for platform-specific AES-GCM encryption adapters.
///
/// This abstraction allows different implementations for different platforms:
/// - Windows: Uses native CNG API via FFI for hardware acceleration
/// - Mobile: Uses FlutterAesGcm from cryptography_flutter package
///           which provides native iOS/Android implementations
///
/// All implementations use the AES-256-GCM encryption algorithm.
abstract class EncryptionAdapterInterface {
  Future<String> encryptString(String plainText);

  Future<String> decryptString(String encryptedText);

  Future<Uint8List> encryptData(Uint8List data);

  Future<Uint8List> decryptData(Uint8List encryptedData);

  /// Encrypts [source] into [destination] in the file format (doc/file_format.md).
  Future<void> encryptFile(String source, String destination);

  /// Decrypts [source] into [destination]: the file format, or else the in-memory format.
  Future<void> decryptFile(String source, String destination);

  /// Encrypts [data] into [destination] in the file format.
  Future<void> encryptDataToFile(Uint8List data, String destination);

  /// Decrypts [source] (the file format, or else the in-memory format) and returns the plaintext.
  Future<Uint8List> decryptFileToData(String source);
}
