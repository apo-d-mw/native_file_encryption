import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:flutter/foundation.dart';
import 'package:native_file_encryption/native_file_encryption.dart';

import 'benchmark_report.dart';
import 'main_isolate_monitor.dart';

/// File sizes measured when `NFE_BENCH_SIZES` is not set.
const List<int> defaultFileSizes = [1 * mib, 16 * mib, 80 * mib, 256 * mib];

/// Benchmarks [EncryptionService.encryptFile] and [EncryptionService.decryptFile] with files in [directory], or with
/// [inMemory] [EncryptionService.encryptDataToFile] and [EncryptionService.decryptFileToData].
///
/// Same procedure as `EncryptionBenchmark`: per size one monitored encrypt and decrypt (peak RSS, main-isolate
/// stalls), a round-trip check, then warm-up and timed iterations. Times include reading and writing the files.
class FileBenchmark {
  final List<int> sizes;
  final String label;
  final Directory directory;
  final bool inMemory;
  final void Function(String message) log;
  final EncryptionService _service;

  FileBenchmark({
    required this.sizes,
    required this.label,
    required this.directory,
    this.inMemory = false,
    void Function(String)? log,
  }) : log = log ?? debugPrint,
       _service = EncryptionService(secretKey: List<int>.generate(32, (i) => i * 7 + 3));

  Future<BenchmarkReport> run() async {
    final plain = '${directory.path}/nfe_bench_plain';
    final encrypted = '${directory.path}/nfe_bench_encrypted';
    final decrypted = '${directory.path}/nfe_bench_decrypted';
    final results = <OperationResult>[];
    try {
      for (final size in [...sizes]..sort()) {
        final Future<EncryptionResult<Object?>> Function() encrypt;
        final Future<EncryptionResult<Object?>> Function() decrypt;
        final (encryptName, decryptName) = inMemory
            ? ('data→file encrypt', 'file→data decrypt')
            : ('file encrypt', 'file decrypt');
        Uint8List? payload;
        if (inMemory) {
          final data = payload = _payload(size);
          encrypt = () => _service.encryptDataToFile(data, encrypted);
          decrypt = () => _service.decryptFileToData(encrypted);
        } else {
          await _writePayload(plain, size);
          encrypt = () => _service.encryptFile(plain, encrypted);
          decrypt = () => _service.decryptFile(encrypted, decrypted);
        }

        final encryptMonitor = await _monitored(encryptName, size, encrypt);
        final decryptMonitor = await _monitored(decryptName, size, decrypt);
        if (payload != null) {
          final result = await _service.decryptFileToData(encrypted);
          if (result is! EncryptionSuccess<Uint8List> || !listEquals(result.value, payload)) {
            throw StateError('Round trip at ${formatSize(size)} did not return the original bytes.');
          }
        } else {
          await _verifyRoundTrip(plain, decrypted, size);
        }

        results
          ..add(await _timed(encryptName, size, encrypt, encryptMonitor))
          ..add(await _timed(decryptName, size, decrypt, decryptMonitor));
      }
    } finally {
      for (final path in [plain, encrypted, decrypted]) {
        if (File(path).existsSync()) File(path).deleteSync();
      }
    }
    return BenchmarkReport(environment: _environment(), results: results);
  }

  Future<MainIsolateMonitor> _monitored(
    String operation,
    int size,
    Future<EncryptionResult<Object?>> Function() op,
  ) async {
    final monitor = MainIsolateMonitor()..start();
    final result = await op();
    monitor.stop();
    _check(result, operation, size);
    return monitor;
  }

  Future<OperationResult> _timed(
    String operation,
    int size,
    Future<EncryptionResult<Object?>> Function() op,
    MainIsolateMonitor monitor,
  ) async {
    final iterations = size <= 16 * mib ? 7 : 3;
    log('${formatSize(size)} $operation: 1 warm-up + $iterations timed');
    _check(await op(), operation, size);

    final timings = <int>[];
    final stopwatch = Stopwatch();
    for (var i = 0; i < iterations; i++) {
      stopwatch
        ..reset()
        ..start();
      final result = await op();
      stopwatch.stop();
      _check(result, operation, size);
      timings.add(stopwatch.elapsedMicroseconds);
    }
    timings.sort();
    return OperationResult(
      operation: operation,
      sizeBytes: size,
      iterations: iterations,
      medianMicros: timings[timings.length ~/ 2],
      minMicros: timings.first,
      peakRssBytes: monitor.peakRssBytes,
      rssDeltaBytes: monitor.peakRssBytes - monitor.rssBeforeBytes,
      maxStallMillis: monitor.maxStallMillis,
      missedFrames: monitor.missedFrames,
    );
  }

  Map<String, String> _environment() {
    return {
      'Label': label,
      'Platform': '${Platform.operatingSystem} (${Platform.operatingSystemVersion})',
      'Methods': inMemory
          ? 'encryptDataToFile / decryptFileToData, 1 MiB segments'
          : 'encryptFile / decryptFile, 1 MiB segments',
      'Backend': defaultTargetPlatform == TargetPlatform.windows
          ? 'Windows CNG via native_file_encryption.dll'
          : 'cryptography_flutter (FlutterAesGcm)',
      'CPU cores': '${Platform.numberOfProcessors}',
      'Build mode': kReleaseMode ? 'release' : (kProfileMode ? 'profile' : 'debug'),
      'Process max RSS': '${(ProcessInfo.maxRss / mib).toStringAsFixed(0)} MiB',
      'Date': DateTime.now().toUtc().toIso8601String(),
    };
  }

  static Uint8List _payload(int size) {
    final random = Random(size);
    final words = Uint32List((size + 3) ~/ 4);
    for (var i = 0; i < words.length; i++) {
      words[i] = random.nextInt(1 << 32);
    }
    return words.buffer.asUint8List(0, size);
  }

  /// Writes [size] random bytes, 1 MiB at a time, so preparing the file doesn't inflate the RSS figures.
  static Future<void> _writePayload(String path, int size) async {
    final random = Random(size);
    final block = Uint8List(mib);
    final file = await File(path).open(mode: FileMode.write);
    try {
      for (var written = 0; written < size; written += block.length) {
        for (var i = 0; i < block.length; i++) {
          block[i] = random.nextInt(256);
        }
        await file.writeFrom(block, 0, min(block.length, size - written));
      }
    } finally {
      await file.close();
    }
  }

  static Future<void> _verifyRoundTrip(String expectedPath, String actualPath, int size) async {
    final expected = await File(expectedPath).open();
    final actual = await File(actualPath).open();
    try {
      if (await expected.length() != await actual.length()) {
        throw StateError('File round trip at ${formatSize(size)} changed the length.');
      }
      while (true) {
        final a = await expected.read(mib);
        final b = await actual.read(mib);
        if (!listEquals(a, b)) throw StateError('File round trip at ${formatSize(size)} changed the content.');
        if (a.isEmpty) return;
      }
    } finally {
      await expected.close();
      await actual.close();
    }
  }

  static void _check(EncryptionResult<Object?> result, String operation, int size) {
    if (result case EncryptionFailure(:final error, :final stackTrace)) {
      throw StateError('$operation failed at ${formatSize(size)}: $error\n$stackTrace');
    }
  }
}
