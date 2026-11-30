/// Outcome of an [EncryptionServiceInterface] call: either [EncryptionSuccess] or [EncryptionFailure].
sealed class EncryptionResult<T> {
  /// Base constructor for the two subclasses.
  const EncryptionResult();
}

/// The operation succeeded and produced [value].
final class EncryptionSuccess<T> extends EncryptionResult<T> {
  /// The result of the operation. `null` for methods that return `EncryptionResult<void>`.
  final T value;

  /// Creates a success carrying [value].
  const EncryptionSuccess(this.value);
}

/// The operation failed with [error], thrown at [stackTrace].
///
/// [type] says what kind of failure it was, the same way on every platform. [error] is the original error, for
/// logging.
final class EncryptionFailure<T> extends EncryptionResult<T> {
  /// The original error or exception, unchanged.
  final Object error;

  /// Where [error] was thrown.
  final StackTrace stackTrace;

  /// What kind of failure this is. [EncryptionFailureType.unknown] if it doesn't fit any other type.
  final EncryptionFailureType type;

  /// Creates a failure for [error] thrown at [stackTrace], of the given [type].
  const EncryptionFailure(this.error, this.stackTrace, {this.type = EncryptionFailureType.unknown});
}

/// What kind of failure an [EncryptionFailure] is.
enum EncryptionFailureType {
  /// Decryption found that the data doesn't match its authentication tag: it was modified, truncated or corrupted,
  /// or it was encrypted with a different key. AES-GCM can't tell these cases apart.
  authenticationFailed,

  /// The input can't be processed: encrypted data shorter than nonce and tag (28 bytes), a string that isn't valid
  /// base64, decrypted bytes that aren't valid UTF-8 (`decryptString`), or a payload over the platform's size limit
  /// (128 MiB on Android). For `decryptFile`: a file that isn't in a format this package writes, or one written by a
  /// newer version of the package.
  invalidInput,

  /// The secret key isn't 32 bytes long. Every call of that [EncryptionService] fails this way.
  invalidKey,

  /// The native library (`native_file_encryption.dll` on Windows) couldn't be loaded, for example because it is
  /// missing from the app bundle.
  nativeLibraryUnavailable,

  /// File methods: the source file, or the destination's folder, doesn't exist.
  fileNotFound,

  /// File methods: no permission to read the source or to write the destination.
  fileAccessDenied,

  /// File methods: the disk ran out of space while writing the destination.
  diskFull,

  /// File methods: any other file-system error. [EncryptionFailure.error] is the `FileSystemException`.
  fileSystemError,

  /// Anything else, for example the platform running out of memory. [EncryptionFailure.error] has the details.
  unknown,
}
