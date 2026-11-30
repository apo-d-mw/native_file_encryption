import 'dart:io';

import 'package:cryptography/cryptography.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:native_file_encryption/native_file_encryption.dart';
import 'package:native_file_encryption/src/adapter/secret_key.dart';
import 'package:native_file_encryption/src/adapter/windows/aes_native.dart';
import 'package:native_file_encryption/src/failure_classification.dart';
import 'package:native_file_encryption/src/file/file_encryption.dart';

void main() {
  group('classifyFailure', () {
    final cases = <String, (Object, EncryptionFailureType)>{
      'SecretBoxAuthenticationError': (SecretBoxAuthenticationError(), .authenticationFailed),
      'CNG decryption failure': (
        const NativeCryptoException('Decryption', -0x3FFF5FFE, failureType: .authenticationFailed),
        .authenticationFailed,
      ),
      'CNG encryption failure': (const NativeCryptoException('Encryption', -2, failureType: .unknown), .unknown),
      'FormatException (base64, UTF-8)': (const FormatException('bad'), .invalidInput),
      'ArgumentError (too short, too large)': (ArgumentError('too short'), .invalidInput),
      'InvalidKeyError': (InvalidKeyError(16), .invalidKey),
      'NativeLibraryUnavailableError': (
        NativeLibraryUnavailableError(ArgumentError('no dll')),
        .nativeLibraryUnavailable,
      ),
      'InvalidFileError': (InvalidFileError('unsupported version'), .invalidInput),
      'PathNotFoundException': (const PathNotFoundException('a', OSError('', 2)), .fileNotFound),
      'PathAccessException': (const PathAccessException('a', OSError('', 13)), .fileAccessDenied),
      'FileSystemException with the disk-full code': (
        FileSystemException('write failed', 'a', OSError('', Platform.isWindows ? 112 : 28)),
        .diskFull,
      ),
      'FileSystemException with another code': (
        const FileSystemException('write failed', 'a', OSError('', 5)),
        .fileSystemError,
      ),
      'FileSystemException without an OS error': (const FileSystemException('changed while reading'), .fileSystemError),
      'StateError': (StateError('worker stopped'), .unknown),
      'Exception': (Exception('anything'), .unknown),
    };

    for (final MapEntry(key: name, value: (error, type)) in cases.entries) {
      test('maps $name to ${type.name}', () {
        expect(classifyFailure(error), type);
      });
    }
  });
}
