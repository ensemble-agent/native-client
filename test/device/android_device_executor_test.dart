import 'dart:async';
import 'dart:convert';

import 'package:ensemble_client/models/device_protocol.dart';
import 'package:ensemble_client/services/device/android_device_executor.dart';
import 'package:ensemble_client/services/device/device_executor.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const channel = MethodChannel('test.ensemble.device/executor');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

  ExecutionContext makeCtx({CancellationToken? cancel}) => ExecutionContext(
        onOutput: (_, _) {},
        cancel: cancel ?? CancellationToken(),
        serverOrigin: Uri.parse('https://ensemble.local'),
      );

  DeviceToolCall makeCall(
    String tool, [
    Map<String, dynamic> args = const <String, dynamic>{},
    int timeoutMs = 120000,
  ]) =>
      DeviceToolCall(
        requestId: 'req_1',
        deviceId: 'dev_1',
        conversationId: 'c_1',
        tool: tool,
        args: args,
        timeoutMs: timeoutMs,
      );

  tearDown(() {
    messenger.setMockMethodCallHandler(channel, null);
  });

  test('non-Android executor stays inert', () async {
    final executor = AndroidDeviceExecutor(channel: channel, isAndroid: false);
    expect(executor.supportedTools, isEmpty);
    expect(
      (await executor.capabilityStatus(DeviceCapability.screen)).state,
      CapabilityState.unsupported,
    );
    await executor.requestCapability(DeviceCapability.input);
    final res = await executor.execute(makeCall('screen_capture'), makeCtx());
    expect(res.ok, isFalse);
    expect(res.error?.code, DeviceErrorCode.notSupported);
  });

  test('supportedTools exposes Android screen, input, uiTree, and apps tools', () {
    final executor = AndroidDeviceExecutor(channel: channel, isAndroid: true);
    expect(
      executor.supportedTools,
      {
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

  test('capabilityStatus and requestCapability map channel responses', () async {
    final recorded = <MethodCall>[];
    messenger.setMockMethodCallHandler(channel, (call) async {
      recorded.add(call);
      if (call.method == 'capabilityStatus') {
        final cap = (call.arguments as Map)['capability'];
        return switch (cap) {
          'screen' => {'state': 'granted', 'hint': null},
          'input' => {
              'state': 'missing',
              'hint': 'Allow restricted settings first.',
            },
          'uiTree' => {'state': 'missing', 'hint': 'Enable Accessibility'},
          'apps' => {'state': 'granted', 'hint': null},
          _ => {'state': 'unsupported'},
        };
      }
      if (call.method == 'requestCapability') {
        return true;
      }
      return null;
    });

    final executor = AndroidDeviceExecutor(channel: channel, isAndroid: true);

    final screen = await executor.capabilityStatus(DeviceCapability.screen);
    expect(screen.state, CapabilityState.granted);

    final input = await executor.capabilityStatus(DeviceCapability.input);
    expect(input.state, CapabilityState.missing);
    expect(input.hint, 'Allow restricted settings first.');

    final shell = await executor.capabilityStatus(DeviceCapability.shell);
    expect(shell.state, CapabilityState.unsupported);

    await executor.requestCapability(DeviceCapability.apps);
    await executor.requestCapability(DeviceCapability.files);

    expect(
      recorded
          .where((c) => c.method == 'requestCapability')
          .map((c) => (c.arguments as Map)['capability'])
          .toList(),
      ['apps'],
    );
  });

  test('screen_capture encodes JPEG and updates coordinate scaling for input and ui_tree', () async {
    final recorded = <MethodCall>[];
    final fakeJpeg = Uint8List.fromList([0xFF, 0xD8, 0xFF, 0xD9]);
    final fakeTree = {
      'id': 'n_1_0',
      'class': 'android.widget.FrameLayout',
      'text': null,
      'desc': null,
      'resourceId': null,
      'bounds': [0, 0, 1080, 2400],
      'clickable': false,
      'editable': false,
      'scrollable': false,
      'children': [
        {
          'id': 'n_1_1',
          'class': 'android.widget.Button',
          'text': 'Continue',
          'desc': null,
          'resourceId': 'dev.ensemble:id/btn',
          'bounds': [200, 400, 600, 800],
          'clickable': true,
          'editable': false,
          'scrollable': false,
          'children': [],
        },
      ],
    };

    messenger.setMockMethodCallHandler(channel, (call) async {
      recorded.add(call);
      switch (call.method) {
        case 'screen_capture':
          return {
            'bytes': fakeJpeg,
            'width': 540,
            'height': 1200,
            'screenWidth': 1080,
            'screenHeight': 2400,
            'scale': 0.5,
            'display': 0,
            'mimeType': 'image/jpeg',
          };
        case 'ui_tree':
          return {'json': jsonEncode(fakeTree)};
        default:
          return true;
      }
    });

    final executor = AndroidDeviceExecutor(channel: channel, isAndroid: true);

    final captureRes = await executor.execute(
      makeCall('screen_capture', {'display': 0, 'maxWidth': 540}),
      makeCtx(),
    );
    expect(captureRes.ok, isTrue);
    expect(captureRes.content.single.isImage, isTrue);
    expect(captureRes.content.single.mimeType, 'image/jpeg');
    expect(captureRes.content.single.data, base64Encode(fakeJpeg));
    expect(captureRes.meta, {
      'width': 540,
      'height': 1200,
      'scale': 0.5,
      'display': 0,
    });

    final clickRes = await executor.execute(
      makeCall('input_click', {'x': 100, 'y': 250, 'button': 'left', 'count': 2}),
      makeCtx(),
    );
    expect(clickRes.ok, isTrue);

    final dragRes = await executor.execute(
      makeCall('input_drag', {
        'x1': 50,
        'y1': 100,
        'x2': 150,
        'y2': 300,
        'durationMs': 450,
      }),
      makeCtx(),
    );
    expect(dragRes.ok, isTrue);

    final scrollRes = await executor.execute(
      makeCall('input_scroll', {'x': 100, 'y': 200, 'dx': 25, 'dy': 50}),
      makeCtx(),
    );
    expect(scrollRes.ok, isTrue);

    final treeRes = await executor.execute(
      makeCall('ui_tree', {'maxDepth': 10, 'packageName': 'dev.ensemble.app'}),
      makeCtx(),
    );
    expect(treeRes.ok, isTrue);
    final scaledTree =
        jsonDecode(treeRes.content.single.text!) as Map<String, dynamic>;
    expect(scaledTree['bounds'], [0, 0, 540, 1200]);
    final child = (scaledTree['children'] as List).single as Map<String, dynamic>;
    expect(child['bounds'], [100, 200, 300, 400]);

    final clickCall = recorded.firstWhere((c) => c.method == 'input_click');
    expect(clickCall.arguments, {
      'x': 200.0,
      'y': 500.0,
      'button': 'left',
      'count': 2,
    });

    final dragCall = recorded.firstWhere((c) => c.method == 'input_drag');
    expect(dragCall.arguments, {
      'x1': 100.0,
      'y1': 200.0,
      'x2': 300.0,
      'y2': 600.0,
      'durationMs': 450,
    });

    final scrollCall = recorded.firstWhere((c) => c.method == 'input_scroll');
    expect(scrollCall.arguments, {
      'x': 200.0,
      'y': 400.0,
      'dx': 50.0,
      'dy': 100.0,
    });

    final treeCall = recorded.firstWhere((c) => c.method == 'ui_tree');
    expect(treeCall.arguments, {
      'maxDepth': 10,
      'timeoutMs': 120000,
      'packageName': 'dev.ensemble.app',
    });
  });

  test('maps input_type, input_key, ui_action, app_launch, and app_install', () async {
    final recorded = <MethodCall>[];
    messenger.setMockMethodCallHandler(channel, (call) async {
      recorded.add(call);
      if (call.method == 'app_install') {
        return {'installed': true, 'packageName': 'com.example.demo'};
      }
      return true;
    });

    final executor = AndroidDeviceExecutor(channel: channel, isAndroid: true);

    expect(
      (await executor.execute(makeCall('input_type', {'text': 'hello'}), makeCtx()))
          .ok,
      isTrue,
    );
    expect(
      (await executor.execute(makeCall('input_key', {'keys': 'back'}), makeCtx()))
          .ok,
      isTrue,
    );
    expect(
      (await executor.execute(
        makeCall('ui_action', {
          'nodeId': 'n_1_2',
          'action': 'set_text',
          'text': 'abc',
        }),
        makeCtx(),
      ))
          .ok,
      isTrue,
    );
    expect(
      (await executor.execute(
        makeCall('app_launch', {'target': 'com.example.demo'}),
        makeCtx(),
      ))
          .ok,
      isTrue,
    );
    final installRes = await executor.execute(
      makeCall('app_install', {'path': '/data/local/tmp/app.apk'}, 1500),
      makeCtx(),
    );
    expect(installRes.ok, isTrue);
    expect(installRes.meta, {'packageName': 'com.example.demo'});

    expect(
      recorded.map((c) => c.method).toList(),
      ['input_type', 'input_key', 'ui_action', 'app_launch', 'app_install'],
    );
    expect(recorded.last.arguments, {
      'requestId': 'req_1',
      'path': '/data/local/tmp/app.apk',
      'timeoutMs': 1500,
    });
  });

  test('validates arguments and maps PlatformException / MissingPluginException', () async {
    final executor = AndroidDeviceExecutor(channel: channel, isAndroid: true);

    // Invalid args before invoking channel
    expect(
      (await executor.execute(makeCall('input_click', {'x': 'bad', 'y': 1}), makeCtx()))
          .error
          ?.code,
      DeviceErrorCode.invalidArgs,
    );
    expect(
      (await executor.execute(
        makeCall('ui_action', {'nodeId': 'n_1', 'action': 'set_text'}),
        makeCtx(),
      ))
          .error
          ?.code,
      DeviceErrorCode.invalidArgs,
    );
    expect(
      (await executor.execute(makeCall('app_launch', {'target': '  '}), makeCtx()))
          .error
          ?.code,
      DeviceErrorCode.invalidArgs,
    );
    expect(
      (await executor.execute(
        makeCall('screen_capture', {'display': -1}),
        makeCtx(),
      ))
          .error
          ?.code,
      DeviceErrorCode.invalidArgs,
    );
    expect(
      (await executor.execute(
        makeCall('screen_capture', {'maxWidth': 0}),
        makeCtx(),
      ))
          .error
          ?.code,
      DeviceErrorCode.invalidArgs,
    );
    expect(
      (await executor.execute(
        makeCall('input_scroll', {'x': 1, 'y': 2, 'dx': double.nan, 'dy': 3}),
        makeCtx(),
      ))
          .error
          ?.code,
      DeviceErrorCode.invalidArgs,
    );
    expect(
      (await executor.execute(
        makeCall('input_drag', {'x1': 1, 'y1': 2, 'x2': 3, 'y2': 4, 'durationMs': 0}),
        makeCtx(),
      ))
          .error
          ?.code,
      DeviceErrorCode.invalidArgs,
    );
    expect(
      (await executor.execute(makeCall('app_install', {'path': ''}), makeCtx()))
          .error
          ?.code,
      DeviceErrorCode.invalidArgs,
    );
    expect(
      (await executor.execute(
        makeCall('app_install', {'path': '/tmp/app.apk'}, 0),
        makeCtx(),
      ))
          .error
          ?.code,
      DeviceErrorCode.invalidArgs,
    );
    expect(
      (await executor.execute(makeCall('ui_tree', {}, 0), makeCtx()))
          .error
          ?.code,
      DeviceErrorCode.invalidArgs,
    );

    // MissingPluginException -> notSupported
    final missingRes = await executor.execute(
      makeCall('input_key', {'keys': 'home'}),
      makeCtx(),
    );
    expect(missingRes.ok, isFalse);
    expect(missingRes.error?.code, DeviceErrorCode.notSupported);

    // PlatformException error codes
    messenger.setMockMethodCallHandler(channel, (call) async {
      switch (call.method) {
        case 'requestCapability':
          throw PlatformException(
            code: 'execution_failed',
            message: 'Activity not active',
          );
        case 'input_key':
          throw PlatformException(
            code: 'capability_disabled',
            message: 'Accessibility disabled',
          );
        case 'app_install':
          throw PlatformException(
            code: 'denied_by_user',
            message: 'Cancelled',
          );
        case 'ui_action':
          throw PlatformException(
            code: 'unknown_code',
            message: 'Boom',
          );
        case 'app_launch':
          throw PlatformException(code: 'execution_failed');
        default:
          return null;
      }
    });

    // requestCapability swallows PlatformException cleanly
    await executor.requestCapability(DeviceCapability.screen);

    final capErr = await executor.execute(
      makeCall('input_key', {'keys': 'back'}),
      makeCtx(),
    );
    expect(capErr.error?.code, DeviceErrorCode.capabilityDisabled);
    expect(capErr.error?.message, 'Accessibility disabled');

    final deniedErr = await executor.execute(
      makeCall('app_install', {'path': '/tmp/app.apk'}),
      makeCtx(),
    );
    expect(deniedErr.error?.code, DeviceErrorCode.deniedByUser);

    final fallbackErr = await executor.execute(
      makeCall('ui_action', {'nodeId': 'n_1', 'action': 'click'}),
      makeCtx(),
    );
    expect(fallbackErr.error?.code, DeviceErrorCode.executionFailed);
    expect(fallbackErr.error?.message, 'Boom');

    final emptyMsgErr = await executor.execute(
      makeCall('app_launch', {'target': 'com.example.demo'}),
      makeCtx(),
    );
    expect(emptyMsgErr.error?.code, DeviceErrorCode.executionFailed);
    expect(emptyMsgErr.error?.message, contains('execution_failed'));
  });

  test('ui_tree truncates oversized payloads to stay within 256 KB', () async {
    final manyChildren = List.generate(
      2500,
      (i) => {
        'id': 'n_1_$i',
        'class': 'android.widget.TextView',
        'text': 'Item number $i with extra padding text to exceed 256 KB',
        'desc': null,
        'resourceId': 'dev.ensemble:id/item_$i',
        'bounds': [0, i * 10, 500, i * 10 + 10],
        'clickable': false,
        'editable': false,
        'scrollable': false,
        'children': [],
      },
    );
    final hugeTree = {
      'id': 'n_1_root',
      'class': 'android.widget.LinearLayout',
      'text': null,
      'desc': null,
      'resourceId': null,
      'bounds': [0, 0, 1080, 2400],
      'clickable': false,
      'editable': false,
      'scrollable': true,
      'children': manyChildren,
    };

    messenger.setMockMethodCallHandler(channel, (call) async {
      if (call.method == 'ui_tree') {
        return {'json': jsonEncode(hugeTree)};
      }
      return null;
    });

    final executor = AndroidDeviceExecutor(channel: channel, isAndroid: true);
    final res = await executor.execute(makeCall('ui_tree'), makeCtx());
    expect(res.ok, isTrue);
    final encoded = res.content.single.text!;
    expect(utf8.encode(encoded).length, lessThanOrEqualTo(256 * 1024));
    final decoded = jsonDecode(encoded) as Map<String, dynamic>;
    expect(decoded['truncated'], isTrue);
    expect((decoded['children'] as List).length, lessThan(manyChildren.length));
  });

  test('respects CancellationToken before and during execution', () async {
    final executor = AndroidDeviceExecutor(channel: channel, isAndroid: true);

    final preCancelled = CancellationToken()..cancel();
    final preRes = await executor.execute(
      makeCall('screen_capture'),
      makeCtx(cancel: preCancelled),
    );
    expect(preRes.ok, isFalse);
    expect(preRes.error?.code, DeviceErrorCode.cancelled);

    final neverCompletes = Completer<dynamic>();
    messenger.setMockMethodCallHandler(channel, (_) => neverCompletes.future);

    final midToken = CancellationToken();
    final pendingFuture = executor.execute(
      makeCall('screen_capture'),
      makeCtx(cancel: midToken),
    );
    midToken.cancel();
    final midRes = await pendingFuture;
    expect(midRes.ok, isFalse);
    expect(midRes.error?.code, DeviceErrorCode.cancelled);

    // Cancelling app_install mid-flight notifies native cancelTool to abandon session.
    final recordedCancels = <MethodCall>[];
    final neverFinishesInstall = Completer<dynamic>();
    messenger.setMockMethodCallHandler(channel, (call) {
      if (call.method == 'app_install') {
        return neverFinishesInstall.future;
      }
      if (call.method == 'cancelTool') {
        recordedCancels.add(call);
        return Future<bool>.value(true);
      }
      return Future<dynamic>.value(null);
    });

    final installToken = CancellationToken();
    final installFuture = executor.execute(
      makeCall('app_install', {'path': '/tmp/app.apk'}, 5000),
      makeCtx(cancel: installToken),
    );
    installToken.cancel();
    final installCancelRes = await installFuture;
    await Future<void>.delayed(Duration.zero);
    expect(installCancelRes.ok, isFalse);
    expect(installCancelRes.error?.code, DeviceErrorCode.cancelled);
    expect(recordedCancels.length, 1);
    expect(recordedCancels.single.arguments, {
      'requestId': 'req_1',
      'tool': 'app_install',
    });
  });
}
