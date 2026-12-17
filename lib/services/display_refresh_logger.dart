import 'dart:async';
import 'dart:io' show Platform;
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

/// Logs the display refresh rate seen by both Dart's [PlatformDispatcher]
/// and native platform window channels in debug builds.
class DisplayRefreshLogger with WidgetsBindingObserver {
  DisplayRefreshLogger._();

  static final DisplayRefreshLogger instance = DisplayRefreshLogger._();
  static const MethodChannel _windowChannel =
      MethodChannel('dev.ensemble.ensemble_client/window');

  bool _started = false;
  String _lastSummary = '';

  void start() {
    if (!kDebugMode || _started) return;
    _started = true;
    WidgetsBinding.instance.addObserver(this);
    logNow(reason: 'startup');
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
