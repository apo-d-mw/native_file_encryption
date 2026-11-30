import 'dart:async';
import 'dart:io';
import 'dart:math';

/// Measures how responsive the main isolate stays, and samples RSS, while an operation runs.
///
/// A periodic timer fires every [_period]. Any longer gap between ticks means the event loop was blocked, so a
/// Flutter app would have dropped frames. Timer granularity limits the resolution: on Windows the default system
/// timer ticks every ~15.6 ms, so gaps up to that size are normal there and not a sign of blocking.
class MainIsolateMonitor {
  static const Duration _period = Duration(milliseconds: 4);
  static const double _frameBudgetMillis = 1000 / 60;

  final Stopwatch _stopwatch = Stopwatch();
  Timer? _timer;
  int _lastTickMicros = 0;
  int _maxGapMicros = 0;
  int _missedFrames = 0;
  int _rssBeforeBytes = 0;
  int _peakRssBytes = 0;

  /// Longest observed gap between heartbeats, in milliseconds.
  double get maxStallMillis => _maxGapMicros / 1000;

  /// Whole 60 Hz frame budgets that fitted inside gaps longer than one frame.
  int get missedFrames => _missedFrames;

  int get rssBeforeBytes => _rssBeforeBytes;

  int get peakRssBytes => _peakRssBytes;

  void start() {
    _rssBeforeBytes = ProcessInfo.currentRss;
    _peakRssBytes = _rssBeforeBytes;
    _maxGapMicros = 0;
    _missedFrames = 0;
    _stopwatch
      ..reset()
      ..start();
    _lastTickMicros = 0;
    _timer = Timer.periodic(_period, (_) => _tick());
  }

  /// Stops monitoring. Call it right after the operation completes, while its input and output are still alive,
  /// so the final RSS sample includes them.
  void stop() {
    _tick();
    _timer?.cancel();
    _timer = null;
    _stopwatch.stop();
  }

  void _tick() {
    final now = _stopwatch.elapsedMicroseconds;
    final gap = now - _lastTickMicros;
    _lastTickMicros = now;
    _maxGapMicros = max(_maxGapMicros, gap);
    final gapMillis = gap / 1000;
    if (gapMillis > _frameBudgetMillis) {
      _missedFrames += (gapMillis / _frameBudgetMillis).floor();
    }
    _peakRssBytes = max(_peakRssBytes, ProcessInfo.currentRss);
  }
}
