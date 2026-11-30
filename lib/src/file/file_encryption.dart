import 'dart:io';
import 'dart:math';

import 'package:flutter/foundation.dart';

import '../wipe.dart';

import 'file_format.dart';
import 'segment_cipher.dart';

/// Implements the file methods (`encryptFile`, `decryptFile`, `encryptDataToFile`, `decryptFileToData`) and the
/// format detection of `decryptData` on top of an adapter's [SegmentCipher] and its in-memory decryption.
class FileEncryption {
  final Uint8List _key;
  final SegmentCipher Function(Uint8List fileKey) _createSegmentCipher;
  final Future<Uint8List> Function(Uint8List encryptedData) _decryptInMemory;
  final int? _maxInMemoryLength;
  final int _segmentSize;
  final Random _random;

  /// `decryptInMemory` decrypts files in the in-memory format. Such files longer than `maxInMemoryLength` are
  /// rejected before they are read.
  FileEncryption({
    required this._key,
    required this._createSegmentCipher,
    required this._decryptInMemory,
    this._maxInMemoryLength,
    this._segmentSize = FileFormat.defaultSegmentSize,
    Random? random,
  }) : _random = random ?? Random.secure();

  Future<void> encryptFile(String source, String destination) async {
    await _checkDistinct(source, destination);
    final input = await File(source).open();
    try {
      final length = await input.length();
      // One buffer for every segment, wiped once at the end. Ciphers are done with their input when their future
      // completes.
      final buffer = Uint8List(min(length, FileFormat.segmentPlaintextLength(_segmentSize, 1)));
      try {
        await _writeAtomically(destination, (output) async {
          await _encrypt(length, (offset, segmentLength) async {
            final plaintext = Uint8List.sublistView(buffer, 0, segmentLength);
            await _readInto(input, plaintext, 0);
            return plaintext;
          }, output);
          // The source grew while it was being read: the output would silently miss the rest.
          if (await input.position() != await input.length()) {
            throw FileSystemException('The source file changed while it was being encrypted', input.path);
          }
        });
      } finally {
        wipe(buffer);
      }
    } finally {
      await input.close();
    }
  }

  Future<void> encryptDataToFile(Uint8List data, String destination) {
    return _writeAtomically(destination, (output) {
      return _encrypt(
        data.length,
        (offset, length) async => Uint8List.sublistView(data, offset, offset + length),
        output,
      );
    });
  }

  Future<void> decryptFile(String source, String destination) async {
    await _checkDistinct(source, destination);
    await _readEncrypted(source, (input, length, start, segmentSize) async {
      if (segmentSize != null) {
        await _writeAtomically(
          destination,
          (output) =>
              _decrypt(length, start, segmentSize, _segmentReader(input, length, segmentSize), output.writeFrom),
        );
      } else {
        final plaintext = await _decryptInMemoryFormat(input, length, start);
        await _writeAtomically(destination, (output) => output.writeFrom(plaintext));
      }
    });
  }

  Future<Uint8List> decryptFileToData(String source) {
    return _readEncrypted(source, (input, length, start, segmentSize) async {
      if (segmentSize == null) return _decryptInMemoryFormat(input, length, start);
      return _decryptToMemory(length, start, segmentSize, _segmentReader(input, length, segmentSize));
    });
  }

  /// Decrypts [encryptedData] in either format: the file format segment by segment, anything else in one piece.
  Future<Uint8List> decryptData(Uint8List encryptedData) {
    final segmentSize = FileFormat.parseSegmentSize(encryptedData);
    if (segmentSize == null) return _decryptSingleBlock(encryptedData);
    return _decryptToMemory(
      encryptedData.length,
      encryptedData,
      segmentSize,
      (offset, length) async => Uint8List.sublistView(encryptedData, offset, offset + length),
    );
  }

  /// Encrypts [length] bytes, obtained segment by segment from [read], into [output].
  Future<void> _encrypt(
    int length,
    Future<Uint8List> Function(int offset, int length) read,
    RandomAccessFile output,
  ) async {
    final salt = _randomBytes(FileFormat.saltLength);
    final noncePrefix = _randomBytes(FileFormat.noncePrefixLength);
    final header = FileFormat.buildHeader(_segmentSize, salt, noncePrefix);
    final fileKey = await FileFormat.deriveFileKey(
      _key,
      salt,
      Uint8List.sublistView(header, 0, FileFormat.prefixLength),
    );
    final cipher = _createSegmentCipher(fileKey);
    fileKey.fillRange(0, fileKey.length, 0);
    try {
      await output.writeFrom(header);
      var offset = 0;
      for (var index = 0; ; index++) {
        final capacity = FileFormat.segmentPlaintextLength(_segmentSize, index);
        final remaining = length - offset;
        final last = remaining <= capacity;
        final plaintext = await read(offset, last ? remaining : capacity);
        final nonce = FileFormat.segmentNonce(noncePrefix, index, last: last);
        await output.writeFrom(await cipher.encrypt(nonce, plaintext));
        if (last) break;
        offset += capacity;
      }
    } finally {
      cipher.dispose();
    }
  }

  /// Opens [source], reads its start and passes it to [handle], with the segment size if it's in the file format or
  /// null otherwise.
  Future<T> _readEncrypted<T>(
    String source,
    Future<T> Function(RandomAccessFile input, int length, Uint8List start, int? segmentSize) handle,
  ) async {
    final input = await File(source).open();
    try {
      final length = await input.length();
      final start = await _readFully(input, min(length, FileFormat.headerLength));
      return await handle(input, length, start, FileFormat.parseSegmentSize(start));
    } finally {
      await input.close();
    }
  }

  /// Decrypts a file in the file format into one buffer, which is wiped if any segment fails.
  Future<Uint8List> _decryptToMemory(int length, Uint8List header, int segmentSize, _SegmentReader read) async {
    final result = Uint8List(FileFormat.plaintextLength(segmentSize, length - FileFormat.headerLength));
    var offset = 0;
    try {
      await _decrypt(length, header, segmentSize, read, (plaintext) async {
        result.setAll(offset, plaintext);
        offset += plaintext.length;
      });
    } catch (_) {
      // Don't leave unauthenticated plaintext in memory.
      wipe(result);
      rethrow;
    }
    return result;
  }

  /// Reads the segments of a file in the file format from [input], whose header has already been read, into one
  /// buffer reused for every segment.
  _SegmentReader _segmentReader(RandomAccessFile input, int length, int segmentSize) {
    Uint8List? buffer;
    return (offset, readLength) async {
      final ciphertext = Uint8List.sublistView(
        buffer ??= Uint8List(min(length - FileFormat.headerLength, segmentSize)),
        0,
        readLength,
      );
      await _readInto(input, ciphertext, 0);
      return ciphertext;
    };
  }

  /// Decrypts the segments of a file in the file format, [length] bytes in all, whose first
  /// [FileFormat.headerLength] bytes are in [header] (which may hold more), and passes
  /// each plaintext segment to [consume], which must be done with it when its future completes. [read] returns the
  /// ciphertext of each segment in order.
  Future<void> _decrypt(
    int length,
    Uint8List header,
    int segmentSize,
    _SegmentReader read,
    Future<void> Function(Uint8List plaintext) consume,
  ) async {
    if (length < FileFormat.headerLength + FileFormat.tagLength) {
      throw InvalidFileError('Encrypted file too short: $length bytes');
    }
    final salt = Uint8List.sublistView(
      header,
      FileFormat.prefixLength + 1,
      FileFormat.prefixLength + 1 + FileFormat.saltLength,
    );
    final noncePrefix = Uint8List.sublistView(
      header,
      FileFormat.prefixLength + 1 + FileFormat.saltLength,
      FileFormat.headerLength,
    );
    final fileKey = await FileFormat.deriveFileKey(
      _key,
      salt,
      Uint8List.sublistView(header, 0, FileFormat.prefixLength),
    );
    final cipher = _createSegmentCipher(fileKey);
    fileKey.fillRange(0, fileKey.length, 0);
    var remaining = length - FileFormat.headerLength;
    var offset = FileFormat.headerLength;
    try {
      for (var index = 0; ; index++) {
        final segmentLength = FileFormat.segmentLength(segmentSize, index);
        final last = remaining <= segmentLength;
        final readLength = last ? remaining : segmentLength;
        if (readLength < FileFormat.tagLength) {
          throw InvalidFileError('Encrypted file ends in a segment of $readLength bytes');
        }
        final ciphertext = await read(offset, readLength);
        final nonce = FileFormat.segmentNonce(noncePrefix, index, last: last);
        // Not wiped here: the platform channel returns read-only lists. Windows wipes its buffer on dispose.
        await consume(await cipher.decrypt(nonce, ciphertext));
        if (last) break;
        remaining -= segmentLength;
        offset += segmentLength;
      }
    } finally {
      cipher.dispose();
    }
  }

  /// Decrypts a file in the in-memory format, of which [start] has already been read.
  Future<Uint8List> _decryptInMemoryFormat(RandomAccessFile input, int length, Uint8List start) async {
    final maxLength = _maxInMemoryLength;
    if (maxLength != null && length > maxLength) {
      throw ArgumentError.value(length, 'length', 'File too large to decrypt in one piece on this platform');
    }
    final encrypted = Uint8List(length)..setAll(0, start);
    await _readInto(input, encrypted, start.length);
    return _decryptSingleBlock(encrypted);
  }

  /// Decrypts [encrypted] in the in-memory format (`nonce | ciphertext | tag`).
  Future<Uint8List> _decryptSingleBlock(Uint8List encrypted) async {
    try {
      return await _decryptInMemory(encrypted);
    } catch (error, stackTrace) {
      // Not readable as the in-memory format either. Data starting with the magic most likely comes from a newer
      // version of the package.
      if (FileFormat.hasMagic(encrypted)) {
        Error.throwWithStackTrace(
          InvalidFileError(
            'Unsupported encrypted file format (version ${encrypted.length > 4 ? encrypted[4] : '?'})',
            error,
          ),
          stackTrace,
        );
      }
      rethrow;
    }
  }

  /// Runs [write] on a temporary file next to [destination], then renames it to [destination]. On failure the
  /// temporary file is deleted, so a failed decryption leaves no plaintext behind.
  Future<void> _writeAtomically(String destination, Future<void> Function(RandomAccessFile output) write) async {
    final temporary = File('$destination.${_randomHex(8)}.tmp');
    final output = await temporary.open(mode: FileMode.writeOnly);
    try {
      try {
        await write(output);
        await output.flush();
      } finally {
        await output.close();
      }
      await temporary.rename(destination);
    } catch (_) {
      try {
        await temporary.delete();
      } on FileSystemException {
        // Already gone, or can't be deleted: the original error matters more.
      }
      rethrow;
    }
  }

  Future<void> _checkDistinct(String source, String destination) async {
    if (File(source).absolute.path == File(destination).absolute.path ||
        (await File(source).exists() &&
            await File(destination).exists() &&
            await FileSystemEntity.identical(source, destination))) {
      throw ArgumentError.value(destination, 'destination', 'Source and destination are the same file');
    }
  }

  Uint8List _randomBytes(int length) => Uint8List.fromList(List<int>.generate(length, (_) => _random.nextInt(256)));

  String _randomHex(int length) => List<String>.generate(length, (_) => _random.nextInt(16).toRadixString(16)).join();

  static Future<Uint8List> _readFully(RandomAccessFile input, int length) async {
    final bytes = Uint8List(length);
    await _readInto(input, bytes, 0);
    return bytes;
  }

  static Future<void> _readInto(RandomAccessFile input, Uint8List bytes, int start) async {
    var position = start;
    while (position < bytes.length) {
      final read = await input.readInto(bytes, position);
      if (read == 0) throw FileSystemException('The source file changed while it was being read', input.path);
      position += read;
    }
  }
}

/// Returns the [length] ciphertext bytes of the segment at [offset] in the encrypted data. Called once per segment,
/// in order. The returned list may be reused by the next call.
typedef _SegmentReader = Future<Uint8List> Function(int offset, int length);

/// The source of `decryptFile` isn't a file this package can read.
class InvalidFileError extends ArgumentError {
  /// The error from reading the file in the in-memory format, if that was tried.
  final Object? cause;

  InvalidFileError(String super.message, [this.cause]);
}
