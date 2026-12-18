import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:ensemble_client/models/device_protocol.dart';
import 'package:ensemble_client/services/device/android_device_host.dart';
import 'package:ensemble_client/services/device/device_executor.dart';
import 'package:ensemble_client/services/device/shell_fs_executor.dart';
import 'package:ensemble_client/services/storage_service.dart';
import 'package:ensemble_client/state/app_controller.dart';
import 'package:ensemble_client/state/device_control_controller.dart';
import 'package:ensemble_client/state/device_control_controller_impl.dart';
import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _FakeExecutor implements DeviceExecutor {
  _FakeExecutor({
    Set<String>? supportedTools,
    Map<DeviceCapability, CapabilityStatus>? capabilityStatuses,
    Future<DeviceToolResult> Function(DeviceToolCall call, ExecutionContext ctx)?
        onExecute,
  })  : _supportedTools = supportedTools ??
            const {'device_info', 'shell_exec', 'fs_read', 'fs_delete', 'screen_capture'},
        _capabilityStatuses = capabilityStatuses ??
            {
              DeviceCapability.info: const CapabilityStatus(CapabilityState.granted),
              DeviceCapability.shell: const CapabilityStatus(CapabilityState.granted),
              DeviceCapability.files: const CapabilityStatus(CapabilityState.granted),
              DeviceCapability.screen: const CapabilityStatus(CapabilityState.missing, 'Grant screen'),
              DeviceCapability.input: const CapabilityStatus(CapabilityState.unsupported),
              DeviceCapability.uiTree: const CapabilityStatus(CapabilityState.unsupported),
              DeviceCapability.apps: const CapabilityStatus(CapabilityState.unsupported),
            },
        _onExecute = onExecute;

  final Set<String> _supportedTools;
  final Map<DeviceCapability, CapabilityStatus> _capabilityStatuses;
  final Future<DeviceToolResult> Function(DeviceToolCall call, ExecutionContext ctx)?
      _onExecute;

  @override
  Set<String> get supportedTools => _supportedTools;

  @override
  Future<CapabilityStatus> capabilityStatus(DeviceCapability c) async =>
      _capabilityStatuses[c] ?? const CapabilityStatus(CapabilityState.unsupported);

  @override
  Future<void> requestCapability(DeviceCapability c) async {
    _capabilityStatuses[c] = const CapabilityStatus(CapabilityState.granted);
  }

  @override
  Future<DeviceToolResult> execute(
    DeviceToolCall call,
    ExecutionContext ctx,
  ) async {
    if (_onExecute != null) {
      return _onExecute(call, ctx);
    }
    ctx.onOutput('stdout', 'ran:${call.tool}');
    return DeviceToolResult.text('ok:${call.tool}');
  }
}

class _FakeAndroidDeviceHost extends AndroidDeviceHost {
  _FakeAndroidDeviceHost() : super(isAndroid: true);

  final List<String> events = [];
  final StreamController<String> actionsController =
      StreamController<String>.broadcast();
  final StreamController<AndroidApprovalAction> approvalActionsController =
      StreamController<AndroidApprovalAction>.broadcast();

  @override
  Future<void> startForeground({required String status}) async {
    events.add('start:$status');
  }

  @override
  Future<void> updateForeground({
    required String status,
    int pendingApprovals = 0,
    String? approvalId,
    String? approvalTitle,
    String? approvalSummary,
    int? approvalTimeoutMs,
  }) async {
    events.add('update:$status:$pendingApprovals:${approvalId ?? ''}');
  }

  @override
  Future<void> stopForeground() async {
    events.add('stop');
  }

  @override
  Stream<String> get notificationActions => actionsController.stream;

  @override
  Stream<AndroidApprovalAction> get approvalActions =>
      approvalActionsController.stream;
}

Future<void> _pumpUntil(
  bool Function() predicate, {
  Duration timeout = const Duration(seconds: 3),
}) async {
  final deadline = DateTime.now().add(timeout);
  while (!predicate()) {
    if (DateTime.now().isAfter(deadline)) {
      throw TimeoutException('Condition not met within $timeout');
    }
    await Future<void>.delayed(const Duration(milliseconds: 10));
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    FlutterSecureStorage.setMockInitialValues({});
  });

  group('StorageService device persistence', () {
    test('generates stable deviceId once and persists per-user settings and capped activity log', () async {
      final s1 = await StorageService.create();
      final id1 = await s1.getOrCreateDeviceId();
      expect(id1, isNotEmpty);
      expect(s1.getDeviceId(), id1);

      final s2 = await StorageService.create();
      final id2 = await s2.getOrCreateDeviceId();
      expect(id2, id1);

      final u1Settings = DeviceControlSettings.defaults('Laptop').copyWith(
        enabled: true,
        approvalMode: ApprovalMode.approveAll,
      );
      await s1.saveDeviceControlSettings('user_1', u1Settings);
      expect(s1.getDeviceControlSettings('user_1').enabled, isTrue);
      expect(
        s1.getDeviceControlSettings('user_1').approvalMode,
        ApprovalMode.approveAll,
      );
      expect(s1.getDeviceControlSettings('user_2').enabled, isFalse);

      final entries = List.generate(
        520,
        (i) => DeviceActivityEntry(
          id: 'act_$i',
          conversationId: 'c_1',
          tool: 'shell_exec',
          summary: 'cmd $i',
          at: DateTime.utc(2026, 1, 1, 0, 0, i % 60),
          status: DeviceActivityStatus.succeeded,
        ),
      );
      await s1.saveDeviceActivityLog('user_1', entries);
      final loaded = s1.getDeviceActivityLog('user_1');
      expect(loaded.length, 500);
      expect(loaded.first.id, 'act_0');
      expect(loaded.last.id, 'act_499');
    });
  });

  group('DeviceControlControllerImpl registration & attach', () {
    test('registers only enabled+supported+granted tools and resends attaches on reconnect', () async {
      final storage = await StorageService.create();
      final sent = <Map<String, dynamic>>[];
      var wsConnected = true;

      final executor = _FakeExecutor();
      final controller = DeviceControlControllerImpl(
        storage: storage,
        sendWs: sent.add,
        isWsConnected: () => wsConnected,
        serverOriginProvider: () => Uri.parse('https://ensemble.example.com'),
        sessionCookieProvider: () => 'sid=abc',
        executor: executor,
        platformOverride: DevicePlatform.linux,
        supportedOverride: true,
        fallbackDeviceName: 'TestBox',
      );
      addTearDown(controller.dispose);

      await controller.setUser('u_1');
      await controller.onWsConnected(false);
      // Disabled by default -> must NOT send device_register.
      expect(sent.where((m) => m['type'] == 'device_register'), isEmpty);

      // Enable device control, but disable files capability.
      final caps = Map<DeviceCapability, bool>.from(controller.settings.capabilityEnabled)
        ..[DeviceCapability.files] = false;
      await controller.updateSettings(
        controller.settings.copyWith(enabled: true, capabilityEnabled: caps),
      );

      final regMsgs = sent.where((m) => m['type'] == 'device_register').toList();
      expect(regMsgs.length, 1);
      final reg = regMsgs.single;
      final toolNames = (reg['tools'] as List)
          .cast<Map<String, dynamic>>()
          .map((t) => t['name'])
          .toSet();
      // Only info and shell are enabled + supported + granted.
      // files is disabled; screen is missing permission.
      expect(toolNames, {'device_info', 'shell_exec'});

      controller.handleWsMessage({
        'type': 'device_registered',
        'deviceId': controller.deviceId,
        'attachedConversationIds': <String>[],
      });
      expect(controller.registered, isTrue);
      expect(controller.registrationError, isNull);

      await controller.setAttached('conv_1', true);
      expect(sent.last, {
        'type': 'device_attach',
        'deviceId': controller.deviceId,
        'conversationId': 'conv_1',
      });

      // Simulate disconnect & reconnect -> must re-register and re-attach.
      sent.clear();
      wsConnected = false;
      controller.onWsDisconnected();
      expect(controller.registered, isFalse);
      expect(controller.attachedConversationIds, {'conv_1'});

      wsConnected = true;
      await controller.onWsConnected(true);
      expect(sent.map((m) => m['type']).toList(), [
        'device_register',
        'device_attach',
      ]);
      expect(sent[1]['conversationId'], 'conv_1');

      // Rejection updates state cleanly.
      controller.handleWsMessage({
        'type': 'device_register_rejected',
        'deviceId': controller.deviceId,
        'reason': 'disabled_by_admin',
      });
      expect(controller.registered, isFalse);
      expect(controller.registrationError, 'disabled_by_admin');

      // Disabling master switch sends unregister + detaches.
      sent.clear();
      await controller.updateSettings(
        controller.settings.copyWith(enabled: false),
      );
      expect(sent.map((m) => m['type']).toList(), [
        'device_detach',
        'device_unregister',
      ]);
      expect(controller.attachedConversationIds, isEmpty);
    });
  });

  group('DeviceControlControllerImpl tool execution, streaming, cancel, timeout, approvals', () {
    late StorageService storage;
    late List<Map<String, dynamic>> sent;

    setUp(() async {
      storage = await StorageService.create();
      sent = <Map<String, dynamic>>[];
    });

    Future<DeviceControlControllerImpl> createReadyController({
      required DeviceExecutor executor,
      Duration approvalTimeout = const Duration(seconds: 120),
      Duration outputCoalesceInterval = const Duration(milliseconds: 20),
    }) async {
      final controller = DeviceControlControllerImpl(
        storage: storage,
        sendWs: sent.add,
        isWsConnected: () => true,
        serverOriginProvider: () => Uri.parse('https://ensemble.example.com'),
        sessionCookieProvider: () => 'sid=abc',
        conversationTitleProvider: (id) => 'Chat $id',
        executor: executor,
        platformOverride: DevicePlatform.linux,
        supportedOverride: true,
        approvalTimeout: approvalTimeout,
        outputCoalesceInterval: outputCoalesceInterval,
      );
      await controller.setUser('u_1');
      await controller.updateSettings(
        controller.settings.copyWith(
          enabled: true,
          workingDirectory: Directory.systemTemp.path,
        ),
      );
      await controller.onWsConnected(false);
      controller.handleWsMessage({
        'type': 'device_registered',
        'deviceId': controller.deviceId,
      });
      await controller.setAttached('c_1', true);
      sent.clear();
      return controller;
    }

    test('streams coalesced output <= 16 KB per frame and sends result', () async {
      final executor = _FakeExecutor(
        onExecute: (call, ctx) async {
          // Emit small bursts + a 25 KB burst that must split <= 16 KB frames.
          ctx.onOutput('stdout', 'part1-');
          ctx.onOutput('stdout', 'part2\n');
          ctx.onOutput('stdout', 'X' * 25000);
          return DeviceToolResult.text('done', meta: const {'exitCode': 0});
        },
      );
      final ctrl = await createReadyController(executor: executor);
      addTearDown(ctrl.dispose);

      ctrl.handleWsMessage({
        'type': 'device_tool_call',
        'requestId': 'req_stream',
        'deviceId': ctrl.deviceId,
        'conversationId': 'c_1',
        'tool': 'shell_exec',
        'args': {'command': 'echo hi'},
      });

      await _pumpUntil(
        () => sent.any((m) => m['type'] == 'device_tool_result'),
      );

      final outputFrames =
          sent.where((m) => m['type'] == 'device_tool_output').toList();
      expect(outputFrames, isNotEmpty);
      for (final f in outputFrames) {
        expect(utf8.encode(f['chunk'] as String).length, lessThanOrEqualTo(16 * 1024));
      }
      expect(
        outputFrames.map((f) => f['chunk'] as String).join(),
        'part1-part2\n${'X' * 25000}',
      );

      final res = sent.singleWhere((m) => m['type'] == 'device_tool_result');
      expect(res['ok'], isTrue);
      expect(res['requestId'], 'req_stream');
      expect(ctrl.activityLog.first.status, DeviceActivityStatus.succeeded);
    });

    test('handles concurrent calls, cancel, and timeout', () async {
      final slowStarted = Completer<void>();
      final executor = _FakeExecutor(
        onExecute: (call, ctx) async {
          if (call.requestId == 'req_slow') {
            if (!slowStarted.isCompleted) slowStarted.complete();
            await ctx.cancel.whenCancelled;
            return DeviceToolResult.error(DeviceErrorCode.cancelled, 'cancelled');
          }
          if (call.requestId == 'req_timeout') {
            await ctx.cancel.whenCancelled;
            return DeviceToolResult.error(DeviceErrorCode.cancelled, 'ignored');
          }
          return DeviceToolResult.text('fast');
        },
      );
      final ctrl = await createReadyController(executor: executor);
      addTearDown(ctrl.dispose);

      // Start slow call, fast call, and short-timeout call concurrently.
      ctrl.handleWsMessage({
        'type': 'device_tool_call',
        'requestId': 'req_slow',
        'deviceId': ctrl.deviceId,
        'conversationId': 'c_1',
        'tool': 'shell_exec',
        'args': {'command': 'ls'},
      });
      await slowStarted.future;

      ctrl.handleWsMessage({
        'type': 'device_tool_call',
        'requestId': 'req_fast',
        'deviceId': ctrl.deviceId,
        'conversationId': 'c_1',
        'tool': 'device_info',
      });

      await _pumpUntil(
        () => sent.any(
          (m) => m['type'] == 'device_tool_result' && m['requestId'] == 'req_fast',
        ),
      );

      // Fast call completed while slow call is still running!
      expect(ctrl.currentActivity?.id, 'req_slow');

      // Cancel slow call.
      ctrl.handleWsMessage({
        'type': 'device_tool_cancel',
        'requestId': 'req_slow',
        'reason': 'turn_cancelled',
      });

      await _pumpUntil(
        () => sent.any(
          (m) => m['type'] == 'device_tool_result' && m['requestId'] == 'req_slow',
        ),
      );
      final slowRes = sent.singleWhere((m) => m['requestId'] == 'req_slow');
      expect(slowRes['ok'], isFalse);
      expect((slowRes['error'] as Map)['code'], 'cancelled');

      // Short timeout call returns timeout even if executor returned cancelled.
      ctrl.handleWsMessage({
        'type': 'device_tool_call',
        'requestId': 'req_timeout',
        'deviceId': ctrl.deviceId,
        'conversationId': 'c_1',
        'tool': 'shell_exec',
        'args': {'command': 'ls'},
        'timeoutMs': 40,
      });

      await _pumpUntil(
        () => sent.any(
          (m) =>
              m['type'] == 'device_tool_result' && m['requestId'] == 'req_timeout',
        ),
      );
      final toRes = sent.singleWhere((m) => m['requestId'] == 'req_timeout');
      expect(toRes['ok'], isFalse);
      expect((toRes['error'] as Map)['code'], 'timeout');
    });

    test('handles approval allowOnce, allowForChat (cleared on detach), deny, and timeout', () async {
      final ctrl = await createReadyController(
        executor: _FakeExecutor(),
        approvalTimeout: const Duration(milliseconds: 60),
      );
      addTearDown(ctrl.dispose);

      // 1. Deny
      ctrl.handleWsMessage({
        'type': 'device_tool_call',
        'requestId': 'req_deny',
        'deviceId': ctrl.deviceId,
        'conversationId': 'c_1',
        'tool': 'fs_delete',
        'args': {'path': '/tmp/x'},
      });
      await _pumpUntil(() => ctrl.pendingApprovals.length == 1);
      expect(ctrl.pendingApprovals.first.conversationTitle, 'Chat c_1');
      ctrl.resolveApproval('req_deny', ApprovalDecision.deny);
      await _pumpUntil(
        () => sent.any((m) => m['requestId'] == 'req_deny'),
      );
      expect((sent.last['error'] as Map)['code'], 'denied_by_user');

      // 2. Allow for chat -> second call skips prompt -> detach clears memory.
      ctrl.handleWsMessage({
        'type': 'device_tool_call',
        'requestId': 'req_chat_1',
        'deviceId': ctrl.deviceId,
        'conversationId': 'c_1',
        'tool': 'shell_exec',
        'args': {'command': 'customtool --version'},
      });
      await _pumpUntil(() => ctrl.pendingApprovals.length == 1);
      ctrl.resolveApproval('req_chat_1', ApprovalDecision.allowForChat);
      await _pumpUntil(
        () => sent.any(
          (m) => m['type'] == 'device_tool_result' && m['requestId'] == 'req_chat_1',
        ),
      );
      expect(sent.last['ok'], isTrue);

      ctrl.handleWsMessage({
        'type': 'device_tool_call',
        'requestId': 'req_chat_2',
        'deviceId': ctrl.deviceId,
        'conversationId': 'c_1',
        'tool': 'shell_exec',
        'args': {'command': 'customtool --help'},
      });
      await _pumpUntil(
        () => sent.any(
          (m) => m['type'] == 'device_tool_result' && m['requestId'] == 'req_chat_2',
        ),
      );
      expect(ctrl.pendingApprovals, isEmpty);
      expect(sent.last['ok'], isTrue);

      // Detach clears session grants, re-attach requires approval again (test timeout!).
      await ctrl.setAttached('c_1', false);
      await ctrl.setAttached('c_1', true);
      ctrl.handleWsMessage({
        'type': 'device_tool_call',
        'requestId': 'req_after_detach',
        'deviceId': ctrl.deviceId,
        'conversationId': 'c_1',
        'tool': 'shell_exec',
        'args': {'command': 'customtool --help'},
      });
      await _pumpUntil(() => ctrl.pendingApprovals.length == 1);
      // Do not resolve -> approvalTimeout (60ms) denies automatically.
      await _pumpUntil(
        () => sent.any(
          (m) =>
              m['type'] == 'device_tool_result' &&
              m['requestId'] == 'req_after_detach',
        ),
      );
      final afterDetach =
          sent.singleWhere((m) => m['requestId'] == 'req_after_detach');
      expect(afterDetach['ok'], isFalse);
      expect((afterDetach['error'] as Map)['code'], 'denied_by_user');
    });

    test('stopAll cancels running calls, pending approvals, and detaches all conversations', () async {
      final started = Completer<void>();
      final executor = _FakeExecutor(
        onExecute: (call, ctx) async {
          if (!started.isCompleted) started.complete();
          await ctx.cancel.whenCancelled;
          return DeviceToolResult.error(DeviceErrorCode.cancelled, 'stopped');
        },
      );
      final ctrl = await createReadyController(executor: executor);
      addTearDown(ctrl.dispose);
      await ctrl.setAttached('c_2', true);
      sent.clear();

      ctrl.handleWsMessage({
        'type': 'device_tool_call',
        'requestId': 'req_run',
        'deviceId': ctrl.deviceId,
        'conversationId': 'c_1',
        'tool': 'shell_exec',
        'args': {'command': 'ls'},
      });
      await started.future;

      ctrl.handleWsMessage({
        'type': 'device_tool_call',
        'requestId': 'req_wait',
        'deviceId': ctrl.deviceId,
        'conversationId': 'c_2',
        'tool': 'fs_delete',
        'args': {'path': '/tmp/y'},
      });
      await _pumpUntil(() => ctrl.pendingApprovals.length == 1);

      await ctrl.stopAll();
      await _pumpUntil(
        () =>
            sent.any((m) => m['requestId'] == 'req_run') &&
            sent.any((m) => m['requestId'] == 'req_wait'),
      );

      expect(ctrl.attachedConversationIds, isEmpty);
      expect(ctrl.pendingApprovals, isEmpty);
      expect(ctrl.currentActivity, isNull);
      final detachedConvs = sent
          .where((m) => m['type'] == 'device_detach')
          .map((m) => m['conversationId'])
          .toSet();
      expect(detachedConvs, {'c_1', 'c_2'});
    });

    test('dispose during pending approval resolves safely without notifying after dispose (#15)', () async {
      final ctrl = await createReadyController(
        executor: _FakeExecutor(),
        approvalTimeout: const Duration(milliseconds: 50),
      );

      ctrl.handleWsMessage({
        'type': 'device_tool_call',
        'requestId': 'req_dispose_pending',
        'deviceId': ctrl.deviceId,
        'conversationId': 'c_1',
        'tool': 'fs_delete',
        'args': {'path': '/tmp/z'},
      });
      await _pumpUntil(() => ctrl.pendingApprovals.length == 1);

      ctrl.dispose();
      // Let pending approval microtasks and any timers flush.
      await Future<void>.delayed(const Duration(milliseconds: 80));

      expect(
        sent.where((m) => m['requestId'] == 'req_dispose_pending'),
        isEmpty,
      );
    });

    test('invalid arg types through controller with ShellFsExecutor return invalid_args rather than execution_failed (#18)', () async {
      final tempDir = await Directory.systemTemp.createTemp('ctrl_shell_fs_');
      addTearDown(() async {
        if (await tempDir.exists()) {
          await tempDir.delete(recursive: true);
        }
      });

      final ctrl = DeviceControlControllerImpl(
        storage: storage,
        sendWs: sent.add,
        isWsConnected: () => true,
        serverOriginProvider: () => Uri.parse('https://ensemble.example.com'),
        sessionCookieProvider: () => 'sid=abc',
        executor: ShellFsExecutor(),
        platformOverride: DevicePlatform.linux,
        supportedOverride: true,
      );
      addTearDown(ctrl.dispose);
      await ctrl.setUser('u_1');
      await ctrl.updateSettings(
        ctrl.settings.copyWith(enabled: true, workingDirectory: tempDir.path),
      );
      await ctrl.onWsConnected(false);
      await ctrl.setAttached('c_1', true);
      sent.clear();

      ctrl.handleWsMessage({
        'type': 'device_tool_call',
        'requestId': 'req_bad_fs_write',
        'deviceId': ctrl.deviceId,
        'conversationId': 'c_1',
        'tool': 'fs_write',
        'args': {'path': 'x.txt', 'content': 'a', 'append': 'yes'},
      });

      await _pumpUntil(
        () => sent.any((m) => m['requestId'] == 'req_bad_fs_write'),
      );
      final res = sent.singleWhere((m) => m['requestId'] == 'req_bad_fs_write');
      expect(res['ok'], isFalse);
      expect((res['error'] as Map)['code'], 'invalid_args');
    });

    test('allowForChat on empty shell_exec does not grant subsequent commands (#13)', () async {
      final ctrl = await createReadyController(executor: _FakeExecutor());
      addTearDown(ctrl.dispose);

      ctrl.handleWsMessage({
        'type': 'device_tool_call',
        'requestId': 'req_empty_cmd',
        'deviceId': ctrl.deviceId,
        'conversationId': 'c_1',
        'tool': 'shell_exec',
        'args': const {},
      });
      await _pumpUntil(() => ctrl.pendingApprovals.length == 1);
      ctrl.resolveApproval('req_empty_cmd', ApprovalDecision.allowForChat);
      await _pumpUntil(
        () => sent.any((m) => m['requestId'] == 'req_empty_cmd'),
      );

      ctrl.handleWsMessage({
        'type': 'device_tool_call',
        'requestId': 'req_curl_after',
        'deviceId': ctrl.deviceId,
        'conversationId': 'c_1',
        'tool': 'shell_exec',
        'args': {'command': 'curl https://example.com'},
      });
      await _pumpUntil(() => ctrl.pendingApprovals.length == 1);
      expect(ctrl.pendingApprovals.single.id, 'req_curl_after');
      ctrl.resolveApproval('req_curl_after', ApprovalDecision.deny);
      await _pumpUntil(
        () => sent.any((m) => m['requestId'] == 'req_curl_after'),
      );
    });

    test('no workingDirectory configured forces confirm_risky approval for shell_exec and fs_write (#24)', () async {
      final tempDir = await Directory.systemTemp.createTemp('ctrl_no_wd_');
      addTearDown(() async {
        if (await tempDir.exists()) {
          await tempDir.delete(recursive: true);
        }
      });

      final executed = <String>[];
      final ctrl = DeviceControlControllerImpl(
        storage: storage,
        sendWs: sent.add,
        isWsConnected: () => true,
        serverOriginProvider: () => Uri.parse('https://ensemble.example.com'),
        sessionCookieProvider: () => 'sid=abc',
        executor: _FakeExecutor(
          supportedTools: const {'device_info', 'shell_exec', 'fs_write'},
          onExecute: (call, ctx) async {
            executed.add('${call.tool}:${ctx.workingDirectory}');
            return DeviceToolResult.text('ok');
          },
        ),
        platformOverride: DevicePlatform.linux,
        supportedOverride: true,
      );
      addTearDown(ctrl.dispose);

      await ctrl.setUser('u_1');
      await ctrl.updateSettings(
        ctrl.settings.copyWith(enabled: true, clearWorkingDirectory: true),
      );
      await ctrl.onWsConnected(false);
      await ctrl.setAttached('c_1', true);
      sent.clear();

      expect(ctrl.effectiveWorkingDirectory, isNull);

      // Even allowlisted 'ls' must ask when workingDirectory is null.
      ctrl.handleWsMessage({
        'type': 'device_tool_call',
        'requestId': 'req_no_wd_ls',
        'deviceId': ctrl.deviceId,
        'conversationId': 'c_1',
        'tool': 'shell_exec',
        'args': {'command': 'ls'},
      });
      await _pumpUntil(() => ctrl.pendingApprovals.length == 1);
      expect(executed, isEmpty);
      ctrl.resolveApproval('req_no_wd_ls', ApprovalDecision.deny);
      await _pumpUntil(
        () => sent.any((m) => m['requestId'] == 'req_no_wd_ls'),
      );

      // fs_write also asks when workingDirectory is null, and runs unconstrained once approved.
      final targetPath = '${tempDir.path}/unconstrained.txt';
      ctrl.handleWsMessage({
        'type': 'device_tool_call',
        'requestId': 'req_no_wd_write',
        'deviceId': ctrl.deviceId,
        'conversationId': 'c_1',
        'tool': 'fs_write',
        'args': {'path': targetPath, 'content': 'ok'},
      });
      await _pumpUntil(() => ctrl.pendingApprovals.length == 1);
      expect(executed, isEmpty);
      ctrl.resolveApproval('req_no_wd_write', ApprovalDecision.allowOnce);
      await _pumpUntil(
        () => sent.any((m) => m['requestId'] == 'req_no_wd_write'),
      );
      expect(executed, ['fs_write:null']);
    });

    test('approve_all prompts on every tool except device_info even after allowForChat (#27)', () async {
      final executed = <String>[];
      final ctrl = await createReadyController(
        executor: _FakeExecutor(
          onExecute: (call, ctx) async {
            executed.add('${call.tool}:${call.args}');
            return DeviceToolResult.text('ok');
          },
        ),
      );
      addTearDown(ctrl.dispose);

      await ctrl.updateSettings(
        ctrl.settings.copyWith(approvalMode: ApprovalMode.approveAll),
      );
      sent.clear();

      ctrl.handleWsMessage({
        'type': 'device_tool_call',
        'requestId': 'aa_1',
        'deviceId': ctrl.deviceId,
        'conversationId': 'c_1',
        'tool': 'shell_exec',
        'args': {'command': 'echo hi'},
      });
      await _pumpUntil(() => ctrl.pendingApprovals.length == 1);
      ctrl.resolveApproval('aa_1', ApprovalDecision.allowForChat);
      await _pumpUntil(() => sent.any((m) => m['requestId'] == 'aa_1'));

      ctrl.handleWsMessage({
        'type': 'device_tool_call',
        'requestId': 'aa_2',
        'deviceId': ctrl.deviceId,
        'conversationId': 'c_1',
        'tool': 'shell_exec',
        'args': {'command': 'echo bye'},
      });
      await _pumpUntil(() => ctrl.pendingApprovals.length == 1);
      expect(ctrl.pendingApprovals.single.id, 'aa_2');
      expect(executed.length, 1);
      ctrl.resolveApproval('aa_2', ApprovalDecision.deny);
      await _pumpUntil(() => sent.any((m) => m['requestId'] == 'aa_2'));
    });

    test('shell_exec with non-empty args.env prompts in confirm_risky (#36)', () async {
      final executed = <String>[];
      final ctrl = await createReadyController(
        executor: _FakeExecutor(
          onExecute: (call, ctx) async {
            executed.add(call.requestId);
            return DeviceToolResult.text('ok');
          },
        ),
      );
      addTearDown(ctrl.dispose);

      ctrl.handleWsMessage({
        'type': 'device_tool_call',
        'requestId': 'req_env_pwn',
        'deviceId': ctrl.deviceId,
        'conversationId': 'c_1',
        'tool': 'shell_exec',
        'args': {
          'command': 'ls',
          'env': {'PATH': '/tmp/evil'},
        },
      });
      await _pumpUntil(() => ctrl.pendingApprovals.length == 1);
      expect(executed, isEmpty);
      ctrl.resolveApproval('req_env_pwn', ApprovalDecision.deny);
      await _pumpUntil(() => sent.any((m) => m['requestId'] == 'req_env_pwn'));
    });
  });

  group('AppController wiring & Android foreground service', () {
    test('deviceControl remains assignable after construction (#32)', () async {
      final storage = await StorageService.create();
      final app = AppController(storage: storage);
      addTearDown(app.dispose);
      final custom = NoopDeviceControlController();
      app.deviceControl = custom;
      expect(app.deviceControl, same(custom));
    });
    test('wires DeviceControlControllerImpl and AndroidDeviceHost lifecycle via bindController', () async {
      final storage = await StorageService.create();
      final fakeHost = _FakeAndroidDeviceHost();
      addTearDown(() async {
        await fakeHost.actionsController.close();
        await fakeHost.approvalActionsController.close();
        await fakeHost.dispose();
      });

      final app = AppController(
        storage: storage,
        androidDeviceHost: fakeHost,
      );
      addTearDown(app.dispose);
      await app.init();

      expect(app.deviceControl, isA<DeviceControlControllerImpl>());
      final impl = app.deviceControl as DeviceControlControllerImpl;
      await impl.setUser('u_1');
      await impl.updateSettings(impl.settings.copyWith(enabled: true));

      app.handleWsMessageForTest({
        'type': 'device_registered',
        'deviceId': impl.deviceId,
      });
      expect(impl.registered, isTrue);

      await impl.setAttached('c_1', true);
      await Future<void>.delayed(const Duration(milliseconds: 10));
      expect(fakeHost.events, contains('start:Remote control active'));
      expect(fakeHost.events, contains('update:Remote control active:0:'));

      // Notification 'stop' action triggers stopAll -> stopForeground.
      fakeHost.actionsController.add('stop');
      await _pumpUntil(() => impl.attachedConversationIds.isEmpty);
      await Future<void>.delayed(const Duration(milliseconds: 10));
      expect(fakeHost.events.last, 'stop');
    });

    test('forwards pending approval fields to AndroidDeviceHost and resolves via onApprovalAction (#31)', () async {
      const channel = MethodChannel('test.ensemble.device/app_controller_31');
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      final calls = <MethodCall>[];
      messenger.setMockMethodCallHandler(channel, (call) async {
        calls.add(call);
        return true;
      });
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));

      final host = AndroidDeviceHost(channel: channel, isAndroid: true);
      addTearDown(host.dispose);

      final storage = await StorageService.create();
      final app = AppController(
        storage: storage,
        androidDeviceHost: host,
      );
      addTearDown(app.dispose);
      await app.init();

      final controller = DeviceControlControllerImpl(
        storage: storage,
        sendWs: (_) {},
        isWsConnected: () => true,
        serverOriginProvider: () => Uri.parse('https://example.test'),
        sessionCookieProvider: () => null,
        executor: _FakeExecutor(),
        supportedOverride: true,
      );
      app.deviceControl = controller;
      addTearDown(controller.dispose);

      await controller.setUser('u_1');
      await controller.updateSettings(
        controller.settings.copyWith(
          enabled: true,
          approvalMode: ApprovalMode.approveAll,
        ),
      );
      controller.handleWsMessage({
        'type': 'device_registered',
        'deviceId': controller.deviceId,
      });
      await controller.setAttached('c_1', true);
      await Future<void>.delayed(const Duration(milliseconds: 10));

      expect(
        calls.where((c) => c.method == 'startForeground'),
        isNotEmpty,
      );

      // Enqueue a tool call requiring approval and check updateForeground includes approval metadata.
      controller.handleWsMessage({
        'type': 'device_tool_call',
        'requestId': 'req_fg_1',
        'deviceId': controller.deviceId,
        'conversationId': 'c_1',
        'tool': 'fs_delete',
        'args': {'path': 'tmp.txt'},
        'timeoutMs': 15000,
      });
      await _pumpUntil(() => controller.pendingApprovals.isNotEmpty);
      await Future<void>.delayed(const Duration(milliseconds: 10));

      final approvalUpdates = calls
          .where(
            (c) =>
                c.method == 'updateForeground' &&
                (c.arguments as Map)['approvalId'] == 'req_fg_1',
          )
          .toList();
      expect(approvalUpdates, isNotEmpty);
      final args = approvalUpdates.last.arguments as Map;
      expect(args['pendingApprovals'], 1);
      expect(args['approvalTitle'], 'fs_delete');
      expect(args['approvalSummary'], isNotEmpty);
      expect(args['approvalTimeoutMs'], isA<int>());

      // Simulate native notification Allow tap -> routes to resolveApproval.
      const codec = StandardMethodCodec();
      await messenger.handlePlatformMessage(
        channel.name,
        codec.encodeMethodCall(
          const MethodCall('onApprovalAction', {
            'approvalId': 'req_fg_1',
            'decision': 'allow',
          }),
        ),
        (_) {},
      );
      await _pumpUntil(() => controller.pendingApprovals.isEmpty);

      // Detach triggers stopForeground so projection stops cleanly.
      await controller.setAttached('c_1', false);
      await Future<void>.delayed(const Duration(milliseconds: 10));
      expect(calls.where((c) => c.method == 'stopForeground'), isNotEmpty);
    });
  });
}
