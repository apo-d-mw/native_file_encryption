import 'dart:ffi' as ffi;

import 'package:ffi/ffi.dart';
import 'package:flutter/foundation.dart';

import '../../encryption_result.dart';
import '../../failure_classification.dart';
import 'native_buffer.dart';

// C struct mapping
base class AesContextNative extends ffi.Opaque {}

typedef AesContextPointer = ffi.Pointer<AesContextNative>;

// C function signatures
typedef AesGcmInitNative = AesContextPointer Function(ffi.Pointer<ffi.Uint8> key, ffi.Size keyLen);
typedef AesGcmInitDart = AesContextPointer Function(ffi.Pointer<ffi.Uint8> key, int keyLen);

typedef AesGcmDecryptNative = ffi.Int32 Function(
  AesContextPointer ctx,
  ffi.Pointer<ffi.Uint8> ciphertext,
  ffi.Size ciphertextLen,
  ffi.Pointer<ffi.Uint8> nonce,
  ffi.Size nonceLen,
  ffi.Pointer<ffi.Uint8> aad,
  ffi.Size aadLen,
  ffi.Pointer<ffi.Uint8> tag,
  ffi.Size tagLen,
  ffi.Pointer<ffi.Uint8> plaintext,
  ffi.Pointer<ffi.Size> plaintextLen,
);
typedef AesGcmDecryptDart = int Function(
  AesContextPointer ctx,
  ffi.Pointer<ffi.Uint8> ciphertext,
  int ciphertextLen,
  ffi.Pointer<ffi.Uint8> nonce,
  int nonceLen,
  ffi.Pointer<ffi.Uint8> aad,
  int aadLen,
  ffi.Pointer<ffi.Uint8> tag,
  int tagLen,
  ffi.Pointer<ffi.Uint8> plaintext,
  ffi.Pointer<ffi.Size> plaintextLen,
);

typedef AesGcmEncryptNative = ffi.Int32 Function(
  AesContextPointer ctx,
  ffi.Pointer<ffi.Uint8> plaintext,
  ffi.Size plaintextLen,
  ffi.Pointer<ffi.Uint8> nonce,
  ffi.Size nonceLen,
  ffi.Pointer<ffi.Uint8> aad,
  ffi.Size aadLen,
  ffi.Pointer<ffi.Uint8> ciphertext,
  ffi.Pointer<ffi.Size> ciphertextLen,
  ffi.Pointer<ffi.Uint8> tag,
  ffi.Size tagLen,
);
typedef AesGcmEncryptDart = int Function(
  AesContextPointer ctx,
  ffi.Pointer<ffi.Uint8> plaintext,
  int plaintextLen,
  ffi.Pointer<ffi.Uint8> nonce,
  int nonceLen,
  ffi.Pointer<ffi.Uint8> aad,
  int aadLen,
  ffi.Pointer<ffi.Uint8> ciphertext,
  ffi.Pointer<ffi.Size> ciphertextLen,
  ffi.Pointer<ffi.Uint8> tag,
  int tagLen,
);

typedef AesGcmFreeNative = ffi.Void Function(AesContextPointer ctx);
typedef AesGcmFreeDart = void Function(AesContextPointer ctx);

class AesNative {
  late final ffi.DynamicLibrary _lib;
  late final AesGcmInitDart _init;
  late final AesGcmDecryptDart _decrypt;
  late final AesGcmEncryptDart _encrypt;
  late final AesGcmFreeDart _free;

  /// Opens the DLL and looks up its functions. Throws [NativeLibraryUnavailableError] if either fails.
  AesNative() {
    try {
      _lib = ffi.DynamicLibrary.open('native_file_encryption.dll');
      _init = _lib.lookup<ffi.NativeFunction<AesGcmInitNative>>('aes_gcm_init').asFunction();
      _decrypt = _lib.lookup<ffi.NativeFunction<AesGcmDecryptNative>>('aes_gcm_decrypt').asFunction();
      _encrypt = _lib.lookup<ffi.NativeFunction<AesGcmEncryptNative>>('aes_gcm_encrypt').asFunction();
      _free = _lib.lookup<ffi.NativeFunction<AesGcmFreeNative>>('aes_gcm_free').asFunction();
    } on ArgumentError catch (error, stackTrace) {
      Error.throwWithStackTrace(NativeLibraryUnavailableError(error), stackTrace);
    }
  }

  AesContext createContext(Uint8List key) {
    if (key.length != 32) {
      throw ArgumentError('Key must be 32 bytes for AES-256');
    }

    final keyPtr = malloc<ffi.Uint8>(key.length);
    final keyBytes = keyPtr.asTypedList(key.length)..setAll(0, key);

    final ctx = _init(keyPtr, key.length);
    keyBytes.fillRange(0, key.length, 0);
    malloc.free(keyPtr);

    if (ctx == ffi.nullptr) {
      throw Exception('Failed to initialize AES context');
    }

    return AesContext._(ctx, this);
  }
}

/// A CNG AES-256-GCM key. Encrypts and decrypts [NativeBuffer]s in place, in the package's wire format
/// `nonce | ciphertext | tag`.
///
/// In-place operation (input and output pointing to the same memory) is supported by `BCryptEncrypt` and
/// `BCryptDecrypt`. It means a call needs no buffer besides the one holding the data.
class AesContext {
  static const int nonceLength = 12;
  static const int tagLength = 16;
  // aes_gcm_encrypt/aes_gcm_decrypt return the NTSTATUS of a failed CNG call. This is STATUS_AUTH_TAG_MISMATCH
  // (0xC000A002) as a signed 32-bit value.
  static const int _statusAuthTagMismatch = -0x3FFF5FFE;

  final AesContextPointer _ctx;
  final AesNative _native;
  bool _disposed = false;

  AesContext._(this._ctx, this._native);

  /// Encrypts [buffer] in place. It must hold `nonce | plaintext | tagLength spare bytes`; afterwards it holds
  /// `nonce | ciphertext | tag`.
  void encryptInPlace(NativeBuffer buffer) {
    final (nonce, text, textLength, tag) = _split(buffer);
    using((arena) {
      final ciphertextLen = arena<ffi.Size>()..value = textLength;
      final result = _native._encrypt(
        _ctx,
        text,
        textLength,
        nonce,
        nonceLength,
        ffi.nullptr,
        0,
        text,
        ciphertextLen,
        tag,
        tagLength,
      );
      if (result != 0) {
        throw NativeCryptoException('Encryption', result, failureType: EncryptionFailureType.unknown);
      }
      // GCM ciphertext is exactly as long as the plaintext; anything else would break the layout.
      if (ciphertextLen.value != textLength) {
        throw StateError('Expected $textLength ciphertext bytes, got ${ciphertextLen.value}');
      }
    });
  }

  /// Decrypts [buffer] in place. It must hold `nonce | ciphertext | tag`; afterwards the plaintext is at
  /// `[nonceLength, buffer.length - tagLength)`. If the tag doesn't match, it throws and the buffer content is
  /// undefined.
  void decryptInPlace(NativeBuffer buffer) {
    final (nonce, text, textLength, tag) = _split(buffer);
    using((arena) {
      final plaintextLen = arena<ffi.Size>()..value = textLength;
      final result = _native._decrypt(
        _ctx,
        text,
        textLength,
        nonce,
        nonceLength,
        ffi.nullptr,
        0,
        tag,
        tagLength,
        text,
        plaintextLen,
      );
      if (result != 0) {
        throw NativeCryptoException(
          'Decryption',
          result,
          failureType: result == _statusAuthTagMismatch
              ? EncryptionFailureType.authenticationFailed
              : EncryptionFailureType.unknown,
        );
      }
      if (plaintextLen.value != textLength) {
        throw StateError('Expected $textLength plaintext bytes, got ${plaintextLen.value}');
      }
    });
  }

  void dispose() {
    if (!_disposed) {
      _native._free(_ctx);
      _disposed = true;
    }
  }

  (ffi.Pointer<ffi.Uint8>, ffi.Pointer<ffi.Uint8>, int, ffi.Pointer<ffi.Uint8>) _split(NativeBuffer buffer) {
    if (_disposed) throw StateError('Context already disposed');
    final textLength = buffer.length - nonceLength - tagLength;
    if (textLength < 0) {
      throw ArgumentError('Buffer must be at least ${nonceLength + tagLength} bytes, got ${buffer.length}');
    }
    final nonce = buffer.pointer;
    final text = nonce + nonceLength;
    return (nonce, text, textLength, text + textLength);
  }
}

/// `native_file_encryption.dll` couldn't be loaded, or doesn't export the expected functions.
///
/// Extends [ArgumentError] and keeps the message of [cause], the error thrown by `DynamicLibrary.open` or `lookup`.
class NativeLibraryUnavailableError extends ArgumentError implements ClassifiedError {
  final ArgumentError cause;

  @override
  EncryptionFailureType get failureType => EncryptionFailureType.nativeLibraryUnavailable;

  NativeLibraryUnavailableError(this.cause) : super(cause.message, cause.name);
}

/// A native AES-GCM call returned error [code].
class NativeCryptoException implements Exception, ClassifiedError {
  final String operation;
  final int code;
  @override
  final EncryptionFailureType failureType;

  const NativeCryptoException(this.operation, this.code, {required this.failureType});

  @override
  String toString() => '$operation failed with code $code (0x${code.toUnsigned(32).toRadixString(16)})';
}
