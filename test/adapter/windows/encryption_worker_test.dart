import 'dart:isolate';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:native_file_encryption/src/adapter/windows/encryption_worker.dart';
import 'package:native_file_encryption/src/adapter/windows/native_buffer.dart';

class _UnsendableError extends Error {
  final ReceivePort port = ReceivePort();
}

int _square(int x) => x * x;

int _killWorker() {
  Isolate.current.kill(priority: Isolate.immediate);
  return 0;
}

int _throwUnsendable() => throw _UnsendableError();

int _throwStateError() => throw StateError('boom');

NativeBuffer _bytesInWorker() => NativeBuffer.copyOf(Uint8List.fromList([1, 2, 3]));

void main() {
  group('[$EncryptionWorker]', () {
    test('returns the result of the computation', () async {
      expect(await EncryptionWorker.run(() => _square(7)), equals(49));
    });

    test('returns each concurrent result to its own caller', () async {
      final results = await Future.wait([for (var i = 0; i < 50; i++) EncryptionWorker.run(() => _square(i))]);

      expect(results, equals([for (var i = 0; i < 50; i++) i * i]));
    });

    test('rethrows errors with their original type', () async {
      await expectLater(EncryptionWorker.run(_throwStateError), throwsA(isA<StateError>()));
    });

    test('rethrows errors that cannot cross isolates as RemoteError', () async {
      await expectLater(EncryptionWorker.run(_throwUnsendable), throwsA(isA<RemoteError>()));
    });

    test('fails pending computations when the worker dies, then starts a new one', () async {
      await expectLater(EncryptionWorker.run(_killWorker), throwsA(isA<StateError>()));

      expect(await EncryptionWorker.run(() => _square(3)), equals(9));
    });

    test('hands native buffers to the caller without copying', () async {
      final buffer = await EncryptionWorker.run(_bytesInWorker);

      expect(buffer.toUint8List(), equals([1, 2, 3]));
    });
  });
}
