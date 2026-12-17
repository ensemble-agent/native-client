import 'dart:async';
import 'dart:io' show Platform;
import 'dart:math' as math;
import 'dart:ui' show FramePhase;
import 'package:flutter/foundation.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

/// Logs the display refresh rate seen by both Dart's [PlatformDispatcher],
/// native platform window channels, and measured [FrameTiming] vsync intervals
/// in debug builds.
class DisplayRefreshLogger with WidgetsBindingObserver {
  DisplayRefreshLogger._();

  static final DisplayRefreshLogger instance = DisplayRefreshLogger._();
  static const MethodChannel _windowChannel =
      MethodChannel('dev.ensemble.ensemble_client/window');

  bool _started = false;
  String _lastSummary = '';
  int? _prevVsyncUs;
  final List<int> _activeIntervalsUs = <int>[];
  final List<int> _buildUs = <int>[];
  final List<int> _rasterUs = <int>[];
  DateTime _lastTimingsLog = DateTime.fromMillisecondsSinceEpoch(0);

  void start() {
    if (!kDebugMode || _started) return;
    _started = true;
    WidgetsBinding.instance.addObserver(this);
    SchedulerBinding.instance.addTimingsCallback(_onFrameTimings);
    logNow(reason: 'startup');
  }

  void _onFrameTimings(List<FrameTiming> timings) {
    if (!kDebugMode || timings.isEmpty) return;
    for (final timing in timings) {
      final vsyncUs = timing.timestampInMicroseconds(FramePhase.vsyncStart);
      final prevUs = _prevVsyncUs;
      _prevVsyncUs = vsyncUs;
      if (prevUs != null) {
        final deltaUs = vsyncUs - prevUs;
        // Include only continuous animation intervals (1 ms .. 100 ms).
        if (deltaUs >= 1000 && deltaUs <= 100000) {
          _activeIntervalsUs.add(deltaUs);
          _buildUs.add(timing.buildDuration.inMicroseconds);
          _rasterUs.add(timing.rasterDuration.inMicroseconds);
        }
      }
    }
    final now = DateTime.now();
    if (_activeIntervalsUs.length >= 24 &&
        now.difference(_lastTimingsLog).inMilliseconds >= 1500) {
      _flushTimingsSummary(now);
    }
  }

  void _flushTimingsSummary(DateTime now) {
    if (_activeIntervalsUs.isEmpty) return;
    final n = _activeIntervalsUs.length;
    var sumUs = 0;
    var minUs = _activeIntervalsUs.first;
    for (final dt in _activeIntervalsUs) {
      sumUs += dt;
      minUs = math.min(minUs, dt);
    }
    final avgUs = sumUs / n;
    final measuredFps = avgUs > 0 ? 1000000.0 / avgUs : 0.0;
    final buildAvgMs =
        _buildUs.fold<int>(0, (a, b) => a + b) / _buildUs.length / 1000.0;
    final rasterAvgMs =
        _rasterUs.fold<int>(0, (a, b) => a + b) / _rasterUs.length / 1000.0;
    _activeIntervalsUs.clear();
    _buildUs.clear();
    _rasterUs.clear();
    _lastTimingsLog = now;
    debugPrint(
      '[DisplayRefresh][timings] measured=${measuredFps.toStringAsFixed(1)}Hz '
      '(avg=${(avgUs / 1000.0).toStringAsFixed(2)}ms, '
      'min=${(minUs / 1000.0).toStringAsFixed(2)}ms, '
      'build=${buildAvgMs.toStringAsFixed(2)}ms, '
      'raster=${rasterAvgMs.toStringAsFixed(2)}ms, n=$n)',
    );
  }

  void handleNativeDisplayChanged(dynamic arguments) {
    if (!kDebugMode) return;
    if (arguments is Map) {
      debugPrint(
        '[DisplayRefresh] native monitor changed: '
        '${Map<Object?, Object?>.from(arguments)}',
      );
    }
    logNow(reason: 'monitor-changed');
  }

  @override
  void didChangeMetrics() {
    logNow(reason: 'metrics-changed');
  }

  void logNow({required String reason}) {
    if (!kDebugMode) return;
    final displays = WidgetsBinding.instance.platformDispatcher.displays;
    final summary = displays
        .map(
          (d) =>
              'id=${d.id} ${d.size.width.toInt()}x${d.size.height.toInt()} '
              '@${d.devicePixelRatio}x ${d.refreshRate.toStringAsFixed(2)}Hz',
        )
        .join('; ');
    if (reason != 'startup' && summary == _lastSummary) return;
    _lastSummary = summary;
    debugPrint(
      '[DisplayRefresh][$reason] engine displays: '
      '${summary.isEmpty ? '<none>' : summary}',
    );
    if (!kIsWeb && (Platform.isLinux || Platform.isAndroid)) {
      unawaited(_queryNativeDisplayInfo(reason));
    }
  }

  Future<void> _queryNativeDisplayInfo(String reason) async {
    try {
      final info = await _windowChannel
          .invokeMapMethod<String, dynamic>('getDisplayInfo');
      if (info != null) {
        debugPrint('[DisplayRefresh][$reason] native display: $info');
      }
    } catch (_) {}
  }
}
