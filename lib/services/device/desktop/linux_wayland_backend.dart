import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import '../device_executor.dart';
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

  Future<List<WaylandOutputInfo>> listOutputs({
    CancellationToken? cancel,
  }) async {
    _throwIfCancelled(cancel);
    // Try wlr-randr --json first, then swaymsg -t get_outputs.
    final wlrRandr = await findExecutable('wlr-randr');
    _throwIfCancelled(cancel);
    if (wlrRandr != null) {
      final res = await runProcess(
        wlrRandr,
        const ['--json'],
        timeout: const Duration(seconds: 3),
        cancel: cancel,
      );
      if (res.exitCode == 0) {
        final parsed = _parseOutputsJson(utf8.decode(res.stdoutBytes));
        if (parsed.isNotEmpty) return parsed;
      }
    }

    final swaymsg = await findExecutable('swaymsg');
    _throwIfCancelled(cancel);
    if (swaymsg != null) {
      final res = await runProcess(
        swaymsg,
        const ['-t', 'get_outputs', '-r'],
        timeout: const Duration(seconds: 3),
        cancel: cancel,
      );
      if (res.exitCode == 0) {
        final parsed = _parseOutputsJson(utf8.decode(res.stdoutBytes));
        if (parsed.isNotEmpty) return parsed;
      }
    }

    final hyprctl = await findExecutable('hyprctl');
    _throwIfCancelled(cancel);
    if (hyprctl != null) {
      final res = await runProcess(
        hyprctl,
        const ['monitors', '-j'],
        timeout: const Duration(seconds: 3),
        cancel: cancel,
      );
      if (res.exitCode == 0) {
        final parsed = _parseOutputsJson(utf8.decode(res.stdoutBytes));
        if (parsed.isNotEmpty) return parsed;
      }
    }

    final kscreenDoctor = await findExecutable('kscreen-doctor');
    _throwIfCancelled(cancel);
    if (kscreenDoctor != null) {
      final res = await runProcess(
        kscreenDoctor,
        const ['-j'],
        timeout: const Duration(seconds: 3),
        cancel: cancel,
      );
      if (res.exitCode == 0) {
        final parsed = _parseKScreenOutputsJson(utf8.decode(res.stdoutBytes));
        if (parsed.isNotEmpty) return parsed;
      }
    }

    // GNOME Wayland (Mutter): query org.gnome.Mutter.DisplayConfig.GetCurrentState.
    final python3 = await findExecutable('python3');
    _throwIfCancelled(cancel);
    if (python3 != null) {
      try {
        final res = await runProcess(
          python3,
          const ['-c', gnomeDisplayConfigPython],
          timeout: const Duration(seconds: 3),
          cancel: cancel,
        );
        if (res.exitCode == 0) {
          final parsed = _parseGnomeOutputsJson(utf8.decode(res.stdoutBytes));
          if (parsed.isNotEmpty) return parsed;
        }
      } on DesktopCancelledException {
        rethrow;
      } catch (_) {
        // Ignore if not running GNOME or PyGObject is unavailable.
      }
    }

    return const [];
  }

  List<WaylandOutputInfo> _parseGnomeOutputsJson(String raw) {
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! List) return const [];
      final outputs = <WaylandOutputInfo>[];
      for (final item in decoded) {
        if (item is! Map) continue;
        final name = item['name']?.toString();
        if (name == null || name.isEmpty) continue;
        final x = (item['x'] as num?)?.toDouble() ?? 0;
        final y = (item['y'] as num?)?.toDouble() ?? 0;
        final w = (item['width'] as num?)?.toDouble() ?? 0;
        final h = (item['height'] as num?)?.toDouble() ?? 0;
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

  /// Queries `org.gnome.Mutter.DisplayConfig.GetCurrentState` and prints a
  /// JSON list of active logical monitors (primary monitor first).
  static const String gnomeDisplayConfigPython = r'''
import json, sys
try:
    import gi
    gi.require_version("Gio", "2.0")
    from gi.repository import Gio, GLib
except Exception:
    sys.exit(2)

try:
    bus = Gio.bus_get_sync(Gio.BusType.SESSION, None)
    res = bus.call_sync(
        "org.gnome.Mutter.DisplayConfig",
        "/org/gnome/Mutter/DisplayConfig",
        "org.gnome.Mutter.DisplayConfig",
        "GetCurrentState",
        None,
        None,
        Gio.DBusCallFlags.NONE,
        2500,
        None,
    )
    _serial, monitors, logical_monitors, state_props = res.unpack()
except Exception:
    sys.exit(1)

layout_mode = state_props.get("layout-mode", 1) if isinstance(state_props, dict) else 1
current_modes = {}
for spec, modes, _mprops in monitors:
    connector = spec[0]
    for mode in modes:
        _mid, mw, mh, _rate, _pref, _supp, mode_props = mode
        if isinstance(mode_props, dict) and mode_props.get("is-current"):
            current_modes[connector] = (float(mw), float(mh))
            break

outputs = []
for lm in logical_monitors:
    x, y, scale, transform, primary, specs, _lprops = lm
    if not specs:
        continue
    connector = specs[0][0]
    dims = current_modes.get(connector)
    if not dims:
        continue
    w, h = dims
    if int(transform) % 2 == 1:
        w, h = h, w
    s = float(scale) if float(scale) > 0 else 1.0
    if layout_mode != 2:
        w /= s
        h /= s
    outputs.append({
        "name": connector,
        "x": float(x),
        "y": float(y),
        "width": w,
        "height": h,
        "primary": bool(primary),
    })

outputs.sort(key=lambda o: (0 if o["primary"] else 1))
sys.stdout.write(json.dumps(outputs))
''';

  List<WaylandOutputInfo> _parseKScreenOutputsJson(String raw) {
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! Map) return const [];
      final rawOutputs = decoded['outputs'];
      if (rawOutputs is! List) return const [];
      final outputs = <WaylandOutputInfo>[];
      for (final item in rawOutputs) {
        if (item is! Map) continue;
        if (item['enabled'] != true) continue;
        final name = item['name']?.toString();
        if (name == null || name.isEmpty) continue;
        final pos = item['pos'];
        final size = item['size'];
        if (size is! Map) continue;
        final x = pos is Map ? (pos['x'] as num?)?.toDouble() ?? 0 : 0.0;
        final y = pos is Map ? (pos['y'] as num?)?.toDouble() ?? 0 : 0.0;
        final scale = (item['scale'] as num?)?.toDouble() ?? 1.0;
        final rawW = (size['width'] as num?)?.toDouble() ?? 0;
        final rawH = (size['height'] as num?)?.toDouble() ?? 0;
        final w = scale > 0 ? rawW / scale : rawW;
        final h = scale > 0 ? rawH / scale : rawH;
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

  List<WaylandOutputInfo> _parseOutputsJson(String raw) {
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! List) return const [];
      final outputs = <WaylandOutputInfo>[];
      for (final item in decoded) {
        if (item is! Map) continue;
        if (item['enabled'] == false ||
            item['active'] == false ||
            item['disabled'] == true) {
          continue;
        }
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
        } else if (item['width'] is num && item['height'] is num) {
          // Hyprland `hyprctl monitors -j` format.
          x = (item['x'] as num?)?.toDouble() ?? 0;
          y = (item['y'] as num?)?.toDouble() ?? 0;
          final scale = (item['scale'] as num?)?.toDouble() ?? 1.0;
          final rawW = (item['width'] as num).toDouble();
          final rawH = (item['height'] as num).toDouble();
          w = scale > 0 ? rawW / scale : rawW;
          h = scale > 0 ? rawH / scale : rawH;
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
    WaylandOutputInfo? overrideOutput,
    bool skipXdgPortal = false,
    CancellationToken? cancel,
    String? opId,
    void Function()? onNativeInvoke,
  }) async {
    _throwIfCancelled(cancel);
    WaylandOutputInfo? selectedOutput = overrideOutput;
    if (selectedOutput == null) {
      final outputs = await listOutputs(cancel: cancel);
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
    }

    final failures = <String>[];

    // 1. Prefer grim (wlroots compositors: Sway, Hyprland, river, labwc).
    final grim = await findExecutable('grim');
    _throwIfCancelled(cancel);
    if (grim != null) {
      try {
        return await _captureWithGrim(
          grim: grim,
          selectedOutput: selectedOutput,
          display: display,
          maxWidth: maxWidth,
          maxBytes: maxBytes,
          cancel: cancel,
          opId: opId,
          onNativeInvoke: onNativeInvoke,
        );
      } on DesktopCancelledException {
        rethrow;
      } catch (e) {
        failures.add('$e');
      }
    }

    // 2. Fallback for non-wlroots Wayland compositors (KDE Plasma / KWin,
    //    GNOME / Mutter, COSMIC, etc.) where grim fails with
    //    "compositor doesn't support the screen capture protocol".
    final fallback = await _captureWithDesktopFallback(
      selectedOutput: selectedOutput,
      display: display,
      maxWidth: maxWidth,
      maxBytes: maxBytes,
      failures: failures,
      skipXdgPortal: skipXdgPortal,
      cancel: cancel,
      opId: opId,
      onNativeInvoke: onNativeInvoke,
    );
    if (fallback != null) return fallback;

    final detail = failures.isEmpty ? '' : ' (${failures.join('; ')})';
    throw StateError(
      grim == null
          ? 'No supported Wayland screenshot tool found. Install grim (wlroots), spectacle (KDE), or gnome-screenshot (GNOME).$detail'
          : 'Wayland screen capture failed$detail. On non-wlroots compositors (KDE/GNOME), install spectacle or gnome-screenshot.',
    );
  }

  Future<WaylandCaptureResult> _captureWithGrim({
    required String grim,
    required WaylandOutputInfo? selectedOutput,
    required int display,
    required int maxWidth,
    required int maxBytes,
    CancellationToken? cancel,
    String? opId,
    void Function()? onNativeInvoke,
  }) async {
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
      cancel: cancel,
    );
    if (res.exitCode != 0) {
      throw StateError(
        'grim failed (exit ${res.exitCode}): ${res.stderr.trim()}',
      );
    }

    var jpegBytes = res.stdoutBytes;
    final initialDims = readJpegDimensions(jpegBytes);
    if (initialDims == null) {
      throw StateError('grim produced invalid JPEG output.');
    }
    var dims = initialDims;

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
        opId: opId,
        onNativeInvoke: onNativeInvoke,
      );
      _throwIfCancelled(cancel);
      if (reencoded != null) {
        jpegBytes = reencoded.bytes;
        dims = (width: reencoded.width, height: reencoded.height);
      } else {
        final attempts = <({int quality, double? scale})>[
          if (dims.width > maxWidth)
            (quality: 75, scale: maxWidth / dims.width),
          (quality: 55, scale: dims.width > maxWidth ? maxWidth / dims.width : null),
          (quality: 35, scale: dims.width > maxWidth ? maxWidth / dims.width : 0.75),
        ];
        for (final attempt in attempts) {
          if (jpegBytes.length <= maxBytes && dims.width <= maxWidth) break;
          final scaledArgs = <String>[
            '-t',
            'jpeg',
            '-q',
            '${attempt.quality}',
            if (selectedOutput != null) ...['-o', selectedOutput.name],
            if (attempt.scale != null) ...[
              '-s',
              attempt.scale!.toStringAsFixed(4),
            ],
            '-',
          ];
          _throwIfCancelled(cancel);
          res = await runProcess(
            grim,
            scaledArgs,
            timeout: const Duration(seconds: 15),
            cancel: cancel,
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

  Future<WaylandCaptureResult?> _captureWithDesktopFallback({
    required WaylandOutputInfo? selectedOutput,
    required int display,
    required int maxWidth,
    required int maxBytes,
    required List<String> failures,
    bool skipXdgPortal = false,
    CancellationToken? cancel,
    String? opId,
    void Function()? onNativeInvoke,
  }) async {
    final stamp = DateTime.now().microsecondsSinceEpoch;
    final tmpPath =
        '${Directory.systemTemp.path}/ensemble-wayland-capture-$stamp.png';
    final tmpFile = File(tmpPath);

    final strategies = <({
      String label,
      String exeName,
      List<String> args,
      Duration timeout,
    })>[
      (
        label: 'spectacle',
        exeName: 'spectacle',
        args: ['-b', '-n', '-f', '-o', tmpPath],
        timeout: const Duration(seconds: 8),
      ),
      if (!skipXdgPortal)
        (
          label: 'xdg-portal',
          exeName: 'python3',
          args: [
            '-c',
            _xdgPortalScreenshotPython,
            tmpPath,
          ],
          timeout: const Duration(seconds: 35),
        ),
      (
        label: 'gnome-shell-dbus',
        exeName: 'gdbus',
        args: [
          'call',
          '--session',
          '--dest',
          'org.gnome.Shell.Screenshot',
          '--object-path',
          '/org/gnome/Shell/Screenshot',
          '--method',
          'org.gnome.Shell.Screenshot.Screenshot',
          'false',
          'false',
          tmpPath,
        ],
        timeout: const Duration(seconds: 5),
      ),
      (
        label: 'gnome-screenshot',
        exeName: 'gnome-screenshot',
        args: ['-f', tmpPath],
        timeout: const Duration(seconds: 5),
      ),
    ];

    try {
      for (final strat in strategies) {
        _throwIfCancelled(cancel);
        final exe = await findExecutable(strat.exeName);
        _throwIfCancelled(cancel);
        if (exe == null) continue;

        try {
          if (await tmpFile.exists()) {
            await tmpFile.delete();
          }
        } catch (_) {}

        ProcessRunResult res;
        try {
          res = await runProcess(
            exe,
            strat.args,
            timeout: strat.timeout,
            cancel: cancel,
          );
        } on DesktopCancelledException {
          rethrow;
        } catch (e) {
          failures.add('${strat.label} failed: $e');
          continue;
        }
        if (res.exitCode != 0) {
          final stderr = res.stderr.trim();
          failures.add(
            '${strat.label} failed (exit ${res.exitCode})${stderr.isNotEmpty ? ': $stderr' : ''}',
          );
          continue;
        }

        Uint8List rawBytes;
        try {
          if (!await tmpFile.exists()) {
            failures.add('${strat.label} produced no output file');
            continue;
          }
          rawBytes = await tmpFile.readAsBytes();
        } catch (e) {
          failures.add('${strat.label} output read failed: $e');
          continue;
        }

        if (rawBytes.isEmpty) {
          failures.add('${strat.label} produced an empty image');
          continue;
        }

        final converted = await _convertCapturedBytesToJpeg(
          rawBytes,
          srcPath: tmpPath,
          maxWidth: maxWidth,
          maxBytes: maxBytes,
          cancel: cancel,
          opId: opId,
          onNativeInvoke: onNativeInvoke,
        );
        if (converted == null) {
          failures.add('${strat.label} output could not be converted to JPEG');
          continue;
        }
        if (converted.bytes.length > maxBytes) {
          failures.add(
            '${strat.label} JPEG (${converted.bytes.length} bytes) exceeds $maxBytes byte limit',
          );
          continue;
        }

        final nativeW = selectedOutput?.width ?? converted.width.toDouble();
        final nativeH = selectedOutput?.height ?? converted.height.toDouble();
        return WaylandCaptureResult(
          bytes: converted.bytes,
          width: converted.width,
          height: converted.height,
          nativeWidth: nativeW,
          nativeHeight: nativeH,
          originX: selectedOutput?.x ?? 0.0,
          originY: selectedOutput?.y ?? 0.0,
          display: display,
        );
      }
      return null;
    } finally {
      try {
        if (await tmpFile.exists()) {
          await tmpFile.delete();
        }
      } catch (_) {}
    }
  }

  Future<({Uint8List bytes, int width, int height})?>
      _convertCapturedBytesToJpeg(
    Uint8List rawBytes, {
    required String srcPath,
    required int maxWidth,
    required int maxBytes,
    CancellationToken? cancel,
    String? opId,
    void Function()? onNativeInvoke,
  }) async {
    final reencoded = await _tryReencodeJpeg(
      rawBytes,
      maxWidth: maxWidth,
      maxBytes: maxBytes,
      opId: opId,
      onNativeInvoke: onNativeInvoke,
    );
    _throwIfCancelled(cancel);
    if (reencoded != null) return reencoded;

    final directDims = readJpegDimensions(rawBytes);
    if (directDims != null) {
      return (bytes: rawBytes, width: directDims.width, height: directDims.height);
    }

    for (final tool in const ['magick', 'convert']) {
      final exe = await findExecutable(tool);
      _throwIfCancelled(cancel);
      if (exe == null) continue;
      final res = await runProcess(
        exe,
        [srcPath, '-resize', '${maxWidth}x>', '-quality', '85', 'jpg:-'],
        timeout: const Duration(seconds: 10),
        cancel: cancel,
      );
      if (res.exitCode == 0) {
        final dims = readJpegDimensions(res.stdoutBytes);
        if (dims != null) {
          return (bytes: res.stdoutBytes, width: dims.width, height: dims.height);
        }
      }
    }

    return null;
  }

  static const String _xdgPortalScreenshotPython = r'''
import os, shutil, sys, urllib.parse
out_path = sys.argv[1]
try:
    import gi
    gi.require_version("Gio", "2.0")
    from gi.repository import Gio, GLib
except Exception as e:
    sys.stderr.write(f"PyGObject/Gio unavailable: {e}\n")
    sys.exit(2)

bus = Gio.bus_get_sync(Gio.BusType.SESSION, None)
sender_name = bus.get_unique_name().lstrip(":").replace(".", "_")

def request_screenshot(interactive, token, timeout_sec):
    loop = GLib.MainLoop()
    result = {"code": 1, "uri": None, "err": "timed out waiting for portal response"}

    def on_timeout():
        result["code"] = 3
        loop.quit()
        return False

    def on_response(conn, sender, path, iface, signal, params, _data):
        code, details = params.unpack()
        result["code"] = code
        result["uri"] = details.get("uri") if isinstance(details, dict) else None
        if code == 1:
            result["err"] = "screenshot cancelled by user"
        elif code == 2:
            result["err"] = "portal denied non-interactive screenshot (code 2)" if not interactive else "portal screenshot failed (code 2)"
        else:
            result["err"] = f"portal response code {code}"
        loop.quit()

    req_path = f"/org/freedesktop/portal/desktop/request/{sender_name}/{token}"
    sub_id = bus.signal_subscribe(
        "org.freedesktop.portal.Desktop",
        "org.freedesktop.portal.Request",
        "Response",
        req_path,
        None,
        Gio.DBusSignalFlags.NONE,
        on_response,
        None,
    )
    timer_id = None
    try:
        bus.call_sync(
            "org.freedesktop.portal.Desktop",
            "/org/freedesktop/portal/desktop",
            "org.freedesktop.portal.Screenshot",
            "Screenshot",
            GLib.Variant(
                "(sa{sv})",
                ("", {
                    "handle_token": GLib.Variant("s", token),
                    "interactive": GLib.Variant("b", interactive),
                }),
            ),
            None,
            Gio.DBusCallFlags.NONE,
            -1,
            None,
        )
        timer_id = GLib.timeout_add_seconds(timeout_sec, on_timeout)
        loop.run()
    finally:
        if timer_id is not None:
            GLib.source_remove(timer_id)
        bus.signal_unsubscribe(sub_id)
    return result

# Try silent capture first; on GNOME Wayland code 2 means silent capture is
# denied without user approval, so retry with interactive=True.
result = request_screenshot(False, f"ensemble_{os.getpid()}_1", 10)
if result["code"] == 2:
    result = request_screenshot(True, f"ensemble_{os.getpid()}_2", 25)

if result["code"] != 0 or not result["uri"]:
    sys.stderr.write(result["err"] + "\n")
    sys.exit(1)

parsed = urllib.parse.urlparse(result["uri"])
src = urllib.parse.unquote(parsed.path)
shutil.copyfile(src, out_path)
try:
    os.remove(src)
except OSError:
    pass
''';

  Future<({Uint8List bytes, int width, int height})?> _tryReencodeJpeg(
    Uint8List jpegBytes, {
    required int maxWidth,
    required int maxBytes,
    String? opId,
    void Function()? onNativeInvoke,
  }) async {
    final ch = channel;
    if (ch == null) return null;
    try {
      onNativeInvoke?.call();
      final resp = await ch.invokeMethod<Map<Object?, Object?>>(
        'reencodeJpeg',
        <String, dynamic>{
          'opId': ?opId,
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
    CancellationToken? cancel,
  }) async {
    _throwIfCancelled(cancel);
    final ydotool = await findExecutable('ydotool');
    _throwIfCancelled(cancel);
    if (ydotool == null) {
      throw StateError(
        'Mouse input on Wayland requires ydotool (and ydotoold running).',
      );
    }
    await _ydotoolMove(ydotool, x, y, cancel: cancel);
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
    await _runChecked(ydotool, args, cancel: cancel);
  }

  Future<void> inputScroll({
    required double x,
    required double y,
    required double dx,
    required double dy,
    CancellationToken? cancel,
  }) async {
    _throwIfCancelled(cancel);
    final ydotool = await findExecutable('ydotool');
    _throwIfCancelled(cancel);
    if (ydotool == null) {
      throw StateError(
        'Scroll input on Wayland requires ydotool (and ydotoold running).',
      );
    }
    await _ydotoolMove(ydotool, x, y, cancel: cancel);
    final wheelY = _scrollSteps(dy);
    final wheelX = _scrollSteps(dx);
    if (wheelY != 0 || wheelX != 0) {
      // ydotool mousemove -w: positive -y scrolls up, positive -x scrolls right.
      await _runChecked(
        ydotool,
        [
          'mousemove',
          '-w',
          '-x',
          '$wheelX',
          '-y',
          '${-wheelY}',
        ],
        cancel: cancel,
      );
    }
  }

  Future<void> inputDrag({
    required double x1,
    required double y1,
    required double x2,
    required double y2,
    required int durationMs,
    CancellationToken? cancel,
  }) async {
    _throwIfCancelled(cancel);
    final ydotool = await findExecutable('ydotool');
    _throwIfCancelled(cancel);
    if (ydotool == null) {
      throw StateError(
        'Drag input on Wayland requires ydotool (and ydotoold running).',
      );
    }
    await _ydotoolMove(ydotool, x1, y1, cancel: cancel);
    _throwIfCancelled(cancel);

    var buttonDown = false;
    try {
      // Mark before awaiting so a cancel/failure mid-down still triggers a
      // best-effort mouse-up in finally (idempotent if down never landed).
      buttonDown = true;
      await _runChecked(
        ydotool,
        const ['click', '0x40'], // left down
        cancel: cancel,
      );

      const steps = 10;
      final stepDelayMs = (durationMs / steps).round().clamp(5, 100);
      for (var i = 1; i <= steps; i++) {
        _throwIfCancelled(cancel);
        final t = i / steps;
        final cx = x1 + (x2 - x1) * t;
        final cy = y1 + (y2 - y1) * t;
        await _ydotoolMove(ydotool, cx, cy, cancel: cancel);
        await _delayCancellable(
          Duration(milliseconds: stepDelayMs),
          cancel,
        );
      }
    } finally {
      if (buttonDown) {
        // Best-effort left button release even on failure, timeout, or cancel.
        try {
          await _runChecked(
            ydotool,
            const ['click', '0x80'], // left up
            timeout: const Duration(seconds: 3),
          );
        } catch (_) {
          // Do not mask the original failure or cancellation.
        }
      }
    }
  }

  Future<void> inputType(
    String text, {
    CancellationToken? cancel,
  }) async {
    _throwIfCancelled(cancel);
    Object? wtypeError;
    final wtype = await findExecutable('wtype');
    _throwIfCancelled(cancel);
    if (wtype != null) {
      try {
        await _runChecked(
          wtype,
          const ['-'],
          stdinBytes: utf8.encode(text),
          cancel: cancel,
        );
        return;
      } on DesktopCancelledException {
        rethrow;
      } catch (e) {
        // Non-wlroots compositors (KDE/GNOME) lack zwp_virtual_keyboard_v1;
        // fall back to ydotool when available.
        wtypeError = e;
      }
    }

    final ydotool = await findExecutable('ydotool');
    _throwIfCancelled(cancel);
    if (ydotool != null) {
      await _runChecked(
        ydotool,
        const ['type', '--file', '-'],
        stdinBytes: utf8.encode(text),
        cancel: cancel,
      );
      return;
    }

    if (wtypeError != null) {
      throw StateError(
        '$wtypeError. On KDE/GNOME Wayland, install ydotool (and start ydotoold).',
      );
    }

    throw StateError(
      'Text input on Wayland requires ydotool or wtype.',
    );
  }

  Future<void> inputKey(
    ParsedKeyChord chord, {
    CancellationToken? cancel,
  }) async {
    _throwIfCancelled(cancel);
    Object? wtypeError;
    final wtype = await findExecutable('wtype');
    _throwIfCancelled(cancel);
    if (wtype != null) {
      final args = <String>[];
      for (final mod in chord.modifiers) {
        args.addAll(['-M', _wtypeModifier(mod)]);
      }
      args.addAll(['-k', _wtypeKey(chord.key)]);
      for (final mod in chord.modifiers.reversed) {
        args.addAll(['-m', _wtypeModifier(mod)]);
      }
      try {
        await _runChecked(wtype, args, cancel: cancel);
        return;
      } on DesktopCancelledException {
        rethrow;
      } catch (e) {
        wtypeError = e;
      }
    }

    final ydotool = await findExecutable('ydotool');
    _throwIfCancelled(cancel);
    if (ydotool != null) {
      final modCodes = chord.modifiers.map(_evdevModifierCode).toList();
      final evdev = _evdevKey(chord.key);
      if (evdev == null) {
        throw ArgumentError('Unsupported key "${chord.key}" for ydotool.');
      }
      final addShift =
          evdev.shift && !chord.modifiers.contains(DesktopKeyModifier.shift);
      final seq = <String>[
        for (final m in modCodes) '$m:1',
        if (addShift) '42:1',
        '${evdev.code}:1',
        '${evdev.code}:0',
        if (addShift) '42:0',
        for (final m in modCodes.reversed) '$m:0',
      ];
      await _runChecked(ydotool, ['key', ...seq], cancel: cancel);
      return;
    }

    if (wtypeError != null) {
      throw StateError(
        '$wtypeError. On KDE/GNOME Wayland, install ydotool (and start ydotoold).',
      );
    }

    throw StateError(
      'Key input on Wayland requires ydotool or wtype.',
    );
  }

  Future<void> _ydotoolMove(
    String ydotool,
    double x,
    double y, {
    CancellationToken? cancel,
  }) {
    return _runChecked(
      ydotool,
      [
        'mousemove',
        '--absolute',
        '-x',
        '${x.round()}',
        '-y',
        '${y.round()}',
      ],
      cancel: cancel,
    );
  }

  Future<void> _runChecked(
    String exe,
    List<String> args, {
    List<int>? stdinBytes,
    Duration timeout = const Duration(seconds: 10),
    CancellationToken? cancel,
  }) async {
    _throwIfCancelled(cancel);
    final res = await runProcess(
      exe,
      args,
      stdinBytes: stdinBytes,
      timeout: timeout,
      cancel: cancel,
    );
    if (res.exitCode != 0) {
      final stderr = res.stderr.trim();
      final isYdotooldError = exe.endsWith('ydotool') &&
          (stderr.contains('ydotoold') ||
              stderr.contains('socket') ||
              stderr.contains('connect'));
      final hint = isYdotooldError
          ? ' Ensure the ydotoold daemon is running and accessible.'
          : '';
      throw StateError(
        '$exe ${args.join(' ')} failed (exit ${res.exitCode}): $stderr$hint',
      );
    }
  }

  static void _throwIfCancelled(CancellationToken? cancel) {
    if (cancel?.isCancelled == true) {
      throw const DesktopCancelledException();
    }
  }

  static Future<void> _delayCancellable(
    Duration duration,
    CancellationToken? cancel,
  ) async {
    if (cancel == null) {
      await Future<void>.delayed(duration);
      return;
    }
    _throwIfCancelled(cancel);
    final completer = Completer<void>();
    final timer = Timer(duration, () {
      if (!completer.isCompleted) {
        completer.complete();
      }
    });
    unawaited(cancel.whenCancelled.then((_) {
      if (!completer.isCompleted) {
        completer.complete();
      }
    }));
    try {
      await completer.future;
    } finally {
      timer.cancel();
    }
    _throwIfCancelled(cancel);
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
        _ => key,
      };

  static int _evdevModifierCode(DesktopKeyModifier mod) => switch (mod) {
        DesktopKeyModifier.ctrl => 29, // KEY_LEFTCTRL
        DesktopKeyModifier.alt => 56, // KEY_LEFTALT
        DesktopKeyModifier.shift => 42, // KEY_LEFTSHIFT
        DesktopKeyModifier.meta => 125, // KEY_LEFTMETA
      };

  static const Map<String, ({int code, bool shift})> _evdevKeyMap = {
    'esc': (code: 1, shift: false),
    '1': (code: 2, shift: false),
    '2': (code: 3, shift: false),
    '3': (code: 4, shift: false),
    '4': (code: 5, shift: false),
    '5': (code: 6, shift: false),
    '6': (code: 7, shift: false),
    '7': (code: 8, shift: false),
    '8': (code: 9, shift: false),
    '9': (code: 10, shift: false),
    '0': (code: 11, shift: false),
    '-': (code: 12, shift: false),
    '=': (code: 13, shift: false),
    '+': (code: 13, shift: true),
    '!': (code: 2, shift: true),
    '@': (code: 3, shift: true),
    '#': (code: 4, shift: true),
    r'$': (code: 5, shift: true),
    '%': (code: 6, shift: true),
    '^': (code: 7, shift: true),
    '&': (code: 8, shift: true),
    '*': (code: 9, shift: true),
    '(': (code: 10, shift: true),
    ')': (code: 11, shift: true),
    '_': (code: 12, shift: true),
    'backspace': (code: 14, shift: false),
    'tab': (code: 15, shift: false),
    'q': (code: 16, shift: false),
    'w': (code: 17, shift: false),
    'e': (code: 18, shift: false),
    'r': (code: 19, shift: false),
    't': (code: 20, shift: false),
    'y': (code: 21, shift: false),
    'u': (code: 22, shift: false),
    'i': (code: 23, shift: false),
    'o': (code: 24, shift: false),
    'p': (code: 25, shift: false),
    '[': (code: 26, shift: false),
    ']': (code: 27, shift: false),
    '{': (code: 26, shift: true),
    '}': (code: 27, shift: true),
    'enter': (code: 28, shift: false),
    'a': (code: 30, shift: false),
    's': (code: 31, shift: false),
    'd': (code: 32, shift: false),
    'f': (code: 33, shift: false),
    'g': (code: 34, shift: false),
    'h': (code: 35, shift: false),
    'j': (code: 36, shift: false),
    'k': (code: 37, shift: false),
    'l': (code: 38, shift: false),
    ';': (code: 39, shift: false),
    ':': (code: 39, shift: true),
    "'": (code: 40, shift: false),
    '"': (code: 40, shift: true),
    '`': (code: 41, shift: false),
    '~': (code: 41, shift: true),
    '\\': (code: 43, shift: false),
    '|': (code: 43, shift: true),
    'z': (code: 44, shift: false),
    'x': (code: 45, shift: false),
    'c': (code: 46, shift: false),
    'v': (code: 47, shift: false),
    'b': (code: 48, shift: false),
    'n': (code: 49, shift: false),
    'm': (code: 50, shift: false),
    ',': (code: 51, shift: false),
    '<': (code: 51, shift: true),
    '.': (code: 52, shift: false),
    '>': (code: 52, shift: true),
    '/': (code: 53, shift: false),
    '?': (code: 53, shift: true),
    'space': (code: 57, shift: false),
    'f1': (code: 59, shift: false),
    'f2': (code: 60, shift: false),
    'f3': (code: 61, shift: false),
    'f4': (code: 62, shift: false),
    'f5': (code: 63, shift: false),
    'f6': (code: 64, shift: false),
    'f7': (code: 65, shift: false),
    'f8': (code: 66, shift: false),
    'f9': (code: 67, shift: false),
    'f10': (code: 68, shift: false),
    'f11': (code: 87, shift: false),
    'f12': (code: 88, shift: false),
    'home': (code: 102, shift: false),
    'up': (code: 103, shift: false),
    'pageup': (code: 104, shift: false),
    'left': (code: 105, shift: false),
    'right': (code: 106, shift: false),
    'end': (code: 107, shift: false),
    'down': (code: 108, shift: false),
    'pagedown': (code: 109, shift: false),
    'insert': (code: 110, shift: false),
    'delete': (code: 111, shift: false),
    'capslock': (code: 58, shift: false),
    'numlock': (code: 69, shift: false),
    'printscreen': (code: 99, shift: false),
    'pause': (code: 119, shift: false),
  };

  static ({int code, bool shift})? _evdevKey(String key) => _evdevKeyMap[key];
}
