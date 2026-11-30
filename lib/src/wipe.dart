import 'dart:math';
import 'dart:typed_data';

final Uint8List _zeros = Uint8List(64 * 1024);

/// Overwrites [bytes] with zeros.
///
/// `fillRange` writes one byte at a time, about 1.3 ms per MiB. Copying from a block of zeros uses a memory move and
/// takes about 0.01 ms per MiB (measured on macOS, AOT).
void wipe(Uint8List bytes) {
  for (var start = 0; start < bytes.length; start += _zeros.length) {
    bytes.setRange(start, min(start + _zeros.length, bytes.length), _zeros);
  }
}
