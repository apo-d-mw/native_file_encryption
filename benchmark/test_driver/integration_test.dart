import 'dart:convert';
import 'dart:io';

import 'package:integration_test/integration_test_driver.dart';
import 'package:native_file_encryption_benchmark/src/benchmark_report.dart';

/// Runs on the host. Receives the report from the device, prints it as Markdown and saves JSON + Markdown copies
/// under `build/benchmark_results/`, which is git-ignored.
Future<void> main() {
  return integrationDriver(
    responseDataCallback: (Map<String, dynamic>? data) async {
      if (data == null) {
        stderr.writeln('The benchmark returned no data.');
        return;
      }
      // windows_overhead_test.dart sends ready-made Markdown instead of a BenchmarkReport.
      if (data['markdown'] case final String markdown) {
        stdout.writeln(markdown);
        return;
      }
      final report = BenchmarkReport.fromJson(data);
      final markdown = report.toMarkdown();
      stdout.writeln(markdown);

      final directory = Directory('build/benchmark_results')..createSync(recursive: true);
      final stamp = DateTime.now().toUtc().toIso8601String().replaceAll(':', '-').split('.').first;
      // The device's OS, not the host's: Platform here is the machine running flutter drive.
      final device = report.environment['Platform']?.split(' ').first ?? 'unknown';
      final base = '${directory.path}/${device}_${report.environment['Label']}_$stamp';
      File('$base.json').writeAsStringSync(const JsonEncoder.withIndent('  ').convert(data));
      File('$base.md').writeAsStringSync(markdown);
      stdout.writeln('Saved $base.json and $base.md');
    },
  );
}
