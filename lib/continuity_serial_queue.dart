import 'dart:async';

/// Order users of one preferences namespace, without retaining a completed
/// Future and the event loop it was created on for the lifetime of the app.
class ContinuitySerialQueue {
  Future<void>? _tail;

  Future<void> get idle => _tail ?? Future.value();

  Future<T> run<T>(Future<T> Function() operation) async {
    final previous = _tail;
    final done = Completer<void>();
    _tail = done.future;
    try {
      if (previous != null) await previous;
      return await operation();
    } finally {
      if (identical(_tail, done.future)) _tail = null;
      done.complete();
    }
  }
}
