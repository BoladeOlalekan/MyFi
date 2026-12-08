import 'dart:async';
import 'dart:collection';

/// FIFO asynchronous mutex that serializes critical sections (NFR-03).
///
/// Used to serialize authenticated MiFi requests (login -> action -> logout)
/// so concurrent background polling and manual USSD/SMS refreshes never collide
/// or invalidate each other's single-session router cookies / CSRF tokens.
class AsyncMutex {
  bool _locked = false;
  final Queue<Completer<void>> _waitQueue = Queue<Completer<void>>();

  /// Executes [action] exclusively once all earlier queued tasks complete.
  Future<T> synchronized<T>(Future<T> Function() action) async {
    await _acquire();
    try {
      return await action();
    } finally {
      _release();
    }
  }

  bool get isLocked => _locked;

  Future<void> _acquire() {
    if (!_locked) {
      _locked = true;
      return Future<void>.value();
    }
    final completer = Completer<void>();
    _waitQueue.addLast(completer);
    return completer.future;
  }

  void _release() {
    if (_waitQueue.isNotEmpty) {
      final next = _waitQueue.removeFirst();
      next.complete();
    } else {
      _locked = false;
    }
  }
}
