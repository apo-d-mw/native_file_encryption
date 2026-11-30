import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:native_file_encryption/src/wipe.dart';

void main() {
  group('wipe', () {
    for (final length in [0, 1, 64 * 1024, 64 * 1024 + 1, 1024 * 1024 + 7]) {
      test('zeroes all $length bytes', () {
        final bytes = Uint8List(length)..fillRange(0, length, 0xAB);

        wipe(bytes);

        expect(bytes.every((b) => b == 0), isTrue);
      });
    }

    test('zeroes only the view it is given', () {
      final bytes = Uint8List(10)..fillRange(0, 10, 0xAB);

      wipe(Uint8List.sublistView(bytes, 2, 8));

      expect(bytes, equals([0xAB, 0xAB, 0, 0, 0, 0, 0, 0, 0xAB, 0xAB]));
    });
  });
}
