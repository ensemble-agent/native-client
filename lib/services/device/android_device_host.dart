import 'dart:async';
import 'dart:io' show Platform;

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

import '../../state/device_control_controller.dart';
import 'device_executor.dart';

const String kAndroidDeviceChannelName = 'dev.ensemble.ensemble_client/device';

/// An approval resolution emitted by an Android notification action or timeout.
class AndroidApprovalAction {
  const AndroidApprovalAction({
    this.approvalId,
    required this.decision,
    this.timedOut = false,
  });

  final String? approvalId;
  final ApprovalDecision decision;
  final bool timedOut;
}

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
  final StreamController<AndroidApprovalAction> _approvalActionsController =
      StreamController<AndroidApprovalAction>.broadcast();
  final StreamController<void> _appResumedController =
      StreamController<void>.broadcast();
  final StreamController<void> _capabilitiesChangedController =
      StreamController<void>.broadcast();
  bool _handlerBound = false;

  DeviceControlController? _boundController;
  StreamSubscription<String>? _notifSub;
  StreamSubscription<AndroidApprovalAction>? _approvalSub;
  StreamSubscription<void>? _resumeSub;
  StreamSubscription<void>? _capsChangedSub;
  _AndroidLifecycleObserver? _lifecycleObserver;
  String? _lastSyncedApprovalKey;

  /// Whether this host targets Android (or is overridden for testing).
  bool get isAndroid => _isAndroid;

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
    } else if (call.method == 'onApprovalAction') {
      final args = call.arguments;
      if (args is Map) {
        final rawId = args['approvalId']?.toString().trim();
        final approvalId =
            (rawId != null && rawId.isNotEmpty) ? rawId : null;
        final rawDecision = args['decision']?.toString().trim().toLowerCase();
        final decision = rawDecision == 'allow'
            ? ApprovalDecision.allowOnce
            : ApprovalDecision.deny;
        final timedOut = args['timedOut'] == true;
        if (!_approvalActionsController.isClosed) {
          _approvalActionsController.add(
            AndroidApprovalAction(
              approvalId: approvalId,
              decision: decision,
              timedOut: timedOut,
            ),
          );
        }
      }
    } else if (call.method == 'onAppResumed') {
      if (!_appResumedController.isClosed) {
        _appResumedController.add(null);
      }
    } else if (call.method == 'onCapabilitiesChanged') {
      if (!_capabilitiesChangedController.isClosed) {
        _capabilitiesChangedController.add(null);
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
    String? approvalId,
    String? approvalTitle,
    String? approvalSummary,
    int? approvalTimeoutMs,
  }) async {
    if (!_isAndroid) return;
    _ensureHandlerBound();
    try {
      await _channel.invokeMethod<dynamic>(
        'updateForeground',
        <String, dynamic>{
          'status': status,
          'pendingApprovals': pendingApprovals,
          'approvalId': ?approvalId,
          'approvalTitle': ?approvalTitle,
          'approvalSummary': ?approvalSummary,
          'approvalTimeoutMs': ?approvalTimeoutMs,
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

  /// Queries Shizuku installation, binder liveness, permission, and UID status.
  Future<ShizukuStatus> shizukuStatus() async {
    if (!_isAndroid) return const ShizukuStatus();
    _ensureHandlerBound();
    try {
      final raw = await _channel.invokeMethod<dynamic>('shizukuStatus');
      if (raw is! Map) return const ShizukuStatus();
      final map = Map<String, dynamic>.from(raw);
      return ShizukuStatus(
        installed: map['installed'] == true,
        running: map['running'] == true,
        granted: map['granted'] == true,
        uid: (map['uid'] as num?)?.toInt(),
        hint: map['hint']?.toString(),
      );
    } on MissingPluginException {
      return const ShizukuStatus();
    } on PlatformException catch (e) {
      return ShizukuStatus(hint: e.message);
    }
  }

  /// Requests Shizuku permission (or opens Shizuku app if not running).
  Future<bool> requestShizukuPermission() async {
    if (!_isAndroid) return false;
    _ensureHandlerBound();
    try {
      final granted = await _channel.invokeMethod<bool>('shizukuRequestPermission');
      return granted ?? false;
    } on MissingPluginException {
      return false;
    } on PlatformException {
      return false;
    }
  }

  /// Opens the Shizuku app if installed.
  Future<bool> openShizukuApp() async {
    if (!_isAndroid) return false;
    _ensureHandlerBound();
    try {
      final opened = await _channel.invokeMethod<bool>('shizukuOpenApp');
      return opened ?? false;
    } on MissingPluginException {
      return false;
    } on PlatformException {
      return false;
    }
  }

  /// Executes a shell command via Shizuku's privileged ADB shell UserService.
  Future<Map<String, dynamic>> shizukuExec({
    required String requestId,
    required String command,
    String? cwd,
    Map<String, String>? env,
    int timeoutMs = 120000,
  }) async {
    if (!_isAndroid) {
      throw PlatformException(
        code: 'not_supported',
        message: 'Shizuku is only supported on Android.',
      );
    }
    _ensureHandlerBound();
    final raw = await _channel.invokeMethod<dynamic>(
      'shizukuExec',
      <String, dynamic>{
        'requestId': requestId,
        'command': command,
        if (cwd != null && cwd.isNotEmpty) 'cwd': cwd,
        if (env != null && env.isNotEmpty) 'env': env,
        'timeoutMs': timeoutMs,
      },
    );
    if (raw is! Map) return const <String, dynamic>{};
    return Map<String, dynamic>.from(raw);
  }

  /// Cancels an in-flight native tool (e.g. Shizuku shell command).
  Future<void> cancelTool({
    required String requestId,
    required String tool,
  }) async {
    if (!_isAndroid) return;
    _ensureHandlerBound();
    try {
      await _channel.invokeMethod<dynamic>(
        'cancelTool',
        <String, dynamic>{'requestId': requestId, 'tool': tool},
      );
    } on MissingPluginException {
      // Ignore if native plugin is unavailable.
    } on PlatformException {
      // Best-effort cancellation.
    }
  }

  /// Updates the Accessibility overlay cursor & breathing border state.
  Future<void> setVisualOverlayState({
    bool? showCursor,
    bool? showBorder,
    bool? working,
  }) async {
    if (!_isAndroid) return;
    _ensureHandlerBound();
    try {
      await _channel.invokeMethod<dynamic>(
        'setVisualOverlayState',
        <String, dynamic>{
          if (showCursor != null) 'showCursor': showCursor,
          if (showBorder != null) 'showBorder': showBorder,
          if (working != null) 'working': working,
        },
      );
    } on MissingPluginException {
      // Ignore if native plugin is unavailable.
    } on PlatformException {
      // Best-effort overlay update.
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

  /// Displays a brief Android rationale dialog before requesting a permission.
  Future<bool> showPermissionPrompt({
    required String capability,
    required String title,
    required String message,
    String positiveLabel = 'Continue',
    String negativeLabel = 'Skip',
  }) async {
    if (!_isAndroid) return false;
    _ensureHandlerBound();
    try {
      final accepted = await _channel.invokeMethod<bool>(
        'showPermissionPrompt',
        <String, dynamic>{
          'capability': capability,
          'title': title,
          'message': message,
          'positiveLabel': positiveLabel,
          'negativeLabel': negativeLabel,
        },
      );
      return accepted ?? false;
    } on MissingPluginException {
      return false;
    } on PlatformException {
      return false;
    }
  }

  /// Displays a brief summary notice when Remote Control attaches with some
  /// requested permissions still missing.
  Future<void> showPermissionSummary({
    required String title,
    required String message,
    String buttonLabel = 'OK',
  }) async {
    if (!_isAndroid) return;
    _ensureHandlerBound();
    try {
      await _channel.invokeMethod<dynamic>(
        'showPermissionSummary',
        <String, dynamic>{
          'title': title,
          'message': message,
          'buttonLabel': buttonLabel,
        },
      );
    } on MissingPluginException {
      // Ignore if called before native plugin binding is ready.
    } on PlatformException {
      // Best-effort summary dialog.
    }
  }

  /// Dismisses any active Android permission rationale or summary dialog.
  Future<void> dismissPermissionDialog() async {
    if (!_isAndroid) return;
    _ensureHandlerBound();
    try {
      await _channel.invokeMethod<dynamic>('dismissPermissionDialog');
    } on MissingPluginException {
      // Ignore if called before native plugin binding is ready.
    } on PlatformException {
      // Best-effort dialog dismissal.
    }
  }

  /// Stream emitted whenever Android MainActivity resumes.
  Stream<void> get appResumed {
    if (!_isAndroid) return const Stream.empty();
    _ensureHandlerBound();
    return _appResumedController.stream;
  }

  /// Stream emitted when native services (Accessibility/MediaProjection) change state.
  Stream<void> get capabilitiesChanged {
    if (!_isAndroid) return const Stream.empty();
    _ensureHandlerBound();
    return _capabilitiesChangedController.stream;
  }

  /// Stream of foreground notification actions (`'stop'` or `'open'`).
  Stream<String> get notificationActions {
    if (!_isAndroid) return const Stream.empty();
    _ensureHandlerBound();
    return _actionsController.stream;
  }

  /// Stream of approval notification actions (`Allow` / `Deny` / timeout `Deny`).
  Stream<AndroidApprovalAction> get approvalActions {
    if (!_isAndroid) return const Stream.empty();
    _ensureHandlerBound();
    return _approvalActionsController.stream;
  }

  /// Binds a [DeviceControlController] so notification Stop and Allow/Deny
  /// actions resolve through the exact same controller paths as the in-app UI,
  /// and pending approval details stay synced with the Android heads-up alert.
  void bindController(DeviceControlController controller) {
    if (identical(_boundController, controller)) return;
    unbindController();
    _boundController = controller;
    if (!_isAndroid) return;
    _ensureHandlerBound();

    _notifSub = notificationActions.listen((action) {
      if (action == 'stop') {
        unawaited(controller.stopAll());
      }
    });
    _approvalSub = approvalActions.listen((action) {
      final pending = controller.pendingApprovals;
      final targetId = action.approvalId ??
          (pending.isNotEmpty ? pending.first.id : null);
      if (targetId != null && targetId.isNotEmpty) {
        controller.resolveApproval(targetId, action.decision);
      }
    });
    _resumeSub = appResumed.listen((_) {
      unawaited(controller.refreshCapabilities());
    });
    _capsChangedSub = capabilitiesChanged.listen((_) {
      unawaited(controller.refreshCapabilities());
    });
    final observer = _AndroidLifecycleObserver(() {
      unawaited(controller.refreshCapabilities());
    });
    _lifecycleObserver = observer;
    WidgetsBinding.instance.addObserver(observer);
    controller.addListener(_onControllerChanged);
    _onControllerChanged();
  }

  void unbindController() {
    _boundController?.removeListener(_onControllerChanged);
    _boundController = null;
    _lastSyncedApprovalKey = null;
    if (_lifecycleObserver != null) {
      WidgetsBinding.instance.removeObserver(_lifecycleObserver!);
      _lifecycleObserver = null;
    }
    unawaited(_notifSub?.cancel());
    _notifSub = null;
    unawaited(_approvalSub?.cancel());
    _approvalSub = null;
    unawaited(_resumeSub?.cancel());
    _resumeSub = null;
    unawaited(_capsChangedSub?.cancel());
    _capsChangedSub = null;
  }

  void _onControllerChanged() {
    final controller = _boundController;
    if (controller == null || !_isAndroid) return;
    if (controller.attachedConversationIds.isEmpty) {
      _lastSyncedApprovalKey = null;
      return;
    }

    final pending = controller.pendingApprovals;
    final top = pending.isNotEmpty ? pending.first : null;
    final key = top == null ? '0' : '${pending.length}:${top.id}';
    if (key == _lastSyncedApprovalKey) return;
    _lastSyncedApprovalKey = key;

    final activity = controller.currentActivity;
    final status = activity != null
        ? '${activity.tool}: ${activity.summary}'
        : 'Remote control active';
    final remainingMs = top?.expiresAt == null
        ? 0
        : top!.expiresAt!
            .difference(DateTime.now().toUtc())
            .inMilliseconds
            .clamp(1000, 900000);

    unawaited(
      updateForeground(
        status: status,
        pendingApprovals: pending.length,
        approvalId: top?.id,
        approvalTitle: top?.tool,
        approvalSummary: top?.summary,
        approvalTimeoutMs: remainingMs,
      ),
    );
  }

  @visibleForTesting
  Future<void> dispose() async {
    unbindController();
    if (_handlerBound) {
      _channel.setMethodCallHandler(null);
      _handlerBound = false;
    }
    if (!_actionsController.isClosed) {
      await _actionsController.close();
    }
    if (!_approvalActionsController.isClosed) {
      await _approvalActionsController.close();
    }
    if (!_appResumedController.isClosed) {
      await _appResumedController.close();
    }
    if (!_capabilitiesChangedController.isClosed) {
      await _capabilitiesChangedController.close();
    }
  }
}

class _AndroidLifecycleObserver with WidgetsBindingObserver {
  _AndroidLifecycleObserver(this.onResume);

  final VoidCallback onResume;

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      onResume();
    }
  }
}
