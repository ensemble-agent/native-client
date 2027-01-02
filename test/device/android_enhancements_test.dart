import 'package:ensemble_client/models/device_protocol.dart';
import 'package:ensemble_client/services/device/android_device_host.dart';
import 'package:ensemble_client/services/device/device_executor.dart';
import 'package:ensemble_client/services/storage_service.dart';
import 'package:ensemble_client/state/device_control_controller.dart';
import 'package:ensemble_client/state/device_control_controller_impl.dart';
import 'package:ensemble_client/theme/ensemble_theme.dart';
import 'package:ensemble_client/widgets/device_approval_dialog.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _FakeExecutor implements DeviceExecutor {
  bool executed = false;

  @override
  Set<String> get supportedTools => const {'input_click'};

  @override
  Future<CapabilityStatus> capabilityStatus(DeviceCapability c) async {
    return c == DeviceCapability.input
        ? const CapabilityStatus(CapabilityState.granted)
        : const CapabilityStatus(CapabilityState.unsupported);
  }

  @override
  Future<void> requestCapability(DeviceCapability c) async {}

  @override
  Future<DeviceToolResult> execute(
    DeviceToolCall call,
    ExecutionContext ctx,
  ) async {
    executed = true;
    return DeviceToolResult.text('ok', requestId: call.requestId);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('DeviceControlSettings persists Shizuku and visual overlay flags', () {
    final defaults = DeviceControlSettings.defaults('Pixel');
    expect(defaults.useShizukuForShell, isTrue);
    expect(defaults.showAgentCursor, isTrue);
    expect(defaults.showWorkingBorder, isTrue);

    final updated = defaults.copyWith(
      useShizukuForShell: false,
      showAgentCursor: false,
      showWorkingBorder: true,
    );
    final decoded = DeviceControlSettings.fromJson(updated.toJson());
    expect(decoded.useShizukuForShell, isFalse);
    expect(decoded.showAgentCursor, isFalse);
    expect(decoded.showWorkingBorder, isTrue);

    // Backwards compatibility when older stored JSON omits the new keys.
    final legacy = DeviceControlSettings.fromJson({
      'enabled': true,
      'deviceName': 'OldPhone',
      'capabilityEnabled': {'input': true},
      'approvalMode': 'confirm_risky',
      'commandAllowlist': ['ls'],
    });
    expect(legacy.useShizukuForShell, isTrue);
    expect(legacy.showAgentCursor, isTrue);
    expect(legacy.showWorkingBorder, isTrue);
  });

  test('DeviceMessages builds approval wait and resume frames', () {
    expect(
      DeviceMessages.toolApprovalWait(requestId: 'req_1'),
      {'type': 'device_tool_approval_wait', 'requestId': 'req_1'},
    );
    expect(
      DeviceMessages.toolApprovalResume(requestId: 'req_1'),
      {'type': 'device_tool_approval_resume', 'requestId': 'req_1'},
    );
  });

  test('Android controller pauses approval indefinitely until user decides', () async {
    SharedPreferences.setMockInitialValues({});
    final storage = await StorageService.create();
    final sent = <Map<String, dynamic>>[];
    final exec = _FakeExecutor();
    final host = AndroidDeviceHost(isAndroid: false);

    final controller = DeviceControlControllerImpl(
      storage: storage,
      sendWs: sent.add,
      isWsConnected: () => true,
      serverOriginProvider: () => Uri.parse('https://example.com'),
      sessionCookieProvider: () => null,
      executor: exec,
      platformOverride: DevicePlatform.android,
      supportedOverride: true,
      androidDeviceHost: host,
    );
    addTearDown(controller.dispose);

    await controller.setUser('user_1');
    await controller.updateSettings(
      controller.settings.copyWith(
        enabled: true,
        approvalMode: ApprovalMode.approveAll,
      ),
    );
    await controller.setAttached('conv_1', true);
    sent.clear();

    controller.handleWsMessage({
      'type': 'device_tool_call',
      'requestId': 'req_pause_1',
      'deviceId': controller.deviceId,
      'conversationId': 'conv_1',
      'tool': 'input_click',
      'args': {'x': 100, 'y': 200},
      'timeoutMs': 1000,
    });

    await Future<void>.delayed(const Duration(milliseconds: 25));
    expect(controller.pendingApprovals.length, 1);
    expect(controller.pendingApprovals.first.expiresAt, isNull);
    expect(exec.executed, isFalse);
    expect(
      sent.any((m) =>
          m['type'] == 'device_tool_approval_wait' &&
          m['requestId'] == 'req_pause_1'),
      isTrue,
    );

    // Wait briefly and confirm it did NOT auto-deny or execute.
    await Future<void>.delayed(const Duration(milliseconds: 120));
    expect(controller.pendingApprovals.length, 1);
    expect(exec.executed, isFalse);

    controller.resolveApproval('req_pause_1', ApprovalDecision.allowOnce);
    await Future<void>.delayed(const Duration(milliseconds: 25));
    expect(controller.pendingApprovals, isEmpty);
    expect(exec.executed, isTrue);
    expect(
      sent.any((m) =>
          m['type'] == 'device_tool_approval_resume' &&
          m['requestId'] == 'req_pause_1'),
      isTrue,
    );
    expect(
      sent.any((m) =>
          m['type'] == 'device_tool_result' &&
          m['requestId'] == 'req_pause_1' &&
          m['ok'] == true),
      isTrue,
    );
  });

  testWidgets('DeviceApprovalDialog displays Paused badge when expiresAt is null',
      (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: buildEnsembleTheme(dark: true),
        home: Scaffold(
          body: Center(
            child: DeviceApprovalDialog(
              approval: const PendingDeviceApproval(
                id: 'appr_paused',
                conversationId: 'conv_1',
                tool: 'shell_exec',
                args: {'command': 'pm list packages'},
                summary: 'pm list packages',
                expiresAt: null,
              ),
              onResolve: (_) {},
            ),
          ),
        ),
      ),
    );
    await tester.pump();
    expect(find.text('Paused'), findsOneWidget);
    expect(find.text('Allow once'), findsOneWidget);
    expect(find.text('Deny'), findsOneWidget);
  });
}
