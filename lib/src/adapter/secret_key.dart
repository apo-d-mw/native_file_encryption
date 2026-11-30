import 'dart:typed_data';

import '../encryption_result.dart';
import '../failure_classification.dart';

/// Length of an AES-256 key in bytes.
const int secretKeyLength = 32;

/// The secret key passed to `EncryptionService` doesn't have [secretKeyLength] bytes.
class InvalidKeyError extends ArgumentError implements ClassifiedError {
  @override
  EncryptionFailureType get failureType => EncryptionFailureType.invalidKey;

  InvalidKeyError(int length)
    : super('Expected a $secretKeyLength-byte key for AES-256, got $length bytes', 'secretKey');
}

/// Returns a copy of [key], so later changes to the caller's list don't affect the adapter, or throws
/// [InvalidKeyError] if it doesn't have [secretKeyLength] bytes.
Uint8List checkedSecretKey(List<int> key) {
  if (key.length != secretKeyLength) throw InvalidKeyError(key.length);
  return Uint8List.fromList(key);
}
