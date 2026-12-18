import 'package:ensemble_client/services/device/android_device_host.dart';
import 'package:ensemble_client/services/device/device_executor.dart';
import 'package:ensemble_client/state/device_control_controller.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

class _RecordingDeviceControlController extends NoopDeviceControlController {
  _RecordingDeviceControlController({
    super.attachedConversationIds,
    super.pendingApprovals,
  });

  final List<({String id, ApprovalDecision decision})> resolved = [];
  int stopAllCalls = 0;
  int refreshCapabilitiesCalls = 0;

  @override
  void resolveApproval(String id, ApprovalDecision decision) {
    resolved.add((id: id, decision: decision));
    super.resolveApproval(id, decision);
  }

  @override
  Future<void> refreshCapabilities() async {
    refreshCapabilitiesCalls++;
    await super.refreshCapabilities();
  }

  @override
  Future<void> stopAll() async {
    stopAllCalls++;
    await super.stopAll();
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const channel = MethodChannel('test.ensemble.device/host');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

  tearDown(() {
    messenger.setMockMethodCallHandler(channel, null);
  });

  test('non-Android host is inert and exposes empty notification stream', () async {
    final host = AndroidDeviceHost(channel: channel, isAndroid: false);
    await host.startForeground(status: '1 chat');
    await host.updateForeground(status: '1 chat', pendingApprovals: 2);
    await host.stopForeground();

    expect(
      (await host.notificationCapabilityStatus()).state,
      CapabilityState.unsupported,
    );
    expect(await host.requestNotificationCapability(), isFalse);
    expect(
      await host.showPermissionPrompt(
        capability: 'screen',
        title: 'Screen',
        message: 'Explain',
      ),
      isFalse,
    );
    await host.showPermissionSummary(title: 'Summary', message: 'Off');
    await host.dismissPermissionDialog();
    expect(await host.notificationActions.isEmpty, isTrue);
    expect(await host.approvalActions.isEmpty, isTrue);
    expect(await host.appResumed.isEmpty, isTrue);
    expect(await host.capabilitiesChanged.isEmpty, isTrue);
  });

  test('foreground methods and notification permission forward to channel', () async {
    final recorded = <MethodCall>[];
    messenger.setMockMethodCallHandler(channel, (call) async {
      recorded.add(call);
      if (call.method == 'capabilityStatus') {
        return {'state': 'missing', 'hint': 'Grant notifications'};
      }
      return true;
    });

    final host = AndroidDeviceHost(channel: channel, isAndroid: true);
    addTearDown(host.dispose);

    await host.startForeground(status: 'Running shell_exec');
    await host.updateForeground(status: 'Waiting approval', pendingApprovals: 1);
    await host.updateForeground(
      status: 'Waiting approval',
      pendingApprovals: 1,
      approvalId: 'req_42',
      approvalTitle: 'shell_exec',
      approvalSummary: 'rm -rf /tmp/test',
      approvalTimeoutMs: 60000,
    );
    await host.stopForeground();
    final status = await host.notificationCapabilityStatus();
    final requested = await host.requestNotificationCapability();

    expect(status.state, CapabilityState.missing);
    expect(status.hint, 'Grant notifications');
    expect(requested, isTrue);

    expect(
      recorded.map((c) => c.method).toList(),
      [
        'startForeground',
        'updateForeground',
        'updateForeground',
        'stopForeground',
        'capabilityStatus',
        'requestCapability',
      ],
    );
    expect(recorded[0].arguments, {'status': 'Running shell_exec'});
    expect(recorded[1].arguments, {
      'status': 'Waiting approval',
      'pendingApprovals': 1,
    });
    expect(recorded[2].arguments, {
      'status': 'Waiting approval',
      'pendingApprovals': 1,
      'approvalId': 'req_42',
      'approvalTitle': 'shell_exec',
      'approvalSummary': 'rm -rf /tmp/test',
      'approvalTimeoutMs': 60000,
    });

    messenger.setMockMethodCallHandler(channel, (call) async {
      throw PlatformException(code: 'execution_failed', message: 'No activity');
    });
    expect(await host.requestNotificationCapability(), isFalse);
  });

  test('onNotificationAction emits stop and open events and ignores invalid actions', () async {
    messenger.setMockMethodCallHandler(channel, (_) async => true);

    final host = AndroidDeviceHost(channel: channel, isAndroid: true);
    addTearDown(host.dispose);

    final events = <String>[];
    final sub = host.notificationActions.listen(events.add);
    addTearDown(sub.cancel);

    final codec = const StandardMethodCodec();
    await messenger.handlePlatformMessage(
      channel.name,
      codec.encodeMethodCall(
        const MethodCall('onNotificationAction', {'action': 'stop'}),
      ),
      (_) {},
    );
    await messenger.handlePlatformMessage(
      channel.name,
      codec.encodeMethodCall(
        const MethodCall('onNotificationAction', 'open'),
      ),
      (_) {},
    );
    await messenger.handlePlatformMessage(
      channel.name,
      codec.encodeMethodCall(
        const MethodCall('onNotificationAction', {'action': 'unknown'}),
      ),
      (_) {},
    );

    await Future<void>.delayed(Duration.zero);
    expect(events, ['stop', 'open']);
  });

  test('onApprovalAction maps allow, deny, and timeout to approvalActions stream', () async {
    messenger.setMockMethodCallHandler(channel, (_) async => true);

    final host = AndroidDeviceHost(channel: channel, isAndroid: true);
    addTearDown(host.dispose);

    final actions = <AndroidApprovalAction>[];
    final sub = host.approvalActions.listen(actions.add);
    addTearDown(sub.cancel);

    const codec = StandardMethodCodec();
    await messenger.handlePlatformMessage(
      channel.name,
      codec.encodeMethodCall(
        const MethodCall('onApprovalAction', {
          'approvalId': 'req_1',
          'decision': 'allow',
        }),
      ),
      (_) {},
    );
    await messenger.handlePlatformMessage(
      channel.name,
      codec.encodeMethodCall(
        const MethodCall('onApprovalAction', {
          'approvalId': 'req_2',
          'decision': 'deny',
          'timedOut': true,
        }),
      ),
      (_) {},
    );
    await messenger.handlePlatformMessage(
      channel.name,
      codec.encodeMethodCall(
        const MethodCall('onApprovalAction', {
          'approvalId': '',
          'decision': 'unexpected',
        }),
      ),
      (_) {},
    );

    await Future<void>.delayed(Duration.zero);
    expect(actions.length, 3);
    expect(actions[0].approvalId, 'req_1');
    expect(actions[0].decision, ApprovalDecision.allowOnce);
    expect(actions[0].timedOut, isFalse);
    expect(actions[1].approvalId, 'req_2');
    expect(actions[1].decision, ApprovalDecision.deny);
    expect(actions[1].timedOut, isTrue);
    expect(actions[2].approvalId, isNull);
    expect(actions[2].decision, ApprovalDecision.deny);
  });

  test('bindController syncs pending approvals and routes Allow/Deny/Stop to controller', () async {
    final recorded = <MethodCall>[];
    messenger.setMockMethodCallHandler(channel, (call) async {
      recorded.add(call);
      return true;
    });

    final controller = _RecordingDeviceControlController(
      attachedConversationIds: {'c_1'},
      pendingApprovals: [
        PendingDeviceApproval(
          id: 'appr_1',
          conversationId: 'c_1',
          tool: 'app_install',
          summary: 'Install build.apk',
          expiresAt: DateTime.now().toUtc().add(const Duration(seconds: 90)),
        ),
        PendingDeviceApproval(
          id: 'appr_2',
          conversationId: 'c_1',
          tool: 'shell_exec',
          summary: 'rm -rf /tmp/x',
          expiresAt: DateTime.now().toUtc().add(const Duration(seconds: 120)),
        ),
      ],
    );

    final host = AndroidDeviceHost(channel: channel, isAndroid: true);
    addTearDown(host.dispose);
    host.bindController(controller);

    await Future<void>.delayed(Duration.zero);
    final updateCalls =
        recorded.where((c) => c.method == 'updateForeground').toList();
    expect(updateCalls.length, 1);
    final args = updateCalls.single.arguments as Map;
    expect(args['pendingApprovals'], 2);
    expect(args['approvalId'], 'appr_1');
    expect(args['approvalTitle'], 'app_install');
    expect(args['approvalSummary'], 'Install build.apk');
    expect(args['approvalTimeoutMs'], inInclusiveRange(1000, 90000));

    const codec = StandardMethodCodec();
    await messenger.handlePlatformMessage(
      channel.name,
      codec.encodeMethodCall(
        const MethodCall('onApprovalAction', {
          'approvalId': 'appr_1',
          'decision': 'allow',
        }),
      ),
      (_) {},
    );
    await Future<void>.delayed(Duration.zero);
    expect(controller.resolved.length, 1);
    expect(controller.resolved.first.id, 'appr_1');
    expect(controller.resolved.first.decision, ApprovalDecision.allowOnce);

    // Fallback to first pending approval when notification omits approvalId (e.g. timeout Deny)
    await messenger.handlePlatformMessage(
      channel.name,
      codec.encodeMethodCall(
        const MethodCall('onApprovalAction', {
          'decision': 'deny',
          'timedOut': true,
        }),
      ),
      (_) {},
    );
    await Future<void>.delayed(Duration.zero);
    expect(controller.resolved.length, 2);
    expect(controller.resolved.last.id, 'appr_2');
    expect(controller.resolved.last.decision, ApprovalDecision.deny);

    // Notification Stop calls controller.stopAll()
    await messenger.handlePlatformMessage(
      channel.name,
      codec.encodeMethodCall(
        const MethodCall('onNotificationAction', {'action': 'stop'}),
      ),
      (_) {},
    );
    await Future<void>.delayed(Duration.zero);
    expect(controller.stopAllCalls, 1);

    // onAppResumed and onCapabilitiesChanged trigger controller.refreshCapabilities()
    await messenger.handlePlatformMessage(
      channel.name,
      codec.encodeMethodCall(const MethodCall('onAppResumed')),
      (_) {},
    );
    await messenger.handlePlatformMessage(
      channel.name,
      codec.encodeMethodCall(const MethodCall('onCapabilitiesChanged')),
      (_) {},
    );
    await Future<void>.delayed(Duration.zero);
    expect(controller.refreshCapabilitiesCalls, 2);
  });

  test('showPermissionPrompt and showPermissionSummary forward to channel', () async {
    final recorded = <MethodCall>[];
    messenger.setMockMethodCallHandler(channel, (call) async {
      recorded.add(call);
      if (call.method == 'showPermissionPrompt') {
        return true;
      }
      return null;
    });

    final host = AndroidDeviceHost(channel: channel, isAndroid: true);
    addTearDown(host.dispose);

    final accepted = await host.showPermissionPrompt(
      capability: 'accessibility',
      title: 'Enable Accessibility',
      message: 'Allow taps and UI tree.',
      positiveLabel: 'Open Settings',
      negativeLabel: 'Skip',
    );
    expect(accepted, isTrue);

    await host.showPermissionSummary(
      title: 'Remote control active',
      message: 'Screen capture is off.',
      buttonLabel: 'OK',
    );
    await host.dismissPermissionDialog();

    expect(recorded.map((c) => c.method).toList(), [
      'showPermissionPrompt',
      'showPermissionSummary',
      'dismissPermissionDialog',
    ]);
    expect(recorded[0].arguments, {
      'capability': 'accessibility',
      'title': 'Enable Accessibility',
      'message': 'Allow taps and UI tree.',
      'positiveLabel': 'Open Settings',
      'negativeLabel': 'Skip',
    });
    expect(recorded[1].arguments, {
      'title': 'Remote control active',
      'message': 'Screen capture is off.',
      'buttonLabel': 'OK',
    });
  });
}
