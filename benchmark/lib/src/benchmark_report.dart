// Pure Dart (no Flutter imports): the host-side driver imports this file to print the report.

const int kib = 1024;
const int mib = 1024 * kib;

/// Payload sizes measured when `NFE_BENCH_SIZES` is not set.
const List<int> defaultSizes = [1 * kib, 64 * kib, 1 * mib, 16 * mib, 256 * mib];

/// Parses a comma-separated size list such as `1K,64K,1M`. Suffixes `K` and `M` are binary (KiB, MiB).
List<int> parseSizes(String value) {
  return [
    for (final raw in value.split(','))
      if (raw.trim().isNotEmpty) _parseSize(raw.trim()),
  ];
}

/// Formats a byte count as `1 KiB`, `16 MiB`, or plain bytes.
String formatSize(int bytes) {
  if (bytes >= mib && bytes % mib == 0) return '${bytes ~/ mib} MiB';
  if (bytes >= kib && bytes % kib == 0) return '${bytes ~/ kib} KiB';
  return '$bytes B';
}

int _parseSize(String raw) {
  final match = RegExp(r'^(\d+)\s*([KkMm]?)$').firstMatch(raw);
  final number = int.tryParse(match?.group(1) ?? '');
  if (match == null || number == null) {
    throw FormatException('Invalid size "$raw". Use bytes or a K/M suffix, e.g. 64K or 16M.');
  }
  return switch (match.group(2)?.toUpperCase()) {
    'K' => number * kib,
    'M' => number * mib,
    _ => number,
  };
}

/// Measurements for one operation (encrypt or decrypt) at one payload size.
class OperationResult {
  final String operation;
  final int sizeBytes;
  final int iterations;
  final int medianMicros;
  final int minMicros;

  /// Highest resident set size sampled during a separate, monitored run of the operation.
  final int peakRssBytes;

  /// [peakRssBytes] minus the resident set size just before that run.
  final int rssDeltaBytes;

  /// Longest gap between main-isolate heartbeats during the monitored run, or null for small payloads.
  final double? maxStallMillis;

  /// 60 Hz frames the main isolate could not have produced during the monitored run, or null for small payloads.
  final int? missedFrames;

  double get throughputMibPerSecond => medianMicros == 0 ? 0 : sizeBytes / mib / (medianMicros / 1e6);

  const OperationResult({
    required this.operation,
    required this.sizeBytes,
    required this.iterations,
    required this.medianMicros,
    required this.minMicros,
    required this.peakRssBytes,
    required this.rssDeltaBytes,
    required this.maxStallMillis,
    required this.missedFrames,
  });

  factory OperationResult.fromJson(Map<String, Object?> json) {
    return OperationResult(
      operation: json['operation'] as String,
      sizeBytes: json['sizeBytes'] as int,
      iterations: json['iterations'] as int,
      medianMicros: json['medianMicros'] as int,
      minMicros: json['minMicros'] as int,
      peakRssBytes: json['peakRssBytes'] as int,
      rssDeltaBytes: json['rssDeltaBytes'] as int,
      maxStallMillis: (json['maxStallMillis'] as num?)?.toDouble(),
      missedFrames: json['missedFrames'] as int?,
    );
  }

  Map<String, Object?> toJson() {
    return {
      'operation': operation,
      'sizeBytes': sizeBytes,
      'iterations': iterations,
      'medianMicros': medianMicros,
      'minMicros': minMicros,
      'throughputMibPerSecond': throughputMibPerSecond,
      'peakRssBytes': peakRssBytes,
      'rssDeltaBytes': rssDeltaBytes,
      'maxStallMillis': maxStallMillis,
      'missedFrames': missedFrames,
    };
  }
}

/// A full benchmark run: the environment it ran in and one [OperationResult] per operation and size.
class BenchmarkReport {
  final Map<String, String> environment;
  final List<OperationResult> results;

  const BenchmarkReport({required this.environment, required this.results});

  factory BenchmarkReport.fromJson(Map<String, Object?> json) {
    final environment = json['environment'] as Map<String, Object?>;
    final results = json['results'] as List<Object?>;
    return BenchmarkReport(
      environment: environment.map((key, value) => MapEntry(key, '$value')),
      results: [for (final result in results) OperationResult.fromJson(result as Map<String, Object?>)],
    );
  }

  Map<String, Object?> toJson() {
    return {
      'environment': environment,
      'results': [for (final result in results) result.toJson()],
    };
  }

  String toMarkdown() {
    final buffer = StringBuffer();
    for (final MapEntry(:key, :value) in environment.entries) {
      buffer.writeln('- $key: $value');
    }
    buffer
      ..writeln()
      ..writeln('| Size | Op | Iter | Median | Min | Throughput | Peak RSS | RSS Δ | Max stall | Missed frames |')
      ..writeln('| ---: | --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |');
    for (final r in results) {
      final cells = [
        formatSize(r.sizeBytes),
        r.operation,
        '${r.iterations}',
        _formatMicros(r.medianMicros),
        _formatMicros(r.minMicros),
        '${r.throughputMibPerSecond.toStringAsFixed(1)} MiB/s',
        '${(r.peakRssBytes / mib).toStringAsFixed(0)} MiB',
        '${(r.rssDeltaBytes / mib).toStringAsFixed(0)} MiB',
        if (r.maxStallMillis case final double ms) '${ms.toStringAsFixed(0)} ms' else '–',
        r.missedFrames?.toString() ?? '–',
      ];
      buffer.writeln('| ${cells.join(' | ')} |');
    }
    return buffer.toString();
  }

  static String _formatMicros(int micros) {
    if (micros < 1000) return '$micros µs';
    if (micros < 1000000) return '${(micros / 1000).toStringAsFixed(2)} ms';
    return '${(micros / 1e6).toStringAsFixed(2)} s';
  }
}
