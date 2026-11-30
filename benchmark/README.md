# native_file_encryption benchmarks

Measures `EncryptionService.encryptData` and `decryptData` through the public API, on whichever backend the platform
selects (Windows CNG on Windows, `cryptography_flutter` elsewhere). It runs as an integration test in profile mode
(AOT-compiled, like release) through `flutter drive`, so the same command works on desktop and mobile.

Not run in CI: shared runners are too noisy for meaningful numbers.

## Running

The platform runner folders (`android/`, `ios/`, `macos/`, `linux/`, `windows/`) are generated boilerplate, so they
are not committed. Generate the ones you need once per checkout, from this directory:

```bash
flutter create --empty --no-pub --platforms=windows --org dev.example.nfe .   # or macos,linux,android,ios
```

Then run:

```bash
flutter pub get
flutter drive --profile -d <device> \
  --driver=test_driver/integration_test.dart \
  --target=integration_test/encryption_benchmark_test.dart \
  --dart-define=NFE_BENCH_LABEL=baseline
```

`<device>` is `windows`, `macos` or `linux` for desktop, or an Android/iOS device id from `flutter devices`. Mobile
needs a physical device: emulators and simulators don't give representative numbers. iOS needs an Apple account
signed in to Xcode (Settings → Accounts); Flutter picks the development team at build time.

The driver prints a Markdown table and saves JSON and Markdown copies under `build/benchmark_results/` (git-ignored).

On Windows, in PowerShell, put the command on one line, or end each line with a backtick instead of `\`.

### Options

| `--dart-define` | Default | Meaning |
| --- | --- | --- |
| `NFE_BENCH_SIZES` | `1K,64K,1M,16M,256M` | Comma-separated payload sizes; `K` = KiB, `M` = MiB. |
| `NFE_BENCH_LABEL` | `unlabelled` | Label stored with the results, e.g. `baseline` or `item-2`. |

On devices with little RAM, leave out `256M`, for example `NFE_BENCH_SIZES=1K,64K,1M,16M`. A 256 MiB payload can need
several GiB, and crashes the app on the Android and 4 GB iOS devices measured below.

### File methods

`integration_test/file_benchmark_test.dart` measures `encryptFile` and `decryptFile` the same way, with files in the
app's temporary directory. Its default sizes are `1M,16M,80M,256M`; `NFE_BENCH_SIZES` and `NFE_BENCH_LABEL` work as
above. The device needs free storage for three copies of the largest size.

```bash
flutter drive --profile -d <device> --driver=test_driver/integration_test.dart --target=integration_test/file_benchmark_test.dart --dart-define=NFE_BENCH_LABEL=item-8
```

### Windows per-call overhead

`integration_test/windows_overhead_test.dart` splits the fixed cost of one Windows call into its parts (isolate
spawn, worker-isolate round trip, DLL load, CNG provider open, key import, inline encrypt at several sizes). It calls
`native_file_encryption.dll` and `bcrypt.dll` through its own bindings and skips on other platforms:

```bash
flutter drive --profile -d windows --driver=test_driver/integration_test.dart --target=integration_test/windows_overhead_test.dart
```

## Method

For each size, smallest first:

1. **One monitored encrypt and one monitored decrypt.** During each, a 4 ms heartbeat timer on the main isolate
   records the longest gap between ticks and samples the process RSS.
2. **A round-trip check.** The decrypted output must equal the input, so a failing backend can't be timed by mistake.
3. **Timed runs** for each operation: warm-up iterations (10%, at least one) are discarded, then 200 / 200 / 30 / 7 / 3
   timed iterations for 1 KiB / 64 KiB / 1 MiB / 16 MiB / 256 MiB.

Columns:

- **Median / Min:** wall time of one `encryptData` or `decryptData` call, including any isolate hop or platform
  channel round trip.
- **Throughput:** payload size divided by the median.
- **Peak RSS:** the highest process RSS sampled during the monitored run, the closest proxy for "how much memory does
  this need".
- **RSS Δ:** peak RSS minus the RSS just before the monitored run. It understates the cost when the GC runs during the
  operation, and RSS rarely drops after a GC, so read it as a lower bound. Peak RSS includes garbage from preparing
  the payload and ciphertext. Running one size alone (`NFE_BENCH_SIZES=256M`) gave almost the same peak on macOS, so
  smaller sizes don't inflate the larger ones.
- **Max stall:** the longest time the main isolate couldn't run its event loop, i.e. how long a Flutter UI would freeze.
  Shown from 1 MiB up; below that the operation is shorter than the timer resolution. On Windows the default timer
  resolution is about 15.6 ms, so stalls up to that size are normal there and don't mean blocking.
- **Missed frames:** the number of 60 Hz frame budgets (16.7 ms) that fitted inside stalls longer than one frame.

Numbers vary between runs by roughly ±10%. Compare runs from the same machine and treat smaller differences as
noise.

## Baseline

### macOS

- Machine: Apple silicon, 18 cores, macOS 27.2.1
- Backend: `cryptography_flutter`. Payloads below 2000 bytes use pure Dart; larger ones go over the platform channel to
  CryptoKit.
- Flutter 3.47.2, Dart 3.13.2, profile mode

| Size | Op | Iter | Median | Min | Throughput | Peak RSS | RSS Δ | Max stall | Missed frames |
| ---: | --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| 1 KiB | encrypt | 200 | 51 µs | 47 µs | 19.1 MiB/s | 120 MiB | 0 MiB | – | – |
| 1 KiB | decrypt | 200 | 26 µs | 25 µs | 37.6 MiB/s | 120 MiB | 0 MiB | – | – |
| 64 KiB | encrypt | 200 | 46 µs | 42 µs | 1358.7 MiB/s | 145 MiB | 0 MiB | – | – |
| 64 KiB | decrypt | 200 | 46 µs | 42 µs | 1358.7 MiB/s | 145 MiB | 0 MiB | – | – |
| 1 MiB | encrypt | 30 | 863 µs | 773 µs | 1158.7 MiB/s | 164 MiB | 6 MiB | 1 ms | 0 |
| 1 MiB | decrypt | 30 | 830 µs | 513 µs | 1204.8 MiB/s | 164 MiB | 0 MiB | 2 ms | 0 |
| 16 MiB | encrypt | 7 | 10.55 ms | 10.32 ms | 1516.3 MiB/s | 329 MiB | 16 MiB | 8 ms | 0 |
| 16 MiB | decrypt | 7 | 10.42 ms | 10.15 ms | 1535.4 MiB/s | 329 MiB | 0 MiB | 6 ms | 0 |
| 256 MiB | encrypt | 3 | 168.97 ms | 151.95 ms | 1515.1 MiB/s | 3034 MiB | 512 MiB | 61 ms | 8 |
| 256 MiB | decrypt | 3 | 158.57 ms | 152.89 ms | 1614.4 MiB/s | 3290 MiB | 256 MiB | 83 ms | 8 |

Observations:

- 1 KiB is slower per call than 64 KiB, because pure Dart runs below the 2000-byte channel threshold. At this size it
  is still only tens of microseconds per call.
- At 256 MiB, peak RSS is about 12× the payload, and the main isolate stalls for 60–80 ms, most likely because the
  platform channel copies the buffer on the main isolate.

### Windows

- Machine: 12th Gen Intel Core i7-12800H, 20 logical cores, Windows (build 26300)
- Backend: Windows CNG via `native_file_encryption.dll`, one `Isolate.run` per call
- Flutter 3.47.2, Dart 3.13.2, profile mode

| Size | Op | Iter | Median | Min | Throughput | Peak RSS | RSS Δ | Max stall | Missed frames |
| ---: | --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| 1 KiB | encrypt | 200 | 526 µs | 330 µs | 1.9 MiB/s | 164 MiB | 14 MiB | – | – |
| 1 KiB | decrypt | 200 | 483 µs | 295 µs | 2.0 MiB/s | 167 MiB | 4 MiB | – | – |
| 64 KiB | encrypt | 200 | 550 µs | 344 µs | 113.6 MiB/s | 202 MiB | 0 MiB | – | – |
| 64 KiB | decrypt | 200 | 627 µs | 376 µs | 99.7 MiB/s | 202 MiB | 0 MiB | – | – |
| 1 MiB | encrypt | 30 | 3.50 ms | 2.11 ms | 286.0 MiB/s | 215 MiB | 1 MiB | 3 ms | 0 |
| 1 MiB | decrypt | 30 | 3.67 ms | 2.21 ms | 272.3 MiB/s | 216 MiB | 1 MiB | 4 ms | 0 |
| 16 MiB | encrypt | 7 | 26.26 ms | 23.76 ms | 609.2 MiB/s | 314 MiB | 33 MiB | 7 ms | 0 |
| 16 MiB | decrypt | 7 | 26.10 ms | 23.82 ms | 613.1 MiB/s | 346 MiB | 48 MiB | 6 ms | 0 |
| 256 MiB | encrypt | 3 | 503.94 ms | 467.90 ms | 508.0 MiB/s | 2009 MiB | 768 MiB | 112 ms | 21 |
| 256 MiB | decrypt | 3 | 515.20 ms | 441.03 ms | 496.9 MiB/s | 2265 MiB | 768 MiB | 87 ms | 18 |

Observations:

- **About 0.5 ms fixed cost per call.** 1 KiB and 64 KiB take the same time, so small calls are all overhead: each call
  spawns an isolate, opens the DLL, opens the CNG provider and imports the key. That is about 10× the per-call cost of
  pure Dart on macOS. Item 2 targets this.
- **Throughput tops out at about 0.5–0.6 GiB/s**, roughly a third of what CryptoKit reached on the Mac and the iPhone 17
  Pro, although CNG uses AES-NI. The copies around the native call (into `malloc` buffers, back out with `Uint8List.fromList`, then
  into the combined output) are the likely limit. Item 3 targets this.
- **256 MiB adds 768 MiB of RSS (3× the payload)** and stalls the main isolate for 87–112 ms, even though the work
  runs in another isolate: `Isolate.run` copies the 256 MiB input on the calling isolate before the worker starts.
  Item 3's `TransferableTypedData` targets this.

### iOS: iPhone 17 Pro

- Device: iPhone 17 Pro (iPhone18,1), 6 cores, iOS 27.2.1, connected wirelessly
- Backend: `cryptography_flutter`. Payloads below 2000 bytes use pure Dart; larger ones go over the platform channel to
  CryptoKit.
- Flutter 3.47.2, Dart 3.13.2, profile mode

| Size | Op | Iter | Median | Min | Throughput | Peak RSS | RSS Δ | Max stall | Missed frames |
| ---: | --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| 1 KiB | encrypt | 200 | 138 µs | 101 µs | 7.1 MiB/s | 56 MiB | 0 MiB | – | – |
| 1 KiB | decrypt | 200 | 48 µs | 43 µs | 20.3 MiB/s | 56 MiB | 0 MiB | – | – |
| 64 KiB | encrypt | 200 | 75 µs | 56 µs | 833.3 MiB/s | 65 MiB | 0 MiB | – | – |
| 64 KiB | decrypt | 200 | 61 µs | 54 µs | 1024.6 MiB/s | 64 MiB | 0 MiB | – | – |
| 1 MiB | encrypt | 30 | 1.17 ms | 869 µs | 858.4 MiB/s | 82 MiB | 6 MiB | 1 ms | 0 |
| 1 MiB | decrypt | 30 | 1.14 ms | 709 µs | 876.4 MiB/s | 82 MiB | 0 MiB | 3 ms | 0 |
| 16 MiB | encrypt | 7 | 9.74 ms | 9.41 ms | 1642.2 MiB/s | 231 MiB | 16 MiB | 12 ms | 0 |
| 16 MiB | decrypt | 7 | 10.42 ms | 9.79 ms | 1536.0 MiB/s | 247 MiB | 16 MiB | 8 ms | 0 |
| 256 MiB | encrypt | 3 | 202.60 ms | 185.30 ms | 1263.5 MiB/s | 2679 MiB | 507 MiB | 92 ms | 11 |
| 256 MiB | decrypt | 3 | 235.23 ms | 214.20 ms | 1088.3 MiB/s | 2935 MiB | 256 MiB | 223 ms | 15 |

Observations:

- Same shape as macOS: about 1.5 GiB/s from 16 MiB up, and pure Dart below 2000 bytes is slower per call (138 µs for
  1 KiB encrypt).
- At 256 MiB, peak RSS is about 11× the payload, and decrypt stalls the main isolate for 223 ms (15 missed frames).

### iOS: iPhone 13

- Device: iPhone 13 (iPhone14,5), 4 GB RAM, iOS 27.2.1
- **256 MiB does not complete.** iOS ends the app during the 256 MiB step, after 16 MiB finished, most likely for
  exceeding its memory limit: the iPhone 17 Pro needed about 2.9 GiB of RSS for this size. With the current
  whole-buffer API, payloads of this size are not usable on 4 GB devices.

Run with `NFE_BENCH_SIZES=1K,64K,1M,16M`:

| Size | Op | Iter | Median | Min | Throughput | Peak RSS | RSS Δ | Max stall | Missed frames |
| ---: | --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| 1 KiB | encrypt | 200 | 150 µs | 117 µs | 6.5 MiB/s | 56 MiB | 0 MiB | – | – |
| 1 KiB | decrypt | 200 | 77 µs | 70 µs | 12.7 MiB/s | 56 MiB | 0 MiB | – | – |
| 64 KiB | encrypt | 200 | 92 µs | 66 µs | 679.3 MiB/s | 61 MiB | 0 MiB | – | – |
| 64 KiB | decrypt | 200 | 83 µs | 76 µs | 753.0 MiB/s | 61 MiB | 0 MiB | – | – |
| 1 MiB | encrypt | 30 | 1.64 ms | 1.45 ms | 610.1 MiB/s | 79 MiB | 6 MiB | 1 ms | 0 |
| 1 MiB | decrypt | 30 | 1.62 ms | 1.51 ms | 617.7 MiB/s | 79 MiB | 0 MiB | 3 ms | 0 |
| 16 MiB | encrypt | 7 | 17.99 ms | 17.52 ms | 889.4 MiB/s | 195 MiB | 16 MiB | 23 ms | 1 |
| 16 MiB | decrypt | 7 | 20.21 ms | 19.80 ms | 791.5 MiB/s | 195 MiB | 0 MiB | 17 ms | 1 |

Roughly half the iPhone 17 Pro's throughput. At 16 MiB the main isolate already misses a frame per call.

### Android: Samsung Galaxy Tab A9+

- Device: Samsung Galaxy Tab A9+ 5G (SM-X216B), Snapdragon 695, 8 cores, about 3.5 GB RAM, Android 16, over USB
- Backend: `cryptography_flutter`. Payloads below 2000 bytes use pure Dart; larger ones go over the platform channel to
  the Android crypto provider.
- Flutter 3.47.2, Dart 3.13.2, profile mode

Run with `NFE_BENCH_SIZES=1K,64K,1M,16M`:

| Size | Op | Iter | Median | Min | Throughput | Peak RSS | RSS Δ | Max stall | Missed frames |
| ---: | --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| 1 KiB | encrypt | 200 | 178 µs | 171 µs | 5.5 MiB/s | 135 MiB | 0 MiB | – | – |
| 1 KiB | decrypt | 200 | 151 µs | 146 µs | 6.5 MiB/s | 135 MiB | 0 MiB | – | – |
| 64 KiB | encrypt | 200 | 2.01 ms | 1.29 ms | 31.1 MiB/s | 140 MiB | 1 MiB | – | – |
| 64 KiB | decrypt | 200 | 1.72 ms | 1.05 ms | 36.3 MiB/s | 140 MiB | 1 MiB | – | – |
| 1 MiB | encrypt | 30 | 22.89 ms | 8.62 ms | 43.7 MiB/s | 164 MiB | 2 MiB | 13 ms | 0 |
| 1 MiB | decrypt | 30 | 13.42 ms | 8.00 ms | 74.5 MiB/s | 167 MiB | 3 MiB | 18 ms | 1 |
| 16 MiB | encrypt | 7 | 110.21 ms | 99.14 ms | 145.2 MiB/s | 347 MiB | 0 MiB | 142 ms | 9 |
| 16 MiB | decrypt | 7 | 146.45 ms | 111.34 ms | 109.3 MiB/s | 388 MiB | 47 MiB | 131 ms | 7 |

Observations:

- About 10× slower than the iPhones from 64 KiB up, with a wide spread between median and minimum.
- The main isolate is blocked for about the whole call: 16 MiB freezes the UI for 130–140 ms (7–9 missed frames).
- **256 MiB crashes the app.** The Android side of `cryptography_flutter` throws `java.lang.OutOfMemoryError`
  allocating a 256 MiB `byte[]`, because the app's Java heap is capped at 256 MB (`growth limit 268435456`)
  whatever the device RAM. The error is not caught, so the process dies instead of returning an `EncryptionFailure`.
  The adapter's `CryptographyChannelPolicy(maxLength: 1 GiB)` is what sends payloads that large to Java.

### Linux

_Not measured yet._

## Optimisations

Each item gets a section here with before/after numbers on the platform it targets.

### Item 2: Windows per-call overhead

- Same machine as the Windows baseline (i7-12800H), profile mode, label `item-2`.
- **What changed:** payloads up to 64 KiB run on the calling isolate. Larger ones run on one shared, long-lived
  worker isolate instead of an `Isolate.run` per call. The DLL is opened once per isolate. The worker returns its
  result as native memory, which the caller wraps as a `Uint8List` with a finalizer instead of copying it. CNG writes
  the ciphertext and tag straight into the `nonce | ciphertext | tag` buffer.
- **What was measured and not done:** a long-lived CNG context and the `BCRYPT_AES_GCM_ALG_HANDLE` pseudo-handle.
  Provider open plus key import costs at most 1 µs per call, so neither would be measurable.

Per-call breakdown before the change (`windows_overhead_test.dart`, 500 iterations, median):

| Step | Median |
| --- | ---: |
| Full `encryptData` call (1 KiB) | 282 µs |
| `Isolate.run` with an empty closure | 201 µs |
| Round trip to a long-lived worker isolate (1 KiB) | 33 µs |
| `DynamicLibrary.open` + 4 lookups | 8 µs |
| `aes_gcm_init` + `aes_gcm_free` (provider + key import) | 1 µs |
| Key import on the pseudo-handle | 0 µs |
| Encrypt inline, reused context: 1 / 4 / 16 / 64 / 256 KiB / 1 MiB | 0 / 1 / 4 / 12 / 116 / 933 µs |

Results:

| Size | Op | Baseline median | Item 2 median | Speed-up | Baseline peak RSS / RSS Δ | Item 2 peak RSS / RSS Δ | Max stall (missed frames) before → after |
| ---: | --- | ---: | ---: | ---: | ---: | ---: | ---: |
| 1 KiB | encrypt | 526 µs | 4 µs | ~130× | 164 / 14 MiB | 116 / 0 MiB | – |
| 1 KiB | decrypt | 483 µs | 3 µs | ~160× | 167 / 4 MiB | 117 / 1 MiB | – |
| 64 KiB | encrypt | 550 µs | 33 µs | 17× | 202 / 0 MiB | 131 / 0 MiB | – |
| 64 KiB | decrypt | 627 µs | 34 µs | 18× | 202 / 0 MiB | 131 / 0 MiB | – |
| 1 MiB | encrypt | 3.50 ms | 1.20 ms | 2.9× | 215 / 1 MiB | 179 / 1 MiB | 3 → 2 ms |
| 1 MiB | decrypt | 3.67 ms | 1.58 ms | 2.3× | 216 / 1 MiB | 182 / 3 MiB | 4 → 2 ms |
| 16 MiB | encrypt | 26.26 ms | 14.15 ms | 1.9× | 314 / 33 MiB | 254 / 31 MiB | 7 → 8 ms |
| 16 MiB | decrypt | 26.10 ms | 16.53 ms | 1.6× | 346 / 48 MiB | 286 / 48 MiB | 6 → 7 ms |
| 256 MiB | encrypt | 503.94 ms | 244.71 ms | 2.1× | 2009 / 768 MiB | 1455 / 496 MiB | 112 (21) → 76 (8) ms |
| 256 MiB | decrypt | 515.20 ms | 300.79 ms | 1.7× | 2265 / 768 MiB | 2010 / 811 MiB | 87 (18) → 86 (13) ms |

Observations:

- **The fixed cost per call is gone.** Small calls dropped from about 0.5 ms to a few µs. The overhead benchmark's
  full 1 KiB call went from 282 µs to 3 µs. 1 KiB is now faster than
  pure Dart on macOS (26–51 µs).
- **Large payloads got about 2× faster**, because results no longer go through `Uint8List.fromList` and the combined
  output is no longer assembled in Dart. Throughput is now 0.85–1.1 GiB/s, up from 0.5–0.6.
- **Encrypting 256 MiB needs 270 MiB less RSS.** Decrypt barely changed: it still copies the ciphertext with
  `sublist` and again into a `malloc` buffer.
- **Large calls still stall the main isolate for 76–86 ms.** Sending the input to the worker copies it on the calling
  isolate. Item 3 targets the remaining input copies.

### Item 3: Windows copies

- Same machine (i7-12800H), profile mode, label `item-3`, compared with item 2 and the baseline.
- **What changed:** each call copies its input once, into a native buffer already laid out as
  `nonce | data | tag`. Large inputs are copied in 4 MiB slices, and the event loop runs between slices. CNG
  encrypts and decrypts in place in that buffer. The result is that buffer (encrypt) or a view into it (decrypt),
  handed to the garbage collector without a copy. Decrypt no longer makes `sublist` copies.
- **Considered and not used:** `TransferableTypedData`. It still copies the input on the calling isolate, in one
  piece, and the worker would then copy it into native memory again.

| Size | Op | Baseline | Item 2 | Item 3 | Item 3 throughput | RSS Δ (item 2 → 3) | Max stall, missed frames (item 2 → 3) |
| ---: | --- | ---: | ---: | ---: | ---: | ---: | ---: |
| 1 KiB | encrypt | 526 µs | 4 µs | 4 µs | 244 MiB/s | 0 → 0 MiB | – |
| 1 KiB | decrypt | 483 µs | 3 µs | 3 µs | 326 MiB/s | 1 → 1 MiB | – |
| 64 KiB | encrypt | 550 µs | 33 µs | 37 µs | 1.6 GiB/s | 0 → 0 MiB | – |
| 64 KiB | decrypt | 627 µs | 34 µs | 34 µs | 1.8 GiB/s | 0 → 0 MiB | – |
| 1 MiB | encrypt | 3.50 ms | 1.20 ms | 674 µs | 1.4 GiB/s | 1 → 0 MiB | 2 → 1 ms |
| 1 MiB | decrypt | 3.67 ms | 1.58 ms | 554 µs | 1.8 GiB/s | 3 → 1 MiB | 2 → 1 ms |
| 16 MiB | encrypt | 26.26 ms | 14.15 ms | 7.09 ms | 2.2 GiB/s | 31 → 16 MiB | 8 → 5 ms |
| 16 MiB | decrypt | 26.10 ms | 16.53 ms | 6.61 ms | 2.4 GiB/s | 48 → 16 MiB | 7 → 5 ms |
| 256 MiB | encrypt | 503.94 ms | 244.71 ms | 119.18 ms | 2.1 GiB/s | 496 → 256 MiB | 76 (8) → 6 (0) ms |
| 256 MiB | decrypt | 515.20 ms | 300.79 ms | 105.09 ms | 2.4 GiB/s | 811 → 256 MiB | 86 (13) → 5 (0) ms |

Peak RSS at 256 MiB: encrypt 2009 → 1455 → 943 MiB, decrypt 2265 → 2010 → 1200 MiB (baseline → item 2 → item 3).

Observations:

- **Memory is now exactly one payload size.** RSS Δ is 256 MiB for a 256 MiB call in both directions, down from 768
  MiB in the baseline. There is no second buffer: the result lives in the buffer the input was copied into.
- **The UI no longer freezes.** The longest main-isolate stall at 256 MiB is 5–6 ms with no missed frames, down from
  87–112 ms in the baseline. Below about 15.6 ms that is Windows timer resolution, not blocking.
- **Throughput is 2.1–2.4 GiB/s from 16 MiB up**, 4–5× the baseline and above CryptoKit on the Mac (about 1.5
  GiB/s). 256 MiB takes 105–119 ms, down from about 510 ms.
- Small calls are unchanged, as expected: their cost was the per-call overhead that item 2 removed.

### Item 4: key-material hygiene (Windows)

- Same machine (i7-12800H), profile mode. Labels `item-4-before` (the commit just before) and `item-4`, run back to
  back.
- **What changed:** the DLL allocates the CNG key object itself and zeroes it, and the context, with
  `SecureZeroMemory` when the context is freed. That adds one `BCryptGetProperty` and one allocation per context. The
  Dart side zeroes its native copy of the key (32 bytes per call) and zeroes a buffer before freeing it after a failed
  call. Successful calls don't wipe their buffer: the encrypt input is overwritten by the ciphertext in place, and
  the decrypt output is the result handed to the caller.
- **Goal:** no measurable cost.

| Size | Op | Before | After | Throughput after |
| ---: | --- | ---: | ---: | ---: |
| 1 KiB | encrypt | 4 µs | 4 µs | 244 MiB/s |
| 1 KiB | decrypt | 3 µs | 3 µs | 326 MiB/s |
| 64 KiB | encrypt | 38 µs | 36 µs | 1.7 GiB/s |
| 64 KiB | decrypt | 33 µs | 33 µs | 1.8 GiB/s |
| 1 MiB | encrypt | 515 µs | 594 µs | 1.6 GiB/s |
| 1 MiB | decrypt | 518 µs | 473 µs | 2.1 GiB/s |
| 16 MiB | encrypt | 6.76 ms | 6.48 ms | 2.4 GiB/s |
| 16 MiB | decrypt | 6.42 ms | 6.22 ms | 2.5 GiB/s |
| 256 MiB | encrypt | 119.12 ms | 105.69 ms | 2.4 GiB/s |
| 256 MiB | decrypt | 110.19 ms | 98.04 ms | 2.6 GiB/s |

Per-call breakdown (`windows_overhead_test.dart`): `aes_gcm_init` + `aes_gcm_free` 1 µs before and after (median and
min), full 1 KiB `encryptData` call 3 → 4 µs median, 3 → 3 µs min.

Observations:

- **No measurable cost.** The context set-up stays at 1 µs, and small calls are unchanged.
- The differences at 1 MiB and above go both ways and are run-to-run noise, not an effect of the change: the wipe
  doesn't run on successful calls. For example, 1 MiB encrypt has a higher median but a lower minimum (405 → 376 µs).
  Rows of the overhead test that don't touch the changed code moved by similar amounts (1 MiB encrypt with a reused
  context, 889 → 1085 µs).
- RSS and UI stalls are unchanged: one payload size of RSS Δ, at most 5–6 ms stall, no missed frames.

### Item 7, step 1: fewer copies in the non-Windows adapter

- **What changed:** `MobileEncryptionAdapter` no longer wraps `concatenation()` (already a new `Uint8List`) in
  `Uint8List.fromList`. It splits the input with `SecretBox.fromConcatenation(copy: false)` (views, not copies) and
  returns the decrypted `Uint8List` as it is. That is one copy fewer per encrypt and two fewer per decrypt. The
  channel policy is unchanged.
- Label `item-7a`, same devices and settings as the baseline. Medians, encrypt / decrypt.

| Device | Size | Baseline | Step 1 | Peak RSS at 256 MiB, baseline → step 1 |
| --- | ---: | ---: | ---: | ---: |
| macOS (2 runs) | 16 MiB | 10.55 / 10.42 ms | 8.22–9.14 / 7.33–8.11 ms | |
| macOS (2 runs) | 256 MiB | 168.97 / 158.57 ms | 142.69–147.91 / 130.88–140.28 ms | 3034 / 3290 → 2797–2806 / 3053–3062 MiB |
| iPhone 17 Pro | 1 MiB | 1.17 / 1.14 ms | 916 / 943 µs | |
| iPhone 17 Pro | 16 MiB | 9.74 / 10.42 ms | 8.53 / 7.57 ms | |
| iPhone 17 Pro | 256 MiB | 202.60 / 235.23 ms | 141.95 / 134.01 ms | 2679 / 2935 → 2427 / 2683 MiB |
| iPhone 13 | 1 MiB | 1.64 / 1.62 ms | 1.47 / 1.25 ms | |
| iPhone 13 | 16 MiB | 17.99 / 20.21 ms | 16.25 / 15.51 ms | |
| iPhone 13 | 256 MiB | app killed by iOS | encrypt OK; decrypt returned `EncryptionFailure` (Dart "Out of Memory") | |
| Galaxy Tab A9+ | 64 KiB | 2.01 / 1.72 ms | 1.40 / 1.45 ms | |
| Galaxy Tab A9+ | 1 MiB | 22.89 / 13.42 ms | 14.19 / 11.91 ms | |
| Galaxy Tab A9+ | 16 MiB | 110.21 / 146.45 ms | 98.99 / 100.64 ms | |
| Galaxy Tab A9+ | 256 MiB | crash (Java `OutOfMemoryError`) | still crashes, same cause | |

Small payloads (1 KiB, and 64 KiB on Apple devices) are unchanged within noise.

Observations:

- **10–43% faster from 1 MiB up**, more on decrypt, which lost two copies. Peak RSS at 256 MiB is 230–250 MiB lower.
- **The iPhone 13 no longer gets killed at 256 MiB.** Encrypt completes. Decrypt fails with a Dart out-of-memory error
  that the service returns as an `EncryptionFailure`. This is one observation, and iOS can still kill the app under
  other memory pressure.
- **The main-isolate stall is unchanged.** It comes from the platform channel serialising the payload on the main
  isolate, not from the adapter. The stall column is a single monitored call per size, so differences of tens of ms
  are noise.
- **Android 256 MiB still crashes:** `Failed to allocate a 268435472 byte allocation with ... 253MB until OOM, growth
  limit 268435456`. A single 256 MiB Java array can't fit under the app's default 256 MB Java heap limit, however
  empty the heap is.

#### Android size sweep (Galaxy Tab A9+, Java heap growth limit 256 MB)

Each size run on its own, after step 1:

| Size | Encrypt | Decrypt |
| ---: | --- | --- |
| 32 MiB | works | works |
| 36 MiB | works, 215 ms | works, 219 ms |
| 40 MiB | works, 250 ms | works, 266 ms |
| 44 MiB | works | `EncryptionFailure`: `OutOfMemoryError` caught by the plugin while decrypting |
| 48 MiB | works | `EncryptionFailure`: `OutOfMemoryError` caught by the plugin while decrypting |
| 64 MiB | `EncryptionFailure`: `OutOfMemoryError` caught by the plugin | not reached |
| 128 MiB | `EncryptionFailure`: `OutOfMemoryError` caught by the plugin | not reached |
| 256 MiB | **process crash**: uncaught `OutOfMemoryError` | not reached |

- **Up to 40 MiB works; decrypt fails from 44 MiB.** The 36–44 MiB rows were added later (same build plus items 4–6,
  default heap). The Java side holds several copies of the payload at once (the decoded channel message, the
  cipher's buffer, the output), so the limit is roughly a sixth of the heap. Decrypt needs more than encrypt.
- **From 44 MiB to at least 128 MiB, the call fails cleanly.** The plugin catches the `OutOfMemoryError` and the
  service returns an `EncryptionFailure`.
- **At 256 MiB the process dies.** The first Java copy of the payload can't be allocated at all (it is larger than the
  heap limit). That happens before the plugin's error handling runs, so nothing catches it.

#### Same sweep with `android:largeHeap="true"`

The device's heap limits are `dalvik.vm.heapgrowthlimit=256m` and `dalvik.vm.heapsize=512m`. `largeHeap` switches
the app from the first to the second.

| Size | Encrypt | Decrypt |
| ---: | --- | --- |
| 48 MiB | works (301 ms, UI stall 281 ms) | works (327 ms, UI stall 277 ms) |
| 64 MiB | works (384 ms, UI stall 393 ms) | works (368 ms, UI stall 456 ms) |
| 80 MiB | works | `EncryptionFailure`: `OutOfMemoryError` caught by the plugin |
| 128 MiB | `EncryptionFailure`: `OutOfMemoryError` caught by the plugin | not reached |

- `largeHeap` raises the working limit from about 32 MiB to about 64 MiB. **An 80 MiB decrypt still fails** on this
  device. Decrypt needs about 6× the payload in Java heap.
- Payloads this size freeze the UI for 0.3–0.5 s, because the platform channel serialises them on the main isolate.

### Item 8: file methods

- **What's new:** `encryptFile` / `decryptFile` process files in 1 MiB segments (see `doc/file_format.md`). There is
  no "before": the numbers below are compared with the in-memory methods on the same device.
- Run with `integration_test/file_benchmark_test.dart`, label `item-8`. Times include reading the source and writing
  the destination. Files live in the app's temporary directory.

#### macOS (Apple silicon, 18 cores)

| Size | Op | Median | Throughput | Peak RSS | Max stall |
| ---: | --- | ---: | ---: | ---: | ---: |
| 1 MiB | encrypt | 3.58 ms | 279 MiB/s | 150 MiB | 5 ms |
| 1 MiB | decrypt | 1.41 ms | 711 MiB/s | 155 MiB | 2 ms |
| 16 MiB | encrypt | 18.87 ms | 848 MiB/s | 165 MiB | 6 ms |
| 16 MiB | decrypt | 16.79 ms | 953 MiB/s | 212 MiB | 6 ms |
| 80 MiB | encrypt | 86.53 ms | 925 MiB/s | 186 MiB | 6 ms |
| 80 MiB | decrypt | 82.81 ms | 966 MiB/s | 260 MiB | 6 ms |
| 256 MiB | encrypt | 269.98 ms | 948 MiB/s | 191 MiB | 6 ms |
| 256 MiB | decrypt | 266.30 ms | 961 MiB/s | 261 MiB | 6 ms |
| 1024 MiB | encrypt | 1.05 s | 974 MiB/s | 279 MiB | 14 ms |
| 1024 MiB | decrypt | 1.06 s | 962 MiB/s | 300 MiB | 6 ms |

- **Memory stays flat.** Peak RSS is 150–300 MiB for every size up to 1 GiB, the app's baseline plus a few segments
  and garbage the GC hasn't collected yet. The in-memory methods peaked at 2.7–3.0 GiB for 256 MiB.
- **About 950 MiB/s from 16 MiB up**, against 1.7–1.9 GiB/s for the in-memory methods, which don't touch the disk.
- **UI stalls stay at one frame or less**, against 60–80 ms for 256 MiB in memory (baseline run).
- The first measurement found encrypt at 410 MiB/s. Zeroing each 1 MiB plaintext buffer with `fillRange` took about
  1.3 ms, more than encrypting it. Encrypt now reads every segment into one buffer and zeroes it once at the end,
  which gave the numbers above (256 MiB: 610 → 270 ms).

#### Android: Samsung Galaxy Tab A9+ (default 256 MB Java heap)

| Size | Op | Median | Throughput | Peak RSS | Max stall | Missed frames |
| ---: | --- | ---: | ---: | ---: | ---: | ---: |
| 1 MiB | encrypt | 31.71 ms | 32 MiB/s | 156 MiB | 56 ms | 4 |
| 1 MiB | decrypt | 29.84 ms | 34 MiB/s | 159 MiB | 13 ms | 0 |
| 16 MiB | encrypt | 293.42 ms | 55 MiB/s | 171 MiB | 23 ms | 3 |
| 16 MiB | decrypt | 318.84 ms | 50 MiB/s | 190 MiB | 29 ms | 6 |
| 80 MiB | encrypt | 1.29 s | 62 MiB/s | 212 MiB | 27 ms | 10 |
| 80 MiB | decrypt | 1.42 s | 56 MiB/s | 178 MiB | 21 ms | 6 |
| 256 MiB | encrypt | 4.06 s | 63 MiB/s | 173 MiB | 23 ms | 17 |
| 256 MiB | decrypt | 4.82 s | 53 MiB/s | 172 MiB | 26 ms | 20 |
| 1024 MiB | encrypt | 16.85 s | 61 MiB/s | 124 MiB | 24 ms | 39 |
| 1024 MiB | decrypt | 19.19 s | 53 MiB/s | 118 MiB | 27 ms | 82 |

The 80 MiB row is from a separate run of that size alone.

- **Every size works**, up to 1 GiB, with flat memory. The in-memory methods fail from 44 MiB on this device.
- **About 55–60 MiB/s**, against about 160 MiB/s for a single 16 MiB in-memory call. Each 1 MiB segment is one
  platform-channel call, and on this device a 1 MiB call takes 12–14 ms, which is most of the per-segment time.
- **The UI stalls for at most 21–29 ms at a time from 16 MiB up**, against 130–460 ms for in-memory calls of 16–64 MiB.
  Over a long file the missed frames add up (82 over 19 s at 1 GiB, about 7% of frames), but none is longer than
  two frames.

Larger segments, measured by changing the package's segment size temporarily (16 MiB and 256 MiB files):

| Segment size | 16 MiB encrypt / decrypt | 256 MiB encrypt / decrypt | Max stall at 256 MiB | Missed frames at 256 MiB |
| ---: | ---: | ---: | ---: | ---: |
| 1 MiB | 293 / 319 ms | 4.06 / 4.82 s | 23 / 26 ms | 17 / 20 |
| 2 MiB | 283 / 276 ms | 3.34 / 3.89 s | 25 / 31 ms | 64 / 87 |
| 4 MiB | 215 / 233 ms | 2.66 / 3.08 s | 33 / 45 ms | 59 / 70 |

4 MiB segments are about 1.5× faster but stall up to three frames at a time and miss more frames overall. 1 MiB
stays the default.

#### iOS: iPhone 17 Pro

| Size | Op | Median | Throughput | Peak RSS | Max stall |
| ---: | --- | ---: | ---: | ---: | ---: |
| 1 MiB | encrypt | 3.91 ms | 256 MiB/s | 71 MiB | 7 ms |
| 1 MiB | decrypt | 2.45 ms | 408 MiB/s | 72 MiB | 4 ms |
| 16 MiB | encrypt | 21.38 ms | 748 MiB/s | 79 MiB | 6 ms |
| 16 MiB | decrypt | 22.38 ms | 715 MiB/s | 115 MiB | 6 ms |
| 80 MiB | encrypt | 105.05 ms | 762 MiB/s | 97 MiB | 6 ms |
| 80 MiB | decrypt | 119.89 ms | 667 MiB/s | 127 MiB | 6 ms |
| 256 MiB | encrypt | 344.38 ms | 743 MiB/s | 97 MiB | 6 ms |
| 256 MiB | decrypt | 388.40 ms | 659 MiB/s | 136 MiB | 6 ms |
| 1024 MiB | encrypt | 1.57 s | 652 MiB/s | 104 MiB | 6 ms |
| 1024 MiB | decrypt | 1.73 s | 593 MiB/s | 129 MiB | 6 ms |

- **Peak RSS stays at 71–136 MiB up to 1 GiB**, against 2.4–2.7 GiB for 256 MiB with the in-memory methods.
- **600–760 MiB/s from 16 MiB up**, against 1.8–2.1 GiB/s for in-memory calls (which don't touch the disk). No frames
  missed at any size.

#### iOS: iPhone 13

| Size | Op | Median | Throughput | Peak RSS | Max stall |
| ---: | --- | ---: | ---: | ---: | ---: |
| 1 MiB | encrypt | 5.61 ms | 178 MiB/s | 67 MiB | 19 ms |
| 1 MiB | decrypt | 3.83 ms | 261 MiB/s | 69 MiB | 4 ms |
| 16 MiB | encrypt | 45.69 ms | 350 MiB/s | 79 MiB | 6 ms |
| 16 MiB | decrypt | 42.39 ms | 377 MiB/s | 84 MiB | 7 ms |
| 80 MiB | encrypt | 175.88 ms | 455 MiB/s | 90 MiB | 6 ms |
| 80 MiB | decrypt | 166.56 ms | 480 MiB/s | 108 MiB | 6 ms |
| 256 MiB | encrypt | 565.91 ms | 452 MiB/s | 90 MiB | 6 ms |
| 256 MiB | decrypt | 569.62 ms | 449 MiB/s | 98 MiB | 6 ms |
| 1024 MiB | encrypt | 6.76 s | 152 MiB/s | 94 MiB | 6 ms |
| 1024 MiB | decrypt | 6.81 s | 150 MiB/s | 129 MiB | 9 ms |

- **1 GiB works on the 4 GB iPhone 13**, with peak RSS under 130 MiB. With the in-memory methods, 256 MiB got the app
  killed (baseline) or failed with an out-of-memory error (item 7).
- About 450 MiB/s up to 256 MiB. At 1 GiB it drops to 150 MiB/s. Memory and stalls don't change, so this is probably
  the phone's storage slowing down under sustained writes (each iteration writes 1 GiB). Not investigated further.

#### Windows (i7-12800H, 20 logical cores)

| Size | Op | Median | Throughput | Peak RSS | Max stall |
| ---: | --- | ---: | ---: | ---: | ---: |
| 1 MiB | encrypt | 15.16 ms | 66 MiB/s | 177 MiB | 7 ms |
| 1 MiB | decrypt | 12.95 ms | 77 MiB/s | 177 MiB | 7 ms |
| 16 MiB | encrypt | 73.80 ms | 217 MiB/s | 182 MiB | 8 ms |
| 16 MiB | decrypt | 81.20 ms | 197 MiB/s | 184 MiB | 8 ms |
| 80 MiB | encrypt | 224.96 ms | 356 MiB/s | 187 MiB | 8 ms |
| 80 MiB | decrypt | 261.01 ms | 307 MiB/s | 185 MiB | 8 ms |
| 256 MiB | encrypt | 657.46 ms | 389 MiB/s | 190 MiB | 8 ms |
| 256 MiB | decrypt | 829.81 ms | 309 MiB/s | 186 MiB | 6 ms |
| 1024 MiB | encrypt | 2.42 s | 423 MiB/s | 192 MiB | 10 ms |
| 1024 MiB | decrypt | 3.07 s | 334 MiB/s | 188 MiB | 7 ms |

- **Memory is flat** at 177–192 MiB, and no frames are missed at any size.
- **Slower than the other desktops.** Each call has a fixed cost of about 10–13 ms (1 MiB takes 13–15 ms; CNG
  encrypts 1 MiB in about 0.4 ms), and each further MiB adds about 2.3 ms on encrypt and 3 ms on decrypt. In memory,
  CNG does 256 MiB in 100–120 ms.

#### `encryptDataToFile` / `decryptFileToData`

Run with `--dart-define=NFE_BENCH_MODE=data`, label `item-8-data`. The plaintext is in memory; only the encrypted
side is a file.

macOS:

| Size | Op | Median | Throughput | Peak RSS | RSS Δ | Max stall |
| ---: | --- | ---: | ---: | ---: | ---: | ---: |
| 1 MiB | data→file encrypt | 1.81 ms | 554 MiB/s | 153 MiB | 8 MiB | 2 ms |
| 1 MiB | file→data decrypt | 869 µs | 1151 MiB/s | 161 MiB | 8 MiB | 1 ms |
| 16 MiB | data→file encrypt | 14.64 ms | 1093 MiB/s | 199 MiB | 0 MiB | 6 ms |
| 16 MiB | file→data decrypt | 12.82 ms | 1248 MiB/s | 197 MiB | 17 MiB | 6 ms |
| 80 MiB | data→file encrypt | 59.79 ms | 1338 MiB/s | 292 MiB | 0 MiB | 6 ms |
| 80 MiB | file→data decrypt | 53.79 ms | 1487 MiB/s | 348 MiB | 96 MiB | 6 ms |
| 256 MiB | data→file encrypt | 199.02 ms | 1286 MiB/s | 613 MiB | 0 MiB | 6 ms |
| 256 MiB | file→data decrypt | 168.33 ms | 1521 MiB/s | 765 MiB | 334 MiB | 6 ms |
| 1024 MiB | data→file encrypt | 687.10 ms | 1490 MiB/s | 1743 MiB | 0 MiB | 6 ms |
| 1024 MiB | file→data decrypt | 677.94 ms | 1511 MiB/s | 2322 MiB | 1080 MiB | 58 ms |

- **Decrypting adds about 1× the plaintext** (RSS Δ 1080 MiB for 1 GiB), against about 10× for `decryptData`.
  Encrypting adds nothing beyond the input. Peak RSS includes the benchmark's own copy of the payload.
- **1.3–1.5 GiB/s from 80 MiB up**, faster than the file-to-file methods because only one side touches the disk.

Galaxy Tab A9+ (default 256 MB Java heap; the 256 MiB row is from a separate run):

| Size | Op | Median | Throughput | Peak RSS | RSS Δ | Max stall |
| ---: | --- | ---: | ---: | ---: | ---: | ---: |
| 1 MiB | data→file encrypt | 25.66 ms | 39 MiB/s | 152 MiB | 13 MiB | 31 ms |
| 1 MiB | file→data decrypt | 18.48 ms | 54 MiB/s | 163 MiB | 13 MiB | 16 ms |
| 16 MiB | data→file encrypt | 266.77 ms | 60 MiB/s | 192 MiB | 12 MiB | 17 ms |
| 16 MiB | file→data decrypt | 216.79 ms | 74 MiB/s | 216 MiB | 42 MiB | 17 ms |
| 80 MiB | data→file encrypt | 997.67 ms | 80 MiB/s | 271 MiB | 0 MiB | 32 ms |
| 80 MiB | file→data decrypt | 978.66 ms | 82 MiB/s | 339 MiB | 115 MiB | 18 ms |
| 256 MiB | data→file encrypt | 3.12 s | 82 MiB/s | 466 MiB | 67 MiB | 61 ms |
| 256 MiB | file→data decrypt | 3.29 s | 78 MiB/s | 644 MiB | 258 MiB | 27 ms |

- **256 MiB decrypts into memory on this tablet.** `decryptData` fails from 44 MiB here, because its copies live in the
  Java heap. With segments, only the Dart result grows with the size.

#### Windows: faster wiping and writing from Dart memory

The first Windows run was well below plain .NET file I/O on the same PC (256 MiB written in 89 ms and read in 50 ms;
1 MiB written and renamed in 4.75 ms; Defender real-time protection off). Three changes: buffers are wiped by copying
from a block of zeros instead of `fillRange` (about 1.3 → 0.01 ms per MiB, measured on macOS); the Windows segment
cipher copies results into a Dart buffer before writing, because `writeFrom` is about 3× slower from native memory
(measured on macOS); decrypt reuses one read buffer. Label `item-8b`, medians, encrypt / decrypt:

| Size | Before | After |
| ---: | ---: | ---: |
| 1 MiB | 15.16 / 12.95 ms | 9.11 / 9.13 ms |
| 16 MiB | 73.80 / 81.20 ms | 58.04 / 57.59 ms |
| 80 MiB | 224.96 / 261.01 ms | 174.25 / 168.87 ms |
| 256 MiB | 657.46 / 829.81 ms | 566.00 / 578.11 ms |
| 1024 MiB | 2.42 / 3.07 s | 2.11 / 2.22 s |

A second "after" run gave 10.79 / 10.14 ms, 67.61 / 68.85 ms, 211.07 / 215.44 ms, 537.76 / 584.39 ms and
2.12 / 2.19 s, so runs differ by up to about 20% below 256 MiB. Even the slower run is faster than "before" at
every size.

The first run took 13–40% less time at every size; decrypt gained most (28–35% from 16 MiB up). On macOS, 1 MiB encrypt went from
3.58 to 2.13 ms; larger sizes were unchanged within noise there.
