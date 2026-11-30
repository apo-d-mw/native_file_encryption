import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:native_file_encryption/native_file_encryption.dart';
import 'package:native_file_encryption/src/adapter/mobile/mobile_encryption_adapter.dart';
import 'package:native_file_encryption/src/adapter/windows/windows_encryption_adapter.dart';
import 'package:native_file_encryption/src/failure_classification.dart';

void main() {
  final key = List<int>.generate(32, (i) => 255 - i);
  final skip = Platform.isWindows ? null : 'Windows CNG is only available on Windows';

  group('cross adapter', () {
    late WindowsEncryptionAdapter windows;
    late MobileEncryptionAdapter mobile;

    setUp(() {
      windows = WindowsEncryptionAdapter(key: key);
      mobile = MobileEncryptionAdapter(key: key);
    });

    // 65536 is the last size the Windows adapter runs inline; 65537 and 1 MiB go through its worker isolate.
    for (final length in [0, 1, 1999, 2000, 65536, 65537, 1024 * 1024]) {
      final data = Uint8List.fromList(List<int>.generate(length, (i) => (i * 31 + 7) % 256));

      test('windows encrypt -> mobile decrypt ($length bytes)', () async {
        expect(await mobile.decryptData(await windows.encryptData(data)), equals(data));
      }, skip: skip);

      test('mobile encrypt -> windows decrypt ($length bytes)', () async {
        expect(await windows.decryptData(await mobile.encryptData(data)), equals(data));
      }, skip: skip);
    }

    // 1 MiB runs on the Windows worker isolate, so the error has to cross isolates with its type intact.
    for (final length in [3, 1024 * 1024]) {
      test('both adapters report a tampered ciphertext as authenticationFailed ($length bytes)', () async {
        final encrypted = await mobile.encryptData(Uint8List(length));
        encrypted[encrypted.length - 1] ^= 0x01;

        for (final adapter in [windows, mobile]) {
          await expectLater(
            adapter.decryptData(encrypted),
            throwsA(predicate((Object e) => classifyFailure(e) == EncryptionFailureType.authenticationFailed)),
          );
        }
      }, skip: skip);
    }

    test('windows encryptString -> mobile decryptString', () async {
      const text = 'Grüße aus Gütersloh ✓';

      expect(await mobile.decryptString(await windows.encryptString(text)), equals(text));
    }, skip: skip);

    test('mobile encryptString -> windows decryptString', () async {
      const text = 'Grüße aus Gütersloh ✓';

      expect(await windows.decryptString(await mobile.encryptString(text)), equals(text));
    }, skip: skip);
  });
}
