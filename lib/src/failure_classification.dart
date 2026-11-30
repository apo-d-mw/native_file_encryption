import 'dart:io';

import 'package:cryptography/cryptography.dart';

import 'encryption_result.dart';

/// An error thrown by this package that knows its own [EncryptionFailureType].
abstract interface class ClassifiedError {
  EncryptionFailureType get failureType;
}

/// Maps an error thrown by an adapter to the [EncryptionFailureType] reported to callers.
EncryptionFailureType classifyFailure(Object error) {
  return switch (error) {
    ClassifiedError(:final failureType) => failureType,
    SecretBoxAuthenticationError() => EncryptionFailureType.authenticationFailed,
    // Invalid base64 or UTF-8.
    FormatException() => EncryptionFailureType.invalidInput,
    // Input too short to hold nonce and tag, or over the platform's size limit.
    ArgumentError() => EncryptionFailureType.invalidInput,
    PathNotFoundException() => EncryptionFailureType.fileNotFound,
    PathAccessException() => EncryptionFailureType.fileAccessDenied,
    FileSystemException(osError: OSError(:final errorCode)) when _isDiskFull(errorCode) =>
      EncryptionFailureType.diskFull,
    FileSystemException() => EncryptionFailureType.fileSystemError,
    _ => EncryptionFailureType.unknown,
  };
}

/// ENOSPC on POSIX systems; ERROR_HANDLE_DISK_FULL and ERROR_DISK_FULL on Windows.
bool _isDiskFull(int errorCode) => Platform.isWindows ? errorCode == 39 || errorCode == 112 : errorCode == 28;
