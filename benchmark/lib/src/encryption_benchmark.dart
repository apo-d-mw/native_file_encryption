import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:flutter/foundation.dart';
import 'package:native_file_encryption/native_file_encryption.dart';

import 'benchmark_report.dart';
import 'main_isolate_monitor.dart';

typedef _Operation = Future<EncryptionResult<Uint8List>> Function(Uint8List input);

/// Benchmarks [EncryptionService.encryptData] and [EncryptionService.decryptData] through the public API, on
/// whichever backend the current platform selects.
///
/// For each size, sizes ascending, it runs:
/// 1. one monitored encrypt and one monitored decrypt, for peak RSS and main-isolate stalls. They are separate from
///    the timed runs because the heartbeat timer competes with work done on the main isolate;
/// 2. a check that the decrypted output matches the input, so a failing backend can't be timed by mistake;
/// 3. per operation, warm-up iterations, which are discarded, then timed iterations, which give the median and
///    minimum wall time.
class EncryptionBenchmark {
  /// Main-isolate stalls are only reported from this size up. Below it an operation is shorter than the timer
  /// granularity, so the number would be noise.
  static const int stallMinSize = 1 * mib;

  final List<int> sizes;
  final String label;
  final void Function(String message) log;
  final EncryptionService _service;

  EncryptionBenchmark({required this.sizes, required this.label, void Function(String message)? log})
    : log = log ?? debugPrint,
      _service = EncryptionService(secretKey: List<int>.generate(32, (i) => i * 7 + 3));

  Future<BenchmarkReport> run() async {
    final results = <OperationResult>[];
    for (final size in [...sizes]..sort()) {
      final plaintext = _payload(size);
      final ciphertext = _unwrap(await _service.encryptData(plaintext), 'encrypt', size);

      // Monitored runs come first for each size: later timed runs leave garbage that inflates the RSS baseline.
      final (encryptMonitor, _) = await _monitored('encrypt', size, plaintext, _service.encryptData);
      final (decryptMonitor, decrypted) = await _monitored('decrypt', size, ciphertext, _service.decryptData);
      _verifyRoundTrip(plaintext, decrypted, size);

      results
        ..add(await _timed('encrypt', size, plaintext, _service.encryptData, encryptMonitor))
        ..add(await _timed('decrypt', size, ciphertext, _service.decryptData, decryptMonitor));
    }
    return BenchmarkReport(environment: _environment(), results: results);
  }

  Future<(MainIsolateMonitor, Uint8List)> _monitored(String operation, int size, Uint8List input, _Operation op) async {
    final monitor = MainIsolateMonitor()..start();
    final result = await op(input);
    monitor.stop();
    return (monitor, _unwrap(result, operation, size));
  }

  Future<OperationResult> _timed(
    String operation,
    int size,
    Uint8List input,
    _Operation op,
    MainIsolateMonitor monitor,
  ) async {
    final iterations = _iterationsFor(size);
    log('${formatSize(size)} $operation: ${_warmupsFor(iterations)} warm-up + $iterations timed');

    for (var i = 0; i < _warmupsFor(iterations); i++) {
      _unwrap(await op(input), operation, size);
    }

    final timings = <int>[];
    final stopwatch = Stopwatch();
    for (var i = 0; i < iterations; i++) {
      stopwatch
        ..reset()
        ..start();
      final result = await op(input);
      stopwatch.stop();
      _unwrap(result, operation, size);
      timings.add(stopwatch.elapsedMicroseconds);
    }
    timings.sort();

    final reportStalls = size >= stallMinSize;
    return OperationResult(
      operation: operation,
      sizeBytes: size,
      iterations: iterations,
      medianMicros: timings[timings.length ~/ 2],
      minMicros: timings.first,
      peakRssBytes: monitor.peakRssBytes,
      rssDeltaBytes: monitor.peakRssBytes - monitor.rssBeforeBytes,
      maxStallMillis: reportStalls ? monitor.maxStallMillis : null,
      missedFrames: reportStalls ? monitor.missedFrames : null,
    );
  }

  Map<String, String> _environment() {
    return {
      'Label': label,
      'Platform': '${Platform.operatingSystem} (${Platform.operatingSystemVersion})',
      'Backend': defaultTargetPlatform == TargetPlatform.windows
          ? 'Windows CNG via native_file_encryption.dll'
          : 'cryptography_flutter (FlutterAesGcm)',
      'CPU cores': '${Platform.numberOfProcessors}',
      'Build mode': kReleaseMode ? 'release' : (kProfileMode ? 'profile' : 'debug'),
      'Dart': Platform.version.split(' ').first,
      'Process max RSS': '${(ProcessInfo.maxRss / mib).toStringAsFixed(0)} MiB',
      'Date': DateTime.now().toUtc().toIso8601String(),
    };
  }

  static int _iterationsFor(int size) {
    if (size <= 64 * kib) return 200;
    if (size <= 1 * mib) return 30;
    if (size <= 16 * mib) return 7;
    return 3;
  }

  static int _warmupsFor(int iterations) => max(1, iterations ~/ 10);

  static Uint8List _payload(int size) {
    final random = Random(size);
    final words = Uint32List((size + 3) ~/ 4);
    for (var i = 0; i < words.length; i++) {
      words[i] = random.nextInt(1 << 32);
    }
    return words.buffer.asUint8List(0, size);
  }

  static Uint8List _unwrap(EncryptionResult<Uint8List> result, String operation, int size) {
    return switch (result) {
      EncryptionSuccess(:final value) => value,
      EncryptionFailure(:final error, :final stackTrace) => throw StateError(
        '$operation failed at ${formatSize(size)}: $error\n$stackTrace',
      ),
    };
  }

  static void _verifyRoundTrip(Uint8List expected, Uint8List actual, int size) {
    if (!listEquals(expected, actual)) {
      throw StateError('Round trip at ${formatSize(size)} did not return the original bytes.');
    }
  }
}
