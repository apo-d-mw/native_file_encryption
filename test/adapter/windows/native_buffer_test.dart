import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:native_file_encryption/src/adapter/windows/native_buffer.dart';

void main() {
  group('[$NativeBuffer]', () {
    test('copyOf copies the bytes', () {
      final buffer = NativeBuffer.copyOf(Uint8List.fromList([1, 2, 3]));

      expect(buffer.toUint8List(), equals([1, 2, 3]));
    });

    test('copyFromInSlices copies across several slices at an offset', () async {
      const length = NativeBuffer.copySliceLength * 2 + 5;
      final source = Uint8List.fromList(List.generate(length, (i) => i % 253));
      final buffer = NativeBuffer.allocate(length + 7)..bytes.fillRange(0, length + 7, 0xaa);

      await buffer.copyFromInSlices(source, offset: 4);

      final bytes = buffer.toUint8List();
      expect(bytes.sublist(0, 4), equals([0xaa, 0xaa, 0xaa, 0xaa]));
      expect(bytes.sublist(4, 4 + length), equals(source));
      expect(bytes.sublist(4 + length), equals([0xaa, 0xaa, 0xaa]));
    });

    test('copyFromInSlices lets the event loop run between slices', () async {
      const length = NativeBuffer.copySliceLength * 3;
      final buffer = NativeBuffer.allocate(length);
      var timerRan = false;
      Future<void>.delayed(Duration.zero, () => timerRan = true);

      await buffer.copyFromInSlices(Uint8List(length));

      expect(timerRan, isTrue);
      buffer.free();
    });

    test('toUint8List returns a view of the requested range', () {
      final buffer = NativeBuffer.copyOf(Uint8List.fromList([0, 1, 2, 3, 4, 5]));

      expect(buffer.toUint8List(offset: 2, length: 3), equals([2, 3, 4]));
    });

    test('toUint8List rejects a range outside the buffer', () {
      final buffer = NativeBuffer.copyOf(Uint8List(4));

      expect(() => buffer.toUint8List(offset: 2, length: 3), throwsRangeError);
      buffer.free();
    });

    test('wipe overwrites every byte with zero', () {
      final buffer = NativeBuffer.copyOf(Uint8List.fromList(List.generate(1000, (i) => i % 255 + 1)));

      buffer.wipe();

      expect(buffer.toUint8List(), equals(Uint8List(1000)));
    });

    test('allocate accepts a length of zero', () {
      final buffer = NativeBuffer.allocate(0);

      expect(buffer.toUint8List(), isEmpty);
    });
  });
}
