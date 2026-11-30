import 'dart:ffi' as ffi;
import 'dart:math';
import 'dart:typed_data';

import 'package:ffi/ffi.dart';

import '../../wipe.dart' as wipe_bytes;

/// A `malloc` buffer passed between isolates by address, so large payloads cross isolates without being copied.
///
/// Native memory is shared by every isolate in the process. The isolate that allocated a [NativeBuffer] owns it and
/// either calls [free] or hands it to the garbage collector with [toUint8List], exactly once.
final class NativeBuffer {
  /// Copying a large payload into native memory happens on the calling isolate. Copying in slices of this size,
  /// with the event loop running in between, keeps each slice well below a frame.
  static const int copySliceLength = 4 * 1024 * 1024;

  final int address;
  final int length;

  ffi.Pointer<ffi.Uint8> get pointer => ffi.Pointer<ffi.Uint8>.fromAddress(address);

  /// The buffer's memory as a list, without copying. Only valid until the buffer is freed.
  Uint8List get bytes => pointer.asTypedList(length);

  NativeBuffer(this.address, this.length);

  /// Allocates a buffer of [length] bytes.
  factory NativeBuffer.allocate(int length) {
    // max(1, ...): malloc(0) may return null on some platforms, which package:ffi reports as an allocation failure.
    return NativeBuffer(malloc<ffi.Uint8>(max(1, length)).address, length);
  }

  /// Copies [bytes] into a new buffer.
  factory NativeBuffer.copyOf(Uint8List bytes) {
    final buffer = NativeBuffer.allocate(bytes.length);
    buffer.bytes.setAll(0, bytes);
    return buffer;
  }

  /// Copies [source] into this buffer at [offset], in slices of [copySliceLength], yielding to the event loop
  /// between slices.
  Future<void> copyFromInSlices(Uint8List source, {int offset = 0}) async {
    final target = bytes;
    for (var start = 0; start < source.length; start += copySliceLength) {
      if (start > 0) await Future<void>.delayed(Duration.zero);
      final end = min(start + copySliceLength, source.length);
      target.setRange(offset + start, offset + end, source, start);
    }
  }

  /// Returns `length` bytes from [offset] as a [Uint8List] without copying, and hands the whole buffer to the
  /// garbage collector: it is freed when the list is collected.
  Uint8List toUint8List({int offset = 0, int? length}) {
    final viewLength = length ?? this.length - offset;
    RangeError.checkValidRange(offset, offset + viewLength, this.length);
    return (pointer + offset).asTypedList(viewLength, finalizer: malloc.nativeFree, token: pointer.cast());
  }

  /// Zeroes the buffer and frees it. Used when a call fails, so plaintext doesn't linger in freed memory: the
  /// input of a failed encryption, or the unauthenticated output of a failed decryption.
  void free() {
    wipe();
    malloc.free(pointer);
  }

  /// Overwrites the whole buffer with zeros.
  void wipe() => wipe_bytes.wipe(bytes);
}
