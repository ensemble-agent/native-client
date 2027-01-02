import 'dart:async';
import 'dart:convert';
import 'dart:io';

import '../models/device_protocol.dart';
import '../services/device/android_device_executor.dart';
import '../services/device/android_device_host.dart';
import '../services/device/android_permission_flow.dart';
import '../services/device/approval_policy.dart';
import '../services/device/composite_executor.dart';
import '../services/device/desktop_gui_executor.dart';
import '../services/device/device_executor.dart';
import '../services/device/shell_fs_executor.dart';
import '../services/storage_service.dart';
import 'device_control_controller.dart';

const int kMaxToolOutputFrameBytes = 16 * 1024;
const Duration kDefaultOutputCoalesceInterval = Duration(milliseconds: 100);

class DeviceControlControllerImpl extends DeviceControlController {
  DeviceControlControllerImpl({
    required StorageService storage,
    required void Function(Map<String, dynamic> payload) sendWs,
    required bool Function() isWsConnected,
    required Uri Function() serverOriginProvider,
    required String? Function() sessionCookieProvider,
    String? Function(String conversationId)? conversationTitleProvider,
    DeviceExecutor? executor,
    ApprovalPolicy? policy,
    DevicePlatform? platformOverride,
    bool? supportedOverride,
    String? fallbackDeviceName,
    Duration? approvalTimeout,
    bool usePlatformApprovalTimeoutDefault = true,
    Duration outputCoalesceInterval = kDefaultOutputCoalesceInterval,
    AndroidDeviceHost? androidDeviceHost,
    AndroidPermissionFlow? androidPermissionFlow,
  })  : _storage = storage,
        _sendWs = sendWs,
        _isWsConnected = isWsConnected,
        _serverOriginProvider = serverOriginProvider,
        _sessionCookieProvider = sessionCookieProvider,
        _conversationTitleProvider = conversationTitleProvider,
        _policy = policy ?? ApprovalPolicy(),
        _platform = platformOverride ?? _detectPlatform(),
        _supported = supportedOverride ?? _detectSupported(),
        _fallbackDeviceName = _resolveFallbackName(fallbackDeviceName),
        _approvalTimeout = approvalTimeout ??
            (usePlatformApprovalTimeoutDefault &&
                    (platformOverride ?? _detectPlatform()) ==
                        DevicePlatform.android
                ? null
                : kDefaultApprovalTimeout),
        _outputCoalesceInterval = outputCoalesceInterval,
        _androidDeviceHost = androidDeviceHost ?? AndroidDeviceHost.instance,
        _androidPermissionFlow = androidPermissionFlow,
        _deviceId = storage.getDeviceId() ?? '',
        _settings = DeviceControlSettings.defaults(
          _resolveFallbackName(fallbackDeviceName),
        ) {
    _executor = executor ??
        CompositeExecutor([
          ShellFsExecutor(
            availableToolsProvider: _advertisedToolNames,
            shizukuStatusProvider: () => _shizukuStatus.toJson(),
            useShizukuProvider: () => _settings.useShizukuForShell,
            shizukuExec: ({
              required String requestId,
              required String command,
              String? cwd,
              Map<String, String>? env,
              int timeoutMs = 120000,
            }) =>
                _androidDeviceHost.shizukuExec(
              requestId: requestId,
              command: command,
              cwd: cwd,
              env: env,
              timeoutMs: timeoutMs,
            ),
            shizukuCancel: (requestId) => _androidDeviceHost.cancelTool(
              requestId: requestId,
              tool: 'shell_exec',
            ),
          ),
          DesktopGuiExecutor(),
          AndroidDeviceExecutor(),
        ]);
  }

  final StorageService _storage;
  final void Function(Map<String, dynamic> payload) _sendWs;
  final bool Function() _isWsConnected;
  final Uri Function() _serverOriginProvider;
  final String? Function() _sessionCookieProvider;
  final String? Function(String conversationId)? _conversationTitleProvider;
  final ApprovalPolicy _policy;
  final DevicePlatform _platform;
  final bool _supported;
  final String _fallbackDeviceName;
  final Duration? _approvalTimeout;
  final Duration _outputCoalesceInterval;
  final AndroidDeviceHost _androidDeviceHost;
  final AndroidPermissionFlow? _androidPermissionFlow;
  late final DeviceExecutor _executor;

  bool _disposed = false;
  int _attachEpoch = 0;
  final Map<String, int> _conversationAttachEpochs = <String, int>{};
  Future<void>? _refreshInFlight;
  _AttachPermissionRun? _activePermissionRun;
  String? _userId;
  String _deviceId;
  DeviceControlSettings _settings;
  bool _registered = false;
  String? _registrationError;
  final Set<String> _attachedConversationIds = <String>{};
  DeviceActivityEntry? _currentActivity;
  List<DeviceActivityEntry> _activityLog = <DeviceActivityEntry>[];
  List<PendingDeviceApproval> _pendingApprovals = <PendingDeviceApproval>[];
  Map<DeviceCapability, CapabilityStatus> _capabilityStatus =
      <DeviceCapability, CapabilityStatus>{};
  ShizukuStatus _shizukuStatus = const ShizukuStatus();

  final Map<String, _ActiveToolExecution> _activeCalls =
      <String, _ActiveToolExecution>{};
  final Map<String, Completer<ApprovalDecision?>> _pendingApprovalCompleters =
      <String, Completer<ApprovalDecision?>>{};
  final Map<String, Timer> _pendingApprovalTimers = <String, Timer>{};

  static DevicePlatform _detectPlatform() {
    if (Platform.isAndroid) return DevicePlatform.android;
    if (Platform.isWindows) return DevicePlatform.windows;
    if (Platform.isMacOS) return DevicePlatform.macos;
    return DevicePlatform.linux;
  }

  static bool _detectSupported() {
    return Platform.isLinux ||
        Platform.isWindows ||
        Platform.isMacOS ||
        Platform.isAndroid;
  }

  static String _resolveFallbackName(String? provided) {
    if (provided != null && provided.trim().isNotEmpty) return provided.trim();
    try {
      final host = Platform.localHostname.trim();
      if (host.isNotEmpty) return host;
    } catch (_) {}
    return 'Device';
  }

  @override
  bool get supported => _supported;

  @override
  DevicePlatform get platform => _platform;

  @override
  String get deviceId => _deviceId;

  @override
  DeviceControlSettings get settings => _settings;

  @override
  bool get registered => _registered;

  @override
  String? get registrationError => _registrationError;

  @override
  Set<String> get attachedConversationIds =>
      Set<String>.unmodifiable(_attachedConversationIds);

  @override
  bool isAttached(String conversationId) =>
      _attachedConversationIds.contains(conversationId);

  @override
  DeviceActivityEntry? get currentActivity => _currentActivity;

  @override
  List<DeviceActivityEntry> get activityLog =>
      List<DeviceActivityEntry>.unmodifiable(_activityLog);

  @override
  List<PendingDeviceApproval> get pendingApprovals =>
      List<PendingDeviceApproval>.unmodifiable(_pendingApprovals);

  @override
  Map<DeviceCapability, CapabilityStatus> get capabilityStatus =>
      Map<DeviceCapability, CapabilityStatus>.unmodifiable(_capabilityStatus);

  @override
  ShizukuStatus get shizukuStatus => _shizukuStatus;

  @override
  Future<void> requestShizukuPermission() async {
    if (_disposed) return;
    await _androidDeviceHost.requestShizukuPermission();
    if (_disposed) return;
    await refreshCapabilities();
  }

  @override
  Future<void> openShizukuApp() async {
    if (_disposed) return;
    await _androidDeviceHost.openShizukuApp();
  }

  String? get effectiveWorkingDirectory {
    final configured = _settings.workingDirectory?.trim();
    if (configured != null && configured.isNotEmpty) return configured;
    return null;
  }

  void _safeNotifyListeners() {
    if (!_disposed) {
      notifyListeners();
    }
  }

  Future<void> ensureInitialized() async {
    if (_disposed) return;
    if (_deviceId.isEmpty) {
      final id = await _storage.getOrCreateDeviceId();
      if (_disposed) return;
      _deviceId = id;
    }
    if (_capabilityStatus.isEmpty) {
      await _refreshCapabilitiesInternal();
    }
  }

  Future<void> setUser(String userId) async {
    if (_disposed) return;
    if (_userId != null && _userId != userId) {
      await _stopAllInternal(sendDetach: true);
      if (_disposed) return;
      _policy.clearAllGrants();
    }

    _userId = userId;
    final deviceId = await _storage.getOrCreateDeviceId();
    if (_disposed) return;
    _deviceId = deviceId;
    _settings = _storage.getDeviceControlSettings(
      userId,
      fallbackDeviceName: _fallbackDeviceName,
    );
    _activityLog = _storage
        .getDeviceActivityLog(userId)
        .take(StorageService.maxDeviceActivityEntries)
        .toList();
    await _refreshCapabilitiesInternal();

    if (_disposed) return;
    if (_settings.enabled && _supported && _isWsConnected()) {
      _sendRegister();
    }
    _safeNotifyListeners();
  }

  Future<void> onSignedOut() async {
    if (_disposed) return;
    _attachEpoch++;
    _cancelActiveAndroidPermissionFlow();
    await _stopAllInternal(sendDetach: true);
    if (_disposed) return;
    if (_registered && _isWsConnected() && _deviceId.isNotEmpty) {
      _sendWs(DeviceMessages.unregister(deviceId: _deviceId));
    }
    _registered = false;
    _registrationError = null;
    _userId = null;
    _settings = DeviceControlSettings.defaults(_fallbackDeviceName);
    _activityLog = <DeviceActivityEntry>[];
    _safeNotifyListeners();
  }

  Future<void> onWsConnected(bool isReconnect) async {
    if (_disposed) return;
    await ensureInitialized();
    if (_disposed) return;

    _registered = false;
    _registrationError = null;
    if (_settings.enabled && _supported && _isWsConnected() && _deviceId.isNotEmpty) {
      _sendRegister();
      for (final convId in _attachedConversationIds) {
        _sendWs(
          DeviceMessages.attach(deviceId: _deviceId, conversationId: convId),
        );
      }
    }
    _safeNotifyListeners();
  }

  void onWsDisconnected() {
    if (_disposed) return;
    _registered = false;
    // Server rejects all pending calls on socket close with device_offline,
    // so cancel local execution/prompts while keeping attachedConversationIds
    // for automatic re-attach upon reconnect.
    for (final active in _activeCalls.values.toList()) {
      active.token.cancel();
    }
    for (final id in _pendingApprovalCompleters.keys.toList()) {
      _completePendingApproval(id, null);
    }
    _safeNotifyListeners();
  }

  void handleWsMessage(Map<String, dynamic> msg) {
    if (_disposed) return;
    final type = msg['type']?.toString();
    switch (type) {
      case 'device_registered':
        final msgDeviceId = msg['deviceId']?.toString() ?? '';
        if (msgDeviceId.isNotEmpty && msgDeviceId != _deviceId) return;
        _registered = true;
        _registrationError = null;
        _safeNotifyListeners();
        return;

      case 'device_register_rejected':
        final msgDeviceId = msg['deviceId']?.toString() ?? '';
        if (msgDeviceId.isNotEmpty && msgDeviceId != _deviceId) return;
        _registered = false;
        _registrationError = msg['reason']?.toString() ?? 'rejected';
        _safeNotifyListeners();
        return;

      case 'device_state':
        if (_deviceId.isEmpty) return;
        final devices = msg['devices'];
        if (devices is List) {
          Map<String, dynamic>? mine;
          for (final entry in devices) {
            if (entry is Map && entry['deviceId']?.toString() == _deviceId) {
              mine = Map<String, dynamic>.from(entry);
              break;
            }
          }
          if (mine != null) {
            _registered = mine['online'] == true;
            if (_registered) {
              _registrationError = null;
            }
          } else {
            _registered = false;
          }
          _safeNotifyListeners();
        }
        return;

      case 'device_tool_call':
        final call = DeviceToolCall.fromJson(msg);
        if (call.requestId.isEmpty) return;
        if (call.deviceId.isNotEmpty && call.deviceId != _deviceId) return;
        unawaited(_handleToolCall(call));
        return;

      case 'device_tool_cancel':
        final requestId = msg['requestId']?.toString() ?? '';
        if (requestId.isEmpty) return;
        final active = _activeCalls[requestId];
        if (active != null) {
          active.token.cancel();
        }
        if (_pendingApprovalCompleters.containsKey(requestId)) {
          _completePendingApproval(requestId, null);
        }
        return;
    }
  }

  @override
  Future<void> updateSettings(DeviceControlSettings s) async {
    if (_disposed) return;
    final wasEnabled = _settings.enabled;
    _settings = s;
    if (!s.enabled) {
      _attachEpoch++;
      _cancelActiveAndroidPermissionFlow();
    }
    if (_userId != null) {
      await _storage.saveDeviceControlSettings(_userId!, s);
      if (_disposed) return;
    }
    await ensureInitialized();
    await _refreshCapabilitiesInternal();
    if (_disposed) return;

    if (!s.enabled) {
      await _stopAllInternal(sendDetach: true);
      if (_disposed) return;
      if ((wasEnabled || _registered) &&
          _isWsConnected() &&
          _deviceId.isNotEmpty) {
        _sendWs(DeviceMessages.unregister(deviceId: _deviceId));
      }
      _registered = false;
      _registrationError = null;
    } else if (_supported && _isWsConnected() && _deviceId.isNotEmpty) {
      _sendRegister();
    }
    _safeNotifyListeners();
  }

  @override
  Future<void> setAttached(String conversationId, bool attached) async {
    if (_disposed || conversationId.isEmpty) return;
    if (attached) {
      if (!_settings.enabled || !_supported) return;
      if (_attachedConversationIds.contains(conversationId)) return;
      final epoch = _attachEpoch;
      final convEpoch = (_conversationAttachEpochs[conversationId] ?? 0) + 1;
      _conversationAttachEpochs[conversationId] = convEpoch;
      await ensureInitialized();
      if (_disposed ||
          !_settings.enabled ||
          epoch != _attachEpoch ||
          _conversationAttachEpochs[conversationId] != convEpoch) {
        return;
      }

      final flow = _effectiveAndroidPermissionFlow();
      _AttachPermissionRun? permRun;
      if (flow != null) {
        permRun = await _ensureAndroidPermissionsBeforeAttach(
          flow,
          conversationId,
          epoch: epoch,
          convEpoch: convEpoch,
        );
        if (_disposed ||
            !_settings.enabled ||
            permRun == null ||
            permRun.result == null ||
            epoch != _attachEpoch ||
            _conversationAttachEpochs[conversationId] != convEpoch) {
          return;
        }
      }

      final added = _attachedConversationIds.add(conversationId);
      if (added && _isWsConnected() && _deviceId.isNotEmpty) {
        _sendWs(
          DeviceMessages.attach(
            deviceId: _deviceId,
            conversationId: conversationId,
          ),
        );
      }
      _safeNotifyListeners();

      final permResult = permRun?.result;
      if (added &&
          flow != null &&
          permRun != null &&
          permResult != null &&
          !permRun.summaryShown &&
          permResult.hasMissingPermissions &&
          !_disposed &&
          _settings.enabled &&
          epoch == _attachEpoch) {
        permRun.summaryShown = true;
        await flow.presentMissingSummary(permResult);
      }
    } else {
      _conversationAttachEpochs[conversationId] =
          (_conversationAttachEpochs[conversationId] ?? 0) + 1;
      final activeRun = _activePermissionRun;
      if (activeRun != null) {
        final matching = activeRun.waiters
            .where((w) => w.conversationId == conversationId)
            .toList();
        if (matching.isNotEmpty) {
          activeRun.waiters.removeWhere(
            (w) => w.conversationId == conversationId,
          );
          for (final w in matching) {
            w.cancel();
          }
          if (activeRun.waiters.isEmpty) {
            _cancelPermissionRun(activeRun);
          }
        }
      }
      final removed = _attachedConversationIds.remove(conversationId);
      _policy.clearConversationGrants(conversationId);
      for (final active in _activeCalls.values.toList()) {
        if (active.call.conversationId == conversationId) {
          active.token.cancel();
        }
      }
      for (final pending in _pendingApprovals.toList()) {
        if (pending.conversationId == conversationId) {
          _completePendingApproval(pending.id, null);
        }
      }
      if (removed && _isWsConnected() && _deviceId.isNotEmpty) {
        _sendWs(
          DeviceMessages.detach(
            deviceId: _deviceId,
            conversationId: conversationId,
          ),
        );
      }
      if (removed &&
          _attachedConversationIds.isEmpty &&
          _activePermissionRun == null) {
        unawaited(_androidDeviceHost.dismissPermissionDialog());
      }
      _safeNotifyListeners();
    }
  }

  @override
  void clearActivityLog() {
    if (_disposed) return;
    _activityLog = <DeviceActivityEntry>[];
    if (_userId != null) {
      unawaited(_storage.saveDeviceActivityLog(_userId!, _activityLog));
    }
    _safeNotifyListeners();
  }

  @override
  void resolveApproval(String id, ApprovalDecision decision) {
    if (_disposed) return;
    _completePendingApproval(id, decision);
  }

  @override
  Future<void> refreshCapabilities() async {
    if (_disposed) return;
    final previous = _refreshInFlight;
    if (previous != null) {
      await previous;
      if (_disposed) return;
    }
    final completer = Completer<void>();
    _refreshInFlight = completer.future;
    try {
      final prevGranted = _grantedCapabilitiesSignature();
      await _refreshCapabilitiesInternal();
      if (_disposed) return;
      final nextGranted = _grantedCapabilitiesSignature();
      if (prevGranted != nextGranted &&
          _settings.enabled &&
          _supported &&
          _isWsConnected() &&
          _deviceId.isNotEmpty) {
        _sendRegister();
      }
      _safeNotifyListeners();
    } finally {
      if (identical(_refreshInFlight, completer.future)) {
        _refreshInFlight = null;
      }
      completer.complete();
    }
  }

  AndroidPermissionFlow? _effectiveAndroidPermissionFlow() {
    if (_androidPermissionFlow != null) return _androidPermissionFlow;
    if (_platform != DevicePlatform.android || !_androidDeviceHost.isAndroid) {
      return null;
    }
    return AndroidPermissionFlow.fromPlatform(
      host: _androidDeviceHost,
      executor: _executor,
    );
  }

  void _cancelActiveAndroidPermissionFlow({bool dismissDialog = true}) {
    final run = _activePermissionRun;
    if (run != null) {
      _cancelPermissionRun(run, dismissDialog: dismissDialog);
    } else if (dismissDialog) {
      unawaited(_androidDeviceHost.dismissPermissionDialog());
    }
  }

  void _cancelPermissionRun(
    _AttachPermissionRun run, {
    bool dismissDialog = true,
  }) {
    final wasCancelled = run.cancelled;
    run.cancelled = true;
    if (identical(_activePermissionRun, run)) {
      _activePermissionRun = null;
    }
    for (final waiter in run.waiters) {
      waiter.cancel();
    }
    run.waiters.clear();
    run.future?.catchError((_) {});
    if (!wasCancelled && dismissDialog) {
      unawaited(_androidDeviceHost.dismissPermissionDialog());
    }
  }

  Future<_AttachPermissionRun?> _ensureAndroidPermissionsBeforeAttach(
    AndroidPermissionFlow flow,
    String conversationId, {
    required int epoch,
    required int convEpoch,
  }) async {
    final existing = _activePermissionRun;
    final isNew =
        existing == null || existing.cancelled || existing.epoch != epoch;
    final run = isNew ? _AttachPermissionRun(epoch: epoch) : existing;
    if (isNew) {
      _activePermissionRun = run;
    }

    final waiter = _AttachWaiter(conversationId, convEpoch);
    run.waiters.add(waiter);
    run.future ??= _runAndroidPermissionFlow(flow, run);

    await Future.any<void>(<Future<void>>[
      run.future!,
      waiter.cancelCompleter.future,
    ]);

    run.waiters.remove(waiter);
    if (_disposed ||
        !_settings.enabled ||
        run.cancelled ||
        waiter.cancelCompleter.isCompleted ||
        epoch != _attachEpoch ||
        _conversationAttachEpochs[conversationId] != convEpoch ||
        run.result == null) {
      return null;
    }
    return run;
  }

  Future<void> _runAndroidPermissionFlow(
    AndroidPermissionFlow flow,
    _AttachPermissionRun run,
  ) async {
    try {
      final result = await flow.run(
        _settings,
        showSummary: false,
        shouldContinue: () =>
            !_disposed &&
            _settings.enabled &&
            !run.cancelled &&
            run.hasActiveWaiters &&
            run.epoch == _attachEpoch,
      );
      if (_disposed ||
          !_settings.enabled ||
          run.cancelled ||
          !run.hasActiveWaiters ||
          run.epoch != _attachEpoch) {
        return;
      }
      run.result = result;

      final pendingRefresh = _refreshInFlight;
      if (pendingRefresh != null) {
        await pendingRefresh;
        if (_disposed ||
            !_settings.enabled ||
            run.cancelled ||
            !run.hasActiveWaiters ||
            run.epoch != _attachEpoch) {
          return;
        }
        // refreshCapabilities() already refreshed _capabilityStatus and sent
        // device_register if capabilities changed; avoid overwriting fresher state.
        if (!_registered &&
            _supported &&
            _isWsConnected() &&
            _deviceId.isNotEmpty) {
          _sendRegister();
        }
        return;
      }

      final preAssignSig = _grantedCapabilitiesSignature();
      _capabilityStatus = Map<DeviceCapability, CapabilityStatus>.from(
        result.capabilityStatus,
      );
      final nextGranted = _grantedCapabilitiesSignature();
      if ((preAssignSig != nextGranted || !_registered) &&
          _supported &&
          _isWsConnected() &&
          _deviceId.isNotEmpty) {
        _sendRegister();
      }
      _safeNotifyListeners();
    } finally {
      if (identical(_activePermissionRun, run)) {
        _activePermissionRun = null;
      }
    }
  }

  @override
  Future<void> requestCapability(DeviceCapability c) async {
    if (_disposed) return;
    await _executor.requestCapability(c);
    if (_disposed) return;
    await refreshCapabilities();
  }

  @override
  Future<void> stopAll() async {
    if (_disposed) return;
    _attachEpoch++;
    _cancelActiveAndroidPermissionFlow();
    await _stopAllInternal(sendDetach: true);
    if (_disposed) return;
    _safeNotifyListeners();
  }

  Future<void> _stopAllInternal({required bool sendDetach}) async {
    for (final active in _activeCalls.values.toList()) {
      active.token.cancel();
    }
    for (final id in _pendingApprovalCompleters.keys.toList()) {
      _completePendingApproval(id, null);
    }
    _policy.clearAllGrants();

    final attachedCopy = _attachedConversationIds.toList();
    _attachedConversationIds.clear();
    if (sendDetach && _isWsConnected() && _deviceId.isNotEmpty) {
      for (final convId in attachedCopy) {
        _sendWs(
          DeviceMessages.detach(deviceId: _deviceId, conversationId: convId),
        );
      }
    }
    _currentActivity = null;
  }

  Future<void> _refreshCapabilitiesInternal() async {
    final next = <DeviceCapability, CapabilityStatus>{};
    for (final cap in DeviceCapability.values) {
      if (_disposed) return;
      next[cap] = await _executor.capabilityStatus(cap);
    }
    if (_disposed) return;
    _capabilityStatus = next;
    if (_platform == DevicePlatform.android && _androidDeviceHost.isAndroid) {
      final shizuku = await _androidDeviceHost.shizukuStatus();
      if (_disposed) return;
      _shizukuStatus = shizuku;
    }
  }

  String _grantedCapabilitiesSignature() {
    return DeviceCapability.values
        .map((c) => '${c.wire}:${_capabilityStatus[c]?.state.name ?? "none"}')
        .join(',');
  }

  List<DeviceToolDescriptor> _advertisedToolDescriptors() {
    final supportedSet = _executor.supportedTools;
    final out = <DeviceToolDescriptor>[];
    for (final desc in kDeviceToolCatalogue.values) {
      if (!supportedSet.contains(desc.name)) continue;
      if (_settings.capabilityEnabled[desc.capability] != true) continue;
      if (_capabilityStatus[desc.capability]?.state !=
          CapabilityState.granted) {
        continue;
      }
      out.add(desc);
    }
    return out;
  }

  List<String> _advertisedToolNames() =>
      _advertisedToolDescriptors().map((d) => d.name).toList();

  void _sendRegister() {
    final caps = <DeviceCapability, bool>{
      for (final c in DeviceCapability.values)
        c: (_settings.capabilityEnabled[c] ?? false) &&
            (_capabilityStatus[c]?.state == CapabilityState.granted),
    };
    _sendWs(
      DeviceMessages.register(
        deviceId: _deviceId,
        name: _settings.deviceName,
        platform: _platform,
        capabilities: caps,
        tools: _advertisedToolDescriptors(),
        approvalMode: _settings.approvalMode,
      ),
    );
  }

  Future<void> _handleToolCall(DeviceToolCall call) async {
    await ensureInitialized();
    if (_disposed) return;

    final stopwatch = Stopwatch()..start();
    final descriptor = kDeviceToolCatalogue[call.tool];

    void sendResult(DeviceToolResult result) {
      if (_disposed) return;
      _sendWs(
        DeviceMessages.toolResult(requestId: call.requestId, result: result),
      );
    }

    if (!_settings.enabled) {
      final err = DeviceToolResult.error(
        DeviceErrorCode.capabilityDisabled,
        'Remote device control is disabled.',
      );
      _recordCompletedEntry(
        call,
        status: DeviceActivityStatus.denied,
        duration: stopwatch.elapsed,
        error: err.error?.message,
      );
      sendResult(err);
      return;
    }

    if (!_attachedConversationIds.contains(call.conversationId)) {
      final err = DeviceToolResult.error(
        DeviceErrorCode.deniedByUser,
        'Device is not attached to conversation ${call.conversationId}.',
      );
      _recordCompletedEntry(
        call,
        status: DeviceActivityStatus.denied,
        duration: stopwatch.elapsed,
        error: err.error?.message,
      );
      sendResult(err);
      return;
    }

    if (descriptor == null || !_executor.supportedTools.contains(call.tool)) {
      final err = DeviceToolResult.error(
        DeviceErrorCode.notSupported,
        '${call.tool} is not supported on this device.',
      );
      _recordCompletedEntry(
        call,
        status: DeviceActivityStatus.failed,
        duration: stopwatch.elapsed,
        error: err.error?.message,
      );
      sendResult(err);
      return;
    }

    if (_settings.capabilityEnabled[descriptor.capability] != true) {
      final err = DeviceToolResult.error(
        DeviceErrorCode.capabilityDisabled,
        'Capability "${descriptor.capability.wire}" is disabled.',
      );
      _recordCompletedEntry(
        call,
        status: DeviceActivityStatus.denied,
        duration: stopwatch.elapsed,
        error: err.error?.message,
      );
      sendResult(err);
      return;
    }

    final capState = _capabilityStatus[descriptor.capability]?.state ??
        CapabilityState.unsupported;
    if (capState != CapabilityState.granted) {
      final code = capState == CapabilityState.unsupported
          ? DeviceErrorCode.notSupported
          : DeviceErrorCode.capabilityDisabled;
      final err = DeviceToolResult.error(
        code,
        'Capability "${descriptor.capability.wire}" is ${capState.name}.',
      );
      _recordCompletedEntry(
        call,
        status: DeviceActivityStatus.failed,
        duration: stopwatch.elapsed,
        error: err.error?.message,
      );
      sendResult(err);
      return;
    }

    final active = _ActiveToolExecution(
      call: call,
      token: CancellationToken(),
      stopwatch: stopwatch,
    );
    _activeCalls[call.requestId] = active;

    final initialEntry = DeviceActivityEntry(
      id: call.requestId,
      conversationId: call.conversationId,
      tool: call.tool,
      summary: _summarizeCall(call),
      at: DateTime.now().toUtc(),
      status: DeviceActivityStatus.pending,
    );
    _upsertActivityEntry(initialEntry);
    _currentActivity = initialEntry;
    _safeNotifyListeners();

    final workDir = effectiveWorkingDirectory;
    final policyDecision = _policy.evaluate(
      call,
      _settings,
      effectiveWorkingDirectory: workDir,
    );

    if (policyDecision.kind == PolicyOutcomeKind.deny) {
      final err = DeviceToolResult.error(
        policyDecision.errorCode ?? DeviceErrorCode.deniedByUser,
        policyDecision.reason ?? 'Tool call denied by policy.',
      );
      _finishExecution(
        active,
        err,
        status: err.error?.code == DeviceErrorCode.capabilityDisabled
            ? DeviceActivityStatus.denied
            : DeviceActivityStatus.failed,
      );
      sendResult(err);
      return;
    }

    if (policyDecision.kind == PolicyOutcomeKind.needsApproval) {
      final approvalResult = await _awaitUserApproval(
        active,
        workDir: workDir,
      );
      if (_disposed) return;
      if (active.token.isCancelled) {
        final err = DeviceToolResult.error(
          DeviceErrorCode.cancelled,
          'Tool call cancelled while awaiting approval.',
        );
        _finishExecution(
          active,
          err,
          status: DeviceActivityStatus.cancelled,
        );
        sendResult(err);
        return;
      }
      if (approvalResult.timedOut) {
        final secs = _approvalTimeout?.inSeconds ?? 0;
        final err = DeviceToolResult.error(
          DeviceErrorCode.deniedByUser,
          secs > 0
              ? 'Approval timed out after ${secs}s.'
              : 'Approval timed out.',
        );
        _finishExecution(
          active,
          err,
          status: DeviceActivityStatus.denied,
        );
        sendResult(err);
        return;
      }
      final decision = approvalResult.decision;
      if (decision == null || decision == ApprovalDecision.deny) {
        final err = DeviceToolResult.error(
          DeviceErrorCode.deniedByUser,
          'Denied by user.',
        );
        _finishExecution(
          active,
          err,
          status: DeviceActivityStatus.denied,
        );
        sendResult(err);
        return;
      }
      if (decision == ApprovalDecision.allowForChat) {
        _policy.grantForConversation(
          call.conversationId,
          call.tool,
          policyDecision.firstCommandToken,
        );
      }
    }

    if (_disposed) return;
    if (active.token.isCancelled) {
      final err = DeviceToolResult.error(
        DeviceErrorCode.cancelled,
        'Tool call cancelled.',
      );
      _finishExecution(active, err, status: DeviceActivityStatus.cancelled);
      sendResult(err);
      return;
    }

    final runningEntry = initialEntry.copyWith(
      status: DeviceActivityStatus.running,
    );
    _upsertActivityEntry(runningEntry);
    _currentActivity = runningEntry;
    _safeNotifyListeners();

    final coalescer = _OutputCoalescer(
      interval: _outputCoalesceInterval,
      maxFrameBytes: kMaxToolOutputFrameBytes,
      onFrame: (stream, chunk) {
        if (_disposed) return;
        _sendWs(
          DeviceMessages.toolOutput(
            requestId: call.requestId,
            stream: stream,
            chunk: chunk,
          ),
        );
      },
    );

    final timeoutMs = call.timeoutMs > 0 ? call.timeoutMs : 120000;
    final timeoutTimer = Timer(Duration(milliseconds: timeoutMs), () {
      active.timedOut = true;
      active.token.cancel();
    });

    final ctx = ExecutionContext(
      onOutput: coalescer.add,
      cancel: active.token,
      workingDirectory: workDir,
      serverOrigin: _serverOriginProvider(),
      sessionCookie: _sessionCookieProvider(),
    );

    DeviceToolResult result;
    Timer? cancelGraceTimer;
    try {
      final execFuture = _executor.execute(call, ctx);
      final cancelGraceCompleter = Completer<DeviceToolResult?>();

      unawaited(
        active.token.whenCancelled.then((_) {
          if (cancelGraceCompleter.isCompleted || _disposed) return;
          cancelGraceTimer = Timer(const Duration(seconds: 2), () {
            if (!cancelGraceCompleter.isCompleted) {
              cancelGraceCompleter.complete(
                active.timedOut
                    ? DeviceToolResult.error(
                        DeviceErrorCode.timeout,
                        'Tool call timed out after ${timeoutMs}ms.',
                      )
                    : DeviceToolResult.error(
                        DeviceErrorCode.cancelled,
                        'Tool call cancelled.',
                      ),
              );
            }
          });
        }),
      );

      final raceResult = await Future.any<DeviceToolResult?>([
        execFuture,
        cancelGraceCompleter.future,
      ]);

      result = raceResult ??
          DeviceToolResult.error(
            DeviceErrorCode.executionFailed,
            'Execution produced no result.',
          );

      if (active.timedOut) {
        result = DeviceToolResult.error(
          DeviceErrorCode.timeout,
          'Tool call timed out after ${timeoutMs}ms.',
        );
      } else if (active.token.isCancelled && result.ok) {
        result = DeviceToolResult.error(
          DeviceErrorCode.cancelled,
          'Tool call cancelled.',
        );
      }
    } catch (e) {
      result = DeviceToolResult.error(
        DeviceErrorCode.executionFailed,
        'Tool execution failed: $e',
      );
    } finally {
      timeoutTimer.cancel();
      cancelGraceTimer?.cancel();
      coalescer.flush();
      coalescer.dispose();
    }

    if (_disposed) return;

    final DeviceActivityStatus finalStatus;
    if (result.ok) {
      finalStatus = DeviceActivityStatus.succeeded;
    } else if (result.error?.code == DeviceErrorCode.cancelled) {
      finalStatus = DeviceActivityStatus.cancelled;
    } else if (result.error?.code == DeviceErrorCode.deniedByUser) {
      finalStatus = DeviceActivityStatus.denied;
    } else {
      finalStatus = DeviceActivityStatus.failed;
    }

    _finishExecution(active, result, status: finalStatus);
    sendResult(result);
  }

  Future<({ApprovalDecision? decision, bool timedOut})> _awaitUserApproval(
    _ActiveToolExecution active, {
    required String? workDir,
  }) async {
    final call = active.call;
    final completer = Completer<ApprovalDecision?>();
    _pendingApprovalCompleters[call.requestId] = completer;

    final timeout = _approvalTimeout;
    final expiresAt =
        timeout != null && timeout > Duration.zero
            ? DateTime.now().toUtc().add(timeout)
            : null;
    final approval = PendingDeviceApproval(
      id: call.requestId,
      conversationId: call.conversationId,
      conversationTitle: _conversationTitleProvider?.call(call.conversationId),
      tool: call.tool,
      args: call.args,
      summary: _summarizeCall(call),
      cwd: call.tool == 'shell_exec'
          ? (call.args['cwd'] is String &&
                  (call.args['cwd'] as String).trim().isNotEmpty
              ? call.args['cwd'] as String
              : workDir)
          : workDir,
      expiresAt: expiresAt,
    );
    _pendingApprovals = [..._pendingApprovals, approval];

    final shouldPauseServer = timeout == null || timeout <= Duration.zero;
    if (shouldPauseServer && _isWsConnected()) {
      _sendWs(DeviceMessages.toolApprovalWait(requestId: call.requestId));
    }

    var didTimeout = false;
    if (!shouldPauseServer) {
      _pendingApprovalTimers[call.requestId] = Timer(timeout, () {
        if (_disposed) return;
        didTimeout = true;
        _completePendingApproval(call.requestId, null);
      });
    }

    unawaited(
      active.token.whenCancelled.then((_) {
        if (_disposed) return;
        _completePendingApproval(call.requestId, null);
      }),
    );

    _safeNotifyListeners();
    final decision = await completer.future;
    if (shouldPauseServer && !_disposed && _isWsConnected()) {
      _sendWs(DeviceMessages.toolApprovalResume(requestId: call.requestId));
    }
    return (decision: decision, timedOut: didTimeout && decision == null);
  }

  void _completePendingApproval(String id, ApprovalDecision? decision) {
    _pendingApprovalTimers.remove(id)?.cancel();
    if (!_disposed) {
      _pendingApprovals = _pendingApprovals.where((a) => a.id != id).toList();
    }
    final completer = _pendingApprovalCompleters.remove(id);
    if (completer != null && !completer.isCompleted) {
      completer.complete(decision);
    }
    _safeNotifyListeners();
  }

  void _finishExecution(
    _ActiveToolExecution active,
    DeviceToolResult result, {
    required DeviceActivityStatus status,
  }) {
    if (_disposed) return;
    active.stopwatch.stop();
    _activeCalls.remove(active.call.requestId);

    final existingIdx =
        _activityLog.indexWhere((e) => e.id == active.call.requestId);
    final base = existingIdx >= 0
        ? _activityLog[existingIdx]
        : DeviceActivityEntry(
            id: active.call.requestId,
            conversationId: active.call.conversationId,
            tool: active.call.tool,
            summary: _summarizeCall(active.call),
            at: DateTime.now().toUtc(),
            status: status,
          );

    final updated = base.copyWith(
      status: status,
      duration: active.stopwatch.elapsed,
      error: result.error?.message,
    );
    _upsertActivityEntry(updated);
    _recomputeCurrentActivity();
    if (_userId != null) {
      unawaited(_storage.saveDeviceActivityLog(_userId!, _activityLog));
    }
    _safeNotifyListeners();
  }

  void _recordCompletedEntry(
    DeviceToolCall call, {
    required DeviceActivityStatus status,
    required Duration duration,
    String? error,
  }) {
    if (_disposed) return;
    final entry = DeviceActivityEntry(
      id: call.requestId,
      conversationId: call.conversationId,
      tool: call.tool,
      summary: _summarizeCall(call),
      at: DateTime.now().toUtc(),
      status: status,
      duration: duration,
      error: error,
    );
    _upsertActivityEntry(entry);
    if (_userId != null) {
      unawaited(_storage.saveDeviceActivityLog(_userId!, _activityLog));
    }
    _safeNotifyListeners();
  }

  void _upsertActivityEntry(DeviceActivityEntry entry) {
    final idx = _activityLog.indexWhere((e) => e.id == entry.id);
    if (idx >= 0) {
      final next = List<DeviceActivityEntry>.of(_activityLog);
      next[idx] = entry;
      _activityLog = next;
    } else {
      _activityLog = [
        entry,
        ..._activityLog.take(StorageService.maxDeviceActivityEntries - 1),
      ];
    }
  }

  void _recomputeCurrentActivity() {
    for (final e in _activityLog) {
      if (e.status == DeviceActivityStatus.running ||
          e.status == DeviceActivityStatus.pending) {
        if (_activeCalls.containsKey(e.id)) {
          _currentActivity = e;
          return;
        }
      }
    }
    _currentActivity = null;
  }

  static String _summarizeCall(DeviceToolCall call) {
    String raw;
    switch (call.tool) {
      case 'shell_exec':
        raw = call.args['command']?.toString() ?? 'shell_exec';
      case 'fs_list':
      case 'fs_read':
      case 'fs_write':
      case 'fs_delete':
        raw = '${call.tool} ${call.args['path'] ?? ''}'.trim();
      case 'fs_download':
        raw = '${call.args['url'] ?? ''} -> ${call.args['path'] ?? ''}'.trim();
      case 'app_launch':
        raw = 'app_launch ${call.args['target'] ?? ''}'.trim();
      case 'app_install':
        raw = 'app_install ${call.args['path'] ?? ''}'.trim();
      default:
        raw = call.tool;
    }
    if (raw.length > 140) {
      return '${raw.substring(0, 137)}...';
    }
    return raw;
  }

  @override
  void dispose() {
    if (_disposed) return;
    _disposed = true;
    _cancelActiveAndroidPermissionFlow(dismissDialog: false);
    for (final timer in _pendingApprovalTimers.values) {
      timer.cancel();
    }
    _pendingApprovalTimers.clear();
    _pendingApprovals = const <PendingDeviceApproval>[];
    for (final completer in _pendingApprovalCompleters.values) {
      if (!completer.isCompleted) {
        completer.complete(ApprovalDecision.deny);
      }
    }
    _pendingApprovalCompleters.clear();
    for (final active in _activeCalls.values.toList()) {
      active.token.cancel();
    }
    _activeCalls.clear();
    _currentActivity = null;
    super.dispose();
  }
}

class _AttachWaiter {
  _AttachWaiter(this.conversationId, this.convEpoch);

  final String conversationId;
  final int convEpoch;
  final Completer<void> cancelCompleter = Completer<void>();

  void cancel() {
    if (!cancelCompleter.isCompleted) {
      cancelCompleter.complete();
    }
  }
}

class _AttachPermissionRun {
  _AttachPermissionRun({required this.epoch});

  final int epoch;
  final List<_AttachWaiter> waiters = <_AttachWaiter>[];
  bool cancelled = false;
  bool summaryShown = false;
  Future<void>? future;
  AndroidPermissionFlowResult? result;

  bool get hasActiveWaiters => !cancelled && waiters.isNotEmpty;
}

class _ActiveToolExecution {
  _ActiveToolExecution({
    required this.call,
    required this.token,
    required this.stopwatch,
  });

  final DeviceToolCall call;
  final CancellationToken token;
  final Stopwatch stopwatch;
  bool timedOut = false;
}

class _OutputCoalescer {
  _OutputCoalescer({
    required this.interval,
    required this.maxFrameBytes,
    required this.onFrame,
  });

  final Duration interval;
  final int maxFrameBytes;
  final void Function(String stream, String chunk) onFrame;

  String? _currentStream;
  final StringBuffer _buffer = StringBuffer();
  int _bufferedBytes = 0;
  Timer? _timer;
  bool _disposed = false;

  void add(String stream, String chunk) {
    if (_disposed || chunk.isEmpty) return;

    if (_currentStream != null && _currentStream != stream) {
      flush();
    }
    _currentStream = stream;

    final chunkBytes = utf8.encode(chunk).length;
    if (_bufferedBytes + chunkBytes > maxFrameBytes) {
      flush();
      if (chunkBytes > maxFrameBytes) {
        _emitSplit(stream, chunk);
        return;
      }
    }

    _buffer.write(chunk);
    _bufferedBytes += chunkBytes;

    if (_bufferedBytes >= maxFrameBytes) {
      flush();
    } else {
      _timer ??= Timer(interval, flush);
    }
  }

  void flush() {
    _timer?.cancel();
    _timer = null;
    if (_buffer.isEmpty || _currentStream == null) {
      _bufferedBytes = 0;
      return;
    }
    final stream = _currentStream!;
    final text = _buffer.toString();
    _buffer.clear();
    _bufferedBytes = 0;
    _emitSplit(stream, text);
  }

  void _emitSplit(String stream, String text) {
    final encoded = utf8.encode(text);
    if (encoded.length <= maxFrameBytes) {
      onFrame(stream, text);
      return;
    }

    var start = 0;
    while (start < encoded.length) {
      var end = start + maxFrameBytes;
      if (end >= encoded.length) {
        onFrame(stream, utf8.decode(encoded.sublist(start), allowMalformed: true));
        break;
      }
      // Back up to avoid splitting inside a multi-byte UTF-8 sequence.
      while (end > start && (encoded[end] & 0xC0) == 0x80) {
        end--;
      }
      if (end == start) {
        end = start + maxFrameBytes;
      }
      onFrame(stream, utf8.decode(encoded.sublist(start, end), allowMalformed: true));
      start = end;
    }
  }

  void dispose() {
    _disposed = true;
    _timer?.cancel();
    _timer = null;
    _buffer.clear();
    _bufferedBytes = 0;
  }
}
