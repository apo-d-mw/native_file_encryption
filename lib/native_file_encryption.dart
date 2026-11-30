/// AES-256-GCM encryption for Flutter apps, on Windows through Windows CNG and on Android, iOS and macOS through
/// `cryptography_flutter`.
///
/// Create an [EncryptionService] with a 32-byte key and call its methods. Every method returns an [EncryptionResult]
/// instead of throwing.
library;

export 'src/encryption_result.dart';
export 'src/encryption_service.dart';
export 'src/encryption_service_interface.dart';
