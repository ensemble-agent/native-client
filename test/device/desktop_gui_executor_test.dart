import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:ensemble_client/models/device_protocol.dart';
import 'package:ensemble_client/services/device/desktop/coordinate_mapper.dart';
import 'package:ensemble_client/services/device/desktop/desktop_platform_channel.dart';
import 'package:ensemble_client/services/device/desktop/jpeg_utils.dart';
import 'package:ensemble_client/services/device/desktop/key_parser.dart';
import 'package:ensemble_client/services/device/desktop/linux_portal_backend.dart';
import 'package:ensemble_client/services/device/desktop/linux_wayland_backend.dart';
import 'package:ensemble_client/services/device/desktop_gui_executor.dart';
import 'package:ensemble_client/services/device/device_executor.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

class _FakeDesktopChannel implements DesktopChannelClient {
  final List<({String method, Object? args})> calls = [];
  Future<Object?> Function(String method, Object? args)? handler;

  @override
  Future<T?> invokeMethod<T>(String method, [Object? arguments]) async {
    calls.add((method: method, args: arguments));
    final fn = handler;
    if (fn == null) return null;
    final res = await fn(method, arguments);
    return res as T?;
  }
}

ExecutionContext _testContext({CancellationToken? cancel}) => ExecutionContext(
      onOutput: (_, _) {},
      cancel: cancel ?? CancellationToken(),
      serverOrigin: Uri.parse('https://example.test'),
    );

/// Minimal valid JPEG SOF0 header bytes for testing `readJpegDimensions`.
Uint8List _buildMinimalJpeg({required int width, required int height}) {
  return Uint8List.fromList([
    0xFF, 0xD8, // SOI
    0xFF, 0xE0, 0x00, 0x10, // APP0 length 16
    0x4A, 0x46, 0x49, 0x46, 0x00, 0x01, 0x01, 0x00,
    0x00, 0x01, 0x00, 0x01, 0x00, 0x00,
    0xFF, 0xC0, 0x00, 0x0B, // SOF0 length 11
    0x08, // 8-bit precision
    (height >> 8) & 0xFF, height & 0xFF,
    (width >> 8) & 0xFF, width & 0xFF,
    0x01, 0x01, 0x11, 0x00,
    0xFF, 0xD9, // EOI
  ]);
}

void main() {
  group('DesktopKeyParser', () {
    test('parses modifiers and single character keys case-insensitively', () {
      final chord = DesktopKeyParser.parse('Ctrl+Shift+S');
      expect(chord.modifiers, [
        DesktopKeyModifier.ctrl,
        DesktopKeyModifier.shift,
      ]);
      expect(chord.key, 's');

      final macChord = DesktopKeyParser.parse('cmd + option + c');
      expect(macChord.modifiers, [
        DesktopKeyModifier.meta,
        DesktopKeyModifier.alt,
      ]);
      expect(macChord.key, 'c');

      final superChord = DesktopKeyParser.parse('Super+Meta+Control+L');
      expect(superChord.modifiers, [
        DesktopKeyModifier.meta,
        DesktopKeyModifier.ctrl,
      ]);
      expect(superChord.key, 'l');
    });

    test('parses all required named keys and aliases', () {
      final cases = <String, String>{
        'enter': 'enter',
        'RETURN': 'enter',
        'tab': 'tab',
        'esc': 'esc',
        'Escape': 'esc',
        'backspace': 'backspace',
        'delete': 'delete',
        'del': 'delete',
        'up': 'up',
        'ArrowUp': 'up',
        'down': 'down',
        'ArrowDown': 'down',
        'left': 'left',
        'ArrowLeft': 'left',
        'right': 'right',
        'ArrowRight': 'right',
        'home': 'home',
        'end': 'end',
        'pageup': 'pageup',
        'pgup': 'pageup',
        'pagedown': 'pagedown',
        'pgdn': 'pagedown',
        'space': 'space',
        ' ': 'space',
      };
      for (final entry in cases.entries) {
        final parsed = DesktopKeyParser.parse(entry.key);
        expect(parsed.modifiers, isEmpty, reason: entry.key);
        expect(parsed.key, entry.value, reason: entry.key);
      }

      for (var i = 1; i <= 12; i++) {
        final f = DesktopKeyParser.parse('F$i');
        expect(f.key, 'f$i');
      }
    });

    test('handles plus key and rejects invalid chords', () {
      expect(DesktopKeyParser.parse('+').key, '+');
      final ctrlPlus = DesktopKeyParser.parse('ctrl++');
      expect(ctrlPlus.modifiers, [DesktopKeyModifier.ctrl]);
      expect(ctrlPlus.key, '+');

      expect(() => DesktopKeyParser.parse(''), throwsFormatException);
      expect(() => DesktopKeyParser.parse('ctrl'), throwsFormatException);
      expect(() => DesktopKeyParser.parse('ctrl+'), throwsFormatException);
      expect(
        () => DesktopKeyParser.parse('unknownmod+a'),
        throwsFormatException,
      );
      expect(() => DesktopKeyParser.parse('notakey'), throwsFormatException);
    });
  });

  group('CoordinateMapper & JPEG header utils', () {
    test('stores scale per display and maps coordinates back to native space', () {
      final mapper = CoordinateMapper();
      // Fallback before any capture is 1:1.
      expect(mapper.mapPoint(100, 200), (x: 100.0, y: 200.0));

      // Display 0: 3200x1800 native at (0,0) captured as 1600x900 (scale = 2.0).
      mapper.recordCapture(const DisplayCaptureTransform(
        display: 0,
        capturedWidth: 1600,
        capturedHeight: 900,
        nativeWidth: 3200,
        nativeHeight: 1800,
        originX: 0,
        originY: 0,
      ));
      expect(mapper.transformFor(0)?.scale, 2.0);
      expect(mapper.mapPoint(400, 225), (x: 800.0, y: 450.0));

      // Display 1: 1920x1080 at offset (3200, 100) captured as 960x540.
      mapper.recordCapture(const DisplayCaptureTransform(
        display: 1,
        capturedWidth: 960,
        capturedHeight: 540,
        nativeWidth: 1920,
        nativeHeight: 1080,
        originX: 3200,
        originY: 100,
      ));
      expect(mapper.latestDisplay, 1);
      expect(mapper.mapPoint(100, 50), (x: 3400.0, y: 200.0));
      // Display 0 transform remains preserved.
      expect(
        mapper.mapPoint(400, 225, display: 0),
        (x: 800.0, y: 450.0),
      );
    });

    test('readJpegDimensions parses SOF0 header', () {
      final bytes = _buildMinimalJpeg(width: 1280, height: 720);
      expect(readJpegDimensions(bytes), (width: 1280, height: 720));
      expect(readJpegDimensions(Uint8List.fromList([1, 2, 3])), isNull);
    });
  });

  group('Capability detection', () {
    test('detects Linux X11, Wayland, and headless sessions cleanly', () async {
      expect(
        detectLinuxSession({'XDG_SESSION_TYPE': 'wayland'}),
        LinuxSessionType.wayland,
      );
      expect(
        detectLinuxSession({'XDG_SESSION_TYPE': 'x11'}),
        LinuxSessionType.x11,
      );
      expect(
        detectLinuxSession({'WAYLAND_DISPLAY': 'wayland-0'}),
        LinuxSessionType.wayland,
      );
      expect(
        detectLinuxSession({'DISPLAY': ':0'}),
        LinuxSessionType.x11,
      );
      expect(detectLinuxSession({}), LinuxSessionType.unknown);

      // Headless session reports missing with hint.
      final headless = DesktopGuiExecutor(
        platformOverride: DesktopHostPlatform.linux,
        environmentLookup: () => const {},
      );
      final headlessScreen =
          await headless.capabilityStatus(DeviceCapability.screen);
      expect(headlessScreen.state, CapabilityState.missing);
      expect(headlessScreen.hint, contains('No graphical session'));
      expect(
        (await headless.capabilityStatus(DeviceCapability.shell)).state,
        CapabilityState.unsupported,
      );

      // Wayland missing grim/ydotool/wtype reports missing with install hints.
      final waylandMissing = DesktopGuiExecutor(
        platformOverride: DesktopHostPlatform.linux,
        environmentLookup: () => const {
          'XDG_SESSION_TYPE': 'wayland',
          'WAYLAND_DISPLAY': 'wayland-0',
        },
        executableLookup: (_) async => null,
      );
      final wScreen =
          await waylandMissing.capabilityStatus(DeviceCapability.screen);
      final wInput =
          await waylandMissing.capabilityStatus(DeviceCapability.input);
      expect(wScreen.state, CapabilityState.missing);
      expect(wScreen.hint, contains('grim'));
      expect(wInput.state, CapabilityState.missing);
      expect(wInput.hint, contains('ydotool'));

      // Wayland with grim + ydotool reports granted.
      final waylandGranted = DesktopGuiExecutor(
        platformOverride: DesktopHostPlatform.linux,
        environmentLookup: () => const {'WAYLAND_DISPLAY': 'wayland-1'},
        executableLookup: (exe) async =>
            (exe == 'grim' || exe == 'ydotool') ? '/usr/bin/$exe' : null,
      );
      expect(
        (await waylandGranted.capabilityStatus(DeviceCapability.screen)).state,
        CapabilityState.granted,
      );
      expect(
        (await waylandGranted.capabilityStatus(DeviceCapability.input)).state,
        CapabilityState.granted,
      );
    });

    test('Linux X11 uses native channel and falls back to xdotool when XTest absent', () async {
      final channel = _FakeDesktopChannel()
        ..handler = (method, _) async {
          if (method == 'checkCapabilities') {
            return <Object?, Object?>{
              'sessionType': 'x11',
              'hasDisplay': true,
              'hasX11': true,
              'hasXTest': false,
            };
          }
          return null;
        };

      final withoutXdotool = DesktopGuiExecutor(
        platformOverride: DesktopHostPlatform.linux,
        environmentLookup: () => const {'DISPLAY': ':0'},
        channelClient: channel,
        executableLookup: (_) async => null,
      );
      expect(
        (await withoutXdotool.capabilityStatus(DeviceCapability.screen)).state,
        CapabilityState.granted,
      );
      final missingInput =
          await withoutXdotool.capabilityStatus(DeviceCapability.input);
      expect(missingInput.state, CapabilityState.missing);
      expect(missingInput.hint, contains('xdotool'));

      final withXdotool = DesktopGuiExecutor(
        platformOverride: DesktopHostPlatform.linux,
        environmentLookup: () => const {'DISPLAY': ':0'},
        channelClient: channel,
        executableLookup: (exe) async =>
            exe == 'xdotool' ? '/usr/bin/xdotool' : null,
      );
      expect(
        (await withXdotool.capabilityStatus(DeviceCapability.input)).state,
        CapabilityState.granted,
      );
    });

    test('macOS reports Screen Recording and Accessibility permissions and requests them', () async {
      final channel = _FakeDesktopChannel()
        ..handler = (method, _) async {
          if (method == 'checkCapabilities') {
            return <Object?, Object?>{'screen': false, 'input': true};
          }
          return null;
        };
      final mac = DesktopGuiExecutor(
        platformOverride: DesktopHostPlatform.macos,
        channelClient: channel,
      );
      final screen = await mac.capabilityStatus(DeviceCapability.screen);
      final input = await mac.capabilityStatus(DeviceCapability.input);
      expect(screen.state, CapabilityState.missing);
      expect(screen.hint, contains('Screen Recording'));
      expect(input.state, CapabilityState.granted);

      await mac.requestCapability(DeviceCapability.screen);
      expect(channel.calls.last.method, 'requestCapability');
      expect(channel.calls.last.args, {'capability': 'screen'});
    });

    test('Windows reports granted capabilities from native channel', () async {
      final channel = _FakeDesktopChannel()
        ..handler = (method, _) async =>
            <Object?, Object?>{'screen': true, 'input': true};
      final win = DesktopGuiExecutor(
        platformOverride: DesktopHostPlatform.windows,
        channelClient: channel,
      );
      expect(
        (await win.capabilityStatus(DeviceCapability.screen)).state,
        CapabilityState.granted,
      );
      expect(
        (await win.capabilityStatus(DeviceCapability.input)).state,
        CapabilityState.granted,
      );
    });
  });

  group('Tool execution & coordinate mapping', () {
    test('ui_tree and ui_action return not_supported; unsupported platform has empty tools', () async {
      final android = DesktopGuiExecutor(
        platformOverride: DesktopHostPlatform.unsupported,
      );
      expect(android.supportedTools, isEmpty);
      expect(
        (await android.capabilityStatus(DeviceCapability.screen)).state,
        CapabilityState.unsupported,
      );

      final desktop = DesktopGuiExecutor(
        platformOverride: DesktopHostPlatform.linux,
      );
      expect(desktop.supportedTools, {
        'screen_capture',
        'input_click',
        'input_type',
        'input_key',
        'input_scroll',
        'input_drag',
      });

      final uiTreeRes = await desktop.execute(
        const DeviceToolCall(
          requestId: 'r1',
          deviceId: 'd1',
          conversationId: 'c1',
          tool: 'ui_tree',
        ),
        _testContext(),
      );
      expect(uiTreeRes.ok, isFalse);
      expect(uiTreeRes.error?.code, DeviceErrorCode.notSupported);

      final uiActRes = await desktop.execute(
        const DeviceToolCall(
          requestId: 'r2',
          deviceId: 'd1',
          conversationId: 'c1',
          tool: 'ui_action',
          args: {'nodeId': '1', 'action': 'click'},
        ),
        _testContext(),
      );
      expect(uiActRes.ok, isFalse);
      expect(uiActRes.error?.code, DeviceErrorCode.notSupported);
    });

    test('screen_capture stores scale and maps click/scroll/drag back to native coordinates', () async {
      final fakeJpeg = _buildMinimalJpeg(width: 1600, height: 900);
      final channel = _FakeDesktopChannel()
        ..handler = (method, args) async {
          if (method == 'captureScreen') {
            return <Object?, Object?>{
              'bytes': fakeJpeg,
              'width': 1600,
              'height': 900,
              'nativeWidth': 3200.0,
              'nativeHeight': 1800.0,
              'originX': 1920.0,
              'originY': 0.0,
              'display': 1,
            };
          }
          return null;
        };

      final executor = DesktopGuiExecutor(
        platformOverride: DesktopHostPlatform.windows,
        channelClient: channel,
      );

      final capRes = await executor.execute(
        const DeviceToolCall(
          requestId: 'r1',
          deviceId: 'd1',
          conversationId: 'c1',
          tool: 'screen_capture',
          args: {'display': 1},
        ),
        _testContext(),
      );
      expect(capRes.ok, isTrue);
      expect(capRes.content.single.isImage, isTrue);
      expect(capRes.content.single.mimeType, 'image/jpeg');
      expect(capRes.content.single.data, base64Encode(fakeJpeg));
      expect(capRes.meta, {
        'width': 1600,
        'height': 900,
        'scale': 2.0,
        'display': 1,
      });

      final clickRes = await executor.execute(
        const DeviceToolCall(
          requestId: 'r2',
          deviceId: 'd1',
          conversationId: 'c1',
          tool: 'input_click',
          args: {'x': 100, 'y': 200, 'button': 'right', 'count': 2},
        ),
        _testContext(),
      );
      expect(clickRes.ok, isTrue);
      expect(channel.calls.last.method, 'inputClick');
      expect(channel.calls.last.args, {
        'opId': isA<String>().having((s) => s.isNotEmpty, 'non-empty', isTrue),
        'x': 2120.0, // 1920 + 100 * 2.0
        'y': 400.0, // 0 + 200 * 2.0
        'button': 'right',
        'count': 2,
      });

      final dragRes = await executor.execute(
        const DeviceToolCall(
          requestId: 'r3',
          deviceId: 'd1',
          conversationId: 'c1',
          tool: 'input_drag',
          args: {'x1': 10, 'y1': 20, 'x2': 50, 'y2': 60, 'durationMs': 400},
        ),
        _testContext(),
      );
      expect(dragRes.ok, isTrue);
      expect(channel.calls.last.method, 'inputDrag');
      expect(channel.calls.last.args, {
        'opId': isA<String>().having((s) => s.isNotEmpty, 'non-empty', isTrue),
        'x1': 1940.0,
        'y1': 40.0,
        'x2': 2020.0,
        'y2': 120.0,
        'durationMs': 400,
      });

      final scrollRes = await executor.execute(
        const DeviceToolCall(
          requestId: 'r4',
          deviceId: 'd1',
          conversationId: 'c1',
          tool: 'input_scroll',
          args: {'x': 50, 'y': 50, 'dx': 0, 'dy': 120},
        ),
        _testContext(),
      );
      expect(scrollRes.ok, isTrue);
      expect(channel.calls.last.method, 'inputScroll');
      expect(channel.calls.last.args, {
        'opId': isA<String>().having((s) => s.isNotEmpty, 'non-empty', isTrue),
        'x': 2020.0,
        'y': 100.0,
        'dx': 0.0,
        'dy': 120.0,
      });
    });

    test('Wayland backend invokes grim, wtype, and ydotool correctly', () async {
      final invocations = <({String exe, List<String> args, List<int>? stdin})>[];
      final fakeJpeg = _buildMinimalJpeg(width: 1280, height: 720);

      final executor = DesktopGuiExecutor(
        platformOverride: DesktopHostPlatform.linux,
        environmentLookup: () => const {
          'XDG_SESSION_TYPE': 'wayland',
          'WAYLAND_DISPLAY': 'wayland-0',
        },
        executableLookup: (exe) async {
          if (exe == 'grim' || exe == 'ydotool' || exe == 'wtype') {
            return '/usr/bin/$exe';
          }
          return null;
        },
        processRunner: (exe, args, {stdinBytes, timeout, cancel}) async {
          invocations.add((exe: exe, args: args, stdin: stdinBytes));
          if (exe.endsWith('grim')) {
            return ProcessRunResult(
              exitCode: 0,
              stdoutBytes: fakeJpeg,
              stderr: '',
            );
          }
          return ProcessRunResult(
            exitCode: 0,
            stdoutBytes: Uint8List(0),
            stderr: '',
          );
        },
      );

      final capRes = await executor.execute(
        const DeviceToolCall(
          requestId: 'r1',
          deviceId: 'd1',
          conversationId: 'c1',
          tool: 'screen_capture',
        ),
        _testContext(),
      );
      expect(capRes.ok, isTrue);
      expect(capRes.meta?['width'], 1280);
      expect(capRes.meta?['height'], 720);
      expect(
        invocations.any((c) => c.exe == '/usr/bin/grim'),
        isTrue,
      );

      final keyRes = await executor.execute(
        const DeviceToolCall(
          requestId: 'r2',
          deviceId: 'd1',
          conversationId: 'c1',
          tool: 'input_key',
          args: {'keys': 'ctrl+s'},
        ),
        _testContext(),
      );
      expect(keyRes.ok, isTrue);
      expect(invocations.last.exe, '/usr/bin/wtype');
      expect(invocations.last.args, ['-M', 'ctrl', '-k', 's', '-m', 'ctrl']);

      final clickRes = await executor.execute(
        const DeviceToolCall(
          requestId: 'r3',
          deviceId: 'd1',
          conversationId: 'c1',
          tool: 'input_click',
          args: {'x': 120, 'y': 240},
        ),
        _testContext(),
      );
      expect(clickRes.ok, isTrue);
      expect(invocations.any((c) => c.exe == '/usr/bin/ydotool'), isTrue);
    });

    test('maps invalid args, permission denied, and cancelled calls properly', () async {
      final channel = _FakeDesktopChannel()
        ..handler = (method, _) async {
          throw PlatformException(
            code: 'permission_denied',
            message: 'Screen Recording not granted',
          );
        };
      final executor = DesktopGuiExecutor(
        platformOverride: DesktopHostPlatform.macos,
        channelClient: channel,
      );

      final denied = await executor.execute(
        const DeviceToolCall(
          requestId: 'r1',
          deviceId: 'd1',
          conversationId: 'c1',
          tool: 'screen_capture',
        ),
        _testContext(),
      );
      expect(denied.ok, isFalse);
      expect(denied.error?.code, DeviceErrorCode.capabilityDisabled);

      final badKey = await executor.execute(
        const DeviceToolCall(
          requestId: 'r2',
          deviceId: 'd1',
          conversationId: 'c1',
          tool: 'input_key',
          args: {'keys': 'ctrl+'},
        ),
        _testContext(),
      );
      expect(badKey.ok, isFalse);
      expect(badKey.error?.code, DeviceErrorCode.invalidArgs);

      final cancelToken = CancellationToken()..cancel();
      final cancelled = await executor.execute(
        const DeviceToolCall(
          requestId: 'r3',
          deviceId: 'd1',
          conversationId: 'c1',
          tool: 'input_type',
          args: {'text': 'hello'},
        ),
        _testContext(cancel: cancelToken),
      );
      expect(cancelled.ok, isFalse);
      expect(cancelled.error?.code, DeviceErrorCode.cancelled);

      // Non-string button returns invalidArgs instead of executionFailed.
      final badButton = await executor.execute(
        const DeviceToolCall(
          requestId: 'r4',
          deviceId: 'd1',
          conversationId: 'c1',
          tool: 'input_click',
          args: {'x': 10, 'y': 20, 'button': 123},
        ),
        _testContext(),
      );
      expect(badButton.ok, isFalse);
      expect(badButton.error?.code, DeviceErrorCode.invalidArgs);

      // Mid-flight cancellation & timeoutMs enforcement.
      final slowChannel = _FakeDesktopChannel()
        ..handler = (_, _) => Future<void>.delayed(const Duration(seconds: 5));
      final slowExec = DesktopGuiExecutor(
        platformOverride: DesktopHostPlatform.windows,
        channelClient: slowChannel,
      );
      final midCancel = CancellationToken();
      final midFuture = slowExec.execute(
        const DeviceToolCall(
          requestId: 'r5',
          deviceId: 'd1',
          conversationId: 'c1',
          tool: 'input_type',
          args: {'text': 'slow'},
        ),
        _testContext(cancel: midCancel),
      );
      await Future<void>.delayed(const Duration(milliseconds: 15));
      midCancel.cancel();
      final midRes = await midFuture;
      expect(midRes.ok, isFalse);
      expect(midRes.error?.code, DeviceErrorCode.cancelled);

      final timedOut = await slowExec.execute(
        const DeviceToolCall(
          requestId: 'r6',
          deviceId: 'd1',
          conversationId: 'c1',
          tool: 'input_type',
          args: {'text': 'slow'},
          timeoutMs: 25,
        ),
        _testContext(),
      );
      expect(timedOut.ok, isFalse);
      expect(timedOut.error?.code, DeviceErrorCode.timeout);
    });

    test('Wayland scroll sign and ydotool shifted key chords match spec', () async {
      final calls = <List<String>>[];
      final ydotoolOnly = DesktopGuiExecutor(
        platformOverride: DesktopHostPlatform.linux,
        environmentLookup: () => const {'WAYLAND_DISPLAY': 'wayland-0'},
        executableLookup: (exe) async =>
            exe == 'ydotool' ? '/usr/bin/ydotool' : null,
        processRunner: (exe, args, {stdinBytes, timeout, cancel}) async {
          calls.add([exe, ...args]);
          return ProcessRunResult(
            exitCode: 0,
            stdoutBytes: Uint8List(0),
            stderr: '',
          );
        },
      );

      final scrollRes = await ydotoolOnly.execute(
        const DeviceToolCall(
          requestId: 'r1',
          deviceId: 'd1',
          conversationId: 'c1',
          tool: 'input_scroll',
          args: {'x': 10, 'y': 20, 'dx': 80, 'dy': 80},
        ),
        _testContext(),
      );
      expect(scrollRes.ok, isTrue);
      // dy=80 (scroll down) -> ydotool -y -2; dx=80 (scroll right) -> ydotool -x 2.
      expect(calls.last, ['/usr/bin/ydotool', 'mousemove', '-w', '-x', '2', '-y', '-2']);

      final plusRes = await ydotoolOnly.execute(
        const DeviceToolCall(
          requestId: 'r2',
          deviceId: 'd1',
          conversationId: 'c1',
          tool: 'input_key',
          args: {'keys': 'ctrl++'},
        ),
        _testContext(),
      );
      expect(plusRes.ok, isTrue);
      expect(
        calls.last,
        ['/usr/bin/ydotool', 'key', '29:1', '42:1', '13:1', '13:0', '42:0', '29:0'],
      );
    });

    test('Wayland input_drag always releases left mouse button on failure', () async {
      final calls = <List<String>>[];
      var moveCount = 0;
      final exec = DesktopGuiExecutor(
        platformOverride: DesktopHostPlatform.linux,
        environmentLookup: () => const {'WAYLAND_DISPLAY': 'wayland-0'},
        executableLookup: (exe) async =>
            exe == 'ydotool' ? '/usr/bin/ydotool' : null,
        processRunner: (exe, args, {stdinBytes, timeout, cancel}) async {
          calls.add([exe, ...args]);
          if (args.isNotEmpty && args.first == 'mousemove') {
            moveCount++;
            if (moveCount == 3) {
              return ProcessRunResult(
                exitCode: 1,
                stdoutBytes: Uint8List(0),
                stderr: 'ydotoold socket error',
              );
            }
          }
          return ProcessRunResult(
            exitCode: 0,
            stdoutBytes: Uint8List(0),
            stderr: '',
          );
        },
      );

      final res = await exec.execute(
        const DeviceToolCall(
          requestId: 'drag-fail',
          deviceId: 'd1',
          conversationId: 'c1',
          tool: 'input_drag',
          args: {'x1': 10, 'y1': 20, 'x2': 100, 'y2': 200, 'durationMs': 100},
        ),
        _testContext(),
      );
      expect(res.ok, isFalse);
      expect(res.error?.code, DeviceErrorCode.executionFailed);
      expect(calls, contains(equals(['/usr/bin/ydotool', 'click', '0x40'])));
      expect(calls.last, ['/usr/bin/ydotool', 'click', '0x80']);
    });

    test('Wayland input_drag aborts steps and releases button on cancel and timeout', () async {
      final cancelCalls = <List<String>>[];
      final cancelToken = CancellationToken();
      var stepMoves = 0;
      final cancelExec = DesktopGuiExecutor(
        platformOverride: DesktopHostPlatform.linux,
        environmentLookup: () => const {'WAYLAND_DISPLAY': 'wayland-0'},
        executableLookup: (exe) async =>
            exe == 'ydotool' ? '/usr/bin/ydotool' : null,
        processRunner: (exe, args, {stdinBytes, timeout, cancel}) async {
          cancelCalls.add([exe, ...args]);
          if (args.isNotEmpty && args.first == 'mousemove') {
            stepMoves++;
            if (stepMoves == 3) {
              cancelToken.cancel();
            }
          }
          return ProcessRunResult(
            exitCode: 0,
            stdoutBytes: Uint8List(0),
            stderr: '',
          );
        },
      );

      final cancelRes = await cancelExec.execute(
        const DeviceToolCall(
          requestId: 'drag-cancel',
          deviceId: 'd1',
          conversationId: 'c1',
          tool: 'input_drag',
          args: {'x1': 0, 'y1': 0, 'x2': 100, 'y2': 100, 'durationMs': 1000},
        ),
        _testContext(cancel: cancelToken),
      );
      expect(cancelRes.ok, isFalse);
      expect(cancelRes.error?.code, DeviceErrorCode.cancelled);
      expect(stepMoves, lessThan(11));
      expect(cancelCalls, contains(equals(['/usr/bin/ydotool', 'click', '0x40'])));
      expect(cancelCalls.last, ['/usr/bin/ydotool', 'click', '0x80']);

      final timeoutCalls = <List<String>>[];
      final timeoutExec = DesktopGuiExecutor(
        platformOverride: DesktopHostPlatform.linux,
        environmentLookup: () => const {'WAYLAND_DISPLAY': 'wayland-0'},
        executableLookup: (exe) async =>
            exe == 'ydotool' ? '/usr/bin/ydotool' : null,
        processRunner: (exe, args, {stdinBytes, timeout, cancel}) async {
          timeoutCalls.add([exe, ...args]);
          return ProcessRunResult(
            exitCode: 0,
            stdoutBytes: Uint8List(0),
            stderr: '',
          );
        },
      );

      final timeoutRes = await timeoutExec.execute(
        const DeviceToolCall(
          requestId: 'drag-timeout',
          deviceId: 'd1',
          conversationId: 'c1',
          tool: 'input_drag',
          args: {'x1': 0, 'y1': 0, 'x2': 100, 'y2': 100, 'durationMs': 1000},
          timeoutMs: 40,
        ),
        _testContext(),
      );
      expect(timeoutRes.ok, isFalse);
      expect(timeoutRes.error?.code, DeviceErrorCode.timeout);
      expect(timeoutCalls, contains(equals(['/usr/bin/ydotool', 'click', '0x40'])));
      expect(timeoutCalls.last, ['/usr/bin/ydotool', 'click', '0x80']);
    });

    test('Wayland input_drag sends mouse-up if cancel or failure hits click 0x40', () async {
      // Case 1: cancelled while click 0x40 is in flight.
      final cancelCalls = <List<String>>[];
      final cancelToken = CancellationToken();
      final cancelExec = DesktopGuiExecutor(
        platformOverride: DesktopHostPlatform.linux,
        environmentLookup: () => const {'WAYLAND_DISPLAY': 'wayland-0'},
        executableLookup: (exe) async =>
            exe == 'ydotool' ? '/usr/bin/ydotool' : null,
        processRunner: (exe, args, {stdinBytes, timeout, cancel}) async {
          cancelCalls.add([exe, ...args]);
          if (args.length >= 2 && args[0] == 'click' && args[1] == '0x40') {
            await cancel?.whenCancelled;
            throw const DesktopCancelledException();
          }
          return ProcessRunResult(
            exitCode: 0,
            stdoutBytes: Uint8List(0),
            stderr: '',
          );
        },
      );

      final cancelFut = cancelExec.execute(
        const DeviceToolCall(
          requestId: 'drag-down-cancel',
          deviceId: 'd1',
          conversationId: 'c1',
          tool: 'input_drag',
          args: {'x1': 0, 'y1': 0, 'x2': 100, 'y2': 100, 'durationMs': 500},
        ),
        _testContext(cancel: cancelToken),
      );
      await Future<void>.delayed(const Duration(milliseconds: 10));
      cancelToken.cancel();
      final cancelRes = await cancelFut;
      expect(cancelRes.ok, isFalse);
      expect(cancelRes.error?.code, DeviceErrorCode.cancelled);
      expect(cancelCalls, contains(equals(['/usr/bin/ydotool', 'click', '0x40'])));
      expect(cancelCalls.last, ['/usr/bin/ydotool', 'click', '0x80']);

      // Case 2: click 0x40 fails with non-zero exit code.
      final failCalls = <List<String>>[];
      final failExec = DesktopGuiExecutor(
        platformOverride: DesktopHostPlatform.linux,
        environmentLookup: () => const {'WAYLAND_DISPLAY': 'wayland-0'},
        executableLookup: (exe) async =>
            exe == 'ydotool' ? '/usr/bin/ydotool' : null,
        processRunner: (exe, args, {stdinBytes, timeout, cancel}) async {
          failCalls.add([exe, ...args]);
          if (args.length >= 2 && args[0] == 'click' && args[1] == '0x40') {
            return ProcessRunResult(
              exitCode: 1,
              stdoutBytes: Uint8List(0),
              stderr: 'ydotool failed after down',
            );
          }
          return ProcessRunResult(
            exitCode: 0,
            stdoutBytes: Uint8List(0),
            stderr: '',
          );
        },
      );

      final failRes = await failExec.execute(
        const DeviceToolCall(
          requestId: 'drag-down-fail',
          deviceId: 'd1',
          conversationId: 'c1',
          tool: 'input_drag',
          args: {'x1': 0, 'y1': 0, 'x2': 100, 'y2': 100, 'durationMs': 100},
        ),
        _testContext(),
      );
      expect(failRes.ok, isFalse);
      expect(failRes.error?.code, DeviceErrorCode.executionFailed);
      expect(failCalls, contains(equals(['/usr/bin/ydotool', 'click', '0x40'])));
      expect(failCalls.last, ['/usr/bin/ydotool', 'click', '0x80']);
    });

    test('late success or error in 250ms grace window still returns timeout or cancelled', () async {
      final channel = _FakeDesktopChannel();
      var throwOnNextOp = false;
      channel.handler = (method, args) async {
        if (method == 'cancelOperation') {
          return null;
        }
        await Future<void>.delayed(const Duration(milliseconds: 50));
        if (throwOnNextOp) {
          throw PlatformException(
            code: 'execution_failed',
            message: 'Late non-cancel failure',
          );
        }
        return null;
      };

      final exec = DesktopGuiExecutor(
        platformOverride: DesktopHostPlatform.windows,
        channelClient: channel,
      );

      // Timeout expires at 10ms; op succeeds at 50ms within 250ms grace window.
      final timeoutRes = await exec.execute(
        const DeviceToolCall(
          requestId: 'grace-timeout-success',
          deviceId: 'd1',
          conversationId: 'c1',
          tool: 'input_click',
          args: {'x': 10, 'y': 20},
          timeoutMs: 10,
        ),
        _testContext(),
      );
      expect(timeoutRes.ok, isFalse);
      expect(timeoutRes.error?.code, DeviceErrorCode.timeout);

      // Cancel fires at 5ms; op succeeds at 50ms within 250ms grace window.
      final cancelToken = CancellationToken();
      final cancelFuture = exec.execute(
        const DeviceToolCall(
          requestId: 'grace-cancel-success',
          deviceId: 'd1',
          conversationId: 'c1',
          tool: 'input_click',
          args: {'x': 10, 'y': 20},
        ),
        _testContext(cancel: cancelToken),
      );
      await Future<void>.delayed(const Duration(milliseconds: 5));
      cancelToken.cancel();
      final cancelRes = await cancelFuture;
      expect(cancelRes.ok, isFalse);
      expect(cancelRes.error?.code, DeviceErrorCode.cancelled);

      // Timeout expires at 10ms; op throws execution_failed at 50ms.
      throwOnNextOp = true;
      final lateErrRes = await exec.execute(
        const DeviceToolCall(
          requestId: 'grace-timeout-error',
          deviceId: 'd1',
          conversationId: 'c1',
          tool: 'input_click',
          args: {'x': 10, 'y': 20},
          timeoutMs: 10,
        ),
        _testContext(),
      );
      expect(lateErrRes.ok, isFalse);
      expect(lateErrRes.error?.code, DeviceErrorCode.timeout);
    });

    test('X11 xtest_missing xdotool input_drag releases button on cancellation', () async {
      final channel = _FakeDesktopChannel()
        ..handler = (method, _) async {
          if (method == 'inputDrag') {
            throw PlatformException(
              code: 'xtest_missing',
              message: 'No XTEST extension',
            );
          }
          return null;
        };
      final xdotoolCalls = <List<String>>[];
      final cancelToken = CancellationToken();
      final exec = DesktopGuiExecutor(
        platformOverride: DesktopHostPlatform.linux,
        environmentLookup: () => const {'DISPLAY': ':0'},
        channelClient: channel,
        executableLookup: (exe) async =>
            exe == 'xdotool' ? '/usr/bin/xdotool' : null,
        processRunner: (exe, args, {stdinBytes, timeout, cancel}) async {
          xdotoolCalls.add([exe, ...args]);
          if (args.contains('mousedown')) {
            await cancel?.whenCancelled;
            throw const DesktopCancelledException();
          }
          return ProcessRunResult(
            exitCode: 0,
            stdoutBytes: Uint8List(0),
            stderr: '',
          );
        },
      );

      final fut = exec.execute(
        const DeviceToolCall(
          requestId: 'x11-drag-cancel',
          deviceId: 'd1',
          conversationId: 'c1',
          tool: 'input_drag',
          args: {'x1': 10, 'y1': 20, 'x2': 100, 'y2': 200, 'durationMs': 500},
        ),
        _testContext(cancel: cancelToken),
      );
      await Future<void>.delayed(const Duration(milliseconds: 10));
      cancelToken.cancel();
      final res = await fut;
      expect(res.ok, isFalse);
      expect(res.error?.code, DeviceErrorCode.cancelled);
      expect(xdotoolCalls.last, ['/usr/bin/xdotool', 'mouseup', '1']);
    });

    test('native cancelOperation is invoked with matching opId on cancel and timeout', () async {
      final channel = _FakeDesktopChannel();
      final pending = <String, Completer<Object?>>{};
      channel.handler = (method, args) {
        final map = args as Map<Object?, Object?>?;
        final opId = map?['opId'] as String?;
        if (method == 'cancelOperation' && opId != null) {
          pending[opId]?.completeError(
            PlatformException(code: 'cancelled', message: 'Aborted'),
          );
          return Future<Object?>.value(null);
        }
        if (opId != null) {
          final c = Completer<Object?>();
          pending[opId] = c;
          return c.future;
        }
        return Future<Object?>.value(null);
      };

      final exec = DesktopGuiExecutor(
        platformOverride: DesktopHostPlatform.windows,
        channelClient: channel,
      );

      final cancelToken = CancellationToken();
      final cancelFuture = exec.execute(
        const DeviceToolCall(
          requestId: 'native-cancel',
          deviceId: 'd1',
          conversationId: 'c1',
          tool: 'input_drag',
          args: {'x1': 0, 'y1': 0, 'x2': 50, 'y2': 50, 'durationMs': 1000},
        ),
        _testContext(cancel: cancelToken),
      );
      await Future<void>.delayed(const Duration(milliseconds: 10));
      cancelToken.cancel();
      final cancelRes = await cancelFuture;
      expect(cancelRes.ok, isFalse);
      expect(cancelRes.error?.code, DeviceErrorCode.cancelled);

      final dragCall =
          channel.calls.firstWhere((c) => c.method == 'inputDrag');
      final cancelCall =
          channel.calls.firstWhere((c) => c.method == 'cancelOperation');
      expect(
        (cancelCall.args as Map)['opId'],
        (dragCall.args as Map)['opId'],
      );

      final timeoutRes = await exec.execute(
        const DeviceToolCall(
          requestId: 'native-timeout',
          deviceId: 'd1',
          conversationId: 'c1',
          tool: 'input_drag',
          args: {'x1': 0, 'y1': 0, 'x2': 50, 'y2': 50, 'durationMs': 1000},
          timeoutMs: 30,
        ),
        _testContext(),
      );
      expect(timeoutRes.ok, isFalse);
      expect(timeoutRes.error?.code, DeviceErrorCode.timeout);
      expect(
        channel.calls.where((c) => c.method == 'cancelOperation').length,
        2,
      );
    });

    test(
      'defaultRunProcess kills spawned process on cancellation',
      () async {
        final tmpDir = Directory.systemTemp.createTempSync('desktop_cancel_');
        addTearDown(() => tmpDir.deleteSync(recursive: true));
        final pidFile = File('${tmpDir.path}/child.pid');

        final cancelToken = CancellationToken();
        final runFuture = DesktopGuiExecutor.defaultRunProcess(
          '/bin/sh',
          ['-c', 'echo \$\$ > "${pidFile.path}"; exec sleep 30'],
          timeout: const Duration(seconds: 10),
          cancel: cancelToken,
        );

        // Wait until child has written its PID.
        final deadline = DateTime.now().add(const Duration(seconds: 3));
        while ((!pidFile.existsSync() ||
                pidFile.readAsStringSync().trim().isEmpty) &&
            DateTime.now().isBefore(deadline)) {
          await Future<void>.delayed(const Duration(milliseconds: 10));
        }
        expect(pidFile.existsSync(), isTrue);
        final pid = int.parse(pidFile.readAsStringSync().trim());
        expect(Process.runSync('kill', ['-0', '$pid']).exitCode, 0);

        cancelToken.cancel();
        await expectLater(
          runFuture,
          throwsA(isA<DesktopCancelledException>()),
        );

        // Process must no longer be alive.
        expect(Process.runSync('kill', ['-0', '$pid']).exitCode, isNot(0));
      },
      skip: Platform.isWindows,
    );

    test(
        'Wayland screen_capture falls back to spectacle when grim fails with unsupported protocol',
        () async {
      final fakePng = Uint8List.fromList([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]);
      final fakeJpeg = _buildMinimalJpeg(width: 1280, height: 720);
      final channel = _FakeDesktopChannel()
        ..handler = (method, args) async {
          if (method == 'reencodeJpeg') {
            return <Object?, Object?>{
              'bytes': fakeJpeg,
              'width': 1280,
              'height': 720,
            };
          }
          return null;
        };

      final calls = <List<String>>[];
      final exec = DesktopGuiExecutor(
        platformOverride: DesktopHostPlatform.linux,
        channelClient: channel,
        environmentLookup: () => const {
          'XDG_SESSION_TYPE': 'wayland',
          'WAYLAND_DISPLAY': 'wayland-0',
        },
        executableLookup: (exe) async =>
            (exe == 'grim' || exe == 'spectacle') ? '/usr/bin/$exe' : null,
        processRunner: (exe, args, {stdinBytes, timeout, cancel}) async {
          calls.add([exe, ...args]);
          if (exe == '/usr/bin/grim') {
            return ProcessRunResult(
              exitCode: 1,
              stdoutBytes: Uint8List(0),
              stderr: "compositor doesn't support the screen capture protocol",
            );
          }
          if (exe == '/usr/bin/spectacle') {
            final outIdx = args.indexOf('-o');
            expect(outIdx, isNonNegative);
            await File(args[outIdx + 1]).writeAsBytes(fakePng);
            return ProcessRunResult(
              exitCode: 0,
              stdoutBytes: Uint8List(0),
              stderr: '',
            );
          }
          return ProcessRunResult(
            exitCode: 1,
            stdoutBytes: Uint8List(0),
            stderr: 'unexpected call',
          );
        },
      );

      final res = await exec.execute(
        const DeviceToolCall(
          requestId: 'wayland-grim-fallback',
          deviceId: 'd1',
          conversationId: 'c1',
          tool: 'screen_capture',
          args: {'display': 0, 'maxWidth': 1600},
        ),
        _testContext(),
      );
      expect(res.ok, isTrue, reason: res.error?.message);
      expect(calls.any((c) => c[0] == '/usr/bin/grim'), isTrue);
      expect(calls.any((c) => c[0] == '/usr/bin/spectacle'), isTrue);
      expect(res.meta?['width'], 1280);
      expect(res.meta?['height'], 720);
    });

    test(
        'Wayland screen_capture falls back to gnome-screenshot when grim and spectacle are unavailable',
        () async {
      final fakeJpeg = _buildMinimalJpeg(width: 800, height: 600);
      final channel = _FakeDesktopChannel()
        ..handler = (method, args) async {
          if (method == 'reencodeJpeg') {
            return <Object?, Object?>{
              'bytes': fakeJpeg,
              'width': 800,
              'height': 600,
            };
          }
          return null;
        };
      final calls = <String>[];
      final exec = DesktopGuiExecutor(
        platformOverride: DesktopHostPlatform.linux,
        channelClient: channel,
        environmentLookup: () => const {'WAYLAND_DISPLAY': 'wayland-0'},
        executableLookup: (exe) async =>
            exe == 'gnome-screenshot' ? '/usr/bin/gnome-screenshot' : null,
        processRunner: (exe, args, {stdinBytes, timeout, cancel}) async {
          if (exe == '/usr/bin/python3' &&
              args.contains(LinuxWaylandBackend.gnomeDisplayConfigPython)) {
            return ProcessRunResult(
              exitCode: 1,
              stdoutBytes: Uint8List(0),
              stderr: 'not gnome',
            );
          }
          calls.add(exe);
          final outIdx = args.indexOf('-f');
          await File(args[outIdx + 1]).writeAsBytes(fakeJpeg);
          return ProcessRunResult(
            exitCode: 0,
            stdoutBytes: Uint8List(0),
            stderr: '',
          );
        },
      );

      final capStatus = await exec.capabilityStatus(DeviceCapability.screen);
      expect(capStatus.state, CapabilityState.granted);

      final res = await exec.execute(
        const DeviceToolCall(
          requestId: 'wayland-gnome-fallback',
          deviceId: 'd1',
          conversationId: 'c1',
          tool: 'screen_capture',
          args: {},
        ),
        _testContext(),
      );
      expect(res.ok, isTrue, reason: res.error?.message);
      expect(calls, ['/usr/bin/gnome-screenshot']);
    });

    test(
        'Wayland screen_capture prefers xdg-portal over gnome-screenshot and survives strategy timeouts',
        () async {
      final fakeJpeg = _buildMinimalJpeg(width: 1024, height: 768);
      final channel = _FakeDesktopChannel()
        ..handler = (method, args) async {
          if (method == 'reencodeJpeg') {
            return <Object?, Object?>{
              'bytes': fakeJpeg,
              'width': 1024,
              'height': 768,
            };
          }
          return null;
        };
      final calls = <String>[];
      final exec = DesktopGuiExecutor(
        platformOverride: DesktopHostPlatform.linux,
        channelClient: channel,
        environmentLookup: () => const {'WAYLAND_DISPLAY': 'wayland-0'},
        executableLookup: (exe) async =>
            (exe == 'grim' || exe == 'python3' || exe == 'gnome-screenshot')
                ? '/usr/bin/$exe'
                : null,
        processRunner: (exe, args, {stdinBytes, timeout, cancel}) async {
          if (exe == '/usr/bin/python3' &&
              args.contains(LinuxWaylandBackend.gnomeDisplayConfigPython)) {
            return ProcessRunResult(
              exitCode: 1,
              stdoutBytes: Uint8List(0),
              stderr: 'not gnome',
            );
          }
          calls.add(exe);
          if (exe == '/usr/bin/grim') {
            return ProcessRunResult(
              exitCode: 1,
              stdoutBytes: Uint8List(0),
              stderr: "compositor doesn't support the screen capture protocol",
            );
          }
          if (exe == '/usr/bin/python3') {
            throw TimeoutException('xdg-portal timed out');
          }
          if (exe == '/usr/bin/gnome-screenshot') {
            final outIdx = args.indexOf('-f');
            await File(args[outIdx + 1]).writeAsBytes(fakeJpeg);
            return ProcessRunResult(
              exitCode: 0,
              stdoutBytes: Uint8List(0),
              stderr: '',
            );
          }
          return ProcessRunResult(
            exitCode: 1,
            stdoutBytes: Uint8List(0),
            stderr: 'unexpected',
          );
        },
      );

      final res = await exec.execute(
        const DeviceToolCall(
          requestId: 'wayland-timeout-fallback',
          deviceId: 'd1',
          conversationId: 'c1',
          tool: 'screen_capture',
          args: {},
        ),
        _testContext(),
      );
      expect(res.ok, isTrue, reason: res.error?.message);
      expect(calls, [
        '/usr/bin/grim',
        '/usr/bin/python3',
        '/usr/bin/gnome-screenshot',
      ]);
    });

    test(
        'Wayland input_type and input_key fall back from wtype to ydotool on unsupported virtual keyboard protocol',
        () async {
      final calls = <List<String>>[];
      final exec = DesktopGuiExecutor(
        platformOverride: DesktopHostPlatform.linux,
        environmentLookup: () => const {'WAYLAND_DISPLAY': 'wayland-0'},
        executableLookup: (exe) async =>
            (exe == 'wtype' || exe == 'ydotool') ? '/usr/bin/$exe' : null,
        processRunner: (exe, args, {stdinBytes, timeout, cancel}) async {
          calls.add([exe, ...args]);
          if (exe == '/usr/bin/wtype') {
            return ProcessRunResult(
              exitCode: 1,
              stdoutBytes: Uint8List(0),
              stderr: 'Compositor does not support the virtual keyboard protocol',
            );
          }
          return ProcessRunResult(
            exitCode: 0,
            stdoutBytes: Uint8List(0),
            stderr: '',
          );
        },
      );

      final typeRes = await exec.execute(
        const DeviceToolCall(
          requestId: 'wtype-fallback-type',
          deviceId: 'd1',
          conversationId: 'c1',
          tool: 'input_type',
          args: {'text': 'hello'},
        ),
        _testContext(),
      );
      expect(typeRes.ok, isTrue, reason: typeRes.error?.message);
      expect(calls, [
        ['/usr/bin/wtype', '-'],
        ['/usr/bin/ydotool', 'type', '--file', '-'],
      ]);

      calls.clear();
      final keyRes = await exec.execute(
        const DeviceToolCall(
          requestId: 'wtype-fallback-key',
          deviceId: 'd1',
          conversationId: 'c1',
          tool: 'input_key',
          args: {'keys': 'Ctrl+C'},
        ),
        _testContext(),
      );
      expect(keyRes.ok, isTrue, reason: keyRes.error?.message);
      expect(calls.first[0], '/usr/bin/wtype');
      expect(calls.last, ['/usr/bin/ydotool', 'key', '29:1', '46:1', '46:0', '29:0']);
    });

    test('LinuxWaylandBackend.listOutputs parses hyprctl and kscreen-doctor JSON',
        () async {
      final hypr = LinuxWaylandBackend(
        findExecutable: (exe) async =>
            exe == 'hyprctl' ? '/usr/bin/hyprctl' : null,
        runProcess: (exe, args, {stdinBytes, timeout, cancel}) async =>
            ProcessRunResult(
          exitCode: 0,
          stdoutBytes: utf8.encode(jsonEncode([
            {
              'name': 'DP-1',
              'x': 0,
              'y': 0,
              'width': 3840,
              'height': 2160,
              'scale': 2.0,
              'disabled': false,
            },
            {
              'name': 'HDMI-A-1',
              'x': 1920,
              'y': 0,
              'width': 1920,
              'height': 1080,
              'scale': 1.0,
              'disabled': true,
            },
          ])),
          stderr: '',
        ),
      );
      final hyprOutputs = await hypr.listOutputs();
      expect(hyprOutputs.length, 1);
      expect(hyprOutputs.first.name, 'DP-1');
      expect(hyprOutputs.first.width, 1920);
      expect(hyprOutputs.first.height, 1080);

      final kde = LinuxWaylandBackend(
        findExecutable: (exe) async =>
            exe == 'kscreen-doctor' ? '/usr/bin/kscreen-doctor' : null,
        runProcess: (exe, args, {stdinBytes, timeout, cancel}) async =>
            ProcessRunResult(
          exitCode: 0,
          stdoutBytes: utf8.encode(jsonEncode({
            'outputs': [
              {
                'name': 'eDP-1',
                'enabled': true,
                'pos': {'x': 0, 'y': 0},
                'size': {'width': 2560, 'height': 1600},
                'scale': 1.25,
              },
              {
                'name': 'DP-2',
                'enabled': false,
                'pos': {'x': 2048, 'y': 0},
                'size': {'width': 1920, 'height': 1080},
                'scale': 1.0,
              },
            ],
          })),
          stderr: '',
        ),
      );
      final kdeOutputs = await kde.listOutputs();
      expect(kdeOutputs.length, 1);
      expect(kdeOutputs.first.name, 'eDP-1');
      expect(kdeOutputs.first.width, closeTo(2048.0, 0.1));
      expect(kdeOutputs.first.height, closeTo(1280.0, 0.1));
    });

    test('LinuxWaylandBackend.listOutputs parses GNOME DisplayConfig JSON',
        () async {
      final gnome = LinuxWaylandBackend(
        findExecutable: (exe) async =>
            exe == 'python3' ? '/usr/bin/python3' : null,
        runProcess: (exe, args, {stdinBytes, timeout, cancel}) async {
          expect(args, contains(LinuxWaylandBackend.gnomeDisplayConfigPython));
          return ProcessRunResult(
            exitCode: 0,
            stdoutBytes: utf8.encode(jsonEncode([
              {
                'name': 'eDP-1',
                'x': 0,
                'y': 0,
                'width': 1920,
                'height': 1080,
                'primary': true,
              },
              {
                'name': 'DP-1',
                'x': 1920,
                'y': 0,
                'width': 1080,
                'height': 1920,
                'primary': false,
              },
            ])),
            stderr: '',
          );
        },
      );
      final outputs = await gnome.listOutputs();
      expect(outputs.length, 2);
      expect(outputs.first.name, 'eDP-1');
      expect(outputs.first.width, 1920);
      expect(outputs.first.height, 1080);
      expect(outputs.last.name, 'DP-1');
      expect(outputs.last.x, 1920);
    });

    test('GNOME Wayland prefers LinuxPortalBackend and scales capture coords to logical stream size',
        () async {
      final fakePortal = _FakePortalBackend(
        stream: const PortalStreamInfo(
          nodeId: 42,
          width: 1920,
          height: 1080,
          x: 0,
          y: 0,
          devices: 3,
        ),
        captureResult: WaylandCaptureResult(
          bytes: _buildMinimalJpeg(width: 1600, height: 900),
          width: 1600,
          height: 900,
          nativeWidth: 1920,
          nativeHeight: 1080,
          originX: 0,
          originY: 0,
          display: 0,
        ),
      );
      var waylandFallbackCalled = false;
      final exec = DesktopGuiExecutor(
        platformOverride: DesktopHostPlatform.linux,
        portalBackend: fakePortal,
        environmentLookup: () => const {
          'XDG_SESSION_TYPE': 'wayland',
          'WAYLAND_DISPLAY': 'wayland-0',
          'XDG_CURRENT_DESKTOP': 'ubuntu:GNOME',
        },
        executableLookup: (exe) async => '/usr/bin/$exe',
        processRunner: (exe, args, {stdinBytes, timeout, cancel}) async {
          waylandFallbackCalled = true;
          return ProcessRunResult(
            exitCode: 1,
            stdoutBytes: Uint8List(0),
            stderr: 'should not be called',
          );
        },
      );

      final capRes = await exec.execute(
        const DeviceToolCall(
          requestId: 'portal-cap',
          deviceId: 'd1',
          conversationId: 'c1',
          tool: 'screen_capture',
          args: {'maxWidth': 1600},
        ),
        _testContext(),
      );
      expect(capRes.ok, isTrue, reason: capRes.error?.message);
      expect(capRes.meta?['width'], 1600);
      expect(capRes.meta?['height'], 900);
      expect(capRes.meta?['scale'], closeTo(1.2, 0.001));
      expect(waylandFallbackCalled, isFalse);

      final clickRes = await exec.execute(
        const DeviceToolCall(
          requestId: 'portal-click',
          deviceId: 'd1',
          conversationId: 'c1',
          tool: 'input_click',
          args: {'x': 800, 'y': 450, 'button': 'left', 'count': 1},
        ),
        _testContext(),
      );
      expect(clickRes.ok, isTrue, reason: clickRes.error?.message);
      expect(fakePortal.lastClick, (
        x: 960.0,
        y: 540.0,
        button: 'left',
        count: 1,
      ));
      expect(waylandFallbackCalled, isFalse);

      final typeRes = await exec.execute(
        const DeviceToolCall(
          requestId: 'portal-type',
          deviceId: 'd1',
          conversationId: 'c1',
          tool: 'input_type',
          args: {'text': 'hello'},
        ),
        _testContext(),
      );
      expect(typeRes.ok, isTrue);
      expect(fakePortal.lastTyped, 'hello');

      final keyRes = await exec.execute(
        const DeviceToolCall(
          requestId: 'portal-key',
          deviceId: 'd1',
          conversationId: 'c1',
          tool: 'input_key',
          args: {'keys': 'ctrl+s'},
        ),
        _testContext(),
      );
      expect(keyRes.ok, isTrue);
      expect(fakePortal.lastKey?.key, 's');
      expect(fakePortal.lastKey?.modifiers, [DesktopKeyModifier.ctrl]);

      final scrollRes = await exec.execute(
        const DeviceToolCall(
          requestId: 'portal-scroll',
          deviceId: 'd1',
          conversationId: 'c1',
          tool: 'input_scroll',
          args: {'x': 800, 'y': 450, 'dx': 0, 'dy': 120},
        ),
        _testContext(),
      );
      expect(scrollRes.ok, isTrue);
      expect(fakePortal.lastScroll?.x, closeTo(960.0, 0.01));
      expect(fakePortal.lastScroll?.y, closeTo(540.0, 0.01));

      final dragRes = await exec.execute(
        const DeviceToolCall(
          requestId: 'portal-drag',
          deviceId: 'd1',
          conversationId: 'c1',
          tool: 'input_drag',
          args: {'x1': 100, 'y1': 200, 'x2': 500, 'y2': 600, 'durationMs': 250},
        ),
        _testContext(),
      );
      expect(dragRes.ok, isTrue);
      expect(fakePortal.lastDrag?.x1, closeTo(120.0, 0.01));
      expect(fakePortal.lastDrag?.y1, closeTo(240.0, 0.01));
      expect(fakePortal.lastDrag?.x2, closeTo(600.0, 0.01));
      expect(fakePortal.lastDrag?.y2, closeTo(720.0, 0.01));
    });

    test('GNOME Wayland surfaces portal user cancel without triggering fallback dialogs',
        () async {
      final fakePortal = _FakePortalBackend(
        captureError: const PortalUserCancelledException(),
      );
      var fallbackRan = false;
      final exec = DesktopGuiExecutor(
        platformOverride: DesktopHostPlatform.linux,
        portalBackend: fakePortal,
        environmentLookup: () => const {
          'XDG_SESSION_TYPE': 'wayland',
          'WAYLAND_DISPLAY': 'wayland-0',
          'XDG_CURRENT_DESKTOP': 'GNOME',
        },
        executableLookup: (exe) async => '/usr/bin/$exe',
        processRunner: (exe, args, {stdinBytes, timeout, cancel}) async {
          fallbackRan = true;
          return ProcessRunResult(
            exitCode: 0,
            stdoutBytes: Uint8List(0),
            stderr: '',
          );
        },
      );

      final res = await exec.execute(
        const DeviceToolCall(
          requestId: 'portal-cancel',
          deviceId: 'd1',
          conversationId: 'c1',
          tool: 'screen_capture',
        ),
        _testContext(),
      );
      expect(res.ok, isFalse);
      expect(res.error?.message, contains('cancelled'));
      expect(fallbackRan, isFalse);
    });

    test('GNOME Wayland falls back to DisplayConfig-scaled ydotool when portal is unavailable',
        () async {
      final fakePortal = _FakePortalBackend(
        captureError: const PortalUnavailableException('no RemoteDesktop'),
        inputError: const PortalUnavailableException('no RemoteDesktop'),
      );
      final fakeJpeg = _buildMinimalJpeg(width: 1600, height: 900);
      final channel = _FakeDesktopChannel()
        ..handler = (method, args) async {
          if (method == 'reencodeJpeg') {
            return <Object?, Object?>{
              'bytes': fakeJpeg,
              'width': 1600,
              'height': 900,
            };
          }
          return null;
        };
      final ydotoolCalls = <List<String>>[];
      final exec = DesktopGuiExecutor(
        platformOverride: DesktopHostPlatform.linux,
        channelClient: channel,
        portalBackend: fakePortal,
        environmentLookup: () => const {
          'XDG_SESSION_TYPE': 'wayland',
          'WAYLAND_DISPLAY': 'wayland-0',
          'XDG_CURRENT_DESKTOP': 'GNOME',
        },
        executableLookup: (exe) async =>
            (exe == 'python3' || exe == 'gnome-screenshot' || exe == 'ydotool')
                ? '/usr/bin/$exe'
                : null,
        processRunner: (exe, args, {stdinBytes, timeout, cancel}) async {
          if (exe == '/usr/bin/python3' &&
              args.contains(LinuxWaylandBackend.gnomeDisplayConfigPython)) {
            return ProcessRunResult(
              exitCode: 0,
              stdoutBytes: utf8.encode(jsonEncode([
                {
                  'name': 'eDP-1',
                  'x': 0,
                  'y': 0,
                  'width': 1920,
                  'height': 1080,
                  'primary': true,
                },
              ])),
              stderr: '',
            );
          }
          if (exe == '/usr/bin/python3') {
            return ProcessRunResult(
              exitCode: 1,
              stdoutBytes: Uint8List(0),
              stderr: 'portal unavailable',
            );
          }
          if (exe == '/usr/bin/gnome-screenshot') {
            final idx = args.indexOf('-f');
            await File(args[idx + 1]).writeAsBytes(fakeJpeg);
            return ProcessRunResult(
              exitCode: 0,
              stdoutBytes: Uint8List(0),
              stderr: '',
            );
          }
          if (exe == '/usr/bin/ydotool') {
            ydotoolCalls.add(args);
            return ProcessRunResult(
              exitCode: 0,
              stdoutBytes: Uint8List(0),
              stderr: '',
            );
          }
          return ProcessRunResult(
            exitCode: 1,
            stdoutBytes: Uint8List(0),
            stderr: 'unexpected $exe',
          );
        },
      );

      final capRes = await exec.execute(
        const DeviceToolCall(
          requestId: 'fb-cap',
          deviceId: 'd1',
          conversationId: 'c1',
          tool: 'screen_capture',
          args: {'maxWidth': 1600},
        ),
        _testContext(),
      );
      expect(capRes.ok, isTrue, reason: capRes.error?.message);
      expect(capRes.meta?['scale'], closeTo(1.2, 0.001));

      final clickRes = await exec.execute(
        const DeviceToolCall(
          requestId: 'fb-click',
          deviceId: 'd1',
          conversationId: 'c1',
          tool: 'input_click',
          args: {'x': 800, 'y': 450},
        ),
        _testContext(),
      );
      expect(clickRes.ok, isTrue, reason: clickRes.error?.message);
      expect(
        ydotoolCalls.first,
        ['mousemove', '--absolute', '-x', '960', '-y', '540'],
      );
    });

    test('Embedded Python portal and DisplayConfig helpers parse cleanly', () {
      for (final script in [
        LinuxPortalBackend.portalHelperPython,
        LinuxWaylandBackend.gnomeDisplayConfigPython,
      ]) {
        final tmp = File(
          '${Directory.systemTemp.path}/ensemble_ast_${DateTime.now().microsecondsSinceEpoch}.py',
        )..writeAsStringSync(script);
        try {
          final check = Process.runSync(
            'python3',
            [
              '-c',
              'import ast, sys; ast.parse(open(sys.argv[1]).read())',
              tmp.path,
            ],
            stdoutEncoding: utf8,
            stderrEncoding: utf8,
          );
          expect(check.exitCode, 0, reason: '${check.stderr}');
        } finally {
          if (tmp.existsSync()) tmp.deleteSync();
        }
      }
    });
  });
}

class _FakePortalBackend extends LinuxPortalBackend {
  _FakePortalBackend({
    this.stream,
    this.captureResult,
    this.captureError,
    this.inputError,
  }) : super(findExecutable: (_) async => '/usr/bin/python3');

  final PortalStreamInfo? stream;
  final WaylandCaptureResult? captureResult;
  final Object? captureError;
  final Object? inputError;

  bool _active = false;
  bool _unavailable = false;

  ({double x, double y, String button, int count})? lastClick;
  ({double x, double y, double dx, double dy})? lastScroll;
  ({double x1, double y1, double x2, double y2, int durationMs})? lastDrag;
  String? lastTyped;
  ParsedKeyChord? lastKey;

  @override
  bool get isActive => _active;

  @override
  bool get isUnavailable => _unavailable;

  @override
  PortalStreamInfo? get activeStream => stream;

  @override
  Future<WaylandCaptureResult?> captureScreen({
    required int display,
    required int maxWidth,
    required int maxBytes,
    CancellationToken? cancel,
    String? opId,
    void Function()? onNativeInvoke,
  }) async {
    final err = captureError;
    if (err != null) {
      if (err is PortalUnavailableException) _unavailable = true;
      throw err;
    }
    _active = true;
    return captureResult;
  }

  @override
  Future<void> inputClick({
    required double x,
    required double y,
    required String button,
    required int count,
    CancellationToken? cancel,
  }) async {
    final err = inputError;
    if (err != null) {
      if (err is PortalUnavailableException) _unavailable = true;
      throw err;
    }
    _active = true;
    lastClick = (x: x, y: y, button: button, count: count);
  }

  @override
  Future<void> inputScroll({
    required double x,
    required double y,
    required double dx,
    required double dy,
    CancellationToken? cancel,
  }) async {
    final err = inputError;
    if (err != null) throw err;
    _active = true;
    lastScroll = (x: x, y: y, dx: dx, dy: dy);
  }

  @override
  Future<void> inputDrag({
    required double x1,
    required double y1,
    required double x2,
    required double y2,
    required int durationMs,
    CancellationToken? cancel,
  }) async {
    final err = inputError;
    if (err != null) throw err;
    _active = true;
    lastDrag = (x1: x1, y1: y1, x2: x2, y2: y2, durationMs: durationMs);
  }

  @override
  Future<void> inputType(String text, {CancellationToken? cancel}) async {
    final err = inputError;
    if (err != null) throw err;
    _active = true;
    lastTyped = text;
  }

  @override
  Future<void> inputKey(
    ParsedKeyChord chord, {
    CancellationToken? cancel,
  }) async {
    final err = inputError;
    if (err != null) throw err;
    _active = true;
    lastKey = chord;
  }
}
