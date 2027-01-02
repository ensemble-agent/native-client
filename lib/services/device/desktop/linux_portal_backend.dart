import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import '../device_executor.dart';
import 'desktop_platform_channel.dart';
import 'jpeg_utils.dart';
import 'key_parser.dart';
import 'linux_wayland_backend.dart';

/// Exception raised when the user explicitly cancels an XDG portal prompt.
class PortalUserCancelledException implements Exception {
  const PortalUserCancelledException([
    this.message = 'Wayland RemoteDesktop portal request was cancelled by the user.',
  ]);
  final String message;

  @override
  String toString() => message;
}

/// Exception raised when the XDG RemoteDesktop/ScreenCast portal is unavailable
/// (missing `python3`, `PyGObject`/`Gio`, D-Bus interface, or unsupported
/// compositor), signalling that callers should fall back cleanly.
class PortalUnavailableException implements Exception {
  const PortalUnavailableException(this.message);
  final String message;

  @override
  String toString() => message;
}

/// Information about the active portal screencast stream.
class PortalStreamInfo {
  const PortalStreamInfo({
    required this.nodeId,
    required this.width,
    required this.height,
    required this.x,
    required this.y,
    required this.devices,
  });

  final int nodeId;
  final double width;
  final double height;
  final double x;
  final double y;
  final int devices;

  bool get hasKeyboard => (devices & 1) != 0;
  bool get hasPointer => (devices & 2) != 0;
}

/// Persistent Wayland backend powered by `org.freedesktop.portal.RemoteDesktop`
/// and `org.freedesktop.portal.ScreenCast` via a `python3` (`PyGObject`/`Gio`)
/// helper speaking line-delimited JSON over stdin/stdout.
///
/// Using the portal avoids `ydotool`'s `EV_REL` `(0, 0)` reset (which triggers
/// GNOME's top-left hot corner) and libinput mouse-speed scaling by injecting
/// true absolute pointer coordinates via `NotifyPointerMotionAbsolute`, and
/// supports PipeWire/GStreamer screen capture when `Gst` + `pipewiresrc` are
/// available.
class LinuxPortalBackend {
  LinuxPortalBackend({
    required this.findExecutable,
    this.channel,
  });

  final ExecutableLookup findExecutable;
  final DesktopChannelClient? channel;

  Process? _process;
  StreamSubscription<String>? _stdoutSub;
  StreamSubscription<String>? _stderrSub;
  final Map<int, Completer<Map<String, dynamic>>> _pending = {};
  final StringBuffer _stderrBuf = StringBuffer();
  Future<PortalStreamInfo>? _ensureInFlight;
  int _nextId = 1;
  bool _closedByUs = false;
  bool _disposed = false;
  PortalStreamInfo? _stream;
  String? _unavailableReason;

  bool get isActive => _process != null && _stream != null && !_disposed;
  bool get isUnavailable => _unavailableReason != null;
  String? get unavailableReason => _unavailableReason;
  PortalStreamInfo? get activeStream => _stream;

  Future<PortalStreamInfo> ensureSession({CancellationToken? cancel}) {
    _throwIfCancelled(cancel);
    if (_disposed) {
      throw const PortalUnavailableException('Portal backend has been disposed.');
    }
    if (_unavailableReason != null) {
      throw PortalUnavailableException(_unavailableReason!);
    }
    final existing = _stream;
    if (_process != null && existing != null) {
      return Future<PortalStreamInfo>.value(existing);
    }
    final inFlight = _ensureInFlight;
    if (inFlight != null) {
      return _awaitWithCancel(inFlight, cancel);
    }
    final fut = _startAndInitSession();
    _ensureInFlight = fut;
    fut.whenComplete(() {
      if (identical(_ensureInFlight, fut)) {
        _ensureInFlight = null;
      }
    });
    return _awaitWithCancel(fut, cancel);
  }

  Future<PortalStreamInfo> _startAndInitSession() async {
    final python = await findExecutable('python3');
    if (python == null) {
      _unavailableReason = 'python3 is not installed.';
      throw PortalUnavailableException(_unavailableReason!);
    }

    _closedByUs = false;
    _stderrBuf.clear();
    Process proc;
    try {
      proc = await Process.start(python, ['-u', '-c', portalHelperPython]);
    } catch (e) {
      _unavailableReason = 'Failed to launch python3 portal helper: $e';
      throw PortalUnavailableException(_unavailableReason!);
    }

    _process = proc;
    _stdoutSub = proc.stdout
        .transform(utf8.decoder)
        .transform(const LineSplitter())
        .listen(
      _onStdoutLine,
      onError: (_) {},
    );
    _stderrSub = proc.stderr.transform(utf8.decoder).listen(
      (chunk) {
        if (_stderrBuf.length < 4096) {
          _stderrBuf.write(chunk);
        }
      },
      onError: (_) {},
    );

    unawaited(proc.exitCode.then((code) {
      if (identical(_process, proc)) {
        _cleanupProcessState(
          'Portal helper exited unexpectedly (code $code)'
          '${_stderrBuf.isNotEmpty ? ': ${_stderrBuf.toString().trim()}' : ''}.',
        );
      }
    }));

    try {
      final resp = await _sendCommand(
        const {'cmd': 'init'},
        timeout: const Duration(seconds: 65),
      );
      final nodeId = (resp['nodeId'] as num?)?.toInt() ?? 0;
      final width = (resp['width'] as num?)?.toDouble() ?? 0;
      final height = (resp['height'] as num?)?.toDouble() ?? 0;
      final x = (resp['x'] as num?)?.toDouble() ?? 0;
      final y = (resp['y'] as num?)?.toDouble() ?? 0;
      final devices = (resp['devices'] as num?)?.toInt() ?? 0;
      final info = PortalStreamInfo(
        nodeId: nodeId,
        width: width,
        height: height,
        x: x,
        y: y,
        devices: devices,
      );
      _stream = info;
      return info;
    } on PortalUnavailableException catch (e) {
      _unavailableReason = e.message;
      await _stopProcess();
      rethrow;
    } on PortalUserCancelledException {
      await _stopProcess();
      rethrow;
    } catch (_) {
      await _stopProcess();
      rethrow;
    }
  }

  /// Captures the active portal screencast stream to JPEG via PipeWire + Gst.
  ///
  /// Returns `null` when `Gst` / `pipewiresrc` is unavailable so the caller can
  /// fall back to `LinuxWaylandBackend.captureScreen()` while keeping the
  /// RemoteDesktop input session active.
  Future<WaylandCaptureResult?> captureScreen({
    required int display,
    required int maxWidth,
    required int maxBytes,
    CancellationToken? cancel,
    String? opId,
    void Function()? onNativeInvoke,
  }) async {
    final stream = await ensureSession(cancel: cancel);
    _throwIfCancelled(cancel);

    final stamp = DateTime.now().microsecondsSinceEpoch;
    final tmpPath =
        '${Directory.systemTemp.path}/ensemble-portal-capture-$stamp.jpg';
    final tmpFile = File(tmpPath);

    try {
      final resp = await _sendCommand(
        {
          'cmd': 'capture',
          'outPath': tmpPath,
          'quality': 85,
        },
        timeout: const Duration(seconds: 12),
        cancel: cancel,
      );
      if (resp['unavailable'] == true) {
        return null;
      }

      if (!await tmpFile.exists()) {
        throw StateError('Portal PipeWire capture produced no output file.');
      }
      var jpegBytes = await tmpFile.readAsBytes();
      if (jpegBytes.isEmpty) {
        throw StateError('Portal PipeWire capture produced an empty image.');
      }

      final respW = (resp['width'] as num?)?.toInt();
      final respH = (resp['height'] as num?)?.toInt();
      var dims = readJpegDimensions(jpegBytes) ??
          ((respW != null && respH != null && respW > 0 && respH > 0)
              ? (width: respW, height: respH)
              : null);
      if (dims == null) {
        throw StateError('Portal PipeWire capture produced invalid JPEG data.');
      }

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
        }
      }

      if (jpegBytes.length > maxBytes) {
        throw StateError(
          'Portal captured JPEG (${jpegBytes.length} bytes) exceeds $maxBytes byte limit.',
        );
      }

      // NotifyPointerMotionAbsolute operates in the stream's local logical
      // coordinate space (0..stream.width, 0..stream.height).
      final nativeW = stream.width > 0 ? stream.width : dims.width.toDouble();
      final nativeH =
          stream.height > 0 ? stream.height : dims.height.toDouble();

      return WaylandCaptureResult(
        bytes: jpegBytes,
        width: dims.width,
        height: dims.height,
        nativeWidth: nativeW,
        nativeHeight: nativeH,
        originX: 0.0,
        originY: 0.0,
        display: display,
      );
    } on PortalUnavailableException {
      return null;
    } finally {
      try {
        if (await tmpFile.exists()) {
          await tmpFile.delete();
        }
      } catch (_) {}
    }
  }

  Future<void> inputClick({
    required double x,
    required double y,
    required String button,
    required int count,
    CancellationToken? cancel,
  }) async {
    final stream = await ensureSession(cancel: cancel);
    if (!stream.hasPointer && stream.devices != 0) {
      throw const PortalUnavailableException(
        'Pointer input was not granted in the RemoteDesktop portal session.',
      );
    }
    await _sendCommand(
      {
        'cmd': 'click',
        'x': x,
        'y': y,
        'button': button,
        'count': count,
      },
      timeout: const Duration(seconds: 10),
      cancel: cancel,
    );
  }

  Future<void> inputScroll({
    required double x,
    required double y,
    required double dx,
    required double dy,
    CancellationToken? cancel,
  }) async {
    final stream = await ensureSession(cancel: cancel);
    if (!stream.hasPointer && stream.devices != 0) {
      throw const PortalUnavailableException(
        'Pointer input was not granted in the RemoteDesktop portal session.',
      );
    }
    final wheelX = _scrollSteps(dx);
    final wheelY = _scrollSteps(dy);
    await _sendCommand(
      {
        'cmd': 'scroll',
        'x': x,
        'y': y,
        'wheelX': wheelX,
        'wheelY': wheelY,
      },
      timeout: const Duration(seconds: 10),
      cancel: cancel,
    );
  }

  Future<void> inputDrag({
    required double x1,
    required double y1,
    required double x2,
    required double y2,
    required int durationMs,
    CancellationToken? cancel,
  }) async {
    final stream = await ensureSession(cancel: cancel);
    if (!stream.hasPointer && stream.devices != 0) {
      throw const PortalUnavailableException(
        'Pointer input was not granted in the RemoteDesktop portal session.',
      );
    }
    await _sendCommand(
      {
        'cmd': 'drag',
        'x1': x1,
        'y1': y1,
        'x2': x2,
        'y2': y2,
        'durationMs': durationMs,
      },
      timeout: Duration(milliseconds: durationMs + 5000),
      cancel: cancel,
    );
  }

  Future<void> inputType(
    String text, {
    CancellationToken? cancel,
  }) async {
    final stream = await ensureSession(cancel: cancel);
    if (!stream.hasKeyboard && stream.devices != 0) {
      throw const PortalUnavailableException(
        'Keyboard input was not granted in the RemoteDesktop portal session.',
      );
    }
    await _sendCommand(
      {
        'cmd': 'type',
        'text': text,
      },
      timeout: Duration(seconds: 10 + (text.length ~/ 20)),
      cancel: cancel,
    );
  }

  Future<void> inputKey(
    ParsedKeyChord chord, {
    CancellationToken? cancel,
  }) async {
    final stream = await ensureSession(cancel: cancel);
    if (!stream.hasKeyboard && stream.devices != 0) {
      throw const PortalUnavailableException(
        'Keyboard input was not granted in the RemoteDesktop portal session.',
      );
    }
    await _sendCommand(
      {
        'cmd': 'key',
        'modifiers': chord.modifiers.map((m) => m.wire).toList(),
        'key': chord.key,
      },
      timeout: const Duration(seconds: 10),
      cancel: cancel,
    );
  }

  Future<void> dispose() async {
    if (_disposed) return;
    _disposed = true;
    await _stopProcess();
  }

  Future<Map<String, dynamic>> _sendCommand(
    Map<String, dynamic> payload, {
    required Duration timeout,
    CancellationToken? cancel,
  }) async {
    _throwIfCancelled(cancel);
    final proc = _process;
    if (proc == null) {
      throw StateError('Portal helper process is not running.');
    }

    final id = _nextId++;
    final completer = Completer<Map<String, dynamic>>();
    _pending[id] = completer;

    final req = <String, dynamic>{'id': id, ...payload};
    try {
      proc.stdin.writeln(jsonEncode(req));
      await proc.stdin.flush();
    } catch (e) {
      _pending.remove(id);
      throw StateError('Failed to send command to portal helper: $e');
    }

    Timer? timer;
    timer = Timer(timeout, () {
      final c = _pending.remove(id);
      if (c != null && !c.isCompleted) {
        c.completeError(
          TimeoutException(
            'Portal helper command "${payload['cmd']}" timed out after ${timeout.inMilliseconds}ms.',
          ),
        );
      }
    });

    var cancelled = false;
    if (cancel != null) {
      unawaited(cancel.whenCancelled.then((_) {
        if (!completer.isCompleted) {
          cancelled = true;
          _pending.remove(id);
          completer.completeError(const DesktopCancelledException());
        }
      }));
    }

    try {
      final result = await completer.future;
      if (cancelled) {
        throw const DesktopCancelledException();
      }
      return result;
    } finally {
      timer.cancel();
      _pending.remove(id);
    }
  }

  void _onStdoutLine(String line) {
    final trimmed = line.trim();
    if (trimmed.isEmpty) return;
    Map<String, dynamic> msg;
    try {
      final decoded = jsonDecode(trimmed);
      if (decoded is! Map<String, dynamic>) return;
      msg = decoded;
    } catch (_) {
      return;
    }

    final event = msg['event'];
    if (event == 'session_closed') {
      _cleanupProcessState('Portal session was closed by the user or compositor.');
      return;
    }

    final id = (msg['id'] as num?)?.toInt();
    if (id == null) return;
    final completer = _pending.remove(id);
    if (completer == null || completer.isCompleted) return;

    if (msg['ok'] == true) {
      completer.complete(msg);
      return;
    }

    final code = msg['code']?.toString() ?? 'error';
    final errMsg = msg['error']?.toString() ?? 'Portal helper error ($code).';
    if (code == 'user_cancelled') {
      completer.completeError(PortalUserCancelledException(errMsg));
    } else if (code == 'unavailable') {
      completer.completeError(PortalUnavailableException(errMsg));
    } else {
      completer.completeError(StateError(errMsg));
    }
  }

  void _cleanupProcessState(String reason) {
    _process = null;
    _stream = null;
    final pending = _pending.values.toList();
    _pending.clear();
    for (final c in pending) {
      if (!c.isCompleted) {
        c.completeError(
          _closedByUs
              ? const DesktopCancelledException('Portal session closed.')
              : StateError(reason),
        );
      }
    }
  }

  Future<void> _stopProcess() async {
    _closedByUs = true;
    final proc = _process;
    _process = null;
    _stream = null;

    if (proc != null) {
      try {
        proc.stdin.writeln(jsonEncode({'id': 0, 'cmd': 'close'}));
        await proc.stdin.flush();
        await proc.stdin.close();
      } catch (_) {}
      try {
        proc.kill(ProcessSignal.sigterm);
      } catch (_) {}
    }

    await _stdoutSub?.cancel();
    _stdoutSub = null;
    await _stderrSub?.cancel();
    _stderrSub = null;
    _cleanupProcessState('Portal session stopped.');
  }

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

  static int _scrollSteps(double delta) {
    if (delta == 0) return 0;
    if (delta.abs() < 20) {
      return delta > 0 ? delta.ceil() : delta.floor();
    }
    final steps = (delta / 40.0).round();
    if (steps == 0) return delta > 0 ? 1 : -1;
    return steps;
  }

  static void _throwIfCancelled(CancellationToken? cancel) {
    if (cancel?.isCancelled == true) {
      throw const DesktopCancelledException();
    }
  }

  static Future<T> _awaitWithCancel<T>(
    Future<T> future,
    CancellationToken? cancel,
  ) {
    if (cancel == null) return future;
    if (cancel.isCancelled) {
      return Future<T>.error(const DesktopCancelledException());
    }
    final completer = Completer<T>();
    unawaited(cancel.whenCancelled.then((_) {
      if (!completer.isCompleted) {
        completer.completeError(const DesktopCancelledException());
      }
    }));
    future.then(
      (value) {
        if (!completer.isCompleted) completer.complete(value);
      },
      onError: (Object error, StackTrace stack) {
        if (!completer.isCompleted) completer.completeError(error, stack);
      },
    );
    return completer.future;
  }

  /// Persistent XDG Desktop Portal helper speaking line-delimited JSON RPC.
  static const String portalHelperPython = r'''
import json
import os
import queue
import sys
import threading
import time

try:
    import gi
    gi.require_version("Gio", "2.0")
    from gi.repository import Gio, GLib
except Exception as e:
    def _emit_init_err(msg):
        sys.stdout.write(json.dumps(msg) + "\n")
        sys.stdout.flush()
    for line in sys.stdin:
        line = line.strip()
        if not line:
            continue
        try:
            req = json.loads(line)
        except Exception:
            continue
        req_id = req.get("id", 0)
        cmd = req.get("cmd")
        if cmd == "close":
            break
        _emit_init_err({
            "id": req_id,
            "ok": False,
            "code": "unavailable",
            "error": f"PyGObject/Gio unavailable: {e}",
        })
    sys.exit(0)

GST_AVAILABLE = False
Gst = None
try:
    gi.require_version("Gst", "1.0")
    from gi.repository import Gst as _Gst
    _Gst.init(None)
    if (_Gst.ElementFactory.find("pipewiresrc") is not None
            and _Gst.ElementFactory.find("videoconvert") is not None
            and _Gst.ElementFactory.find("jpegenc") is not None):
        Gst = _Gst
        GST_AVAILABLE = True
except Exception:
    GST_AVAILABLE = False

PORTAL_BUS = "org.freedesktop.portal.Desktop"
PORTAL_PATH = "/org/freedesktop/portal/desktop"
REQ_IFACE = "org.freedesktop.portal.Request"
SESSION_IFACE = "org.freedesktop.portal.Session"
RD_IFACE = "org.freedesktop.portal.RemoteDesktop"
SC_IFACE = "org.freedesktop.portal.ScreenCast"

BTN_MAP = {
    "left": 272,
    "right": 273,
    "middle": 274,
}

MOD_KEYSYMS = {
    "ctrl": 0xffe3,
    "alt": 0xffe9,
    "shift": 0xffe1,
    "meta": 0xffeb,
}

NAMED_KEYSYMS = {
    "enter": 0xff0d,
    "tab": 0xff09,
    "esc": 0xff1b,
    "backspace": 0xff08,
    "delete": 0xffff,
    "insert": 0xff63,
    "up": 0xff52,
    "down": 0xff54,
    "left": 0xff51,
    "right": 0xff53,
    "home": 0xff50,
    "end": 0xff57,
    "pageup": 0xff55,
    "pagedown": 0xff56,
    "space": 0x0020,
    "capslock": 0xffe5,
    "numlock": 0xff7f,
    "printscreen": 0xff61,
    "pause": 0xff13,
    "f1": 0xffbe,
    "f2": 0xffbf,
    "f3": 0xffc0,
    "f4": 0xffc1,
    "f5": 0xffc2,
    "f6": 0xffc3,
    "f7": 0xffc4,
    "f8": 0xffc5,
    "f9": 0xffc6,
    "f10": 0xffc7,
    "f11": 0xffc8,
    "f12": 0xffc9,
}

out_lock = threading.Lock()
def emit(obj):
    with out_lock:
        sys.stdout.write(json.dumps(obj) + "\n")
        sys.stdout.flush()

def token_path():
    base = os.environ.get("XDG_CONFIG_HOME") or os.path.join(os.path.expanduser("~"), ".config")
    return os.path.join(base, "ensemble", "portal_restore_token")

def load_restore_token():
    try:
        with open(token_path(), "r", encoding="utf-8") as f:
            tok = f.read().strip()
            return tok or None
    except OSError:
        return None

def save_restore_token(token):
    if not token:
        return
    path = token_path()
    try:
        os.makedirs(os.path.dirname(path), mode=0o700, exist_ok=True)
        tmp = path + ".tmp"
        fd = os.open(tmp, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600)
        with os.fdopen(fd, "w", encoding="utf-8") as f:
            f.write(token)
        os.replace(tmp, path)
    except OSError:
        pass

def key_to_keysym(name, has_shift=False):
    if name in NAMED_KEYSYMS:
        return NAMED_KEYSYMS[name]
    if len(name) == 1:
        ch = name.upper() if (has_shift and "a" <= name <= "z") else name
        cp = ord(ch)
        if 0x20 <= cp <= 0x7e:
            return cp
        if cp == 0x0a:
            return 0xff0d
        if cp == 0x09:
            return 0xff09
        if cp >= 0xa0:
            return 0x01000000 | cp
    return None

def char_to_keysym(ch):
    cp = ord(ch)
    if ch == "\n":
        return 0xff0d
    if ch == "\t":
        return 0xff09
    if ch == "\r":
        return None
    if 0x20 <= cp <= 0x7e:
        return cp
    if cp >= 0xa0:
        return 0x01000000 | cp
    return None

class PortalSession:
    def __init__(self):
        self.bus = Gio.bus_get_sync(Gio.BusType.SESSION, None)
        self.sender = self.bus.get_unique_name().lstrip(":").replace(".", "_")
        self.session_handle = None
        self.closed_sub_id = None
        self.node_id = None
        self.stream_w = 0.0
        self.stream_h = 0.0
        self.stream_x = 0.0
        self.stream_y = 0.0
        self.devices = 0
        self.tok_seq = 0
        self.closed = False
        self.shutdown = threading.Event()
        self.active_wait_events = set()
        self.events_lock = threading.Lock()

    def _next_token(self):
        self.tok_seq += 1
        return f"ensemble_rd_{os.getpid()}_{self.tok_seq}"

    def _get_iface_version(self, iface):
        try:
            res = self.bus.call_sync(
                PORTAL_BUS,
                PORTAL_PATH,
                "org.freedesktop.DBus.Properties",
                "Get",
                GLib.Variant("(ss)", (iface, "version")),
                GLib.VariantType("(v)"),
                Gio.DBusCallFlags.NONE,
                3000,
                None,
            )
            return int(res.unpack()[0])
        except Exception:
            return 0

    def _get_available_cursor_modes(self):
        try:
            res = self.bus.call_sync(
                PORTAL_BUS,
                PORTAL_PATH,
                "org.freedesktop.DBus.Properties",
                "Get",
                GLib.Variant("(ss)", (SC_IFACE, "AvailableCursorModes")),
                GLib.VariantType("(v)"),
                Gio.DBusCallFlags.NONE,
                3000,
                None,
            )
            return int(res.unpack()[0])
        except Exception:
            return 0

    def _request(self, iface, method, signature, args_builder, timeout_sec):
        tok = self._next_token()
        req_path = f"/org/freedesktop/portal/desktop/request/{self.sender}/{tok}"
        ev = threading.Event()
        box = {"code": 3, "details": {}}

        def on_response(conn, sender, path, sig_iface, signal, params, _data):
            code, details = params.unpack()
            box["code"] = int(code)
            box["details"] = details if isinstance(details, dict) else {}
            ev.set()

        sub_id = self.bus.signal_subscribe(
            PORTAL_BUS,
            REQ_IFACE,
            "Response",
            req_path,
            None,
            Gio.DBusSignalFlags.NONE,
            on_response,
            None,
        )
        with self.events_lock:
            self.active_wait_events.add(ev)
        try:
            self.bus.call_sync(
                PORTAL_BUS,
                PORTAL_PATH,
                iface,
                method,
                GLib.Variant(signature, args_builder(tok)),
                None,
                Gio.DBusCallFlags.NONE,
                10000,
                None,
            )
            if not ev.wait(timeout_sec):
                raise RuntimeError(f"{iface}.{method} timed out waiting for portal response")
            if self.shutdown.is_set():
                raise RuntimeError("Portal helper shutting down")
            return box["code"], box["details"]
        finally:
            with self.events_lock:
                self.active_wait_events.discard(ev)
            self.bus.signal_unsubscribe(sub_id)

    def _on_session_closed(self, conn, sender, path, iface, signal, params, _data):
        if self.closed:
            return
        self.closed = True
        self.session_handle = None
        emit({"event": "session_closed"})

    def init(self):
        rd_ver = self._get_iface_version(RD_IFACE)
        if rd_ver <= 0:
            raise LookupError("org.freedesktop.portal.RemoteDesktop is unavailable")

        sess_tok = f"ensemble_sess_{os.getpid()}_{self.tok_seq + 1}"
        code, details = self._request(
            RD_IFACE,
            "CreateSession",
            "(a{sv})",
            lambda tok: ({
                "handle_token": GLib.Variant("s", tok),
                "session_handle_token": GLib.Variant("s", sess_tok),
            },),
            10,
        )
        if code != 0 or "session_handle" not in details:
            raise LookupError(f"RemoteDesktop.CreateSession failed (code {code})")

        self.session_handle = details["session_handle"]
        self.closed_sub_id = self.bus.signal_subscribe(
            PORTAL_BUS,
            SESSION_IFACE,
            "Closed",
            self.session_handle,
            None,
            Gio.DBusSignalFlags.NONE,
            self._on_session_closed,
            None,
        )

        # SelectDevices (keyboard=1 | pointer=2 => 3). On portal v2+, request
        # persistence and reuse any saved restore_token.
        def build_devices(tok):
            opts = {
                "handle_token": GLib.Variant("s", tok),
                "types": GLib.Variant("u", 3),
            }
            if rd_ver >= 2:
                opts["persist_mode"] = GLib.Variant("u", 2)
                saved = load_restore_token()
                if saved:
                    opts["restore_token"] = GLib.Variant("s", saved)
            return (self.session_handle, opts)

        code, _ = self._request(RD_IFACE, "SelectDevices", "(oa{sv})", build_devices, 10)
        if code != 0:
            raise LookupError(f"RemoteDesktop.SelectDevices failed (code {code})")

        # SelectSources on ScreenCast so we obtain a monitor node_id and logical size.
        avail_cursor = self._get_available_cursor_modes()
        cursor_mode = 2 if (avail_cursor & 2) else (1 if (avail_cursor & 1) else 0)
        def build_sources(tok):
            opts = {
                "handle_token": GLib.Variant("s", tok),
                "types": GLib.Variant("u", 1),
                "multiple": GLib.Variant("b", False),
            }
            if cursor_mode:
                opts["cursor_mode"] = GLib.Variant("u", cursor_mode)
            return (self.session_handle, opts)

        code, _ = self._request(SC_IFACE, "SelectSources", "(oa{sv})", build_sources, 10)
        if code != 0:
            raise LookupError(f"ScreenCast.SelectSources failed (code {code})")

        code, start_details = self._request(
            RD_IFACE,
            "Start",
            "(osa{sv})",
            lambda tok: (self.session_handle, "", {"handle_token": GLib.Variant("s", tok)}),
            60,
        )
        if code == 1:
            raise InterruptedError("RemoteDesktop portal request was cancelled by the user.")
        if code != 0:
            raise LookupError(f"RemoteDesktop.Start failed (code {code})")

        new_tok = start_details.get("restore_token")
        if isinstance(new_tok, str) and new_tok:
            save_restore_token(new_tok)

        self.devices = int(start_details.get("devices", 0))
        streams = start_details.get("streams") or []
        if not streams:
            raise LookupError("RemoteDesktop.Start returned no screencast streams")

        node_id, props = streams[0]
        self.node_id = int(node_id)
        if isinstance(props, dict):
            size = props.get("size")
            if isinstance(size, (tuple, list)) and len(size) == 2:
                self.stream_w = float(size[0])
                self.stream_h = float(size[1])
            pos = props.get("position")
            if isinstance(pos, (tuple, list)) and len(pos) == 2:
                self.stream_x = float(pos[0])
                self.stream_y = float(pos[1])

        return {
            "nodeId": self.node_id,
            "width": self.stream_w,
            "height": self.stream_h,
            "x": self.stream_x,
            "y": self.stream_y,
            "devices": self.devices,
            "pipewireCapture": GST_AVAILABLE,
        }

    def _require_active(self):
        if self.closed or not self.session_handle or self.node_id is None:
            raise RuntimeError("Portal session is no longer active")

    def _clamp_point(self, x, y):
        fx = float(x)
        fy = float(y)
        if self.stream_w > 0:
            fx = max(0.0, min(self.stream_w, fx))
        if self.stream_h > 0:
            fy = max(0.0, min(self.stream_h, fy))
        return fx, fy

    def _move_abs(self, x, y):
        self._require_active()
        fx, fy = self._clamp_point(x, y)
        self.bus.call_sync(
            PORTAL_BUS,
            PORTAL_PATH,
            RD_IFACE,
            "NotifyPointerMotionAbsolute",
            GLib.Variant("(oa{sv}udd)", (self.session_handle, {}, self.node_id, fx, fy)),
            None,
            Gio.DBusCallFlags.NONE,
            5000,
            None,
        )

    def _button(self, code, state):
        self.bus.call_sync(
            PORTAL_BUS,
            PORTAL_PATH,
            RD_IFACE,
            "NotifyPointerButton",
            GLib.Variant("(oa{sv}iu)", (self.session_handle, {}, int(code), int(state))),
            None,
            Gio.DBusCallFlags.NONE,
            5000,
            None,
        )

    def _keysym(self, sym, state):
        self.bus.call_sync(
            PORTAL_BUS,
            PORTAL_PATH,
            RD_IFACE,
            "NotifyKeyboardKeysym",
            GLib.Variant("(oa{sv}iu)", (self.session_handle, {}, int(sym), int(state))),
            None,
            Gio.DBusCallFlags.NONE,
            5000,
            None,
        )

    def click(self, x, y, button, count):
        btn_code = BTN_MAP.get(button, 272)
        self._move_abs(x, y)
        time.sleep(0.01)
        for i in range(max(1, int(count))):
            self._button(btn_code, 1)
            time.sleep(0.015)
            self._button(btn_code, 0)
            if i + 1 < count:
                time.sleep(0.04)

    def scroll(self, x, y, wheel_x, wheel_y):
        self._move_abs(x, y)
        wy = int(wheel_y)
        wx = int(wheel_x)
        if wy != 0:
            self.bus.call_sync(
                PORTAL_BUS,
                PORTAL_PATH,
                RD_IFACE,
                "NotifyPointerAxisDiscrete",
                GLib.Variant("(oa{sv}ui)", (self.session_handle, {}, 0, wy)),
                None,
                Gio.DBusCallFlags.NONE,
                5000,
                None,
            )
        if wx != 0:
            self.bus.call_sync(
                PORTAL_BUS,
                PORTAL_PATH,
                RD_IFACE,
                "NotifyPointerAxisDiscrete",
                GLib.Variant("(oa{sv}ui)", (self.session_handle, {}, 1, wx)),
                None,
                Gio.DBusCallFlags.NONE,
                5000,
                None,
            )

    def drag(self, x1, y1, x2, y2, duration_ms):
        self._move_abs(x1, y1)
        time.sleep(0.01)
        btn = BTN_MAP["left"]
        self._button(btn, 1)
        try:
            steps = 10
            delay = max(0.005, min(0.1, (float(duration_ms) / 1000.0) / steps))
            for i in range(1, steps + 1):
                t = i / steps
                cx = float(x1) + (float(x2) - float(x1)) * t
                cy = float(y1) + (float(y2) - float(y1)) * t
                self._move_abs(cx, cy)
                time.sleep(delay)
        finally:
            try:
                self._button(btn, 0)
            except Exception:
                pass

    def type_text(self, text):
        self._require_active()
        for ch in text:
            sym = char_to_keysym(ch)
            if sym is None:
                continue
            self._keysym(sym, 1)
            time.sleep(0.003)
            self._keysym(sym, 0)
            time.sleep(0.003)

    def press_key(self, modifiers, key):
        self._require_active()
        has_shift = "shift" in modifiers
        sym = key_to_keysym(key, has_shift=has_shift)
        if sym is None:
            raise ValueError(f"Unsupported key '{key}' for portal RemoteDesktop")
        mod_syms = [MOD_KEYSYMS[m] for m in modifiers if m in MOD_KEYSYMS]
        for m in mod_syms:
            self._keysym(m, 1)
        try:
            self._keysym(sym, 1)
            time.sleep(0.01)
            self._keysym(sym, 0)
        finally:
            for m in reversed(mod_syms):
                try:
                    self._keysym(m, 0)
                except Exception:
                    pass

    def capture(self, out_path, quality=85):
        self._require_active()
        if not GST_AVAILABLE:
            return {"unavailable": True}

        fd_list = Gio.UnixFDList()
        res, out_fds = self.bus.call_with_unix_fd_list_sync(
            PORTAL_BUS,
            PORTAL_PATH,
            SC_IFACE,
            "OpenPipeWireRemote",
            GLib.Variant("(oa{sv})", (self.session_handle, {})),
            GLib.VariantType("(h)"),
            Gio.DBusCallFlags.NONE,
            5000,
            fd_list,
            None,
        )
        pw_fd = out_fds.get(res.unpack()[0])
        pipeline = None
        try:
            desc = (
                f"pipewiresrc name=src fd={pw_fd} path={self.node_id} do-timestamp=true num-buffers=1 "
                f"! videoconvert ! jpegenc quality={int(quality)} "
                f"! appsink name=sink emit-signals=false max-buffers=1 drop=true sync=false"
            )
            pipeline = Gst.parse_launch(desc)
            sink = pipeline.get_by_name("sink")
            pipeline.set_state(Gst.State.PLAYING)
            sample = sink.emit("try-pull-sample", 6 * Gst.SECOND)
            if sample is None:
                raise RuntimeError("Timed out waiting for PipeWire video frame")
            buf = sample.get_buffer()
            caps = sample.get_caps()
            width = 0
            height = 0
            if caps and caps.get_size() > 0:
                st = caps.get_structure(0)
                ok_w, w = st.get_int("width")
                ok_h, h = st.get_int("height")
                if ok_w:
                    width = w
                if ok_h:
                    height = h
            ok, map_info = buf.map(Gst.MapFlags.READ)
            if not ok:
                raise RuntimeError("Failed to map PipeWire JPEG buffer")
            try:
                with open(out_path, "wb") as f:
                    f.write(map_info.data)
            finally:
                buf.unmap(map_info)
            return {
                "unavailable": False,
                "width": width,
                "height": height,
            }
        finally:
            if pipeline is not None:
                try:
                    pipeline.set_state(Gst.State.NULL)
                except Exception:
                    pass
            try:
                os.close(pw_fd)
            except OSError:
                pass

    def close(self):
        self.shutdown.set()
        with self.events_lock:
            for ev in list(self.active_wait_events):
                ev.set()
        if self.closed_sub_id is not None:
            try:
                self.bus.signal_unsubscribe(self.closed_sub_id)
            except Exception:
                pass
            self.closed_sub_id = None
        if self.session_handle and not self.closed:
            self.closed = True
            try:
                self.bus.call_sync(
                    PORTAL_BUS,
                    self.session_handle,
                    SESSION_IFACE,
                    "Close",
                    None,
                    None,
                    Gio.DBusCallFlags.NONE,
                    2000,
                    None,
                )
            except Exception:
                pass
        self.session_handle = None

def main():
    loop = GLib.MainLoop()
    cmd_queue = queue.Queue()
    try:
        portal = PortalSession()
    except Exception as e:
        for line in sys.stdin:
            line = line.strip()
            if not line:
                continue
            try:
                req = json.loads(line)
            except Exception:
                continue
            if req.get("cmd") == "close":
                break
            emit({
                "id": req.get("id", 0),
                "ok": False,
                "code": "unavailable",
                "error": f"Failed to connect to D-Bus session bus: {e}",
            })
        return

    def reader():
        try:
            for line in sys.stdin:
                line = line.strip()
                if not line:
                    continue
                try:
                    req = json.loads(line)
                except Exception:
                    continue
                if req.get("cmd") == "close":
                    break
                cmd_queue.put(req)
        finally:
            portal.close()
            cmd_queue.put(None)

    def worker():
        try:
            while True:
                req = cmd_queue.get()
                if req is None:
                    break
                req_id = req.get("id", 0)
                cmd = req.get("cmd")
                try:
                    if cmd == "init":
                        data = portal.init()
                        emit({"id": req_id, "ok": True, **data})
                    elif cmd == "capture":
                        data = portal.capture(req["outPath"], req.get("quality", 85))
                        emit({"id": req_id, "ok": True, **data})
                    elif cmd == "click":
                        portal.click(req["x"], req["y"], req.get("button", "left"), req.get("count", 1))
                        emit({"id": req_id, "ok": True})
                    elif cmd == "scroll":
                        portal.scroll(req["x"], req["y"], req.get("wheelX", 0), req.get("wheelY", 0))
                        emit({"id": req_id, "ok": True})
                    elif cmd == "drag":
                        portal.drag(req["x1"], req["y1"], req["x2"], req["y2"], req.get("durationMs", 300))
                        emit({"id": req_id, "ok": True})
                    elif cmd == "type":
                        portal.type_text(req.get("text", ""))
                        emit({"id": req_id, "ok": True})
                    elif cmd == "key":
                        portal.press_key(req.get("modifiers") or [], req["key"])
                        emit({"id": req_id, "ok": True})
                    else:
                        emit({"id": req_id, "ok": False, "code": "invalid_cmd", "error": f"Unknown cmd: {cmd}"})
                except InterruptedError as e:
                    emit({"id": req_id, "ok": False, "code": "user_cancelled", "error": str(e)})
                except LookupError as e:
                    emit({"id": req_id, "ok": False, "code": "unavailable", "error": str(e)})
                except Exception as e:
                    emit({"id": req_id, "ok": False, "code": "error", "error": str(e)})
        finally:
            portal.close()
            GLib.idle_add(loop.quit)

    t_reader = threading.Thread(target=reader, daemon=True)
    t_worker = threading.Thread(target=worker, daemon=True)
    t_reader.start()
    t_worker.start()
    try:
        loop.run()
    finally:
        portal.close()

main()
''';
}
