import 'dart:async';
import 'dart:convert';
import 'dart:io' show Platform;

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import '../../models/device_protocol.dart';
import 'android_device_host.dart';
import 'device_executor.dart';

class _CaptureScale {
  const _CaptureScale(this.scaleX, this.scaleY);

  final double scaleX;
  final double scaleY;
}

/// Android implementation of [DeviceExecutor] backed by the
/// `dev.ensemble.ensemble_client/device` MethodChannel.
///
/// Handles screen capture, accessibility input/UI-tree tools, and app launch/install.
/// Returns inert unsupported responses on non-Android platforms unless [isAndroid]
/// is overridden for unit testing.
class AndroidDeviceExecutor implements DeviceExecutor {
  AndroidDeviceExecutor({
    MethodChannel? channel,
    bool? isAndroid,
  })  : _channel = channel ?? const MethodChannel(kAndroidDeviceChannelName),
        _isAndroid = isAndroid ?? (!kIsWeb && Platform.isAndroid);

  static const Set<String> _androidTools = <String>{
    'screen_capture',
    'input_click',
    'input_type',
    'input_key',
    'input_scroll',
    'input_drag',
    'ui_tree',
    'ui_action',
    'app_launch',
    'app_install',
  };

  static const Set<String> _validButtons = <String>{'left', 'right', 'middle'};

  static const Set<String> _validUiActions = <String>{
    'click',
    'long_click',
    'set_text',
    'scroll_forward',
    'scroll_backward',
    'focus',
  };

  static const int _maxUiTreeUtf8Bytes = 256 * 1024;

  final MethodChannel _channel;
  final bool _isAndroid;
  final Map<int, _CaptureScale> _scalesByDisplay = <int, _CaptureScale>{};
  int _lastDisplay = 0;

  @override
  Set<String> get supportedTools => _isAndroid ? _androidTools : const <String>{};

  _CaptureScale _scaleForDisplay([int? display]) {
    final key = display ?? _lastDisplay;
    return _scalesByDisplay[key] ??
        _scalesByDisplay[0] ??
        const _CaptureScale(1.0, 1.0);
  }

  @override
  Future<CapabilityStatus> capabilityStatus(DeviceCapability c) async {
    if (!_isAndroid) {
      return const CapabilityStatus(CapabilityState.unsupported);
    }
    switch (c) {
      case DeviceCapability.screen:
      case DeviceCapability.input:
      case DeviceCapability.uiTree:
      case DeviceCapability.apps:
        break;
      case DeviceCapability.shell:
      case DeviceCapability.files:
      case DeviceCapability.info:
        return const CapabilityStatus(CapabilityState.unsupported);
    }

    try {
      final result = await _channel.invokeMapMethod<String, dynamic>(
        'capabilityStatus',
        <String, dynamic>{'capability': c.wire},
      );
      if (result == null) {
        return const CapabilityStatus(CapabilityState.unsupported);
      }
      final state = switch (result['state']?.toString()) {
        'granted' => CapabilityState.granted,
        'missing' => CapabilityState.missing,
        _ => CapabilityState.unsupported,
      };
      return CapabilityStatus(state, result['hint']?.toString());
    } on MissingPluginException {
      return const CapabilityStatus(CapabilityState.unsupported);
    } on PlatformException catch (e) {
      return CapabilityStatus(CapabilityState.missing, e.message);
    }
  }

  @override
  Future<void> requestCapability(DeviceCapability c) async {
    if (!_isAndroid) return;
    switch (c) {
      case DeviceCapability.screen:
      case DeviceCapability.input:
      case DeviceCapability.uiTree:
      case DeviceCapability.apps:
        break;
      case DeviceCapability.shell:
      case DeviceCapability.files:
      case DeviceCapability.info:
        return;
    }

    try {
      await _channel.invokeMethod<dynamic>(
        'requestCapability',
        <String, dynamic>{'capability': c.wire},
      );
    } on MissingPluginException {
      // No-op when plugin is unavailable.
    } on PlatformException {
      // Capability status remains missing; callers refresh capabilityStatus().
    }
  }

  @override
  Future<DeviceToolResult> execute(
    DeviceToolCall call,
    ExecutionContext ctx,
  ) async {
    if (!_isAndroid || !_androidTools.contains(call.tool)) {
      return DeviceToolResult.error(
        DeviceErrorCode.notSupported,
        '${call.tool} is not supported on this platform.',
        requestId: call.requestId,
      );
    }
    if (ctx.cancel.isCancelled) {
      return DeviceToolResult.error(
        DeviceErrorCode.cancelled,
        'Cancelled before execution.',
        requestId: call.requestId,
      );
    }

    final future = _executeDispatch(call);
    if (ctx.cancel.isCancelled) {
      return DeviceToolResult.error(
        DeviceErrorCode.cancelled,
        'Tool call cancelled.',
        requestId: call.requestId,
      );
    }

    final completer = Completer<DeviceToolResult>();
    void onCancel() {
      if (!completer.isCompleted) {
        completer.complete(
          DeviceToolResult.error(
            DeviceErrorCode.cancelled,
            'Tool call cancelled.',
            requestId: call.requestId,
          ),
        );
      }
    }

    ctx.cancel.whenCancelled.then((_) {
      if (!completer.isCompleted && call.tool == 'app_install') {
        unawaited(_cancelNativeTool(call));
      }
      onCancel();
    });
    future.then(
      (result) {
        if (!completer.isCompleted) {
          completer.complete(result);
        }
      },
      onError: (Object error, StackTrace stackTrace) {
        if (!completer.isCompleted) {
          completer.complete(_mapError(error, call.requestId));
        }
      },
    );

    return completer.future;
  }

  Future<DeviceToolResult> _executeDispatch(DeviceToolCall call) async {
    try {
      return switch (call.tool) {
        'screen_capture' => await _handleScreenCapture(call),
        'input_click' => await _handleInputClick(call),
        'input_type' => await _handleInputType(call),
        'input_key' => await _handleInputKey(call),
        'input_scroll' => await _handleInputScroll(call),
        'input_drag' => await _handleInputDrag(call),
        'ui_tree' => await _handleUiTree(call),
        'ui_action' => await _handleUiAction(call),
        'app_launch' => await _handleAppLaunch(call),
        'app_install' => await _handleAppInstall(call),
        _ => DeviceToolResult.error(
            DeviceErrorCode.notSupported,
            '${call.tool} is not supported on Android.',
            requestId: call.requestId,
          ),
      };
    } catch (e) {
      return _mapError(e, call.requestId);
    }
  }

  Future<void> _cancelNativeTool(DeviceToolCall call) async {
    try {
      await _channel.invokeMethod<dynamic>(
        'cancelTool',
        <String, dynamic>{
          'requestId': call.requestId,
          'tool': call.tool,
        },
      );
    } on MissingPluginException {
      // Ignore when native plugin is unavailable (e.g. unit tests).
    } on PlatformException {
      // Best-effort cancellation.
    }
  }

  Future<DeviceToolResult> _handleScreenCapture(DeviceToolCall call) async {
    final rawDisplay = call.args['display'];
    final display = rawDisplay == null ? 0 : _asInt(rawDisplay);
    if (display == null || display < 0) {
      return _invalidArgs(call, 'display must be a non-negative integer.');
    }

    final rawMaxWidth = call.args['maxWidth'];
    final maxWidth = rawMaxWidth == null ? 1600 : _asInt(rawMaxWidth);
    if (maxWidth == null || maxWidth < 1) {
      return _invalidArgs(call, 'maxWidth must be a positive integer.');
    }

    final res = await _channel.invokeMapMethod<String, dynamic>(
      'screen_capture',
      <String, dynamic>{
        'display': display,
        'maxWidth': maxWidth,
      },
    );
    if (res == null) {
      return DeviceToolResult.error(
        DeviceErrorCode.executionFailed,
        'screen_capture returned null.',
        requestId: call.requestId,
      );
    }

    final rawBytes = res['bytes'];
    final Uint8List bytes;
    if (rawBytes is Uint8List) {
      bytes = rawBytes;
    } else if (rawBytes is List<int>) {
      bytes = Uint8List.fromList(rawBytes);
    } else {
      return DeviceToolResult.error(
        DeviceErrorCode.executionFailed,
        'screen_capture returned invalid image bytes.',
        requestId: call.requestId,
      );
    }

    final width = _asInt(res['width']) ?? 0;
    final height = _asInt(res['height']) ?? 0;
    final screenWidth = _asInt(res['screenWidth']) ?? width;
    final screenHeight = _asInt(res['screenHeight']) ?? height;
    final rawScale = _asDouble(res['scale']);
    final scaleX = (screenWidth > 0 && width > 0)
        ? width / screenWidth
        : (rawScale != null && rawScale > 0 ? rawScale : 1.0);
    final scaleY = (screenHeight > 0 && height > 0)
        ? height / screenHeight
        : scaleX;
    final reportedScale = rawScale != null && rawScale > 0 ? rawScale : scaleX;
    final mimeType = res['mimeType']?.toString() ?? 'image/jpeg';
    final returnedDisplay = _asInt(res['display']) ?? display;

    _scalesByDisplay[returnedDisplay] = _CaptureScale(scaleX, scaleY);
    _lastDisplay = returnedDisplay;

    return DeviceToolResult.ok(
      requestId: call.requestId,
      content: <DeviceToolContent>[
        DeviceToolContent.image(
          data: base64Encode(bytes),
          mimeType: mimeType,
        ),
      ],
      meta: <String, dynamic>{
        'width': width,
        'height': height,
        'scale': reportedScale,
        'display': returnedDisplay,
      },
    );
  }

  Future<DeviceToolResult> _handleInputClick(DeviceToolCall call) async {
    final x = _asDouble(call.args['x']);
    final y = _asDouble(call.args['y']);
    if (x == null || y == null || !x.isFinite || !y.isFinite) {
      return _invalidArgs(call, 'input_click requires finite numeric x and y.');
    }

    final button = call.args['button']?.toString() ?? 'left';
    if (!_validButtons.contains(button)) {
      return _invalidArgs(call, 'Invalid button: $button.');
    }

    final rawCount = call.args['count'];
    final count = rawCount == null ? 1 : _asInt(rawCount);
    if (count == null || count < 1) {
      return _invalidArgs(call, 'count must be a positive integer.');
    }

    final scale = _scaleForDisplay();
    await _channel.invokeMethod<dynamic>(
      'input_click',
      <String, dynamic>{
        'x': x / scale.scaleX,
        'y': y / scale.scaleY,
        'button': button,
        'count': count,
      },
    );
    return DeviceToolResult.text('ok', requestId: call.requestId);
  }

  Future<DeviceToolResult> _handleInputType(DeviceToolCall call) async {
    final text = call.args['text'];
    if (text is! String) {
      return _invalidArgs(call, 'input_type requires string text.');
    }

    await _channel.invokeMethod<dynamic>(
      'input_type',
      <String, dynamic>{'text': text},
    );
    return DeviceToolResult.text('ok', requestId: call.requestId);
  }

  Future<DeviceToolResult> _handleInputKey(DeviceToolCall call) async {
    final keys = call.args['keys'];
    if (keys is! String || keys.trim().isEmpty) {
      return _invalidArgs(call, 'input_key requires non-empty string keys.');
    }

    await _channel.invokeMethod<dynamic>(
      'input_key',
      <String, dynamic>{'keys': keys},
    );
    return DeviceToolResult.text('ok', requestId: call.requestId);
  }

  Future<DeviceToolResult> _handleInputScroll(DeviceToolCall call) async {
    final x = _asDouble(call.args['x']);
    final y = _asDouble(call.args['y']);
    final dx = _asDouble(call.args['dx']);
    final dy = _asDouble(call.args['dy']);
    if (x == null ||
        y == null ||
        dx == null ||
        dy == null ||
        !x.isFinite ||
        !y.isFinite ||
        !dx.isFinite ||
        !dy.isFinite) {
      return _invalidArgs(
        call,
        'input_scroll requires finite numeric x, y, dx, and dy.',
      );
    }

    final scale = _scaleForDisplay();
    await _channel.invokeMethod<dynamic>(
      'input_scroll',
      <String, dynamic>{
        'x': x / scale.scaleX,
        'y': y / scale.scaleY,
        'dx': dx / scale.scaleX,
        'dy': dy / scale.scaleY,
      },
    );
    return DeviceToolResult.text('ok', requestId: call.requestId);
  }

  Future<DeviceToolResult> _handleInputDrag(DeviceToolCall call) async {
    final x1 = _asDouble(call.args['x1']);
    final y1 = _asDouble(call.args['y1']);
    final x2 = _asDouble(call.args['x2']);
    final y2 = _asDouble(call.args['y2']);
    if (x1 == null ||
        y1 == null ||
        x2 == null ||
        y2 == null ||
        !x1.isFinite ||
        !y1.isFinite ||
        !x2.isFinite ||
        !y2.isFinite) {
      return _invalidArgs(
        call,
        'input_drag requires finite numeric x1, y1, x2, and y2.',
      );
    }

    final rawDuration = call.args['durationMs'];
    final durationMs = rawDuration == null ? 300 : _asInt(rawDuration);
    if (durationMs == null || durationMs < 1) {
      return _invalidArgs(call, 'durationMs must be a positive integer.');
    }

    final scale = _scaleForDisplay();
    await _channel.invokeMethod<dynamic>(
      'input_drag',
      <String, dynamic>{
        'x1': x1 / scale.scaleX,
        'y1': y1 / scale.scaleY,
        'x2': x2 / scale.scaleX,
        'y2': y2 / scale.scaleY,
        'durationMs': durationMs,
      },
    );
    return DeviceToolResult.text('ok', requestId: call.requestId);
  }

  Future<DeviceToolResult> _handleUiTree(DeviceToolCall call) async {
    final rawMaxDepth = call.args['maxDepth'];
    final maxDepth = rawMaxDepth == null ? 25 : _asInt(rawMaxDepth);
    if (maxDepth == null || maxDepth < 1) {
      return _invalidArgs(call, 'maxDepth must be a positive integer.');
    }

    if (call.timeoutMs <= 0) {
      return _invalidArgs(call, 'ui_tree timeoutMs must be a positive integer.');
    }

    final packageName = call.args['packageName']?.toString();
    final res = await _channel.invokeMapMethod<String, dynamic>(
      'ui_tree',
      <String, dynamic>{
        'maxDepth': maxDepth,
        'timeoutMs': call.timeoutMs,
        if (packageName != null && packageName.isNotEmpty)
          'packageName': packageName,
      },
    );

    final rawJson = res?['json']?.toString();
    if (rawJson == null || rawJson.isEmpty) {
      return DeviceToolResult.error(
        DeviceErrorCode.executionFailed,
        'ui_tree returned an empty response.',
        requestId: call.requestId,
      );
    }

    final decoded = jsonDecode(rawJson);
    final scale = _scaleForDisplay();
    final scaled = _scaleTreeNode(decoded, scale);
    var encoded = jsonEncode(scaled);
    if (utf8.encode(encoded).length > _maxUiTreeUtf8Bytes) {
      encoded = jsonEncode(
        _truncateTreeToFit(scaled, _maxUiTreeUtf8Bytes),
      );
    }
    return DeviceToolResult.text(encoded, requestId: call.requestId);
  }

  Future<DeviceToolResult> _handleUiAction(DeviceToolCall call) async {
    final nodeId = call.args['nodeId'];
    final action = call.args['action'];
    if (nodeId is! String || nodeId.trim().isEmpty) {
      return _invalidArgs(call, 'ui_action requires non-empty string nodeId.');
    }
    if (action is! String || !_validUiActions.contains(action)) {
      return _invalidArgs(call, 'Invalid ui_action action: $action.');
    }

    final text = call.args['text'];
    if (action == 'set_text' && text is! String) {
      return _invalidArgs(call, 'ui_action set_text requires string text.');
    }

    await _channel.invokeMethod<dynamic>(
      'ui_action',
      <String, dynamic>{
        'nodeId': nodeId,
        'action': action,
        if (text != null) 'text': text.toString(),
      },
    );
    return DeviceToolResult.text('ok', requestId: call.requestId);
  }

  Future<DeviceToolResult> _handleAppLaunch(DeviceToolCall call) async {
    final target = call.args['target'];
    if (target is! String || target.trim().isEmpty) {
      return _invalidArgs(call, 'app_launch requires non-empty string target.');
    }

    await _channel.invokeMethod<dynamic>(
      'app_launch',
      <String, dynamic>{'target': target.trim()},
    );
    return DeviceToolResult.text(
      'ok',
      requestId: call.requestId,
      meta: <String, dynamic>{'target': target.trim()},
    );
  }

  Future<DeviceToolResult> _handleAppInstall(DeviceToolCall call) async {
    final path = call.args['path'];
    if (path is! String || path.trim().isEmpty) {
      return _invalidArgs(call, 'app_install requires non-empty string path.');
    }
    if (call.timeoutMs <= 0) {
      return _invalidArgs(call, 'app_install timeoutMs must be a positive integer.');
    }

    final res = await _channel.invokeMapMethod<String, dynamic>(
      'app_install',
      <String, dynamic>{
        'requestId': call.requestId,
        'path': path.trim(),
        'timeoutMs': call.timeoutMs,
      },
    );
    final packageName = res?['packageName']?.toString();
    return DeviceToolResult.text(
      'ok',
      requestId: call.requestId,
      meta: <String, dynamic>{
        if (packageName != null && packageName.isNotEmpty)
          'packageName': packageName,
      },
    );
  }

  dynamic _scaleTreeNode(dynamic node, _CaptureScale scale) {
    if (node is! Map) return node;
    final copy = Map<String, dynamic>.from(node);
    final bounds = copy['bounds'];
    if (bounds is List && bounds.length == 4) {
      final l = _asDouble(bounds[0]) ?? 0;
      final t = _asDouble(bounds[1]) ?? 0;
      final r = _asDouble(bounds[2]) ?? 0;
      final b = _asDouble(bounds[3]) ?? 0;
      copy['bounds'] = <int>[
        (l * scale.scaleX).round(),
        (t * scale.scaleY).round(),
        (r * scale.scaleX).round(),
        (b * scale.scaleY).round(),
      ];
    }
    final children = copy['children'];
    if (children is List) {
      copy['children'] =
          children.map((child) => _scaleTreeNode(child, scale)).toList();
    }
    return copy;
  }

  dynamic _truncateTreeToFit(dynamic root, int maxBytes) {
    dynamic candidate = root;
    for (var depth = 16; depth >= 1; depth = (depth * 3) ~/ 4) {
      candidate = _pruneTreeDepth(root, 0, depth);
      if (utf8.encode(jsonEncode(candidate)).length <= maxBytes) {
        return candidate;
      }
      if (depth == 1) break;
    }
    if (candidate is Map) {
      var trimmed = Map<String, dynamic>.from(candidate);
      final children = trimmed['children'];
      if (children is List && children.isNotEmpty) {
        var count = children.length;
        while (count > 0 &&
            utf8.encode(jsonEncode(trimmed)).length > maxBytes) {
          count = count ~/ 2;
          trimmed = Map<String, dynamic>.from(trimmed)
            ..['children'] = children.sublist(0, count)
            ..['truncated'] = true;
        }
      }
      if (utf8.encode(jsonEncode(trimmed)).length > maxBytes) {
        final rawText = trimmed['text'];
        if (rawText is String && rawText.length > 1024) {
          trimmed['text'] = rawText.substring(0, 1024);
          trimmed['truncated'] = true;
        }
      }
      return trimmed;
    }
    return candidate;
  }

  dynamic _pruneTreeDepth(dynamic node, int depth, int maxDepth) {
    if (node is! Map) return node;
    final copy = Map<String, dynamic>.from(node);
    final children = copy['children'];
    if (children is List) {
      if (depth >= maxDepth) {
        copy['children'] = const <dynamic>[];
      } else {
        copy['children'] = children
            .map((c) => _pruneTreeDepth(c, depth + 1, maxDepth))
            .toList();
      }
    }
    return copy;
  }

  DeviceToolResult _invalidArgs(DeviceToolCall call, String message) {
    return DeviceToolResult.error(
      DeviceErrorCode.invalidArgs,
      message,
      requestId: call.requestId,
    );
  }

  DeviceToolResult _mapError(Object error, String requestId) {
    if (error is PlatformException) {
      final code =
          DeviceErrorCode.parse(error.code) ?? DeviceErrorCode.executionFailed;
      final message = (error.message != null && error.message!.isNotEmpty)
          ? error.message!
          : 'Android device error (${error.code}).';
      return DeviceToolResult.error(code, message, requestId: requestId);
    }
    if (error is MissingPluginException) {
      return DeviceToolResult.error(
        DeviceErrorCode.notSupported,
        error.message ?? 'Android device plugin is not available.',
        requestId: requestId,
      );
    }
    return DeviceToolResult.error(
      DeviceErrorCode.executionFailed,
      error.toString(),
      requestId: requestId,
    );
  }

  static int? _asInt(Object? raw) {
    if (raw is int) return raw;
    if (raw is num) return raw.toInt();
    return null;
  }

  static double? _asDouble(Object? raw) {
    if (raw is double) return raw;
    if (raw is num) return raw.toDouble();
    return null;
  }
}
