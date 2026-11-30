# native_file_encryption

[![pub package](https://img.shields.io/pub/v/native_file_encryption.svg)](https://pub.dev/packages/native_file_encryption)
[![CI](https://github.com/apo-d-mw/native_file_encryption/actions/workflows/ci.yml/badge.svg)](https://github.com/apo-d-mw/native_file_encryption/actions/workflows/ci.yml)

AES-256-GCM encryption for Flutter apps, using each platform's native, hardware-accelerated crypto.

| Platform | How it encrypts |
| --- | --- |
| Windows | Windows CNG (`bcrypt.dll`), through a small bundled DLL (`native_file_encryption.dll`) |
| Android, iOS, macOS | [`cryptography_flutter`](https://pub.dev/packages/cryptography_flutter), which uses the platform's native crypto |

Data encrypted on one platform decrypts on all the others. On Windows the DLL is built with your app and needs no
Visual C++ redistributable.

Linux and web are not supported (see [Limitations](#limitations)).

## Usage

```dart
import 'package:native_file_encryption/native_file_encryption.dart';

final EncryptionServiceInterface service = EncryptionService(secretKey: key); // 32 bytes

final result = await service.encryptData(bytes);
switch (result) {
  case EncryptionSuccess(:final value):
    await file.writeAsBytes(value);
  case EncryptionFailure(:final type, :final error, :final stackTrace):
    log('Encryption failed ($type)', error: error, stackTrace: stackTrace);
}
```

Nothing throws. Every failure comes back as an `EncryptionFailure` with the original error and stack trace.

### Which methods to use

| Your data | Methods |
| --- | --- |
| Bytes or strings in memory, up to about 32 MiB | `encryptData` / `decryptData`, `encryptString` / `decryptString` |
| Files over 32 MiB | `encryptFile` / `decryptFile` |
| Data in memory that you store as an encrypted file, of any size | `encryptDataToFile` / `decryptFileToData` |

The in-memory methods need a few times the payload size in RAM. On Android that memory comes out of the app's Java
heap, which is limited (see [Android payload size](#android-payload-size)). The file methods work through the file
1 MiB at a time, so they need only a few MiB whatever the file size. They work for small files too.

There are two formats, and not every method reads both:

| Format | Written by | Read by |
| --- | --- | --- |
| Single-block | `encryptData`, `encryptString` | `decryptData`, `decryptString`, `decryptFile`, `decryptFileToData` |
| Chunked | `encryptFile`, `encryptDataToFile` | `decryptData`, `decryptFile`, `decryptFileToData` |

Read encrypted data with `decryptData`, `decryptFile` or `decryptFileToData`. They detect the format, so they keep
working when the code that writes your data switches to the chunked format.

### Errors

`EncryptionFailure.type` tells you what went wrong. It's the same on every platform.

| `EncryptionFailureType` | Meaning |
| --- | --- |
| `authenticationFailed` | The data was changed or corrupted, or it was encrypted with a different key. AES-GCM can't tell which. |
| `invalidInput` | The input isn't something this package wrote: too short, not valid base64, not valid UTF-8 after decrypting (`decryptString`), or bigger than the platform allows. |
| `invalidKey` | The key isn't 32 bytes. This is checked when the service is created, and then every call fails with it. |
| `nativeLibraryUnavailable` | Windows only: `native_file_encryption.dll` couldn't be loaded. |
| `fileNotFound` | File methods: the source file, or the destination folder, doesn't exist. |
| `fileAccessDenied` | File methods: no permission to read the source or write the destination. |
| `diskFull` | File methods: the disk ran out of space while writing. |
| `fileSystemError` | File methods: any other file-system error. |
| `unknown` | Anything else, for example running out of memory. Check `error`. |

## Format

Every ciphertext is a single byte sequence:

```
nonce (12 bytes) | ciphertext (same length as the plaintext) | tag (16 bytes)
```

- Algorithm: AES-256-GCM, 32-byte key, 96-bit nonce, 128-bit tag, no associated data.
- `encryptData`/`decryptData` work on raw bytes in this layout. `decryptData` also reads the chunked format (see
  [Large files](#large-files)).
- `encryptString` encrypts the UTF-8 bytes of the string and base64-encodes the result. `decryptString` expects that
  base64 string.

## Large files

```dart
await service.encryptFile('video.mp4', 'video.mp4.enc');
await service.decryptFile('video.mp4.enc', 'video.mp4');

// Without a plaintext file on disk:
await service.encryptDataToFile(bytes, 'photo.jpg.enc');
final result = await service.decryptFileToData('photo.jpg.enc');
```

- The file is processed 1 MiB at a time, so memory use stays low however big the file is.
- If something goes wrong, the destination isn't touched. You get the complete file or nothing.
- A file that was changed, cut short or added to won't decrypt.
- An existing destination file is overwritten.
- `encryptDataToFile` and `decryptFileToData` use the same format, with the plaintext in memory instead of a file.
  They need memory for the plaintext plus a few MiB, so they work far beyond the in-memory limits (on Android too).
- `decryptFile` also reads files written with `encryptData`, so you can switch to the file methods without converting
  existing files. Those older files are still decrypted in one piece, though, so the in-memory size limits apply to
  them.
- `decryptData` reads the chunked format too, for chunked data you already have in memory (for example a file
  inside a zip archive). Like `decryptFileToData`, it decrypts it 1 MiB at a time, so the in-memory size limits
  don't apply.
- The format is compatible with Google's [Tink](https://developers.google.com/tink) streaming encryption, so a
  backend can read and write these files with Tink. See [doc/file_format.md](doc/file_format.md).

## Where the work runs

- **Windows:** payloads up to 64 KiB are encrypted right away on the calling isolate. That takes microseconds.
  Larger ones go to a background isolate that all services share. It starts on first use and then stays alive.
  Large calls run one at a time, in order. The input is copied once into native memory, in 4 MiB steps so the UI
  stays responsive. Don't change the input until the call finishes.
- **Android, iOS, macOS:** payloads under 2000 bytes are encrypted in Dart. Larger ones go to the platform's native
  crypto over a platform channel.

### Android payload size

Android keeps several copies of the payload in the app's Java heap. That heap has a fixed limit per app (often
256 MB), whatever the device's RAM. On the device we measured (256 MB heap), the in-memory methods worked up to
40 MiB and failed from 44 MiB. Failures come back as an `EncryptionFailure`. Payloads over 128 MiB are rejected up
front, because they would crash the app.

`android:largeHeap="true"` in the app's manifest raises the limit on most devices. On the device we measured, the
heap went from 256 to 512 MB, and the working size from about 40 to about 64 MiB.

For anything bigger, use the file methods.

## Performance

Decryption throughput, measured with a 16 MiB payload in memory and a 256 MiB file:

| Device | In memory (`decryptData`) | File to file (`decryptFile`) |
| --- | ---: | ---: |
| Windows, Intel i7-12800H | 2.5 GiB/s | 440 MiB/s |
| macOS, Apple silicon | 1.9–2.1 GiB/s | 960 MiB/s |
| iPhone 17 Pro | 2.1 GiB/s | 660 MiB/s |
| iPhone 13 | 1 GiB/s | 450 MiB/s |
| Samsung Galaxy Tab A9+ | 160 MiB/s | 53 MiB/s |

Small payloads take microseconds (a 1 KiB call is 3–4 µs on Windows). The file methods keep memory flat and the UI
smooth at any size. On Android, iOS and macOS, large in-memory calls freeze the UI briefly, because the platform
channel copies the data on the main isolate: 60–80 ms for 256 MiB on the Mac, and 130–460 ms for 16–64 MiB on the
Galaxy Tab.

Full results and how to run the benchmarks: [benchmark/README.md](https://github.com/apo-d-mw/native_file_encryption/blob/main/benchmark/README.md).

## Limitations

- **Platforms:** Android, iOS, macOS and Windows. Linux and web are not supported. On Linux the package falls back to
  pure Dart, which is slow, blocks the UI for large payloads, and isn't tested beyond the unit tests.
- **Android in-memory size:** the in-memory methods handle about 40 MiB on a typical device (see
  [Android payload size](#android-payload-size)). Use the file methods for anything bigger.
- **No progress or cancellation** for the file methods.
- **No associated data (AAD)** and no key rotation. Keys are 32 raw bytes.
- **Windows:** calls over 64 KiB run one at a time, in order, on one background isolate shared by all services.

## Security notes

- **Key management is up to you.** The package never creates or stores keys. Keep them in the platform keystore (for
  example with `flutter_secure_storage`), never in source code.
- **Every encryption uses a new random nonce**, so encrypting the same data twice gives different output.
- **Tampering is always detected.** If the tag doesn't match, decryption fails and returns nothing.
- **On Windows, key material is wiped from memory the package controls.** The DLL zeroes CNG's copy of the key when
  it's done, and the package zeroes its own native copies and the buffers of failed calls. It can't wipe the
  decrypted result (that's yours), copies of the key in Dart memory (the garbage collector moves objects around), or
  memory owned by the platform's crypto on Android, iOS and macOS.

## Contributing

See [CONTRIBUTING.md](CONTRIBUTING.md) for how the native code is built and checked, how to run the tests, and the
rules for changing the code. Benchmarks and their results are in [benchmark/README.md](benchmark/README.md).
