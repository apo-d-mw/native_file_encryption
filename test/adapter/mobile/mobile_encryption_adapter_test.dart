import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:native_file_encryption/src/adapter/secret_key.dart';
import 'package:native_file_encryption/src/adapter/mobile/mobile_encryption_adapter.dart';

void main() {
  group('[$MobileEncryptionAdapter]', () {
    late MobileEncryptionAdapter sut;
    late List<int> testKey;

    setUp(() {
      testKey = List.generate(32, (i) => i);
      sut = MobileEncryptionAdapter(key: testKey);
    });

    group('constructor', () {
      for (final length in [0, 16, 24, 31, 33]) {
        test('throws InvalidKeyError for a $length-byte key', () {
          expect(
            () => MobileEncryptionAdapter(key: List.filled(length, 1)),
            throwsA(isA<InvalidKeyError>().having((e) => e.message, 'message', contains('got $length bytes'))),
          );
        });
      }

      test('uses a copy of the key, unaffected by later changes to the caller\'s list', () async {
        final plainData = utf8.encode('TastyIcecream');
        final encrypted = await sut.encryptData(plainData);
        testKey[0] = 99;

        expect(await sut.decryptData(encrypted), equals(plainData));
      });
    });

    group('encryptData and decryptData', () {
      test('encrypts and decrypts data correctly', () async {
        final plainData = utf8.encode('TastyIcecream');

        final encrypted = await sut.encryptData(plainData);
        final decrypted = await sut.decryptData(encrypted);

        expect(decrypted, equals(plainData));
      });

      test('encrypted data is different from plaintext', () async {
        final plainData = utf8.encode('TastyIcecream');

        final encrypted = await sut.encryptData(plainData);

        expect(encrypted, isNot(equals(plainData)));
      });

      test('encrypts empty data correctly', () async {
        final plainData = utf8.encode('');

        final encrypted = await sut.encryptData(plainData);
        final decrypted = await sut.decryptData(encrypted);

        expect(decrypted, equals(plainData));
      });

      test('produces different ciphertext for same plaintext on multiple encryptions', () async {
        final plainData = utf8.encode('TastyIcecream');

        final encrypted1 = await sut.encryptData(plainData);
        final encrypted2 = await sut.encryptData(plainData);

        final decrypted1 = await sut.decryptData(encrypted1);
        final decrypted2 = await sut.decryptData(encrypted2);

        expect(encrypted1, isNot(equals(encrypted2)));
        expect(decrypted1, equals(decrypted2));
      });

      test('decrypts input that is a view at an offset into a larger buffer', () async {
        final plainData = Uint8List.fromList(List.generate(5000, (i) => i % 256));
        final encrypted = await sut.encryptData(plainData);
        final padded = Uint8List(encrypted.length + 10)..setAll(7, encrypted);

        final decrypted = await sut.decryptData(Uint8List.sublistView(padded, 7, 7 + encrypted.length));

        expect(decrypted, equals(plainData));
      });

      test('leaves the encrypted input unchanged', () async {
        final encrypted = await sut.encryptData(Uint8List.fromList(List.generate(5000, (i) => i % 256)));
        final before = Uint8List.fromList(encrypted);

        await sut.decryptData(encrypted);

        expect(encrypted, equals(before));
      });

      test('throws when decrypting invalid data', () async {
        final invalidData = Uint8List.fromList([1, 2, 3]);

        expect(() => sut.decryptData(invalidData), throwsA(isA<ArgumentError>()));
      });

      test('throws when decrypting tampered ciphertext', () async {
        final plainData = utf8.encode('TastyIcecream');
        final encrypted = await sut.encryptData(plainData);

        encrypted[10] = encrypted[10] + 1;

        expect(() => sut.decryptData(encrypted), throwsException);
      });
    });

    group('encryptString and decryptString', () {
      test('encrypts and decrypts string correctly', () async {
        const plainText = 'Hello, World!';

        final encrypted = await sut.encryptString(plainText);
        final decrypted = await sut.decryptString(encrypted);

        expect(decrypted, equals(plainText));
      });

      test('encrypted string is base64 encoded', () async {
        const plainText = 'Test';

        final encrypted = await sut.encryptString(plainText);

        expect(() => base64Decode(encrypted), returnsNormally);
      });

      test('encrypts empty string correctly', () async {
        const plainText = '';

        final encrypted = await sut.encryptString(plainText);
        final decrypted = await sut.decryptString(encrypted);

        expect(decrypted, equals(plainText));
      });

      test('produces different ciphertext for same plaintext on multiple encryptions', () async {
        const plainText = 'Test';

        final encrypted1 = await sut.encryptString(plainText);
        final encrypted2 = await sut.encryptString(plainText);

        final decrypted1 = await sut.decryptString(encrypted1);
        final decrypted2 = await sut.decryptString(encrypted2);

        expect(encrypted1, isNot(equals(encrypted2)));
        expect(decrypted1, equals(decrypted2));
      });

      test('throws when decrypting an invalid string', () async {
        const invalidBase64 = 'not-valid-base64!!!';

        expect(() => sut.decryptString(invalidBase64), throwsA(isA<FormatException>()));
      });
    });

    group('Android size limit', () {
      const tooLong = MobileEncryptionAdapter.androidMaxLength + 1;

      setUp(() => debugDefaultTargetPlatformOverride = TargetPlatform.android);
      tearDown(() => debugDefaultTargetPlatformOverride = null);

      test('encryptData refuses payloads over androidMaxLength', () async {
        await expectLater(sut.encryptData(Uint8List(tooLong)), throwsA(isA<ArgumentError>()));
      });

      test('decryptData refuses ciphertexts whose plaintext is over androidMaxLength', () async {
        await expectLater(sut.decryptData(Uint8List(12 + tooLong + 16)), throwsA(isA<ArgumentError>()));
      });

      test('encryptString refuses strings whose UTF-8 form is over androidMaxLength', () async {
        await expectLater(sut.encryptString('a' * tooLong), throwsA(isA<ArgumentError>()));
      });

      test('decryptString refuses ciphertexts whose plaintext is over androidMaxLength', () async {
        await expectLater(sut.decryptString(base64Encode(Uint8List(12 + tooLong + 16))), throwsA(isA<ArgumentError>()));
      });

      test('still handles payloads within the limit', () async {
        final plainData = Uint8List.fromList(List.generate(5000, (i) => i % 256));

        expect(await sut.decryptData(await sut.encryptData(plainData)), equals(plainData));
      });
    });
  });
}
