## 0.1.0

- Initial release
- Windows: payloads up to 64 KiB are processed on the calling isolate, and larger ones on one shared, long-lived
  background isolate instead of a new isolate per call. Results come back without an extra copy.
- Windows: each call copies its input once, into native memory in slices of 4 MiB so the calling isolate keeps
  responding, and CNG encrypts and decrypts in place there.
- Android, iOS, macOS: encrypting copies the payload one time fewer, and decrypting two times fewer.
- Android: payloads over 128 MiB return an `EncryptionFailure` instead of crashing the app with a Java
  `OutOfMemoryError`.
- `EncryptionFailure.type` (`EncryptionFailureType`) classifies every failure the same way on all platforms:
  `authenticationFailed`, `invalidInput`, `invalidKey`, `nativeLibraryUnavailable` or `unknown`.
- A key that isn't 32 bytes is detected when `EncryptionService` is created, on every platform. The constructor
  still doesn't throw: every call returns an `EncryptionFailure` of type `invalidKey`. The service keeps its own copy
  of the key.
- Windows: the CNG key object, the native copy of the key and the buffers of failed calls are zeroed before they are
  freed. The DLL returns CNG's status code, so a tag mismatch is reported exactly as `authenticationFailed`.
- `encryptFile` and `decryptFile` encrypt and decrypt files 1 MiB at a time, so memory use doesn't grow with the file
  size. The output is written to a temporary file and renamed when complete. The format is compatible with Google
  Tink's AES-GCM-HKDF streaming encryption (see `doc/file_format.md`). `decryptFile` also reads files containing the
  output of `encryptData`. New failure types for the file methods: `fileNotFound`, `fileAccessDenied`, `diskFull` and
  `fileSystemError`.
- `encryptDataToFile` and `decryptFileToData` use the file format with the plaintext in memory, so data can be stored
  encrypted without a plaintext file on disk. They need memory for the plaintext plus a few MiB.
- `decryptData` detects the format like `decryptFileToData`, so it also reads chunked data already in memory, 1 MiB at
  a time and without the in-memory size limits. `decryptString` still reads only the single-block format.
