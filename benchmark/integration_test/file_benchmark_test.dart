import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:native_file_encryption_benchmark/src/benchmark_report.dart';
import 'package:native_file_encryption_benchmark/src/file_benchmark.dart';
import 'package:path_provider/path_provider.dart';

/// Comma-separated file sizes, e.g. `--dart-define=NFE_BENCH_SIZES=1M,80M`. Defaults to [defaultFileSizes].
const String _sizes = String.fromEnvironment('NFE_BENCH_SIZES');

/// `--dart-define=NFE_BENCH_MODE=data` measures `encryptDataToFile` / `decryptFileToData` instead of the file-to-file
/// methods.
const String _mode = String.fromEnvironment('NFE_BENCH_MODE');

/// Free-text label stored with the results.
const String _label = String.fromEnvironment('NFE_BENCH_LABEL', defaultValue: 'unlabelled');

void main() {
  final binding = IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('file benchmark', (tester) async {
    final report = await tester.runAsync(() async {
      final benchmark = FileBenchmark(
        sizes: _sizes.isEmpty ? defaultFileSizes : parseSizes(_sizes),
        label: _label,
        inMemory: _mode.toLowerCase() == 'data',
        directory: await (await getTemporaryDirectory()).create(recursive: true),
      );
      return benchmark.run();
    });

    expect(report, isNotNull);
    binding.reportData = report?.toJson();
  }, timeout: Timeout.none);
}
