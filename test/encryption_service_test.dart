import 'package:cryptography/cryptography.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:native_file_encryption/native_file_encryption.dart';
import 'package:native_file_encryption/src/adapter/encryption_adapter_factory.dart';
import 'package:native_file_encryption/src/adapter/encryption_adapter_interface.dart';
import 'package:native_file_encryption/src/adapter/secret_key.dart';

class MockEncryptionAdapterFactory extends Mock implements EncryptionAdapterFactory {}

class MockEncryptionAdapter extends Mock implements EncryptionAdapterInterface {}

void main() {
  final testKey = List<int>.generate(32, (index) => index);

  group('[$EncryptionService]', () {
    late MockEncryptionAdapterFactory factory;
    late MockEncryptionAdapter mockAdapter;
    late EncryptionService sut;

    setUp(() {
      factory = MockEncryptionAdapterFactory();
      mockAdapter = MockEncryptionAdapter();

      when(() => factory.getAdapter(any())).thenAnswer((_) => mockAdapter);

      sut = EncryptionService(secretKey: testKey, factory: factory);
    });

    group('key selection', () {
      test('builds the adapter with the key it was given', () {
        final captured = verify(() => factory.getAdapter(captureAny())).captured.single;

        expect(captured, equals(testKey));
      });
    });

    group('encryptData', () {
      test('returns encrypted data on success', () async {
        final plainData = Uint8List.fromList([1, 2, 3]);
        final encryptedData = Uint8List.fromList([4, 5, 6]);
        when(() => mockAdapter.encryptData(plainData)).thenAnswer((_) async => encryptedData);

        final result = await sut.encryptData(plainData);

        expect(result, isA<EncryptionSuccess<Uint8List>>().having((r) => r.value, 'value', equals(encryptedData)));
        verify(() => mockAdapter.encryptData(plainData)).called(1);
      });

      test('returns failure when adapter throws exception', () async {
        final plainData = Uint8List.fromList([1, 2, 3]);
        final error = Exception('Encryption failed');
        when(() => mockAdapter.encryptData(plainData)).thenThrow(error);

        final result = await sut.encryptData(plainData);

        expect(result, isA<EncryptionFailure<Uint8List>>().having((r) => r.error, 'error', same(error)));
        verify(() => mockAdapter.encryptData(plainData)).called(1);
      });
    });

    group('decryptData', () {
      test('returns decrypted data on success', () async {
        final encryptedData = Uint8List.fromList([4, 5, 6]);
        final decryptedData = Uint8List.fromList([1, 2, 3]);
        when(() => mockAdapter.decryptData(encryptedData)).thenAnswer((_) async => decryptedData);

        final result = await sut.decryptData(encryptedData);

        expect(result, isA<EncryptionSuccess<Uint8List>>().having((r) => r.value, 'value', equals(decryptedData)));
        verify(() => mockAdapter.decryptData(encryptedData)).called(1);
      });

      test('returns failure when adapter throws exception', () async {
        final encryptedData = Uint8List.fromList([4, 5, 6]);
        final error = Exception('Decryption failed');
        when(() => mockAdapter.decryptData(encryptedData)).thenThrow(error);

        final result = await sut.decryptData(encryptedData);

        expect(result, isA<EncryptionFailure<Uint8List>>().having((r) => r.error, 'error', same(error)));
        verify(() => mockAdapter.decryptData(encryptedData)).called(1);
      });

      test('returns failure when adapter completes with an error asynchronously', () async {
        final encryptedData = Uint8List.fromList([4, 5, 6]);
        when(() => mockAdapter.decryptData(encryptedData)).thenAnswer((_) async => throw StateError('async'));

        final result = await sut.decryptData(encryptedData);

        expect(result, isA<EncryptionFailure<Uint8List>>().having((r) => r.error, 'error', isA<StateError>()));
      });
    });

    group('encryptString', () {
      test('returns encrypted string on success', () async {
        const plainText = 'Hello';
        const encryptedText = 'base64EncryptedText';
        when(() => mockAdapter.encryptString(plainText)).thenAnswer((_) async => encryptedText);

        final result = await sut.encryptString(plainText);

        expect(result, isA<EncryptionSuccess<String>>().having((r) => r.value, 'value', encryptedText));
        verify(() => mockAdapter.encryptString(plainText)).called(1);
      });

      test('returns failure when adapter throws exception', () async {
        const plainText = 'Hello';
        final error = Exception('Encryption failed');
        when(() => mockAdapter.encryptString(plainText)).thenThrow(error);

        final result = await sut.encryptString(plainText);

        expect(result, isA<EncryptionFailure<String>>().having((r) => r.error, 'error', same(error)));
        verify(() => mockAdapter.encryptString(plainText)).called(1);
      });
    });

    group('decryptString', () {
      test('returns decrypted string on success', () async {
        const encryptedText = 'base64EncryptedText';
        const decryptedText = 'Hello';
        when(() => mockAdapter.decryptString(encryptedText)).thenAnswer((_) async => decryptedText);

        final result = await sut.decryptString(encryptedText);

        expect(result, isA<EncryptionSuccess<String>>().having((r) => r.value, 'value', decryptedText));
        verify(() => mockAdapter.decryptString(encryptedText)).called(1);
      });

      test('returns failure when adapter throws exception', () async {
        const encryptedText = 'base64EncryptedText';
        final error = Exception('Decryption failed');
        when(() => mockAdapter.decryptString(encryptedText)).thenThrow(error);

        final result = await sut.decryptString(encryptedText);

        expect(result, isA<EncryptionFailure<String>>().having((r) => r.error, 'error', same(error)));
        verify(() => mockAdapter.decryptString(encryptedText)).called(1);
      });
    });

    group('failure type', () {
      test('reports the type of the adapter\'s error and keeps the error itself', () async {
        final encryptedData = Uint8List(3);
        final error = SecretBoxAuthenticationError();
        when(() => mockAdapter.decryptData(encryptedData)).thenThrow(error);

        final result = await sut.decryptData(encryptedData);

        expect(
          result,
          isA<EncryptionFailure<Uint8List>>()
              .having((r) => r.type, 'type', EncryptionFailureType.authenticationFailed)
              .having((r) => r.error, 'error', same(error)),
        );
      });

      test('reports unknown for errors it doesn\'t recognise', () async {
        when(() => mockAdapter.encryptString(any())).thenThrow(StateError('anything'));

        final result = await sut.encryptString('Hello');

        expect(result, isA<EncryptionFailure<String>>().having((r) => r.type, 'type', EncryptionFailureType.unknown));
      });
    });

    group('adapter creation failure', () {
      test('does not throw, and every call returns the error with its type', () async {
        final error = InvalidKeyError(16);
        final failingFactory = MockEncryptionAdapterFactory();
        when(() => failingFactory.getAdapter(any())).thenThrow(error);

        final service = EncryptionService(secretKey: testKey, factory: failingFactory);

        final results = [
          await service.encryptData(Uint8List(1)),
          await service.decryptData(Uint8List(1)),
          await service.encryptString('a'),
          await service.decryptString('a'),
        ];
        for (final result in results) {
          expect(
            result,
            isA<EncryptionFailure<Object>>()
                .having((r) => r.error, 'error', same(error))
                .having((r) => r.type, 'type', EncryptionFailureType.invalidKey),
          );
        }
      });
    });
  });

  // The real factory and adapters: a wrong key length behaves the same on every platform.
  group('[$EncryptionService] with an invalid key', () {
    tearDown(() => debugDefaultTargetPlatformOverride = null);

    for (final platform in [TargetPlatform.windows, TargetPlatform.android, TargetPlatform.iOS, TargetPlatform.linux]) {
      for (final length in [0, 16, 31, 33]) {
        test('${platform.name}: every call returns invalidKey for a $length-byte key', () async {
          debugDefaultTargetPlatformOverride = platform;
          final service = EncryptionService(secretKey: List.filled(length, 1));

          final results = [
            await service.encryptData(Uint8List(1)),
            await service.decryptData(Uint8List(40)),
            await service.encryptString('a'),
            await service.decryptString('AAAA'),
          ];
          for (final result in results) {
            expect(
              result,
              isA<EncryptionFailure<Object>>()
                  .having((r) => r.type, 'type', EncryptionFailureType.invalidKey)
                  .having((r) => r.error, 'error', isA<ArgumentError>()),
            );
          }
        });
      }
    }
  });
}
