import 'dart:async';
import 'dart:io' show Platform;

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import 'device_executor.dart';

const String kAndroidDeviceChannelName = 'dev.ensemble.ensemble_client/device';

/// Manages the Android foreground service and notification actions over the
/// `dev.ensemble.ensemble_client/device` method channel.
///
/// Becomes a safe no-op on non-Android platforms unless [isAndroid] is overridden
/// for unit testing.
class AndroidDeviceHost {
  AndroidDeviceHost({
    MethodChannel? channel,
    bool? isAndroid,
  })  : _channel = channel ?? const MethodChannel(kAndroidDeviceChannelName),
        _isAndroid = isAndroid ?? (!kIsWeb && Platform.isAndroid);

  static final AndroidDeviceHost instance = AndroidDeviceHost();

  final MethodChannel _channel;
  final bool _isAndroid;
  final StreamController<String> _actionsController =
      StreamController<String>.broadcast();
  bool _handlerBound = false;

  void _ensureHandlerBound() {
    if (!_isAndroid || _handlerBound) return;
    _handlerBound = true;
    _channel.setMethodCallHandler(_handleMethodCall);
  }

  Future<dynamic> _handleMethodCall(MethodCall call) async {
    if (call.method == 'onNotificationAction') {
      final args = call.arguments;
      String? action;
      if (args is String) {
        action = args;
      } else if (args is Map) {
        action = args['action']?.toString();
      }
      if (action == 'stop' || action == 'open') {
        if (!_actionsController.isClosed) {
          _actionsController.add(action!);
        }
      }
    }
    return null;
  }

  Future<void> startForeground({required String status}) async {
    if (!_isAndroid) return;
    _ensureHandlerBound();
    try {
      await _channel.invokeMethod<dynamic>(
        'startForeground',
        <String, dynamic>{'status': status},
      );
    } on MissingPluginException {
      // Ignore if called before native plugin binding is ready.
    }
  }

  Future<void> updateForeground({
    required String status,
    int pendingApprovals = 0,
  }) async {
    if (!_isAndroid) return;
    _ensureHandlerBound();
    try {
      await _channel.invokeMethod<dynamic>(
        'updateForeground',
        <String, dynamic>{
          'status': status,
          'pendingApprovals': pendingApprovals,
        },
      );
    } on MissingPluginException {
      // Ignore if called before native plugin binding is ready.
    }
  }

  Future<void> stopForeground() async {
    if (!_isAndroid) return;
    _ensureHandlerBound();
    try {
      await _channel.invokeMethod<dynamic>('stopForeground');
    } on MissingPluginException {
      // Ignore if called before native plugin binding is ready.
    }
  }

  /// Checks Android 13+ POST_NOTIFICATIONS runtime permission status.
  Future<CapabilityStatus> notificationCapabilityStatus() async {
    if (!_isAndroid) {
      return const CapabilityStatus(CapabilityState.unsupported);
    }
    _ensureHandlerBound();
    try {
      final map = await _channel.invokeMapMethod<String, dynamic>(
        'capabilityStatus',
        const <String, dynamic>{'capability': 'notifications'},
      );
      final state = switch (map?['state']?.toString()) {
        'granted' => CapabilityState.granted,
        'missing' => CapabilityState.missing,
        _ => CapabilityState.unsupported,
      };
      return CapabilityStatus(state, map?['hint']?.toString());
    } on MissingPluginException {
      return const CapabilityStatus(CapabilityState.unsupported);
    } on PlatformException catch (e) {
      return CapabilityStatus(CapabilityState.missing, e.message);
    }
  }

  /// Requests Android 13+ POST_NOTIFICATIONS permission when missing.
  Future<bool> requestNotificationCapability() async {
    if (!_isAndroid) return false;
    _ensureHandlerBound();
    try {
      final granted = await _channel.invokeMethod<bool>(
        'requestCapability',
        const <String, dynamic>{'capability': 'notifications'},
      );
      return granted ?? false;
    } on MissingPluginException {
      return false;
    } on PlatformException {
      return false;
    }
  }

  Stream<String> get notificationActions {
    if (!_isAndroid) return const Stream.empty();
    _ensureHandlerBound();
    return _actionsController.stream;
  }

  @visibleForTesting
  Future<void> dispose() async {
    if (_handlerBound) {
      _channel.setMethodCallHandler(null);
      _handlerBound = false;
    }
    if (!_actionsController.isClosed) {
      await _actionsController.close();
    }
  }
}
