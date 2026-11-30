import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:native_file_encryption/native_file_encryption.dart';
import 'package:native_file_encryption/src/adapter/secret_key.dart';
import 'package:native_file_encryption/src/adapter/windows/aes_native.dart';
import 'package:native_file_encryption/src/adapter/windows/native_aes_context_factory.dart';
import 'package:native_file_encryption/src/adapter/windows/native_buffer.dart';
import 'package:native_file_encryption/src/adapter/windows/windows_encryption_adapter.dart';

class MockNativeAesContextFactory extends Mock implements NativeAesContextFactory {}

class MockAesContext extends Mock implements AesContext {}

// Payloads above inlineMaxLength go to the worker isolate, which receives a copy of the mocks. Calls made there are
// not recorded on the mocks here, which is how these tests tell the two paths apart.
const int _inline = WindowsEncryptionAdapter.inlineMaxLength;
const int _worker = WindowsEncryptionAdapter.inlineMaxLength + 1;
// Large enough to be copied into native memory in more than one slice.
const int _multiSlice = NativeBuffer.copySliceLength * 2 + 3;

void main() {
  group('[$WindowsEncryptionAdapter]', () {
    final List<int> testKey = List.generate(32, (i) => i);
    late MockNativeAesContextFactory mockFactory;
    late MockAesContext mockAesContext;
    late WindowsEncryptionAdapter sut;

    setUpAll(() {
      registerFallbackValue(Uint8List(0));
      registerFallbackValue(NativeBuffer(0, 0));
    });

    setUp(() {
      mockFactory = MockNativeAesContextFactory();
      mockAesContext = MockAesContext();

      when(() => mockFactory.create(any())).thenReturn(mockAesContext);
      when(() => mockAesContext.dispose()).thenReturn(null);

      sut = WindowsEncryptionAdapter(key: testKey, contextFactory: mockFactory);
    });

    // The stubs change the buffer in place, like CNG. On the worker path they run in the worker isolate, on the same
    // native memory.
    void stubEncrypt() {
      // Ciphertext = plaintext + 1, tag = 16 × 0xee.
      when(() => mockAesContext.encryptInPlace(any())).thenAnswer((invocation) {
        final bytes = (invocation.positionalArguments.single as NativeBuffer).bytes;
        for (var i = 12; i < bytes.length - 16; i++) {
          bytes[i] = (bytes[i] + 1) % 256;
        }
        bytes.fillRange(bytes.length - 16, bytes.length, 0xee);
      });
    }

    void stubDecrypt() {
      // Plaintext = ciphertext - 1.
      when(() => mockAesContext.decryptInPlace(any())).thenAnswer((invocation) {
        final bytes = (invocation.positionalArguments.single as NativeBuffer).bytes;
        for (var i = 12; i < bytes.length - 16; i++) {
          bytes[i] = (bytes[i] + 255) % 256;
        }
      });
    }

    group('constructor', () {
      for (final length in [0, 16, 24, 31, 33]) {
        test('throws InvalidKeyError for a $length-byte key', () {
          expect(
            () => WindowsEncryptionAdapter(key: List.filled(length, 1), contextFactory: mockFactory),
            throwsA(isA<InvalidKeyError>().having((e) => e.message, 'message', contains('got $length bytes'))),
          );
        });
      }

      test('uses a copy of the key, unaffected by later changes to the caller\'s list', () async {
        stubEncrypt();
        final key = List<int>.generate(32, (i) => i);
        final adapter = WindowsEncryptionAdapter(key: key, contextFactory: mockFactory);
        key[0] = 99;

        await adapter.encryptData(Uint8List(3));

        final usedKey = verify(() => mockFactory.create(captureAny())).captured.last as Uint8List;
        expect(usedKey, equals(List<int>.generate(32, (i) => i)));
      });
    });

    group('encryptData', () {
      for (final (path, length) in [('inline', _inline), ('worker', _worker), ('worker, sliced copy', _multiSlice)]) {
        test('returns nonce + ciphertext + tag from the context ($path)', () async {
          stubEncrypt();
          final plainData = Uint8List.fromList(List.generate(length, (i) => i % 251));

          final result = await sut.encryptData(plainData);

          expect(result.length, equals(12 + length + 16));
          expect(result.sublist(12, 12 + length), equals(plainData.map((b) => (b + 1) % 256).toList()));
          expect(result.sublist(12 + length), equals(List.filled(16, 0xee)));
        });
      }

      test('runs payloads up to inlineMaxLength on the calling isolate', () async {
        stubEncrypt();

        await sut.encryptData(Uint8List(_inline));

        verify(() => mockFactory.create(any())).called(1);
        verify(() => mockAesContext.dispose()).called(1);
      });

      test('runs payloads above inlineMaxLength on the worker isolate', () async {
        stubEncrypt();

        await sut.encryptData(Uint8List(_worker));

        verifyNever(() => mockFactory.create(any()));
      });

      test('nonce is different on each call (randomness)', () async {
        stubEncrypt();
        final plainData = Uint8List.fromList([1, 2, 3]);

        final result1 = await sut.encryptData(plainData);
        final result2 = await sut.encryptData(plainData);

        expect(result1.sublist(0, 12), isNot(equals(result2.sublist(0, 12))));
      });

      test('disposes the context when encryption fails', () async {
        when(() => mockAesContext.encryptInPlace(any())).thenThrow(Exception('Encryption failed with code -2'));

        await expectLater(sut.encryptData(Uint8List(3)), throwsA(isA<Exception>()));
        verify(() => mockAesContext.dispose()).called(1);
      });

      test('rethrows errors from the worker isolate with their original type', () async {
        when(() => mockAesContext.encryptInPlace(any())).thenThrow(Exception('Encryption failed with code -2'));

        await expectLater(
          sut.encryptData(Uint8List(_worker)),
          throwsA(isA<Exception>().having((e) => e.toString(), 'message', contains('code -2'))),
        );
      });
    });

    group('decryptData', () {
      test('throws ArgumentError when encrypted data is shorter than minimum length', () async {
        // 12 (nonce) + 16 (tag) = 28. Sending 27 should fail.
        final tooShortData = Uint8List(27);

        expect(
          () => sut.decryptData(tooShortData),
          throwsA(
            isA<ArgumentError>().having(
              (e) => e.message,
              'message',
              contains('Invalid encrypted data: minimum length is 28 bytes'),
            ),
          ),
        );
      });

      for (final (path, length) in [('inline', _inline), ('worker', _worker), ('worker, sliced copy', _multiSlice)]) {
        test('splits nonce, ciphertext and tag, and returns the plaintext ($path)', () async {
          stubDecrypt();
          final ciphertext = Uint8List.fromList(List.generate(length, (i) => (i % 251) + 1));
          final combined = Uint8List.fromList([...List.filled(12, 1), ...ciphertext, ...List.filled(16, 2)]);

          final result = await sut.decryptData(combined);

          expect(result, equals(ciphertext.map((b) => b - 1).toList()));
        });
      }

      test('hands the context the encrypted data unchanged, as nonce + ciphertext + tag', () async {
        Uint8List? seen;
        when(() => mockAesContext.decryptInPlace(any())).thenAnswer((invocation) {
          seen = Uint8List.fromList((invocation.positionalArguments.single as NativeBuffer).bytes);
        });
        final combined = Uint8List.fromList([
          ...List.generate(12, (i) => i),
          10,
          20,
          30,
          ...List.generate(16, (i) => i),
        ]);

        await sut.decryptData(combined);

        expect(seen, equals(combined));
      });

      test('disposes the context when authentication fails', () async {
        when(() => mockAesContext.decryptInPlace(any())).thenThrow(Exception('Decryption failed with code -2'));

        await expectLater(sut.decryptData(Uint8List(28 + 3)), throwsA(isA<Exception>()));
        verify(() => mockAesContext.dispose()).called(1);
      });

      test('runs ciphertexts above inlineMaxLength on the worker isolate', () async {
        stubDecrypt();

        await sut.decryptData(Uint8List(12 + _worker + 16));

        verifyNever(() => mockFactory.create(any()));
      });

      test('rethrows authentication failures from the worker isolate with their failure type', () async {
        when(() => mockAesContext.decryptInPlace(any())).thenThrow(
          const NativeCryptoException(
            'Decryption',
            -0x3FFF5FFE,
            failureType: EncryptionFailureType.authenticationFailed,
          ),
        );

        await expectLater(
          sut.decryptData(Uint8List(12 + _worker + 16)),
          throwsA(
            isA<NativeCryptoException>()
                .having((e) => e.code, 'code', -0x3FFF5FFE)
                .having((e) => e.failureType, 'failureType', EncryptionFailureType.authenticationFailed),
          ),
        );
      });
    });

    group('String methods', () {
      test('encryptString returns valid base64', () async {
        stubEncrypt();

        final result = await sut.encryptString('Dart');

        expect(base64Decode(result).length, equals(12 + 4 + 16));
      });

      test('decryptString returns original text', () async {
        const originalText = 'Secret Message';
        stubDecrypt();
        // stubDecrypt subtracts 1 from each ciphertext byte.
        final ciphertext = utf8.encode(originalText).map((b) => b + 1);
        final encryptedData = Uint8List.fromList([...List.filled(12, 0), ...ciphertext, ...List.filled(16, 0)]);

        final result = await sut.decryptString(base64Encode(encryptedData));

        expect(result, equals(originalText));
      });
    });
  });
}
