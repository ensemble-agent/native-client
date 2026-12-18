import 'dart:async';

import 'package:ensemble_client/models/device_protocol.dart';
import 'package:ensemble_client/services/device/android_device_host.dart';
import 'package:ensemble_client/services/device/android_permission_flow.dart';
import 'package:ensemble_client/services/device/device_executor.dart';
import 'package:ensemble_client/services/storage_service.dart';
import 'package:ensemble_client/state/device_control_controller.dart';
import 'package:ensemble_client/state/device_control_controller_impl.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _ScriptedAndroidExecutor implements DeviceExecutor {
  _ScriptedAndroidExecutor({
    required Map<DeviceCapability, CapabilityStatus> statuses,
    this.onRequest,
  }) : _statuses = Map<DeviceCapability, CapabilityStatus>.from(statuses);

  final Map<DeviceCapability, CapabilityStatus> _statuses;
  final Future<void> Function(
    DeviceCapability capability,
    Map<DeviceCapability, CapabilityStatus> statuses,
  )? onRequest;
  final List<DeviceCapability> requested = <DeviceCapability>[];

  @override
  Set<String> get supportedTools => const <String>{
        'device_info',
        'shell_exec',
        'fs_read',
        'screen_capture',
        'input_click',
        'ui_tree',
        'app_launch',
        'app_install',
      };

  @override
  Future<CapabilityStatus> capabilityStatus(DeviceCapability c) async {
    return _statuses[c] ??
        const CapabilityStatus(CapabilityState.unsupported);
  }

  @override
  Future<void> requestCapability(DeviceCapability c) async {
    requested.add(c);
    if (onRequest != null) {
      await onRequest!(c, _statuses);
    }
  }

  @override
  Future<DeviceToolResult> execute(
    DeviceToolCall call,
    ExecutionContext ctx,
  ) async {
    return DeviceToolResult.text('ok');
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    FlutterSecureStorage.setMockInitialValues({});
  });

  group('AndroidPermissionFlow state machine', () {
    test('prompts missing permissions in exact sequence and explains each', () async {
      var notifStatus = const CapabilityStatus(
        CapabilityState.missing,
        'Grant notifications',
      );
      final capStatuses = <DeviceCapability, CapabilityStatus>{
        DeviceCapability.info: const CapabilityStatus(CapabilityState.granted),
        DeviceCapability.shell: const CapabilityStatus(CapabilityState.granted),
        DeviceCapability.files: const CapabilityStatus(CapabilityState.granted),
        DeviceCapability.screen: const CapabilityStatus(CapabilityState.missing),
        DeviceCapability.input: const CapabilityStatus(
          CapabilityState.missing,
          'Enable Accessibility. On Android 13+, Allow restricted settings first.',
        ),
        DeviceCapability.uiTree: const CapabilityStatus(
          CapabilityState.missing,
          'Enable Accessibility.',
        ),
        DeviceCapability.apps: const CapabilityStatus(CapabilityState.missing),
      };

      final events = <String>[];
      final prompts = <AndroidPermissionPrompt>[];
      final summaries = <(String, String)>[];

      final flow = AndroidPermissionFlow(
        readNotificationStatus: () async => notifStatus,
        requestNotificationPermission: () async {
          events.add('request:notifications');
          notifStatus = const CapabilityStatus(CapabilityState.granted);
          return true;
        },
        readCapabilityStatus: (cap) async =>
            capStatuses[cap] ??
            const CapabilityStatus(CapabilityState.unsupported),
        requestCapabilityPermission: (cap) async {
          events.add('request:${cap.wire}');
          if (cap == DeviceCapability.screen) {
            capStatuses[DeviceCapability.screen] =
                const CapabilityStatus(CapabilityState.granted);
          } else if (cap == DeviceCapability.input ||
              cap == DeviceCapability.uiTree) {
            capStatuses[DeviceCapability.input] =
                const CapabilityStatus(CapabilityState.granted);
            capStatuses[DeviceCapability.uiTree] =
                const CapabilityStatus(CapabilityState.granted);
          } else if (cap == DeviceCapability.apps) {
            capStatuses[DeviceCapability.apps] =
                const CapabilityStatus(CapabilityState.granted);
          }
        },
        presentPrompt: (prompt) async {
          prompts.add(prompt);
          events.add('prompt:${prompt.step.name}');
          return true;
        },
        presentSummary: (title, message) async {
          summaries.add((title, message));
        },
      );

      final result = await flow.run(DeviceControlSettings.defaults('Pixel'));

      expect(
        result.promptedSteps,
        [
          AndroidPermissionStep.notifications,
          AndroidPermissionStep.screen,
          AndroidPermissionStep.accessibility,
          AndroidPermissionStep.installApps,
        ],
      );
      expect(events, [
        'prompt:notifications',
        'request:notifications',
        'prompt:screen',
        'request:screen',
        'prompt:accessibility',
        'request:input',
        'prompt:installApps',
        'request:apps',
      ]);
      expect(prompts[0].message, contains('notification'));
      expect(prompts[1].message, contains('each session'));
      expect(prompts[2].message, contains('Allow restricted settings'));
      expect(prompts[3].message, contains('APK'));
      expect(result.hasMissingPermissions, isFalse);
      expect(summaries, isEmpty);
    });

    test('skips disabled or already-granted permissions and lists only missing enabled ones when denied', () async {
      const notifStatus = CapabilityStatus(CapabilityState.missing);
      final capStatuses = <DeviceCapability, CapabilityStatus>{
        DeviceCapability.info: const CapabilityStatus(CapabilityState.granted),
        DeviceCapability.shell: const CapabilityStatus(CapabilityState.granted),
        DeviceCapability.files: const CapabilityStatus(CapabilityState.granted),
        DeviceCapability.screen: const CapabilityStatus(CapabilityState.missing),
        DeviceCapability.input: const CapabilityStatus(CapabilityState.missing),
        DeviceCapability.uiTree: const CapabilityStatus(CapabilityState.missing),
        DeviceCapability.apps: const CapabilityStatus(CapabilityState.missing),
      };

      final summaries = <(String, String)>[];
      final flow = AndroidPermissionFlow(
        readNotificationStatus: () async => notifStatus,
        requestNotificationPermission: () async => false,
        readCapabilityStatus: (cap) async =>
            capStatuses[cap] ??
            const CapabilityStatus(CapabilityState.unsupported),
        requestCapabilityPermission: (cap) async {
          // User enables Accessibility in settings, which also satisfies
          // screen screenshot fallback on Android 11+.
          if (cap == DeviceCapability.input || cap == DeviceCapability.uiTree) {
            capStatuses[DeviceCapability.input] =
                const CapabilityStatus(CapabilityState.granted);
            capStatuses[DeviceCapability.uiTree] =
                const CapabilityStatus(CapabilityState.granted);
            capStatuses[DeviceCapability.screen] = const CapabilityStatus(
              CapabilityState.granted,
              'Using Accessibility screenshot fallback (Android 11+).',
            );
          }
        },
        presentPrompt: (prompt) async {
          // Skip notifications and screen; open settings for accessibility.
          return prompt.step == AndroidPermissionStep.accessibility;
        },
        presentSummary: (title, message) async {
          summaries.add((title, message));
        },
      );

      final caps =
          Map<DeviceCapability, bool>.from(DeviceControlSettings.defaults('P').capabilityEnabled)
            ..[DeviceCapability.apps] = false; // disabled in settings
      final settings = DeviceControlSettings.defaults('P').copyWith(
        enabled: true,
        capabilityEnabled: caps,
      );

      final result = await flow.run(settings);

      // apps is disabled so it must NOT be prompted or listed as missing.
      expect(result.promptedSteps, [
        AndroidPermissionStep.notifications,
        AndroidPermissionStep.screen,
        AndroidPermissionStep.accessibility,
      ]);
      expect(result.acceptedPromptSteps, {AndroidPermissionStep.accessibility});
      // Screen is satisfied by Accessibility fallback so only notifications is off.
      expect(result.missingLabels, ['Notifications (status & approval prompts)']);
      expect(summaries.length, 1);
      expect(summaries.single.$2, contains('Notifications'));
      expect(summaries.single.$2, isNot(contains('Screen capture')));
      expect(summaries.single.$2, isNot(contains('Install unknown apps')));
    });

    test('accessibility step asks once for uiTree-only and formats missing labels accurately', () async {
      final capStatuses = <DeviceCapability, CapabilityStatus>{
        DeviceCapability.info: const CapabilityStatus(CapabilityState.granted),
        DeviceCapability.shell: const CapabilityStatus(CapabilityState.granted),
        DeviceCapability.files: const CapabilityStatus(CapabilityState.granted),
        DeviceCapability.screen: const CapabilityStatus(CapabilityState.missing),
        DeviceCapability.input: const CapabilityStatus(CapabilityState.missing),
        DeviceCapability.uiTree: const CapabilityStatus(CapabilityState.missing),
        DeviceCapability.apps: const CapabilityStatus(CapabilityState.missing),
      };

      final requestedCaps = <DeviceCapability>[];
      final flow = AndroidPermissionFlow(
        readNotificationStatus: () async =>
            const CapabilityStatus(CapabilityState.granted),
        requestNotificationPermission: () async => true,
        readCapabilityStatus: (cap) async => capStatuses[cap]!,
        requestCapabilityPermission: (cap) async {
          requestedCaps.add(cap);
        },
        presentPrompt: (_) async => false,
        presentSummary: (_, _) async {},
      );

      final caps =
          Map<DeviceCapability, bool>.from(DeviceControlSettings.defaults('P').capabilityEnabled)
            ..[DeviceCapability.input] = false;
      final settings = DeviceControlSettings.defaults('P').copyWith(
        enabled: true,
        capabilityEnabled: caps,
      );

      final result = await flow.run(settings, showSummary: false);
      expect(requestedCaps, isEmpty);
      expect(result.promptedSteps, [
        AndroidPermissionStep.screen,
        AndroidPermissionStep.accessibility,
        AndroidPermissionStep.installApps,
      ]);
      expect(result.missingLabels, [
        'Screen capture',
        'UI tree (Accessibility)',
        'Install unknown apps',
      ]);
    });
  });

  group('DeviceControlControllerImpl Android attach & resume integration', () {
    const channel = MethodChannel('test.ensemble.device/perm_flow_ctrl');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

    tearDown(() {
      messenger.setMockMethodCallHandler(channel, null);
    });

    test('setAttached runs permission flow, still attaches on partial denial, and re-registers on resume', () async {
      var notifGranted = false;
      var screenGranted = false;
      var accessibilityGranted = false;
      var appsGranted = false;

      final methodCalls = <MethodCall>[];
      messenger.setMockMethodCallHandler(channel, (call) async {
        methodCalls.add(call);
        switch (call.method) {
          case 'capabilityStatus':
            final cap = (call.arguments as Map)['capability'];
            return switch (cap) {
              'notifications' => {
                  'state': notifGranted ? 'granted' : 'missing',
                  'hint': null,
                },
              'screen' => {
                  'state': screenGranted ? 'granted' : 'missing',
                  'hint': null,
                },
              'input' || 'uiTree' => {
                  'state': accessibilityGranted ? 'granted' : 'missing',
                  'hint': 'Enable Accessibility',
                },
              'apps' => {
                  'state': appsGranted ? 'granted' : 'missing',
                  'hint': null,
                },
              _ => {'state': 'unsupported'},
            };
          case 'showPermissionPrompt':
            final cap = (call.arguments as Map)['capability'];
            // Accept notifications and screen; skip accessibility and apps.
            return cap == 'notifications' || cap == 'screen';
          case 'requestCapability':
            final cap = (call.arguments as Map)['capability'];
            if (cap == 'notifications') {
              notifGranted = true;
              return true;
            }
            if (cap == 'screen') {
              screenGranted = true;
              return true;
            }
            return false;
          case 'showPermissionSummary':
            return true;
          default:
            return true;
        }
      });

      final host = AndroidDeviceHost(channel: channel, isAndroid: true);
      addTearDown(host.dispose);

      final executor = _ScriptedAndroidExecutor(
        statuses: {
          DeviceCapability.info: const CapabilityStatus(CapabilityState.granted),
          DeviceCapability.shell: const CapabilityStatus(CapabilityState.granted),
          DeviceCapability.files: const CapabilityStatus(CapabilityState.granted),
          DeviceCapability.screen: const CapabilityStatus(CapabilityState.missing),
          DeviceCapability.input: const CapabilityStatus(CapabilityState.missing),
          DeviceCapability.uiTree: const CapabilityStatus(CapabilityState.missing),
          DeviceCapability.apps: const CapabilityStatus(CapabilityState.missing),
        },
        onRequest: (cap, statuses) async {
          if (cap == DeviceCapability.screen) {
            screenGranted = true;
            statuses[DeviceCapability.screen] =
                const CapabilityStatus(CapabilityState.granted);
          }
        },
      );

      final sent = <Map<String, dynamic>>[];
      final storage = await StorageService.create();
      final controller = DeviceControlControllerImpl(
        storage: storage,
        sendWs: sent.add,
        isWsConnected: () => true,
        serverOriginProvider: () => Uri.parse('https://ensemble.example.com'),
        sessionCookieProvider: () => 'sid=abc',
        executor: executor,
        platformOverride: DevicePlatform.android,
        supportedOverride: true,
        androidDeviceHost: host,
      );
      addTearDown(controller.dispose);
      host.bindController(controller);

      await controller.setUser('u_1');
      await controller.updateSettings(controller.settings.copyWith(enabled: true));
      sent.clear();

      await controller.setAttached('c_1', true);

      // Still attaches with available capabilities even though accessibility & apps were skipped.
      expect(controller.isAttached('c_1'), isTrue);
      expect(
        sent.map((m) => m['type']).toList(),
        ['device_register', 'device_attach'],
      );
      final reg = sent.first;
      expect(reg['capabilities']['screen'], isTrue);
      expect(reg['capabilities']['input'], isFalse);
      expect(reg['capabilities']['uiTree'], isFalse);
      expect(reg['capabilities']['apps'], isFalse);

      final summaryCalls =
          methodCalls.where((c) => c.method == 'showPermissionSummary').toList();
      expect(summaryCalls.length, 1);
      final summaryMsg =
          (summaryCalls.single.arguments as Map)['message'] as String;
      expect(summaryMsg, contains('Input & UI tree (Accessibility)'));
      expect(summaryMsg, contains('Install unknown apps'));

      // Simulate user granting Accessibility in system settings and returning to app.
      sent.clear();
      accessibilityGranted = true;
      executor._statuses[DeviceCapability.input] =
          const CapabilityStatus(CapabilityState.granted);
      executor._statuses[DeviceCapability.uiTree] =
          const CapabilityStatus(CapabilityState.granted);

      const codec = StandardMethodCodec();
      await messenger.handlePlatformMessage(
        channel.name,
        codec.encodeMethodCall(const MethodCall('onAppResumed')),
        (_) {},
      );
      await Future<void>.delayed(const Duration(milliseconds: 20));

      expect(sent.length, 1);
      expect(sent.single['type'], 'device_register');
      expect(sent.single['capabilities']['input'], isTrue);
      expect(sent.single['capabilities']['uiTree'], isTrue);

      // Also verify WidgetsBinding app resume re-checks and re-registers on change.
      sent.clear();
      appsGranted = true;
      executor._statuses[DeviceCapability.apps] =
          const CapabilityStatus(CapabilityState.granted);
      TestWidgetsFlutterBinding.instance
          .handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await Future<void>.delayed(const Duration(milliseconds: 20));

      expect(sent.length, 1);
      expect(sent.single['type'], 'device_register');
      expect(sent.single['capabilities']['apps'], isTrue);
    });

    test('concurrent setAttached calls coalesce permission flow and stopAll cancels pending attach', () async {
      final promptCompleter = Completer<bool>();
      var promptCalls = 0;

      final flow = AndroidPermissionFlow(
        readNotificationStatus: () async =>
            const CapabilityStatus(CapabilityState.missing),
        requestNotificationPermission: () async => true,
        readCapabilityStatus: (_) async =>
            const CapabilityStatus(CapabilityState.granted),
        requestCapabilityPermission: (_) async {},
        presentPrompt: (_) {
          promptCalls++;
          return promptCompleter.future;
        },
        presentSummary: (_, _) async {},
      );

      final sent = <Map<String, dynamic>>[];
      final storage = await StorageService.create();
      final controller = DeviceControlControllerImpl(
        storage: storage,
        sendWs: sent.add,
        isWsConnected: () => true,
        serverOriginProvider: () => Uri.parse('https://ensemble.example.com'),
        sessionCookieProvider: () => null,
        executor: _ScriptedAndroidExecutor(
          statuses: {
            for (final c in DeviceCapability.values)
              c: const CapabilityStatus(CapabilityState.granted),
          },
        ),
        platformOverride: DevicePlatform.android,
        supportedOverride: true,
        androidPermissionFlow: flow,
      );
      addTearDown(controller.dispose);

      await controller.setUser('u_1');
      await controller.updateSettings(controller.settings.copyWith(enabled: true));
      sent.clear();

      final f1 = controller.setAttached('c_1', true);
      final f2 = controller.setAttached('c_1', true);
      await Future<void>.delayed(Duration.zero);
      expect(promptCalls, 1);

      promptCompleter.complete(true);
      await Future.wait([f1, f2]);
      expect(controller.isAttached('c_1'), isTrue);
      expect(
        sent.where((m) => m['type'] == 'device_attach').length,
        1,
      );

      // Now test stopAll cancelling an in-flight attach on another chat.
      final promptCompleter2 = Completer<bool>();
      final flow2 = AndroidPermissionFlow(
        readNotificationStatus: () async =>
            const CapabilityStatus(CapabilityState.missing),
        requestNotificationPermission: () async => true,
        readCapabilityStatus: (_) async =>
            const CapabilityStatus(CapabilityState.granted),
        requestCapabilityPermission: (_) async {},
        presentPrompt: (_) => promptCompleter2.future,
        presentSummary: (_, _) async {},
      );
      final controller2 = DeviceControlControllerImpl(
        storage: storage,
        sendWs: sent.add,
        isWsConnected: () => true,
        serverOriginProvider: () => Uri.parse('https://ensemble.example.com'),
        sessionCookieProvider: () => null,
        executor: _ScriptedAndroidExecutor(
          statuses: {
            for (final c in DeviceCapability.values)
              c: const CapabilityStatus(CapabilityState.granted),
          },
        ),
        platformOverride: DevicePlatform.android,
        supportedOverride: true,
        androidPermissionFlow: flow2,
      );
      addTearDown(controller2.dispose);
      await controller2.setUser('u_1');
      await controller2.updateSettings(controller2.settings.copyWith(enabled: true));

      final attachFuture = controller2.setAttached('c_2', true);
      await Future<void>.delayed(Duration.zero);
      await controller2.stopAll();
      promptCompleter2.complete(true);
      await attachFuture;

      expect(controller2.isAttached('c_2'), isFalse);
    });

    test('concurrent attaches show summary once and setAttached(false) cancels in-flight attach', () async {
      final promptCompleter = Completer<bool>();
      var summaryCalls = 0;

      final flow = AndroidPermissionFlow(
        readNotificationStatus: () async =>
            const CapabilityStatus(CapabilityState.missing),
        requestNotificationPermission: () async => false,
        readCapabilityStatus: (_) async =>
            const CapabilityStatus(CapabilityState.granted),
        requestCapabilityPermission: (_) async {},
        presentPrompt: (_) => promptCompleter.future,
        presentSummary: (_, _) async {
          summaryCalls++;
        },
      );

      final sent = <Map<String, dynamic>>[];
      final storage = await StorageService.create();
      final controller = DeviceControlControllerImpl(
        storage: storage,
        sendWs: sent.add,
        isWsConnected: () => true,
        serverOriginProvider: () => Uri.parse('https://ensemble.example.com'),
        sessionCookieProvider: () => null,
        executor: _ScriptedAndroidExecutor(
          statuses: {
            for (final c in DeviceCapability.values)
              c: const CapabilityStatus(CapabilityState.granted),
          },
        ),
        platformOverride: DevicePlatform.android,
        supportedOverride: true,
        androidPermissionFlow: flow,
      );
      addTearDown(controller.dispose);

      await controller.setUser('u_1');
      await controller.updateSettings(controller.settings.copyWith(enabled: true));
      sent.clear();

      final f1 = controller.setAttached('c_1', true);
      final f2 = controller.setAttached('c_2', true);
      await Future<void>.delayed(Duration.zero);

      // Detach c_1 before the permission prompt finishes.
      await controller.setAttached('c_1', false);

      promptCompleter.complete(false);
      await Future.wait([f1, f2]);

      expect(controller.isAttached('c_1'), isFalse);
      expect(controller.isAttached('c_2'), isTrue);
      expect(
        sent.where((m) => m['type'] == 'device_attach').map((m) => m['conversationId']).toList(),
        ['c_2'],
      );
      expect(summaryCalls, 1);
    });

    test('setAttached(false) mid-flow cancels pending flow with no events after detach and dismisses native dialog', () async {
      final firstPromptCompleter = Completer<bool>();
      final eventsAfterDetach = <String>[];
      var detached = false;
      var promptCalls = 0;

      final methodCalls = <MethodCall>[];
      messenger.setMockMethodCallHandler(channel, (call) async {
        methodCalls.add(call);
        return true;
      });
      final host = AndroidDeviceHost(channel: channel, isAndroid: true);
      addTearDown(host.dispose);

      final flow = AndroidPermissionFlow(
        readNotificationStatus: () async =>
            const CapabilityStatus(CapabilityState.missing),
        requestNotificationPermission: () async {
          if (detached) eventsAfterDetach.add('request:notifications');
          return true;
        },
        readCapabilityStatus: (_) async =>
            const CapabilityStatus(CapabilityState.missing),
        requestCapabilityPermission: (cap) async {
          if (detached) eventsAfterDetach.add('request:${cap.wire}');
        },
        presentPrompt: (prompt) {
          promptCalls++;
          if (promptCalls == 1) {
            return firstPromptCompleter.future;
          }
          if (detached) eventsAfterDetach.add('prompt:${prompt.step.name}');
          return Future<bool>.value(true);
        },
        presentSummary: (_, _) async {
          if (detached) eventsAfterDetach.add('summary');
        },
      );

      final sent = <Map<String, dynamic>>[];
      final storage = await StorageService.create();
      final controller = DeviceControlControllerImpl(
        storage: storage,
        sendWs: sent.add,
        isWsConnected: () => true,
        serverOriginProvider: () => Uri.parse('https://ensemble.example.com'),
        sessionCookieProvider: () => null,
        executor: _ScriptedAndroidExecutor(
          statuses: {
            for (final c in DeviceCapability.values)
              c: const CapabilityStatus(CapabilityState.missing),
          },
        ),
        platformOverride: DevicePlatform.android,
        supportedOverride: true,
        androidDeviceHost: host,
        androidPermissionFlow: flow,
      );
      addTearDown(controller.dispose);

      await controller.setUser('u_1');
      await controller.updateSettings(controller.settings.copyWith(enabled: true));
      sent.clear();
      methodCalls.clear();

      final attachFuture = controller.setAttached('c_1', true);
      await Future<void>.delayed(Duration.zero);
      expect(promptCalls, 1);

      detached = true;
      await controller.setAttached('c_1', false);
      await attachFuture;

      expect(
        methodCalls.where((c) => c.method == 'dismissPermissionDialog').length,
        1,
      );
      expect(controller.isAttached('c_1'), isFalse);

      // Even if the pending prompt later resolves accepted, the cancelled flow
      // must stop immediately without requesting or prompting further.
      firstPromptCompleter.complete(true);
      await Future<void>.delayed(const Duration(milliseconds: 20));

      expect(eventsAfterDetach, isEmpty);
      expect(controller.isAttached('c_1'), isFalse);
      expect(sent.where((m) => m['type'] == 'device_attach'), isEmpty);
    });

    test('toggle off/on while prompt is pending starts a fresh flow and never reuses cancelled flow future', () async {
      final firstFlowPrompt = Completer<bool>();
      final secondFlowPrompt = Completer<bool>();
      var promptCalls = 0;
      var requestCalls = 0;

      final methodCalls = <MethodCall>[];
      messenger.setMockMethodCallHandler(channel, (call) async {
        methodCalls.add(call);
        return true;
      });
      final host = AndroidDeviceHost(channel: channel, isAndroid: true);
      addTearDown(host.dispose);

      var notifGranted = false;
      final flow = AndroidPermissionFlow(
        readNotificationStatus: () async => notifGranted
            ? const CapabilityStatus(CapabilityState.granted)
            : const CapabilityStatus(CapabilityState.missing),
        requestNotificationPermission: () async {
          requestCalls++;
          notifGranted = true;
          return true;
        },
        readCapabilityStatus: (_) async =>
            const CapabilityStatus(CapabilityState.granted),
        requestCapabilityPermission: (_) async {},
        presentPrompt: (_) {
          promptCalls++;
          return promptCalls == 1
              ? firstFlowPrompt.future
              : secondFlowPrompt.future;
        },
        presentSummary: (_, _) async {},
      );

      final sent = <Map<String, dynamic>>[];
      final storage = await StorageService.create();
      final controller = DeviceControlControllerImpl(
        storage: storage,
        sendWs: sent.add,
        isWsConnected: () => true,
        serverOriginProvider: () => Uri.parse('https://ensemble.example.com'),
        sessionCookieProvider: () => null,
        executor: _ScriptedAndroidExecutor(
          statuses: {
            for (final c in DeviceCapability.values)
              c: const CapabilityStatus(CapabilityState.granted),
          },
        ),
        platformOverride: DevicePlatform.android,
        supportedOverride: true,
        androidDeviceHost: host,
        androidPermissionFlow: flow,
      );
      addTearDown(controller.dispose);

      await controller.setUser('u_1');
      await controller.updateSettings(controller.settings.copyWith(enabled: true));
      sent.clear();
      methodCalls.clear();

      final c1Future = controller.setAttached('c_1', true);
      await Future<void>.delayed(Duration.zero);
      expect(promptCalls, 1);

      await controller.updateSettings(controller.settings.copyWith(enabled: false));
      await c1Future;
      expect(
        methodCalls.where((c) => c.method == 'dismissPermissionDialog'),
        isNotEmpty,
      );

      await controller.updateSettings(controller.settings.copyWith(enabled: true));
      final c2Future = controller.setAttached('c_2', true);
      await Future<void>.delayed(Duration.zero);

      // Fresh flow must have prompted immediately without waiting for firstFlowPrompt.
      expect(promptCalls, 2);
      expect(controller.isAttached('c_2'), isFalse);

      // Complete the second flow while the old firstFlowPrompt is still unresolved.
      secondFlowPrompt.complete(true);
      await c2Future;

      expect(requestCalls, 1);
      expect(controller.isAttached('c_1'), isFalse);
      expect(controller.isAttached('c_2'), isTrue);
      expect(
        sent.where((m) => m['type'] == 'device_attach').map((m) => m['conversationId']).toList(),
        ['c_2'],
      );

      // Resolving the abandoned first prompt later must have no effect.
      firstFlowPrompt.complete(true);
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(promptCalls, 2);
      expect(requestCalls, 1);
      expect(controller.isAttached('c_1'), isFalse);
      expect(controller.isAttached('c_2'), isTrue);
    });
  });
}
