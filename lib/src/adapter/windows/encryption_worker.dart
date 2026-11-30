import 'dart:async';
import 'dart:isolate';

/// Runs computations on one long-lived background isolate, shared by all callers in the current isolate.
///
/// Spawning an isolate per call (`Isolate.run`) costs about 200 µs on Windows, while a round trip to an isolate that
/// is already running costs about 30 µs. Computations run one at a time, in the order they were submitted.
///
/// The worker is spawned on first use. If it dies, pending computations fail with a [StateError] and the next call
/// spawns a new one. It never keeps the calling isolate alive while idle.
class EncryptionWorker {
  static Future<EncryptionWorker>? _shared;

  final SendPort _commands;
  final RawReceivePort _responses;
  final Map<int, Completer<Object?>> _pending = {};
  int _nextId = 0;
  bool _stopped = false;

  EncryptionWorker._(this._commands, this._responses) {
    _responses
      ..handler = _handleResponse
      ..keepIsolateAlive = false;
  }

  /// Runs [computation] on the worker isolate and returns its result.
  ///
  /// [computation] and its result are sent between isolates, so they must be sendable. Pass a closure created in a
  /// static scope, so it captures nothing but its arguments. Errors thrown by [computation] are rethrown here,
  /// as a [RemoteError] if the original error can't be sent.
  static Future<R> run<R>(R Function() computation) async {
    final spawning = _shared ??= _spawn();
    final EncryptionWorker worker;
    try {
      worker = await spawning;
    } catch (_) {
      if (identical(_shared, spawning)) _shared = null;
      rethrow;
    }
    return worker._run(computation);
  }

  Future<R> _run<R>(R Function() computation) async {
    if (_stopped) throw StateError('The encryption worker has stopped');

    final id = _nextId++;
    final completer = Completer<Object?>();
    _pending[id] = completer;
    _responses.keepIsolateAlive = true;
    try {
      _commands.send((id, computation));
    } catch (_) {
      _pending.remove(id);
      _responses.keepIsolateAlive = _pending.isNotEmpty;
      rethrow;
    }
    return await completer.future as R;
  }

  void _handleResponse(Object? message) {
    switch (message) {
      case (final int id, final Object? result):
        _pending.remove(id)?.complete(result);
      case (final int id, final Object error, final String stackTrace):
        _pending.remove(id)?.completeError(error, StackTrace.fromString(stackTrace));
      case null:
        // onExit: the worker died, for example because a computation killed its isolate.
        _stop();
    }
    if (!_stopped) _responses.keepIsolateAlive = _pending.isNotEmpty;
  }

  void _stop() {
    _stopped = true;
    _shared = null;
    _responses.close();
    final pending = [..._pending.values];
    _pending.clear();
    for (final completer in pending) {
      completer.completeError(StateError('The encryption worker stopped unexpectedly'), StackTrace.current);
    }
  }

  static Future<EncryptionWorker> _spawn() async {
    final responses = RawReceivePort();
    final ready = Completer<SendPort>();
    responses.handler = (Object? message) {
      if (ready.isCompleted) return;
      if (message is SendPort) {
        ready.complete(message);
      } else {
        ready.completeError(StateError('The encryption worker stopped while starting'));
      }
    };
    try {
      await Isolate.spawn(
        _workerMain,
        responses.sendPort,
        onExit: responses.sendPort,
        debugName: 'native_file_encryption worker',
      );
      return EncryptionWorker._(await ready.future, responses);
    } catch (_) {
      responses.close();
      rethrow;
    }
  }

  static void _workerMain(SendPort responses) {
    final commands = RawReceivePort();
    commands.handler = (Object? message) {
      if (message case (final int id, final Object? Function() computation)) {
        try {
          responses.send((id, computation()));
        } catch (error, stackTrace) {
          try {
            responses.send((id, error, stackTrace.toString()));
          } catch (_) {
            // The error object itself can't cross isolates.
            responses.send((id, RemoteError(error.toString(), stackTrace.toString()), stackTrace.toString()));
          }
        }
      }
    };
    responses.send(commands.sendPort);
  }
}
