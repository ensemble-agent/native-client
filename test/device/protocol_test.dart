import 'dart:convert';

import 'package:ensemble_client/models/device_protocol.dart';
import 'package:ensemble_client/services/device/android_device_executor.dart';
import 'package:ensemble_client/services/device/android_device_host.dart';
import 'package:ensemble_client/services/device/desktop_gui_executor.dart';
import 'package:ensemble_client/services/device/device_executor.dart';
import 'package:ensemble_client/state/device_control_controller.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('protocol version and enum wire IDs match spec', () {
    expect(kDeviceProtocolVersion, 1);
    expect(DevicePlatform.parse('linux'), DevicePlatform.linux);
    expect(DevicePlatform.parse('android'), DevicePlatform.android);
    expect(ApprovalMode.confirmRisky.wire, 'confirm_risky');
    expect(ApprovalMode.approveAll.wire, 'approve_all');
    expect(ApprovalMode.fullTrust.wire, 'full_trust');
    expect(
      DeviceErrorCode.values.map((e) => e.wire).toSet(),
      {
        'denied_by_user',
        'capability_disabled',
        'not_supported',
        'invalid_args',
        'timeout',
        'cancelled',
        'execution_failed',
        'device_offline',
        'outside_scope',
        'already_exists',
      },
    );
    expect(
      kDeviceToolCatalogue.keys.toSet(),
      {
        'device_info',
        'shell_exec',
        'fs_list',
        'fs_read',
        'fs_write',
        'fs_delete',
        'fs_download',
        'fs_transfer_download',
        'fs_transfer_upload',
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
      },
    );
  });

  test('DeviceToolDescriptor, DeviceToolCall, and DeviceToolResult round-trip JSON', () {
    final descriptor = kDeviceToolCatalogue['shell_exec']!;
    final decodedDesc = DeviceToolDescriptor.fromJson(
      jsonDecode(jsonEncode(descriptor.toJson())) as Map<String, dynamic>,
    );
    expect(decodedDesc.name, 'shell_exec');
    expect(decodedDesc.capability, DeviceCapability.shell);
    expect(decodedDesc.risk, DeviceToolRisk.dangerous);
    expect(decodedDesc.inputSchema['required'], ['command']);

    const call = DeviceToolCall(
      requestId: 'dreq_123',
      deviceId: 'dev_abc',
      conversationId: 'c_xyz',
      tool: 'shell_exec',
      args: {'command': 'ls -la', 'cwd': '/tmp'},
      timeoutMs: 30000,
    );
    final decodedCall = DeviceToolCall.fromJson(
      jsonDecode(jsonEncode(call.toJson())) as Map<String, dynamic>,
    );
    expect(decodedCall.requestId, 'dreq_123');
    expect(decodedCall.deviceId, 'dev_abc');
    expect(decodedCall.conversationId, 'c_xyz');
    expect(decodedCall.tool, 'shell_exec');
    expect(decodedCall.args, {'command': 'ls -la', 'cwd': '/tmp'});
    expect(decodedCall.timeoutMs, 30000);

    final okResult = DeviceToolResult.ok(
      requestId: 'dreq_123',
      content: const [
        DeviceToolContent.text('hello'),
        DeviceToolContent.image(data: 'AQID', mimeType: 'image/jpeg'),
      ],
      meta: const {'exitCode': 0},
    );
    final decodedOk = DeviceToolResult.fromJson(
      jsonDecode(jsonEncode(okResult.toJson())) as Map<String, dynamic>,
    );
    expect(decodedOk.ok, isTrue);
    expect(decodedOk.requestId, 'dreq_123');
    expect(decodedOk.error, isNull);
    expect(decodedOk.meta, {'exitCode': 0});
    expect(decodedOk.content.length, 2);
    expect(decodedOk.content[0].isText, isTrue);
    expect(decodedOk.content[0].text, 'hello');
    expect(decodedOk.content[1].isImage, isTrue);
    expect(decodedOk.content[1].mimeType, 'image/jpeg');
    expect(decodedOk.content[1].data, 'AQID');

    final errResult = DeviceToolResult.error(
      DeviceErrorCode.deniedByUser,
      'User denied shell_exec',
      requestId: 'dreq_456',
    );
    final decodedErr = DeviceToolResult.fromJson(
      jsonDecode(jsonEncode(errResult.toJson())) as Map<String, dynamic>,
    );
    expect(decodedErr.ok, isFalse);
    expect(decodedErr.requestId, 'dreq_456');
    expect(decodedErr.error?.code, DeviceErrorCode.deniedByUser);
    expect(decodedErr.error?.message, 'User denied shell_exec');
  });

  test('DeviceMessages builders produce expected wire payloads', () {
    final reg = DeviceMessages.register(
      deviceId: 'dev_1',
      name: 'My Laptop',
      platform: DevicePlatform.linux,
      capabilities: const {
        DeviceCapability.shell: true,
        DeviceCapability.files: true,
      },
      tools: [kDeviceToolCatalogue['device_info']!],
      approvalMode: ApprovalMode.confirmRisky,
    );
    expect(reg['type'], 'device_register');
    expect(reg['protocolVersion'], kDeviceProtocolVersion);
    expect(reg['platform'], 'linux');
    expect(reg['approvalMode'], 'confirm_risky');
    expect((reg['capabilities'] as Map)['shell'], isTrue);
    expect((reg['tools'] as List).length, 1);

    expect(
      DeviceMessages.unregister(deviceId: 'dev_1'),
      {'type': 'device_unregister', 'deviceId': 'dev_1'},
    );
    expect(
      DeviceMessages.attach(deviceId: 'dev_1', conversationId: 'c_1'),
      {'type': 'device_attach', 'deviceId': 'dev_1', 'conversationId': 'c_1'},
    );
    expect(
      DeviceMessages.detach(deviceId: 'dev_1', conversationId: 'c_1'),
      {'type': 'device_detach', 'deviceId': 'dev_1', 'conversationId': 'c_1'},
    );
    expect(
      DeviceMessages.toolOutput(
        requestId: 'dreq_1',
        stream: 'stdout',
        chunk: 'line 1\n',
      ),
      {
        'type': 'device_tool_output',
        'requestId': 'dreq_1',
        'stream': 'stdout',
        'chunk': 'line 1\n',
      },
    );

    final resultMsg = DeviceMessages.toolResult(
      requestId: 'dreq_1',
      result: DeviceToolResult.text('done', meta: const {'exitCode': 0}),
    );
    expect(resultMsg['type'], 'device_tool_result');
    expect(resultMsg['requestId'], 'dreq_1');
    expect(resultMsg['ok'], isTrue);
    expect(resultMsg['meta'], {'exitCode': 0});
  });

  test('DeviceControlSettings and DeviceActivityEntry round-trip JSON', () {
    final settings = DeviceControlSettings.defaults('Workstation').copyWith(
      enabled: true,
      approvalMode: ApprovalMode.approveAll,
      workingDirectory: '/home/user/work',
    );
    final decodedSettings = DeviceControlSettings.fromJson(
      jsonDecode(jsonEncode(settings.toJson())) as Map<String, dynamic>,
    );
    expect(decodedSettings.enabled, isTrue);
    expect(decodedSettings.deviceName, 'Workstation');
    expect(decodedSettings.approvalMode, ApprovalMode.approveAll);
    expect(decodedSettings.workingDirectory, '/home/user/work');
    expect(decodedSettings.commandAllowlist, contains('flutter'));

    final entry = DeviceActivityEntry(
      id: 'act_1',
      conversationId: 'c_1',
      tool: 'shell_exec',
      summary: 'flutter test',
      at: DateTime.utc(2026, 1, 2, 3, 4, 5),
      status: DeviceActivityStatus.succeeded,
      duration: const Duration(milliseconds: 1234),
    );
    final decodedEntry = DeviceActivityEntry.fromJson(
      jsonDecode(jsonEncode(entry.toJson())) as Map<String, dynamic>,
    );
    expect(decodedEntry.id, 'act_1');
    expect(decodedEntry.conversationId, 'c_1');
    expect(decodedEntry.tool, 'shell_exec');
    expect(decodedEntry.summary, 'flutter test');
    expect(decodedEntry.at, DateTime.utc(2026, 1, 2, 3, 4, 5));
    expect(decodedEntry.status, DeviceActivityStatus.succeeded);
    expect(decodedEntry.duration, const Duration(milliseconds: 1234));
    expect(decodedEntry.error, isNull);
  });

  test('Stub executors, AndroidDeviceHost, and NoopDeviceControlController have inert defaults', () async {
    final desktop = DesktopGuiExecutor();
    final android = AndroidDeviceExecutor();
    expect(desktop.supportedTools, {
      'screen_capture',
      'input_click',
      'input_type',
      'input_key',
      'input_scroll',
      'input_drag',
    });
    expect(android.supportedTools, isEmpty);
    expect(
      (await desktop.capabilityStatus(DeviceCapability.uiTree)).state,
      CapabilityState.unsupported,
    );
    expect(
      (await android.capabilityStatus(DeviceCapability.uiTree)).state,
      CapabilityState.unsupported,
    );

    final token = CancellationToken();
    expect(token.isCancelled, isFalse);
    token.cancel();
    expect(token.isCancelled, isTrue);
    await token.whenCancelled;

    await AndroidDeviceHost.instance.startForeground(status: 'active');
    await AndroidDeviceHost.instance.updateForeground(status: 'active');
    await AndroidDeviceHost.instance.stopForeground();

    final noop = NoopDeviceControlController();
    expect(noop.supported, isFalse);
    expect(noop.registered, isFalse);
    expect(noop.attachedConversationIds, isEmpty);
  });
}
