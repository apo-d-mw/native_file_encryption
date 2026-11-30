# Contributing

## Compatibility

- Data encrypted by an older version must keep decrypting. Don't change the in-memory format
  (`nonce | ciphertext | tag`, AES-256-GCM, no associated data) or the [file format](doc/file_format.md). If a new
  format is needed, add it next to the old one.
- `test/golden_vector_test.dart` holds fixed ciphertexts that check this. Don't regenerate them to make a test pass.
- Methods don't throw. Failures come back as an `EncryptionFailure`, also in new methods.
- Performance changes come with before and after numbers from `benchmark/`.

## Code style

- `dart format -l 120 .` and `flutter analyze` with zero issues.
- Single quotes, explicit return types, and no `!` null assertions.
- Class members in this order: fields and getters, constructors, public methods, private methods.
- Comments only where the reason isn't obvious from the code. Public API gets dartdoc.
- Tests use `flutter_test` and `mocktail`, grouped as `group('[$ClassName]', ...)`.
- User-visible changes get a line in `CHANGELOG.md`.

## Tests

```bash
flutter test
```

This runs on every platform. The Windows backend tests (golden vectors, cross-platform tests) only run on Windows,
with `native_file_encryption.dll` on the loader path. Build the example app first (`flutter build windows` in
`example/`) and copy the DLL from `example/build/windows/x64/runner/Release/` next to the test runner, or add that
folder to `PATH`. Elsewhere those tests are skipped.

CI runs format, analyze and tests on Linux, macOS and Windows. The Windows job fails if any test is skipped, so the
Windows backend is always tested for real. The Linux job also runs `dart pub publish --dry-run` and
[pana](https://pub.dev/packages/pana), and fails if any pub point is missing.

## Native code (Windows)

`src/aes_native.cpp` is a small C++ wrapper around Windows CNG (`BCryptOpenAlgorithmProvider`,
`BCryptGenerateSymmetricKey`, `BCryptEncrypt`, `BCryptDecrypt` in GCM mode). It exports four functions, which
`lib/src/adapter/windows/aes_native.dart` looks up:

- `aes_gcm_init`
- `aes_gcm_encrypt`
- `aes_gcm_decrypt`
- `aes_gcm_free`

`aes_gcm_encrypt` and `aes_gcm_decrypt` return 0 on success, -1 for invalid arguments, and otherwise CNG's `NTSTATUS`
(`STATUS_AUTH_TAG_MISMATCH` when the tag doesn't match). `aes_gcm_free` zeroes the key material before freeing it.

Flutter's Windows build compiles the DLL (`src/CMakeLists.txt`, `windows/CMakeLists.txt`) and puts it next to the
app's executable.

The DLL always links the static release C runtime (`/MT`). A debug runtime (`VCRUNTIME140D.dll`, `ucrtbased.dll`) is
only installed with Visual Studio and can't be redistributed. A DLL linked against it works on a developer machine
and fails everywhere else with error 126 ("The specified module could not be found").

### Checking a build

CI does both checks on every push. To do them by hand, open a Developer Command Prompt and point them at the built
DLL (for example `example\build\windows\x64\runner\Release\native_file_encryption.dll`):

1. **Dependencies** must be only `KERNEL32.dll` and `bcrypt.dll`:

   ```
   dumpbin /dependents native_file_encryption.dll
   ```

   An entry ending in `D.dll`, or `ucrtbased.dll`, means a debug runtime slipped in. `VCRUNTIME140.dll` means the
   dynamic runtime was linked.

2. **Exports** must include all four functions above:

   ```
   dumpbin /exports native_file_encryption.dll
   ```

   If they're missing, the DLL still loads but fails on first use.

Before a release, also try the app on a machine **without** Visual Studio. Runtime problems only show up there.

## Benchmarks

`benchmark/` is a separate Flutter app that measures speed, memory and UI stalls on desktop and mobile. See
[benchmark/README.md](benchmark/README.md) for how to run it and for all results so far. Don't run benchmarks in CI:
shared runners are too noisy.
