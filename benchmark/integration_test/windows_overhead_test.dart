import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:native_file_encryption_benchmark/src/windows_overhead_benchmark.dart';

void main() {
  final binding = IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets(
    'windows per-call overhead',
    (tester) async {
      // runAsync: real timers and real isolates, not the test binding's fake clock.
      final markdown = await tester.runAsync(WindowsOverheadBenchmark().run);

      expect(markdown, isNotNull);
      binding.reportData = {'markdown': markdown};
    },
    skip: !Platform.isWindows,
    timeout: Timeout.none,
  );
}
