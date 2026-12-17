import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';

import '../../models/device_protocol.dart';
import 'desktop/coordinate_mapper.dart';
import 'desktop/desktop_platform_channel.dart';
import 'desktop/key_parser.dart';
import 'desktop/linux_wayland_backend.dart';
import 'device_executor.dart';

const int kDefaultScreenCaptureMaxWidth = 1600;
const int kMaxScreenCaptureJpegBytes = 1572864; // 1.5 MiB

/// Desktop implementation of [DeviceExecutor] for `screen_capture` and
/// `input_*` tools across Linux (X11 runner / Wayland CLI), Windows (runner
/// BitBlt + SendInput), and macOS (runner screencapture + CGEvent).
class DesktopGuiExecutor implements DeviceExecutor {
  DesktopGuiExecutor({
    DesktopHostPlatform? platformOverride,
    DesktopChannelClient? channelClient,
    EnvironmentLookup? environmentLookup,
    ExecutableLookup? executableLookup,
    ProcessRunner? processRunner,
    CoordinateMapper? coordinateMapper,
  })  : _platform = platformOverride ?? _detectPlatform(),
        _channel = channelClient ?? MethodChannelDesktopClient(),
        _envLookup = environmentLookup ?? (() => Platform.environment),
        _findExecutable = executableLookup ?? _defaultFindExecutable,
        _runProcess = processRunner ?? _defaultRunProcess,
        _coordinates = coordinateMapper ?? CoordinateMapper();

  final DesktopHostPlatform _platform;
  final DesktopChannelClient _channel;
  final EnvironmentLookup _envLookup;
  final ExecutableLookup _findExecutable;
  final ProcessRunner _runProcess;
  final CoordinateMapper _coordinates;

  static const Set<String> _desktopTools = {
    'screen_capture',
    'input_click',
    'input_type',
    'input_key',
    'input_scroll',
    'input_drag',
  };

  CoordinateMapper get coordinateMapper => _coordinates;

  @override
  Set<String> get supportedTools =>
      _platform == DesktopHostPlatform.unsupported ? const {} : _desktopTools;

  @override
  Future<CapabilityStatus> capabilityStatus(DeviceCapability c) async {
    if (_platform == DesktopHostPlatform.unsupported) {
      return const CapabilityStatus(CapabilityState.unsupported);
    }
    if (c != DeviceCapability.screen && c != DeviceCapability.input) {
      return const CapabilityStatus(CapabilityState.unsupported);
    }

    switch (_platform) {
      case DesktopHostPlatform.linux:
        return _linuxCapabilityStatus(c);
      case DesktopHostPlatform.windows:
        return _windowsCapabilityStatus(c);
      case DesktopHostPlatform.macos:
        return _macosCapabilityStatus(c);
      case DesktopHostPlatform.unsupported:
        return const CapabilityStatus(CapabilityState.unsupported);
    }
  }

  @override
  Future<void> requestCapability(DeviceCapability c) async {
    if (_platform != DesktopHostPlatform.macos) return;
    if (c != DeviceCapability.screen && c != DeviceCapability.input) return;
    try {
      await _channel.invokeMethod<void>(
        'requestCapability',
        <String, dynamic>{'capability': c.wire},
      );
    } on MissingPluginException {
      // Ignore in headless tests without runner registration.
    } on PlatformException {
      // Ignore failures opening System Settings.
    }
  }

  @override
  Future<DeviceToolResult> execute(
    DeviceToolCall call,
    ExecutionContext ctx,
  ) async {
    if (ctx.cancel.isCancelled) {
      return DeviceToolResult.error(
        DeviceErrorCode.cancelled,
        'Tool call was cancelled.',
      );
    }

    if (_platform == DesktopHostPlatform.unsupported) {
      return DeviceToolResult.error(
        DeviceErrorCode.notSupported,
        '${call.tool} is not supported on this platform.',
      );
    }

    if (call.tool == 'ui_tree' || call.tool == 'ui_action') {
      return DeviceToolResult.error(
        DeviceErrorCode.notSupported,
        '${call.tool} is not supported on desktop in v1.',
      );
    }

    if (!_desktopTools.contains(call.tool)) {
      return DeviceToolResult.error(
        DeviceErrorCode.notSupported,
        '${call.tool} is not supported by DesktopGuiExecutor.',
      );
    }

    try {
      final Future<DeviceToolResult> runFuture = switch (call.tool) {
        'screen_capture' => _executeScreenCapture(call.args, ctx),
        'input_click' => _executeInputClick(call.args, ctx),
        'input_type' => _executeInputType(call.args, ctx),
        'input_key' => _executeInputKey(call.args, ctx),
        'input_scroll' => _executeInputScroll(call.args, ctx),
        'input_drag' => _executeInputDrag(call.args, ctx),
        _ => Future.value(
            DeviceToolResult.error(
              DeviceErrorCode.notSupported,
              '${call.tool} is not supported.',
            ),
          ),
      };

      final Future<DeviceToolResult> guarded = Future.any<DeviceToolResult>([
        runFuture,
        ctx.cancel.whenCancelled.then(
          (_) => DeviceToolResult.error(
            DeviceErrorCode.cancelled,
            'Tool call was cancelled.',
          ),
        ),
      ]);

      if (call.timeoutMs > 0) {
        return await guarded.timeout(Duration(milliseconds: call.timeoutMs));
      }
      return await guarded;
    } on _InvalidToolArgsException catch (e) {
      return DeviceToolResult.error(DeviceErrorCode.invalidArgs, e.message);
    } on FormatException catch (e) {
      return DeviceToolResult.error(DeviceErrorCode.invalidArgs, e.message);
    } on ArgumentError catch (e) {
      return DeviceToolResult.error(
        DeviceErrorCode.invalidArgs,
        e.message?.toString() ?? e.toString(),
      );
    } on TimeoutException catch (e) {
      return DeviceToolResult.error(
        DeviceErrorCode.timeout,
        e.message ?? 'Desktop tool timed out after ${call.timeoutMs}ms.',
      );
    } on PlatformException catch (e) {
      final code = switch (e.code) {
        'invalid_args' => DeviceErrorCode.invalidArgs,
        'not_supported' => DeviceErrorCode.notSupported,
        'capability_disabled' || 'permission_denied' =>
          DeviceErrorCode.capabilityDisabled,
        'cancelled' => DeviceErrorCode.cancelled,
        'timeout' => DeviceErrorCode.timeout,
        _ => DeviceErrorCode.executionFailed,
      };
      return DeviceToolResult.error(
        code,
        e.message ?? 'Native desktop action failed (${e.code}).',
      );
    } on MissingPluginException {
      return DeviceToolResult.error(
        DeviceErrorCode.executionFailed,
        'Native desktop channel dev.ensemble.ensemble_client/desktop_device is unavailable.',
      );
    } catch (e) {
      return DeviceToolResult.error(
        DeviceErrorCode.executionFailed,
        e.toString(),
      );
    }
  }

  Future<CapabilityStatus> _linuxCapabilityStatus(DeviceCapability c) async {
    final env = _envLookup();
    final session = detectLinuxSession(env);

    if (session == LinuxSessionType.unknown) {
      return const CapabilityStatus(
        CapabilityState.missing,
        'No graphical session detected (XDG_SESSION_TYPE, DISPLAY, and WAYLAND_DISPLAY are unset).',
      );
    }

    if (session == LinuxSessionType.wayland) {
      final waylandDisplay = (env['WAYLAND_DISPLAY'] ?? '').trim();
      if (waylandDisplay.isEmpty) {
        return const CapabilityStatus(
          CapabilityState.missing,
          'Wayland session detected, but WAYLAND_DISPLAY is unset.',
        );
      }
      if (c == DeviceCapability.screen) {
        final grim = await _findExecutable('grim');
        if (grim != null) {
          return const CapabilityStatus(CapabilityState.granted);
        }
        return const CapabilityStatus(
          CapabilityState.missing,
          'Install "grim" for Wayland screen capture (e.g. sudo apt install grim / sudo dnf install grim).',
        );
      } else {
        final ydotool = await _findExecutable('ydotool');
        if (ydotool != null) {
          return const CapabilityStatus(CapabilityState.granted);
        }
        final wtype = await _findExecutable('wtype');
        if (wtype != null) {
          return const CapabilityStatus(
            CapabilityState.granted,
            'Found "wtype" (keyboard only). Install "ydotool" for pointer/scroll/drag input.',
          );
        }
        return const CapabilityStatus(
          CapabilityState.missing,
          'Install "ydotool" (mouse + keyboard, with ydotoold) or "wtype" (keyboard) for Wayland input.',
        );
      }
    }

    // X11 session: prefer native runner (XGetImage + XTest), fall back to xdotool.
    Map<Object?, Object?>? nativeCaps;
    try {
      nativeCaps =
          await _channel.invokeMethod<Map<Object?, Object?>>('checkCapabilities');
    } on MissingPluginException {
      nativeCaps = null;
    } on PlatformException {
      nativeCaps = null;
    }

    final xDisplay = (env['DISPLAY'] ?? '').trim();
    final hasDisplay =
        (nativeCaps?['hasDisplay'] as bool?) ?? xDisplay.isNotEmpty;
    if (!hasDisplay) {
      return const CapabilityStatus(
        CapabilityState.missing,
        'No X11 display available (DISPLAY is unset or unreachable).',
      );
    }

    if (c == DeviceCapability.screen) {
      final hasX11 = (nativeCaps?['hasX11'] as bool?) ?? false;
      if (hasX11) {
        return const CapabilityStatus(CapabilityState.granted);
      }
      final hint = nativeCaps?['error']?.toString();
      return CapabilityStatus(
        CapabilityState.missing,
        hint != null && hint.isNotEmpty
            ? hint
            : 'X11 screen capture is unavailable in the native runner.',
      );
    } else {
      final hasXTest = (nativeCaps?['hasXTest'] as bool?) ?? false;
      if (hasXTest) {
        return const CapabilityStatus(CapabilityState.granted);
      }
      final xdotool = await _findExecutable('xdotool');
      if (xdotool != null) {
        return const CapabilityStatus(CapabilityState.granted);
      }
      return const CapabilityStatus(
        CapabilityState.missing,
        'XTest extension (libxtst6) is unavailable and xdotool was not found. Install libxtst6 or xdotool.',
      );
    }
  }

  Future<CapabilityStatus> _windowsCapabilityStatus(DeviceCapability c) async {
    try {
      final resp =
          await _channel.invokeMethod<Map<Object?, Object?>>('checkCapabilities');
      final key = c == DeviceCapability.screen ? 'screen' : 'input';
      final ok = resp?[key] as bool? ?? true;
      if (ok) return const CapabilityStatus(CapabilityState.granted);
      final hint = resp?['error']?.toString();
      return CapabilityStatus(
        CapabilityState.missing,
        hint != null && hint.isNotEmpty
            ? hint
            : 'Windows desktop $key capability is unavailable.',
      );
    } on MissingPluginException {
      return const CapabilityStatus(
        CapabilityState.missing,
        'Native Windows desktop channel is unavailable.',
      );
    } on PlatformException catch (e) {
      return CapabilityStatus(
        CapabilityState.missing,
        e.message ?? 'Windows capability check failed.',
      );
    }
  }

  Future<CapabilityStatus> _macosCapabilityStatus(DeviceCapability c) async {
    try {
      final resp =
          await _channel.invokeMethod<Map<Object?, Object?>>('checkCapabilities');
      if (c == DeviceCapability.screen) {
        final granted = resp?['screen'] as bool? ?? false;
        return granted
            ? const CapabilityStatus(CapabilityState.granted)
            : const CapabilityStatus(
                CapabilityState.missing,
                'Grant Screen Recording permission in System Settings -> Privacy & Security -> Screen Recording.',
              );
      } else {
        final granted = resp?['input'] as bool? ?? false;
        return granted
            ? const CapabilityStatus(CapabilityState.granted)
            : const CapabilityStatus(
                CapabilityState.missing,
                'Grant Accessibility permission in System Settings -> Privacy & Security -> Accessibility.',
              );
      }
    } on MissingPluginException {
      return const CapabilityStatus(
        CapabilityState.missing,
        'Native macOS desktop channel is unavailable.',
      );
    } on PlatformException catch (e) {
      return CapabilityStatus(
        CapabilityState.missing,
        e.message ?? 'macOS capability check failed.',
      );
    }
  }

  bool get _isWaylandLinux =>
      _platform == DesktopHostPlatform.linux &&
      detectLinuxSession(_envLookup()) == LinuxSessionType.wayland;

  Future<DeviceToolResult> _executeScreenCapture(
    Map<String, dynamic> args,
    ExecutionContext ctx,
  ) async {
    final display = _readOptionalInt(args, 'display') ?? 0;
    if (display < 0) {
      throw const _InvalidToolArgsException('display must be >= 0.');
    }
    final maxWidth =
        _readOptionalInt(args, 'maxWidth') ?? kDefaultScreenCaptureMaxWidth;
    if (maxWidth < 1) {
      throw const _InvalidToolArgsException('maxWidth must be >= 1.');
    }

    if (_isWaylandLinux) {
      final wayland = LinuxWaylandBackend(
        findExecutable: _findExecutable,
        runProcess: _runProcess,
        channel: _channel,
      );
      final cap = await wayland.captureScreen(
        display: display,
        maxWidth: maxWidth,
        maxBytes: kMaxScreenCaptureJpegBytes,
      );
      final transform = DisplayCaptureTransform(
        display: cap.display,
        capturedWidth: cap.width,
        capturedHeight: cap.height,
        nativeWidth: cap.nativeWidth,
        nativeHeight: cap.nativeHeight,
        originX: cap.originX,
        originY: cap.originY,
      );
      _coordinates.recordCapture(transform);
      return DeviceToolResult.ok(
        content: [
          DeviceToolContent.image(
            data: base64Encode(cap.bytes),
            mimeType: 'image/jpeg',
          ),
        ],
        meta: <String, dynamic>{
          'width': cap.width,
          'height': cap.height,
          'scale': transform.scale,
          'display': cap.display,
        },
      );
    }

    final resp = await _channel.invokeMethod<Map<Object?, Object?>>(
      'captureScreen',
      <String, dynamic>{
        'display': display,
        'maxWidth': maxWidth,
        'maxBytes': kMaxScreenCaptureJpegBytes,
      },
    );
    if (resp == null) {
      return DeviceToolResult.error(
        DeviceErrorCode.executionFailed,
        'Native captureScreen returned null.',
      );
    }

    final rawBytes = resp['bytes'];
    if (rawBytes is! Uint8List || rawBytes.isEmpty) {
      return DeviceToolResult.error(
        DeviceErrorCode.executionFailed,
        'Native captureScreen did not return JPEG bytes.',
      );
    }
    final width = (resp['width'] as num?)?.toInt();
    final height = (resp['height'] as num?)?.toInt();
    final nativeWidth = (resp['nativeWidth'] as num?)?.toDouble();
    final nativeHeight = (resp['nativeHeight'] as num?)?.toDouble();
    final originX = (resp['originX'] as num?)?.toDouble() ?? 0.0;
    final originY = (resp['originY'] as num?)?.toDouble() ?? 0.0;
    final resolvedDisplay = (resp['display'] as num?)?.toInt() ?? display;

    if (width == null || height == null || width <= 0 || height <= 0) {
      return DeviceToolResult.error(
        DeviceErrorCode.executionFailed,
        'Native captureScreen returned invalid image dimensions.',
      );
    }

    final transform = DisplayCaptureTransform(
      display: resolvedDisplay,
      capturedWidth: width,
      capturedHeight: height,
      nativeWidth: nativeWidth ?? width.toDouble(),
      nativeHeight: nativeHeight ?? height.toDouble(),
      originX: originX,
      originY: originY,
    );
    _coordinates.recordCapture(transform);

    return DeviceToolResult.ok(
      content: [
        DeviceToolContent.image(
          data: base64Encode(rawBytes),
          mimeType: 'image/jpeg',
        ),
      ],
      meta: <String, dynamic>{
        'width': width,
        'height': height,
        'scale': transform.scale,
        'display': resolvedDisplay,
      },
    );
  }

  Future<DeviceToolResult> _executeInputClick(
    Map<String, dynamic> args,
    ExecutionContext ctx,
  ) async {
    final x = _readRequiredNum(args, 'x').toDouble();
    final y = _readRequiredNum(args, 'y').toDouble();
    final rawButton = args['button'];
    if (rawButton != null && rawButton is! String) {
      throw const _InvalidToolArgsException('button must be a string.');
    }
    final button = (rawButton as String?) ?? 'left';
    if (button != 'left' && button != 'right' && button != 'middle') {
      throw _InvalidToolArgsException('Unsupported mouse button "$button".');
    }
    final count = _readOptionalInt(args, 'count') ?? 1;
    if (count < 1) {
      throw const _InvalidToolArgsException('count must be >= 1.');
    }

    final mapped = _coordinates.mapPoint(x, y);
    if (_isWaylandLinux) {
      final wayland = LinuxWaylandBackend(
        findExecutable: _findExecutable,
        runProcess: _runProcess,
      );
      await wayland.inputClick(
        x: mapped.x,
        y: mapped.y,
        button: button,
        count: count,
      );
      return DeviceToolResult.text('ok');
    }

    await _invokeLinuxInputWithXdotoolFallback(
      'inputClick',
      <String, dynamic>{
        'x': mapped.x,
        'y': mapped.y,
        'button': button,
        'count': count,
      },
      xdotoolFallback: (xdotool) async {
        final btn = switch (button) {
          'right' => '3',
          'middle' => '2',
          _ => '1',
        };
        await _runXdotool(xdotool, [
          'mousemove',
          '--sync',
          '${mapped.x.round()}',
          '${mapped.y.round()}',
          'click',
          '--repeat',
          '$count',
          btn,
        ]);
      },
    );
    return DeviceToolResult.text('ok');
  }

  Future<DeviceToolResult> _executeInputType(
    Map<String, dynamic> args,
    ExecutionContext ctx,
  ) async {
    final text = args['text'];
    if (text is! String) {
      throw const _InvalidToolArgsException('text must be a string.');
    }
    if (text.isEmpty) {
      return DeviceToolResult.text('ok');
    }

    if (_isWaylandLinux) {
      final wayland = LinuxWaylandBackend(
        findExecutable: _findExecutable,
        runProcess: _runProcess,
      );
      await wayland.inputType(text);
      return DeviceToolResult.text('ok');
    }

    await _invokeLinuxInputWithXdotoolFallback(
      'inputType',
      <String, dynamic>{'text': text},
      xdotoolFallback: (xdotool) =>
          _runXdotool(xdotool, ['type', '--clearmodifiers', '--', text]),
    );
    return DeviceToolResult.text('ok');
  }

  Future<DeviceToolResult> _executeInputKey(
    Map<String, dynamic> args,
    ExecutionContext ctx,
  ) async {
    final rawKeys = args['keys'];
    if (rawKeys is! String || rawKeys.isEmpty) {
      throw const _InvalidToolArgsException('keys must be a non-empty string.');
    }
    final chord = DesktopKeyParser.parse(rawKeys);

    if (_isWaylandLinux) {
      final wayland = LinuxWaylandBackend(
        findExecutable: _findExecutable,
        runProcess: _runProcess,
      );
      await wayland.inputKey(chord);
      return DeviceToolResult.text('ok');
    }

    await _invokeLinuxInputWithXdotoolFallback(
      'inputKey',
      chord.toChannelArgs(),
      xdotoolFallback: (xdotool) =>
          _runXdotool(xdotool, ['key', _toXdotoolChord(chord)]),
    );
    return DeviceToolResult.text('ok');
  }

  Future<DeviceToolResult> _executeInputScroll(
    Map<String, dynamic> args,
    ExecutionContext ctx,
  ) async {
    final x = _readRequiredNum(args, 'x').toDouble();
    final y = _readRequiredNum(args, 'y').toDouble();
    final dx = _readRequiredNum(args, 'dx').toDouble();
    final dy = _readRequiredNum(args, 'dy').toDouble();

    final mapped = _coordinates.mapPoint(x, y);
    if (_isWaylandLinux) {
      final wayland = LinuxWaylandBackend(
        findExecutable: _findExecutable,
        runProcess: _runProcess,
      );
      await wayland.inputScroll(
        x: mapped.x,
        y: mapped.y,
        dx: dx,
        dy: dy,
      );
      return DeviceToolResult.text('ok');
    }

    await _invokeLinuxInputWithXdotoolFallback(
      'inputScroll',
      <String, dynamic>{
        'x': mapped.x,
        'y': mapped.y,
        'dx': dx,
        'dy': dy,
      },
      xdotoolFallback: (xdotool) async {
        await _runXdotool(xdotool, [
          'mousemove',
          '--sync',
          '${mapped.x.round()}',
          '${mapped.y.round()}',
        ]);
        final vSteps = _discreteScrollSteps(dy);
        if (vSteps != 0) {
          final btn = vSteps > 0 ? '5' : '4';
          await _runXdotool(xdotool, [
            'click',
            '--repeat',
            '${vSteps.abs()}',
            btn,
          ]);
        }
        final hSteps = _discreteScrollSteps(dx);
        if (hSteps != 0) {
          final btn = hSteps > 0 ? '7' : '6';
          await _runXdotool(xdotool, [
            'click',
            '--repeat',
            '${hSteps.abs()}',
            btn,
          ]);
        }
      },
    );
    return DeviceToolResult.text('ok');
  }

  Future<DeviceToolResult> _executeInputDrag(
    Map<String, dynamic> args,
    ExecutionContext ctx,
  ) async {
    final x1 = _readRequiredNum(args, 'x1').toDouble();
    final y1 = _readRequiredNum(args, 'y1').toDouble();
    final x2 = _readRequiredNum(args, 'x2').toDouble();
    final y2 = _readRequiredNum(args, 'y2').toDouble();
    final durationMs = _readOptionalInt(args, 'durationMs') ?? 300;
    if (durationMs < 1) {
      throw const _InvalidToolArgsException('durationMs must be >= 1.');
    }

    final p1 = _coordinates.mapPoint(x1, y1);
    final p2 = _coordinates.mapPoint(x2, y2);

    if (_isWaylandLinux) {
      final wayland = LinuxWaylandBackend(
        findExecutable: _findExecutable,
        runProcess: _runProcess,
      );
      await wayland.inputDrag(
        x1: p1.x,
        y1: p1.y,
        x2: p2.x,
        y2: p2.y,
        durationMs: durationMs,
      );
      return DeviceToolResult.text('ok');
    }

    await _invokeLinuxInputWithXdotoolFallback(
      'inputDrag',
      <String, dynamic>{
        'x1': p1.x,
        'y1': p1.y,
        'x2': p2.x,
        'y2': p2.y,
        'durationMs': durationMs,
      },
      xdotoolFallback: (xdotool) async {
        await _runXdotool(xdotool, [
          'mousemove',
          '--sync',
          '${p1.x.round()}',
          '${p1.y.round()}',
          'mousedown',
          '1',
          'mousemove',
          '--sync',
          '${p2.x.round()}',
          '${p2.y.round()}',
          'mouseup',
          '1',
        ]);
      },
    );
    return DeviceToolResult.text('ok');
  }

  Future<void> _invokeLinuxInputWithXdotoolFallback(
    String method,
    Map<String, dynamic> args, {
    required Future<void> Function(String xdotool) xdotoolFallback,
  }) async {
    try {
      await _channel.invokeMethod<void>(method, args);
    } on PlatformException catch (e) {
      if (_platform == DesktopHostPlatform.linux && e.code == 'xtest_missing') {
        final xdotool = await _findExecutable('xdotool');
        if (xdotool != null) {
          await xdotoolFallback(xdotool);
          return;
        }
      }
      rethrow;
    }
  }

  Future<void> _runXdotool(String xdotool, List<String> args) async {
    final res = await _runProcess(
      xdotool,
      args,
      timeout: const Duration(seconds: 10),
    );
    if (res.exitCode != 0) {
      throw StateError(
        'xdotool failed (exit ${res.exitCode}): ${res.stderr.trim()}',
      );
    }
  }

  static String _toXdotoolChord(ParsedKeyChord chord) {
    final mods = chord.modifiers.map((m) => switch (m) {
          DesktopKeyModifier.ctrl => 'ctrl',
          DesktopKeyModifier.alt => 'alt',
          DesktopKeyModifier.shift => 'shift',
          DesktopKeyModifier.meta => 'super',
        });
    final key = switch (chord.key) {
      'enter' => 'Return',
      'tab' => 'Tab',
      'esc' => 'Escape',
      'backspace' => 'BackSpace',
      'delete' => 'Delete',
      'up' => 'Up',
      'down' => 'Down',
      'left' => 'Left',
      'right' => 'Right',
      'home' => 'Home',
      'end' => 'End',
      'pageup' => 'Prior',
      'pagedown' => 'Next',
      'space' => 'space',
      '+' => 'plus',
      '-' => 'minus',
      '=' => 'equal',
      '[' => 'bracketleft',
      ']' => 'bracketright',
      '\\' => 'backslash',
      ';' => 'semicolon',
      "'" => 'apostrophe',
      ',' => 'comma',
      '.' => 'period',
      '/' => 'slash',
      '`' => 'grave',
      '!' => 'exclam',
      '@' => 'at',
      '#' => 'numbersign',
      r'$' => 'dollar',
      '%' => 'percent',
      '^' => 'asciicircum',
      '&' => 'ampersand',
      '*' => 'asterisk',
      '(' => 'parenleft',
      ')' => 'parenright',
      '_' => 'underscore',
      '{' => 'braceleft',
      '}' => 'braceright',
      '|' => 'bar',
      ':' => 'colon',
      '"' => 'quotedbl',
      '<' => 'less',
      '>' => 'greater',
      '?' => 'question',
      '~' => 'asciitilde',
      'f1' => 'F1',
      'f2' => 'F2',
      'f3' => 'F3',
      'f4' => 'F4',
      'f5' => 'F5',
      'f6' => 'F6',
      'f7' => 'F7',
      'f8' => 'F8',
      'f9' => 'F9',
      'f10' => 'F10',
      'f11' => 'F11',
      'f12' => 'F12',
      _ => chord.key,
    };
    return [...mods, key].join('+');
  }

  static int _discreteScrollSteps(double delta) {
    if (delta == 0) return 0;
    if (delta.abs() < 20) {
      return delta > 0 ? delta.ceil() : delta.floor();
    }
    final steps = (delta / 40.0).round();
    return steps == 0 ? (delta > 0 ? 1 : -1) : steps;
  }

  static num _readRequiredNum(Map<String, dynamic> args, String key) {
    final val = args[key];
    if (val is num && val.isFinite) return val;
    throw _InvalidToolArgsException('$key must be a finite number.');
  }

  static int? _readOptionalInt(Map<String, dynamic> args, String key) {
    final val = args[key];
    if (val == null) return null;
    if (val is int) return val;
    if (val is num && val.isFinite) return val.round();
    throw _InvalidToolArgsException('$key must be an integer.');
  }

  static DesktopHostPlatform _detectPlatform() {
    if (Platform.isLinux) return DesktopHostPlatform.linux;
    if (Platform.isWindows) return DesktopHostPlatform.windows;
    if (Platform.isMacOS) return DesktopHostPlatform.macos;
    return DesktopHostPlatform.unsupported;
  }

  static Future<String?> _defaultFindExecutable(String executable) async {
    final finder = Platform.isWindows ? 'where' : 'which';
    try {
      final result = await Process.run(finder, [executable]);
      if (result.exitCode != 0) return null;
      final out = result.stdout.toString().trim();
      if (out.isEmpty) return null;
      return out.split('\n').first.trim();
    } catch (_) {
      return null;
    }
  }

  static Future<ProcessRunResult> _defaultRunProcess(
    String executable,
    List<String> arguments, {
    List<int>? stdinBytes,
    Duration? timeout,
  }) async {
    final process = await Process.start(executable, arguments);
    final stdoutFuture = process.stdout.fold<List<int>>(
      <int>[],
      (acc, chunk) => acc..addAll(chunk),
    );
    final stderrFuture = process.stderr.transform(utf8.decoder).join();
    if (stdinBytes != null) {
      process.stdin.add(stdinBytes);
    }
    await process.stdin.close();

    final exitFuture = process.exitCode;
    final exitCode = timeout != null
        ? await exitFuture.timeout(
            timeout,
            onTimeout: () {
              process.kill(ProcessSignal.sigkill);
              throw TimeoutException(
                'Process "$executable" timed out after ${timeout.inMilliseconds}ms.',
              );
            },
          )
        : await exitFuture;

    final stdoutBytes = Uint8List.fromList(await stdoutFuture);
    final stderrStr = await stderrFuture;
    return ProcessRunResult(
      exitCode: exitCode,
      stdoutBytes: stdoutBytes,
      stderr: stderrStr,
    );
  }
}

class _InvalidToolArgsException implements Exception {
  const _InvalidToolArgsException(this.message);
  final String message;
}
