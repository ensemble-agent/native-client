import 'package:ensemble_client/services/device/android_device_host.dart';
import 'package:ensemble_client/services/device/device_executor.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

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
    expect(await host.notificationActions.isEmpty, isTrue);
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
}
