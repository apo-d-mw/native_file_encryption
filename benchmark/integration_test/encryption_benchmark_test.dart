import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:native_file_encryption_benchmark/src/benchmark_report.dart';
import 'package:native_file_encryption_benchmark/src/encryption_benchmark.dart';

/// Comma-separated sizes, e.g. `--dart-define=NFE_BENCH_SIZES=1K,64K,1M`. Defaults to [defaultSizes].
const String _sizes = String.fromEnvironment('NFE_BENCH_SIZES');

/// Free-text label stored with the results, e.g. `--dart-define=NFE_BENCH_LABEL=baseline`.
const String _label = String.fromEnvironment('NFE_BENCH_LABEL', defaultValue: 'unlabelled');

void main() {
  final binding = IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('encryption benchmark', (tester) async {
    final benchmark = EncryptionBenchmark(sizes: _sizes.isEmpty ? defaultSizes : parseSizes(_sizes), label: _label);

    // runAsync: the benchmark needs real timers and real isolates, not the test binding's fake clock.
    final report = await tester.runAsync(benchmark.run);

    expect(report, isNotNull);
    binding.reportData = report?.toJson();
  }, timeout: Timeout.none);
}
