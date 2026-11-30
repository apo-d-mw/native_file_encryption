import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:native_file_encryption/native_file_encryption.dart';
import 'package:native_file_encryption/src/adapter/windows/aes_native.dart';
import 'package:native_file_encryption/src/failure_classification.dart';

void main() {
  group('[$AesNative]', () {
    group('NativeCryptoException', () {
      test('shows the NTSTATUS in hex', () {
        const error = NativeCryptoException('Decryption', -0x3FFF5FFE, failureType: EncryptionFailureType.unknown);

        expect(error.toString(), 'Decryption failed with code -1073700862 (0xc000a002)');
      });
    });

    // Not skipped on either side: the Windows CI job fails on skipped tests.
    if (Platform.isWindows) {
      test('loads the DLL', () {
        expect(AesNative.new, returnsNormally);
      });
    } else {
      test('throws NativeLibraryUnavailableError when the DLL can\'t be loaded', () {
        expect(
          AesNative.new,
          throwsA(
            isA<NativeLibraryUnavailableError>()
                .having((e) => e.message, 'message', contains('native_file_encryption.dll'))
                .having((e) => classifyFailure(e), 'type', EncryptionFailureType.nativeLibraryUnavailable),
          ),
        );
      });
    }
  });
}
