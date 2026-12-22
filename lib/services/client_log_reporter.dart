import 'dart:async';
import 'app_logger.dart';

/// Batches warnings and errors to `POST /api/client-logs`. It must never log
/// its own failures, which would feed back into itself.
class ClientLogReporter {
  ClientLogReporter({
    required this.send,
    required this.canSend,
    required this.platform,
    required this.appVersion,
    this.interval = const Duration(seconds: 10),
  });

  static const maxBatch = 20;
  static const maxQueued = 100;

  /// Returns the HTTP status code.
  final Future<int> Function(Map<String, dynamic> body) send;
  final bool Function() canSend;
  final String platform;
  final Future<String> Function() appVersion;
  final Duration interval;

  final List<LogEntry> _queue = [];
  Timer? _timer;
  bool _sending = false;
  bool _unsupported = false;
  int _generation = 0;

  int get queuedCount => _queue.length;

  void add(LogEntry entry) {
    if (_unsupported) return;
    if (_queue.length >= maxQueued) _queue.removeAt(0);
    _queue.add(entry);
    resume();
  }

  /// Schedules delivery of anything queued while [canSend] was false.
  void resume() {
    if (canSend()) _schedule();
  }

  /// Drops queued entries so they never reach another account or server.
  void reset() {
    _generation++;
    _timer?.cancel();
    _timer = null;
    _queue.clear();
    _unsupported = false;
  }

  void dispose() => reset();

  void _schedule() {
    if (_timer != null || _queue.isEmpty || _unsupported) return;
    _timer = Timer(interval, () {
      _timer = null;
      flush();
    });
  }

  Future<void> flush() async {
    if (_sending || _unsupported || _queue.isEmpty) return;
    if (!canSend()) return;
    _sending = true;
    final generation = _generation;
    try {
      final version = await appVersion();
      if (generation != _generation || _queue.isEmpty) return;
      final count = _queue.length < maxBatch ? _queue.length : maxBatch;
      final batch = _queue.sublist(0, count);
      _queue.removeRange(0, count);
      final status = await send({
        'source': 'native',
        'platform': platform,
        'appVersion': version,
        'entries': [
          for (final e in batch)
            {
              'level': e.level == LogLevel.error ? 'error' : 'warn',
              'message': e.message,
              if (e.context != null && e.context!.isNotEmpty)
                'context': e.context,
              'ts': e.ts,
            },
        ],
      });
      if (status == 404 && generation == _generation) {
        _unsupported = true;
        _queue.clear();
      }
    } catch (_) {
    } finally {
      _sending = false;
      resume();
    }
  }
}
