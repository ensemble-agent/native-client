import 'dart:convert';
import 'dart:typed_data';

import 'desktop_platform_channel.dart';
import 'jpeg_utils.dart';
import 'key_parser.dart';

enum LinuxSessionType { x11, wayland, unknown }

/// Detects the active Linux graphical session from `XDG_SESSION_TYPE`,
/// `WAYLAND_DISPLAY`, and `DISPLAY`.
LinuxSessionType detectLinuxSession(Map<String, String> env) {
  final xdg = (env['XDG_SESSION_TYPE'] ?? '').trim().toLowerCase();
  final waylandDisplay = (env['WAYLAND_DISPLAY'] ?? '').trim();
  final xDisplay = (env['DISPLAY'] ?? '').trim();

  if (xdg == 'wayland') return LinuxSessionType.wayland;
  if (xdg == 'x11') return LinuxSessionType.x11;
  if (waylandDisplay.isNotEmpty) return LinuxSessionType.wayland;
  if (xDisplay.isNotEmpty) return LinuxSessionType.x11;
  return LinuxSessionType.unknown;
}

class WaylandOutputInfo {
  const WaylandOutputInfo({
    required this.name,
    required this.x,
    required this.y,
    required this.width,
    required this.height,
  });

  final String name;
  final double x;
  final double y;
  final double width;
  final double height;
}

class WaylandCaptureResult {
  const WaylandCaptureResult({
    required this.bytes,
    required this.width,
    required this.height,
    required this.nativeWidth,
    required this.nativeHeight,
    required this.originX,
    required this.originY,
    required this.display,
  });

  final Uint8List bytes;
  final int width;
  final int height;
  final double nativeWidth;
  final double nativeHeight;
  final double originX;
  final double originY;
  final int display;
}

/// Wayland backend preferring `grim` for screen capture and `ydotool`/`wtype`
/// for input injection.
class LinuxWaylandBackend {
  LinuxWaylandBackend({
    required this.findExecutable,
    required this.runProcess,
    this.channel,
  });

  final ExecutableLookup findExecutable;
  final ProcessRunner runProcess;
  final DesktopChannelClient? channel;

  Future<List<WaylandOutputInfo>> listOutputs() async {
    // Try wlr-randr --json first, then swaymsg -t get_outputs.
    final wlrRandr = await findExecutable('wlr-randr');
    if (wlrRandr != null) {
      final res = await runProcess(
        wlrRandr,
        const ['--json'],
        timeout: const Duration(seconds: 3),
      );
      if (res.exitCode == 0) {
        final parsed = _parseOutputsJson(utf8.decode(res.stdoutBytes));
        if (parsed.isNotEmpty) return parsed;
      }
    }

    final swaymsg = await findExecutable('swaymsg');
    if (swaymsg != null) {
      final res = await runProcess(
        swaymsg,
        const ['-t', 'get_outputs', '-r'],
        timeout: const Duration(seconds: 3),
      );
      if (res.exitCode == 0) {
        final parsed = _parseOutputsJson(utf8.decode(res.stdoutBytes));
        if (parsed.isNotEmpty) return parsed;
      }
    }

    return const [];
  }

  List<WaylandOutputInfo> _parseOutputsJson(String raw) {
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! List) return const [];
      final outputs = <WaylandOutputInfo>[];
      for (final item in decoded) {
        if (item is! Map) continue;
        if (item['enabled'] == false || item['active'] == false) continue;
        final name = item['name']?.toString();
        if (name == null || name.isEmpty) continue;

        double x = 0;
        double y = 0;
        double w = 0;
        double h = 0;

        final rect = item['rect'];
        if (rect is Map) {
          x = (rect['x'] as num?)?.toDouble() ?? 0;
          y = (rect['y'] as num?)?.toDouble() ?? 0;
          w = (rect['width'] as num?)?.toDouble() ?? 0;
          h = (rect['height'] as num?)?.toDouble() ?? 0;
        } else {
          final pos = item['position'];
          if (pos is Map) {
            x = (pos['x'] as num?)?.toDouble() ?? 0;
            y = (pos['y'] as num?)?.toDouble() ?? 0;
          }
          final modes = item['modes'];
          if (modes is List) {
            for (final m in modes) {
              if (m is Map && m['current'] == true) {
                final scale = (item['scale'] as num?)?.toDouble() ?? 1.0;
                final rawW = (m['width'] as num?)?.toDouble() ?? 0;
                final rawH = (m['height'] as num?)?.toDouble() ?? 0;
                w = scale > 0 ? rawW / scale : rawW;
                h = scale > 0 ? rawH / scale : rawH;
                break;
              }
            }
          }
        }
        if (w > 0 && h > 0) {
          outputs.add(
            WaylandOutputInfo(name: name, x: x, y: y, width: w, height: h),
          );
        }
      }
      return outputs;
    } catch (_) {
      return const [];
    }
  }

  Future<WaylandCaptureResult> captureScreen({
    required int display,
    required int maxWidth,
    required int maxBytes,
  }) async {
    final grim = await findExecutable('grim');
    if (grim == null) {
      throw StateError(
        'grim is not installed. Install grim for Wayland screen capture.',
      );
    }

    final outputs = await listOutputs();
    WaylandOutputInfo? selectedOutput;
    if (outputs.isNotEmpty) {
      if (display < 0 || display >= outputs.length) {
        throw RangeError.range(display, 0, outputs.length - 1, 'display');
      }
      selectedOutput = outputs[display];
    } else if (display != 0) {
      throw RangeError.value(
        display,
        'display',
        'Only display 0 is available when output enumeration is unavailable.',
      );
    }

    final args = <String>['-t', 'jpeg', '-q', '85'];
    if (selectedOutput != null) {
      args.addAll(['-o', selectedOutput.name]);
      if (selectedOutput.width > maxWidth && maxWidth > 0) {
        final factor = maxWidth / selectedOutput.width;
        args.addAll(['-s', factor.toStringAsFixed(4)]);
      }
    }
    args.add('-');

    var res = await runProcess(
      grim,
      args,
      timeout: const Duration(seconds: 15),
    );
    if (res.exitCode != 0) {
      throw StateError(
        'grim failed (exit ${res.exitCode}): ${res.stderr.trim()}',
      );
    }

    var jpegBytes = res.stdoutBytes;
    var dims = readJpegDimensions(jpegBytes);
    if (dims == null) {
      throw StateError('grim produced invalid JPEG output.');
    }

    // If output geometry wasn't known beforehand and captured width exceeds
    // maxWidth, or JPEG exceeds maxBytes, try re-encoding via native gdk-pixbuf
    // or re-invoking grim with -s.
    final nativeW = selectedOutput?.width ?? dims.width.toDouble();
    final nativeH = selectedOutput?.height ?? dims.height.toDouble();
    final originX = selectedOutput?.x ?? 0.0;
    final originY = selectedOutput?.y ?? 0.0;

    if (dims.width > maxWidth || jpegBytes.length > maxBytes) {
      final reencoded = await _tryReencodeJpeg(
        jpegBytes,
        maxWidth: maxWidth,
        maxBytes: maxBytes,
      );
      if (reencoded != null) {
        jpegBytes = reencoded.bytes;
        dims = (width: reencoded.width, height: reencoded.height);
      } else if (dims.width > maxWidth) {
        final factor = maxWidth / dims.width;
        final scaledArgs = <String>[
          '-t',
          'jpeg',
          '-q',
          '75',
          if (selectedOutput != null) ...['-o', selectedOutput.name],
          '-s',
          factor.toStringAsFixed(4),
          '-',
        ];
        res = await runProcess(
          grim,
          scaledArgs,
          timeout: const Duration(seconds: 15),
        );
        if (res.exitCode == 0) {
          final scaledDims = readJpegDimensions(res.stdoutBytes);
          if (scaledDims != null) {
            jpegBytes = res.stdoutBytes;
            dims = scaledDims;
          }
        }
      }
    }

    if (jpegBytes.length > maxBytes) {
      throw StateError(
        'Captured JPEG (${jpegBytes.length} bytes) exceeds $maxBytes byte limit.',
      );
    }

    return WaylandCaptureResult(
      bytes: jpegBytes,
      width: dims.width,
      height: dims.height,
      nativeWidth: nativeW,
      nativeHeight: nativeH,
      originX: originX,
      originY: originY,
      display: display,
    );
  }

  Future<({Uint8List bytes, int width, int height})?> _tryReencodeJpeg(
    Uint8List jpegBytes, {
    required int maxWidth,
    required int maxBytes,
  }) async {
    final ch = channel;
    if (ch == null) return null;
    try {
      final resp = await ch.invokeMethod<Map<Object?, Object?>>(
        'reencodeJpeg',
        <String, dynamic>{
          'bytes': jpegBytes,
          'maxWidth': maxWidth,
          'maxBytes': maxBytes,
        },
      );
      if (resp == null) return null;
      final outBytes = resp['bytes'];
      final w = (resp['width'] as num?)?.toInt();
      final h = (resp['height'] as num?)?.toInt();
      if (outBytes is Uint8List && w != null && h != null) {
        return (bytes: outBytes, width: w, height: h);
      }
    } catch (_) {
      return null;
    }
    return null;
  }

  Future<void> inputClick({
    required double x,
    required double y,
    required String button,
    required int count,
  }) async {
    final ydotool = await findExecutable('ydotool');
    if (ydotool == null) {
      throw StateError(
        'Mouse input on Wayland requires ydotool (and ydotoold running).',
      );
    }
    await _ydotoolMove(ydotool, x, y);
    final buttonCode = switch (button) {
      'right' => '0xC1',
      'middle' => '0xC2',
      _ => '0xC0',
    };
    final args = <String>['click'];
    if (count > 1) {
      args.addAll(['--repeat', '$count']);
    }
    args.add(buttonCode);
    await _runChecked(ydotool, args);
  }

  Future<void> inputScroll({
    required double x,
    required double y,
    required double dx,
    required double dy,
  }) async {
    final ydotool = await findExecutable('ydotool');
    if (ydotool == null) {
      throw StateError(
        'Scroll input on Wayland requires ydotool (and ydotoold running).',
      );
    }
    await _ydotoolMove(ydotool, x, y);
    final wheelY = _scrollSteps(dy);
    final wheelX = _scrollSteps(dx);
    if (wheelY != 0 || wheelX != 0) {
      // ydotool mousemove -w -x <horiz> -y <vert>; positive vertical scrolls up in ydotool.
      await _runChecked(ydotool, [
        'mousemove',
        '-w',
        '-x',
        '${-wheelX}',
        '-y',
        '${-wheelY}',
      ]);
    }
  }

  Future<void> inputDrag({
    required double x1,
    required double y1,
    required double x2,
    required double y2,
    required int durationMs,
  }) async {
    final ydotool = await findExecutable('ydotool');
    if (ydotool == null) {
      throw StateError(
        'Drag input on Wayland requires ydotool (and ydotoold running).',
      );
    }
    await _ydotoolMove(ydotool, x1, y1);
    await _runChecked(ydotool, const ['click', '0x40']); // left down
    const steps = 10;
    final stepDelayMs = (durationMs / steps).round().clamp(5, 100);
    for (var i = 1; i <= steps; i++) {
      final t = i / steps;
      final cx = x1 + (x2 - x1) * t;
      final cy = y1 + (y2 - y1) * t;
      await _ydotoolMove(ydotool, cx, cy);
      await Future<void>.delayed(Duration(milliseconds: stepDelayMs));
    }
    await _runChecked(ydotool, const ['click', '0x80']); // left up
  }

  Future<void> inputType(String text) async {
    final wtype = await findExecutable('wtype');
    if (wtype != null) {
      await _runChecked(
        wtype,
        const ['-'],
        stdinBytes: utf8.encode(text),
      );
      return;
    }

    final ydotool = await findExecutable('ydotool');
    if (ydotool != null) {
      await _runChecked(
        ydotool,
        const ['type', '--file', '-'],
        stdinBytes: utf8.encode(text),
      );
      return;
    }

    throw StateError(
      'Text input on Wayland requires ydotool or wtype.',
    );
  }

  Future<void> inputKey(ParsedKeyChord chord) async {
    final wtype = await findExecutable('wtype');
    if (wtype != null) {
      final args = <String>[];
      for (final mod in chord.modifiers) {
        args.addAll(['-M', _wtypeModifier(mod)]);
      }
      args.addAll(['-k', _wtypeKey(chord.key)]);
      for (final mod in chord.modifiers.reversed) {
        args.addAll(['-m', _wtypeModifier(mod)]);
      }
      await _runChecked(wtype, args);
      return;
    }

    final ydotool = await findExecutable('ydotool');
    if (ydotool != null) {
      final modCodes = chord.modifiers.map(_evdevModifierCode).toList();
      final keyCode = _evdevKeyCode(chord.key);
      if (keyCode == null) {
        throw ArgumentError('Unsupported key "${chord.key}" for ydotool.');
      }
      final seq = <String>[
        for (final m in modCodes) '$m:1',
        '$keyCode:1',
        '$keyCode:0',
        for (final m in modCodes.reversed) '$m:0',
      ];
      await _runChecked(ydotool, ['key', ...seq]);
      return;
    }

    throw StateError(
      'Key input on Wayland requires ydotool or wtype.',
    );
  }

  Future<void> _ydotoolMove(String ydotool, double x, double y) {
    return _runChecked(ydotool, [
      'mousemove',
      '--absolute',
      '-x',
      '${x.round()}',
      '-y',
      '${y.round()}',
    ]);
  }

  Future<void> _runChecked(
    String exe,
    List<String> args, {
    List<int>? stdinBytes,
  }) async {
    final res = await runProcess(
      exe,
      args,
      stdinBytes: stdinBytes,
      timeout: const Duration(seconds: 10),
    );
    if (res.exitCode != 0) {
      throw StateError(
        '$exe ${args.join(' ')} failed (exit ${res.exitCode}): ${res.stderr.trim()}',
      );
    }
  }

  static int _scrollSteps(double delta) {
    if (delta == 0) return 0;
    if (delta.abs() < 20) {
      return delta > 0 ? delta.ceil() : delta.floor();
    }
    final steps = (delta / 40.0).round();
    if (steps == 0) return delta > 0 ? 1 : -1;
    return steps;
  }

  static String _wtypeModifier(DesktopKeyModifier mod) => switch (mod) {
        DesktopKeyModifier.ctrl => 'ctrl',
        DesktopKeyModifier.alt => 'alt',
        DesktopKeyModifier.shift => 'shift',
        DesktopKeyModifier.meta => 'logo',
      };

  static String _wtypeKey(String key) => switch (key) {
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
        _ => key,
      };

  static int _evdevModifierCode(DesktopKeyModifier mod) => switch (mod) {
        DesktopKeyModifier.ctrl => 29, // KEY_LEFTCTRL
        DesktopKeyModifier.alt => 56, // KEY_LEFTALT
        DesktopKeyModifier.shift => 42, // KEY_LEFTSHIFT
        DesktopKeyModifier.meta => 125, // KEY_LEFTMETA
      };

  static const Map<String, int> _evdevKeyCodes = {
    'esc': 1,
    '1': 2,
    '2': 3,
    '3': 4,
    '4': 5,
    '5': 6,
    '6': 7,
    '7': 8,
    '8': 9,
    '9': 10,
    '0': 11,
    '-': 12,
    '=': 13,
    '+': 13,
    'backspace': 14,
    'tab': 15,
    'q': 16,
    'w': 17,
    'e': 18,
    'r': 19,
    't': 20,
    'y': 21,
    'u': 22,
    'i': 23,
    'o': 24,
    'p': 25,
    '[': 26,
    ']': 27,
    'enter': 28,
    'a': 30,
    's': 31,
    'd': 32,
    'f': 33,
    'g': 34,
    'h': 35,
    'j': 36,
    'k': 37,
    'l': 38,
    ';': 39,
    "'": 40,
    '`': 41,
    '\\': 43,
    'z': 44,
    'x': 45,
    'c': 46,
    'v': 47,
    'b': 48,
    'n': 49,
    'm': 50,
    ',': 51,
    '.': 52,
    '/': 53,
    'space': 57,
    'f1': 59,
    'f2': 60,
    'f3': 61,
    'f4': 62,
    'f5': 63,
    'f6': 64,
    'f7': 65,
    'f8': 66,
    'f9': 67,
    'f10': 68,
    'f11': 87,
    'f12': 88,
    'home': 102,
    'up': 103,
    'pageup': 104,
    'left': 105,
    'right': 106,
    'end': 107,
    'down': 108,
    'pagedown': 109,
    'delete': 111,
  };

  static int? _evdevKeyCode(String key) => _evdevKeyCodes[key];
}
