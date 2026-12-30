import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import '../models/ensemble_types.dart';
import '../services/app_logger.dart';
import '../services/ensemble_api_client.dart';
import '../theme/ensemble_theme.dart';

class BrowserViewerPanel extends StatefulWidget {
  const BrowserViewerPanel({
    super.key,
    required this.conversationId,
    required this.state,
    required this.apiClient,
    required this.onStart,
    required this.onStop,
    required this.onClose,
  });

  final String conversationId;
  final BrowserSessionState state;
  final EnsembleApiClient apiClient;
  final Future<void> Function() onStart;
  final Future<void> Function() onStop;
  final VoidCallback onClose;

  @override
  State<BrowserViewerPanel> createState() => _BrowserViewerPanelState();
}

class _BrowserViewerPanelState extends State<BrowserViewerPanel> {
  static const int _defaultViewportW = 1280;
  static const int _defaultViewportH = 960;

  final TextEditingController _urlCtrl = TextEditingController();
  final FocusNode _urlFocus = FocusNode();
  final FocusNode _viewportFocus = FocusNode();
  final GlobalKey _imageKey = GlobalKey();

  WebSocket? _ws;
  Uint8List? _frameBytes;
  int _frameW = _defaultViewportW;
  int _frameH = _defaultViewportH;
  bool _isLoading = false;
  bool _canGoBack = false;
  bool _canGoForward = false;
  bool _interactive = false;
  String _wsStatus = 'disconnected'; // disconnected | connecting | connected
  String? _wsError;
  String? _busyAction; // start | stop | null
  Timer? _tickTimer;
  int _nowMs = DateTime.now().millisecondsSinceEpoch;
  Offset? _touchStart;
  Offset? _touchLast;
  bool _touchMoved = false;

  @override
  void initState() {
    super.initState();
    _urlCtrl.text = widget.state.url.isNotEmpty ? widget.state.url : 'about:blank';
    _syncRunningState();
  }

  @override
  void didUpdateWidget(covariant BrowserViewerPanel oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.state.url.isNotEmpty &&
        widget.state.url != oldWidget.state.url &&
        !_urlFocus.hasFocus) {
      _urlCtrl.text = widget.state.url;
    }
    if (oldWidget.conversationId != widget.conversationId) {
      _disconnectWs();
      _frameBytes = null;
      _interactive = false;
      _urlCtrl.text =
          widget.state.url.isNotEmpty ? widget.state.url : 'about:blank';
      _syncRunningState();
    } else if (oldWidget.state.status != widget.state.status) {
      _syncRunningState();
    }
  }

  @override
  void dispose() {
    _tickTimer?.cancel();
    _disconnectWs();
    _urlCtrl.dispose();
    _urlFocus.dispose();
    _viewportFocus.dispose();
    super.dispose();
  }

  void _syncRunningState() {
    _tickTimer?.cancel();
    _tickTimer = null;
    if (widget.state.isRunning) {
      _tickTimer = Timer.periodic(const Duration(seconds: 1), (_) {
        if (mounted) {
          setState(() => _nowMs = DateTime.now().millisecondsSinceEpoch);
        }
      });
      if (_ws == null) {
        unawaited(_connectWs());
      }
    } else {
      _disconnectWs();
      _frameBytes = null;
      _isLoading = false;
      _interactive = false;
      _wsStatus = 'disconnected';
      _wsError = null;
    }
  }

  void _disconnectWs() {
    final sock = _ws;
    _ws = null;
    try {
      sock?.close();
    } catch (_) {}
  }

  Future<void> _connectWs() async {
    if (!mounted || !widget.state.isRunning) return;
    _disconnectWs();
    setState(() {
      _wsStatus = 'connecting';
      _wsError = null;
    });

    final cookie = widget.apiClient.sessionCookie ?? '';
    final encodedId = Uri.encodeComponent(widget.conversationId);
    final uri = widget.apiClient.wsUriFor('/ws/browser/$encodedId');
    final targetConvId = widget.conversationId;

    try {
      final ws = await WebSocket.connect(
        uri.toString(),
        headers: {if (cookie.isNotEmpty) 'Cookie': cookie},
      ).timeout(const Duration(seconds: 12));
      if (!mounted ||
          targetConvId != widget.conversationId ||
          !widget.state.isRunning) {
        await ws.close();
        return;
      }
      _ws = ws;

      ws.listen(
        (raw) {
          if (raw is! String || !mounted || _ws != ws) return;
          try {
            final msg = jsonDecode(raw) as Map<String, dynamic>;
            final type = msg['type']?.toString();
            if (type == 'frame') {
              final data = msg['data']?.toString();
              if (data != null && data.isNotEmpty) {
                final bytes = base64Decode(data);
                final meta = msg['metadata'];
                var nextW = _frameW;
                var nextH = _frameH;
                if (meta is Map) {
                  final dw = (meta['deviceWidth'] as num?)?.round() ?? 0;
                  final dh = (meta['deviceHeight'] as num?)?.round() ?? 0;
                  if (dw > 0 && dh > 0) {
                    nextW = dw;
                    nextH = dh;
                  }
                }
                setState(() {
                  _frameBytes = bytes;
                  _frameW = nextW;
                  _frameH = nextH;
                  if (_wsStatus != 'connected') _wsStatus = 'connected';
                });
              }
            } else if (type == 'loading') {
              setState(() => _isLoading = msg['loading'] == true);
            } else if (type == 'meta') {
              final url = msg['url']?.toString();
              if (url != null && !_urlFocus.hasFocus) {
                _urlCtrl.text = url;
              }
              setState(() {
                _canGoBack = msg['canGoBack'] == true;
                _canGoForward = msg['canGoForward'] == true;
              });
            } else if (type == 'status') {
              final st = msg['status']?.toString();
              setState(() {
                if (st == 'connected') {
                  _wsStatus = 'connected';
                } else if (st == 'stopped') {
                  _wsStatus = 'disconnected';
                }
              });
            } else if (type == 'error') {
              final err = msg['message']?.toString();
              if (err != null && err.isNotEmpty) {
                setState(() => _wsError = err);
              }
            }
          } catch (_) {}
        },
        onDone: () {
          if (_ws == ws && mounted) {
            setState(() {
              _ws = null;
              _wsStatus = 'disconnected';
            });
          }
        },
        onError: (Object err) {
          AppLogger.instance.warn(
            'Browser WS error: ${AppLogger.describeError(err)}',
          );
          if (_ws == ws && mounted) {
            setState(() {
              _ws = null;
              _wsStatus = 'disconnected';
              _wsError = 'Lost live browser stream connection';
            });
          }
        },
      );
    } catch (e) {
      AppLogger.instance.warn(
        'Browser WS connect failed: ${AppLogger.describeError(e)}',
      );
      if (mounted && targetConvId == widget.conversationId) {
        setState(() {
          _wsStatus = 'disconnected';
          _wsError = 'Lost live browser stream connection';
        });
      }
    }
  }

  void _sendCmd(Map<String, dynamic> payload) {
    final sock = _ws;
    if (sock != null && sock.readyState == WebSocket.open) {
      sock.add(jsonEncode(payload));
    }
  }

  Offset _mapGlobalToViewport(Offset globalPos) {
    final box = _imageKey.currentContext?.findRenderObject() as RenderBox?;
    if (box == null || box.size.width <= 0 || box.size.height <= 0) {
      return Offset.zero;
    }
    final local = box.globalToLocal(globalPos);
    final x = ((local.dx / box.size.width) * _frameW).clamp(0.0, _frameW.toDouble());
    final y = ((local.dy / box.size.height) * _frameH).clamp(0.0, _frameH.toDouble());
    return Offset(x.roundToDouble(), y.roundToDouble());
  }

  String _mouseButtonFor(int buttons) {
    if ((buttons & kSecondaryMouseButton) != 0) return 'right';
    if ((buttons & kMiddleMouseButton) != 0) return 'middle';
    return 'left';
  }

  KeyEventResult _handleKeyEvent(FocusNode _, KeyEvent event) {
    if (!_interactive || _urlFocus.hasFocus) return KeyEventResult.ignored;
    if (event is! KeyDownEvent && event is! KeyRepeatEvent) {
      return KeyEventResult.ignored;
    }
    final hw = HardwareKeyboard.instance;
    final ctrl = hw.isControlPressed;
    final meta = hw.isMetaPressed;
    final alt = hw.isAltPressed;
    final shift = hw.isShiftPressed;

    final ch = event.character;
    if (ch != null && ch.isNotEmpty && !ctrl && !meta && !alt) {
      _sendCmd({'type': 'text', 'text': ch});
      return KeyEventResult.handled;
    }

    final key = event.logicalKey;
    final keyName = switch (key) {
      LogicalKeyboardKey.enter || LogicalKeyboardKey.numpadEnter => 'Enter',
      LogicalKeyboardKey.backspace => 'Backspace',
      LogicalKeyboardKey.delete => 'Delete',
      LogicalKeyboardKey.tab => 'Tab',
      LogicalKeyboardKey.escape => 'Escape',
      LogicalKeyboardKey.arrowUp => 'ArrowUp',
      LogicalKeyboardKey.arrowDown => 'ArrowDown',
      LogicalKeyboardKey.arrowLeft => 'ArrowLeft',
      LogicalKeyboardKey.arrowRight => 'ArrowRight',
      LogicalKeyboardKey.home => 'Home',
      LogicalKeyboardKey.end => 'End',
      LogicalKeyboardKey.pageUp => 'PageUp',
      LogicalKeyboardKey.pageDown => 'PageDown',
      LogicalKeyboardKey.space => ' ',
      _ => key.keyLabel,
    };
    if (keyName.isEmpty) return KeyEventResult.ignored;
    final modifiers =
        (alt ? 1 : 0) | (ctrl ? 2 : 0) | (meta ? 4 : 0) | (shift ? 8 : 0);
    _sendCmd({
      'type': 'key',
      'eventType': 'keyDown',
      'key': keyName,
      'code': keyName,
      'keyCode': 0,
      'modifiers': modifiers,
    });
    return KeyEventResult.handled;
  }

  Future<void> _handleStart() async {
    setState(() => _busyAction = 'start');
    try {
      await widget.onStart();
    } finally {
      if (mounted) setState(() => _busyAction = null);
    }
  }

  Future<void> _handleStop() async {
    setState(() => _busyAction = 'stop');
    try {
      await widget.onStop();
      if (mounted) setState(() => _interactive = false);
    } finally {
      if (mounted) setState(() => _busyAction = null);
    }
  }

  String? _formatCountdown() {
    final st = widget.state;
    if (!st.isRunning || st.lastActiveAt == null || st.idleTimeoutMinutes <= 0) {
      return null;
    }
    final expiresAt = st.lastActiveAt! + st.idleTimeoutMinutes * 60000;
    final remainingSec = ((expiresAt - _nowMs) / 1000).floor().clamp(0, 99999);
    final m = remainingSec ~/ 60;
    final s = remainingSec % 60;
    return '$m:${s.toString().padLeft(2, '0')}';
  }

  @override
  Widget build(BuildContext context) {
    final t = context.tokens;
    final st = widget.state;
    final countdown = _formatCountdown();

    final statusLabel = st.isStarting
        ? 'Starting…'
        : st.agentActive
            ? 'Agent: ${(st.currentTool ?? 'active').replaceFirst(RegExp(r'^browser_'), '')}'
            : _isLoading
                ? 'Loading…'
                : st.isRunning
                    ? (_interactive ? 'You control' : 'Live')
                    : 'Stopped';

    final statusColor = st.agentActive
        ? const Color(0xFF38BDF8)
        : (_interactive && st.isRunning)
            ? EnsembleTokens.mint
            : st.isRunning
                ? t.textSecondary
                : t.textMuted;

    final statusBg = st.agentActive
        ? const Color(0x1A38BDF8)
        : (_interactive && st.isRunning)
            ? EnsembleTokens.mint.withValues(alpha: 0.12)
            : t.bg;

    final statusBorder = st.agentActive
        ? const Color(0x4D38BDF8)
        : (_interactive && st.isRunning)
            ? EnsembleTokens.mint.withValues(alpha: 0.35)
            : t.border;

    final topInset = MediaQuery.paddingOf(context).top;
    final bottomInset = MediaQuery.paddingOf(context).bottom;
    final isWide = MediaQuery.sizeOf(context).width >= 480;

    return Container(
      decoration: BoxDecoration(
        color: t.bg,
        border: Border(left: BorderSide(color: t.border)),
      ),
      child: Column(
        children: [
          // Header
          Material(
            color: t.sidebar,
            child: Container(
              padding: EdgeInsets.only(top: topInset),
              decoration: BoxDecoration(
                border: Border(bottom: BorderSide(color: t.border)),
              ),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Padding(
                    padding: const EdgeInsets.fromLTRB(12, 8, 12, 8),
                    child: Row(
                      children: [
                        Expanded(
                          child: Row(
                            children: [
                              Container(
                                width: 32,
                                height: 32,
                                decoration: BoxDecoration(
                                  color: t.surface,
                                  borderRadius: BorderRadius.circular(8),
                                  border: Border.all(color: t.border),
                                ),
                                child: Center(
                                  child: Icon(
                                    LucideIcons.globe,
                                    size: 16,
                                    color: t.text,
                                  ),
                                ),
                              ),
                              const SizedBox(width: 8),
                              Text(
                                'Browser',
                                style: TextStyle(
                                  fontSize: 13.5,
                                  fontWeight: FontWeight.w600,
                                  color: t.text,
                                  height: 1.0,
                                ),
                              ),
                              const SizedBox(width: 8),
                              Flexible(
                                child: Container(
                                  height: 22,
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 7,
                                  ),
                                  decoration: BoxDecoration(
                                    color: statusBg,
                                    borderRadius: BorderRadius.circular(6),
                                    border: Border.all(color: statusBorder),
                                  ),
                                  child: Row(
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                      Container(
                                        width: 6,
                                        height: 6,
                                        decoration: BoxDecoration(
                                          color: statusColor,
                                          shape: BoxShape.circle,
                                        ),
                                      ),
                                      const SizedBox(width: 5),
                                      Flexible(
                                        child: Text(
                                          statusLabel,
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                          style: TextStyle(
                                            fontSize: 10.5,
                                            fontWeight: FontWeight.w500,
                                            color: statusColor,
                                            height: 1.0,
                                          ),
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                              ),
                              if (countdown != null && isWide) ...[
                                const SizedBox(width: 6),
                                Tooltip(
                                  message: 'Idle shutdown countdown',
                                  child: Container(
                                    height: 22,
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 6,
                                    ),
                                    alignment: Alignment.center,
                                    decoration: BoxDecoration(
                                      color: t.bg,
                                      borderRadius: BorderRadius.circular(6),
                                      border: Border.all(color: t.border),
                                    ),
                                    child: Text(
                                      countdown,
                                      style: TextStyle(
                                        fontFamily: 'JetBrainsMono',
                                        fontSize: 10.5,
                                        color: t.textMuted,
                                        height: 1.0,
                                      ),
                                    ),
                                  ),
                                ),
                              ],
                            ],
                          ),
                        ),
                        const SizedBox(width: 8),
                        if (st.isRunning) ...[
                          _BrowserHeaderIconBtn(
                            tooltip: _interactive
                                ? 'Hand back control (read-only view)'
                                : 'Take over browser input',
                            onTap: () =>
                                setState(() => _interactive = !_interactive),
                            bgColor: _interactive
                                ? EnsembleTokens.mint.withValues(alpha: 0.14)
                                : t.bg,
                            borderColor: _interactive
                                ? EnsembleTokens.mint.withValues(alpha: 0.4)
                                : t.border,
                            child: Icon(
                              LucideIcons.hand,
                              size: 13.5,
                              color: _interactive
                                  ? EnsembleTokens.mint
                                  : t.textSecondary,
                            ),
                          ),
                          const SizedBox(width: 6),
                          _BrowserHeaderIconBtn(
                            tooltip: 'Stop browser container',
                            onTap: _busyAction != null ? null : _handleStop,
                            hoverColor: const Color(0x1AF43F5E),
                            hoverBorderColor: const Color(0x66F43F5E),
                            child: _busyAction == 'stop'
                                ? SizedBox(
                                    width: 12,
                                    height: 12,
                                    child: CircularProgressIndicator(
                                      strokeWidth: 1.8,
                                      color: t.textSecondary,
                                    ),
                                  )
                                : Icon(
                                    LucideIcons.square,
                                    size: 12,
                                    color: t.textSecondary,
                                  ),
                          ),
                          const SizedBox(width: 6),
                        ],
                        _BrowserHeaderIconBtn(
                          tooltip: 'Close Browser',
                          onTap: widget.onClose,
                          child: Icon(
                            LucideIcons.x,
                            size: 14,
                            color: t.textSecondary,
                          ),
                        ),
                      ],
                    ),
                  ),
                  if (st.isRunning)
                    Padding(
                      padding: const EdgeInsets.fromLTRB(12, 0, 12, 8),
                      child: Row(
                        children: [
                          _BrowserHeaderIconBtn(
                            tooltip: 'Back',
                            onTap: _canGoBack
                                ? () => _sendCmd({'type': 'back'})
                                : null,
                            child: Icon(
                              LucideIcons.arrowLeft,
                              size: 13.5,
                              color: t.textSecondary,
                            ),
                          ),
                          const SizedBox(width: 4),
                          _BrowserHeaderIconBtn(
                            tooltip: 'Forward',
                            onTap: _canGoForward
                                ? () => _sendCmd({'type': 'forward'})
                                : null,
                            child: Icon(
                              LucideIcons.arrowRight,
                              size: 13.5,
                              color: t.textSecondary,
                            ),
                          ),
                          const SizedBox(width: 4),
                          _BrowserHeaderIconBtn(
                            tooltip: 'Reload',
                            onTap: () => _sendCmd({'type': 'reload'}),
                            child: Icon(
                              LucideIcons.rotateCw,
                              size: 13.5,
                              color: t.textSecondary,
                            ),
                          ),
                          const SizedBox(width: 6),
                          Expanded(
                            child: SizedBox(
                              height: 32,
                              child: TextField(
                                controller: _urlCtrl,
                                focusNode: _urlFocus,
                                readOnly: !_interactive,
                                textAlignVertical: TextAlignVertical.center,
                                onSubmitted: (v) {
                                  final trimmed = v.trim();
                                  if (trimmed.isNotEmpty) {
                                    _sendCmd({
                                      'type': 'navigate',
                                      'url': trimmed,
                                    });
                                  }
                                },
                                style: TextStyle(
                                  fontFamily: 'JetBrainsMono',
                                  fontSize: 11,
                                  color: _interactive
                                      ? t.text
                                      : t.textSecondary,
                                ),
                                decoration: InputDecoration(
                                  isDense: true,
                                  hintText: 'https://example.com',
                                  hintStyle: TextStyle(
                                    fontFamily: 'JetBrainsMono',
                                    fontSize: 11,
                                    color: t.textMuted,
                                  ),
                                  filled: true,
                                  fillColor: t.bg,
                                  contentPadding: const EdgeInsets.symmetric(
                                    horizontal: 9,
                                    vertical: 0,
                                  ),
                                  border: OutlineInputBorder(
                                    borderRadius: BorderRadius.circular(8),
                                    borderSide: BorderSide(color: t.border),
                                  ),
                                  enabledBorder: OutlineInputBorder(
                                    borderRadius: BorderRadius.circular(8),
                                    borderSide: BorderSide(color: t.border),
                                  ),
                                  focusedBorder: OutlineInputBorder(
                                    borderRadius: BorderRadius.circular(8),
                                    borderSide:
                                        BorderSide(color: t.textSecondary),
                                  ),
                                ),
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  if (_isLoading && st.isRunning)
                    const LinearProgressIndicator(
                      minHeight: 2,
                      backgroundColor: Color(0x2638BDF8),
                      color: Color(0xFF38BDF8),
                    ),
                ],
              ),
            ),
          ),

          // Viewport
          Expanded(
            child: Focus(
              focusNode: _viewportFocus,
              onKeyEvent: _handleKeyEvent,
              child: ColoredBox(
                color: const Color(0xE6000000),
                child: Padding(
                  padding: EdgeInsets.only(bottom: bottomInset),
                  child: Center(
                  child: st.status == 'stopped'
                      ? Padding(
                          padding: const EdgeInsets.all(24),
                          child: ConstrainedBox(
                            constraints: const BoxConstraints(maxWidth: 300),
                            child: Column(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Container(
                                  width: 48,
                                  height: 48,
                                  decoration: BoxDecoration(
                                    color: t.surface,
                                    borderRadius: BorderRadius.circular(14),
                                    border: Border.all(color: t.border),
                                  ),
                                  child: Icon(
                                    LucideIcons.globe,
                                    size: 24,
                                    color: t.textSecondary,
                                  ),
                                ),
                                const SizedBox(height: 12),
                                Text(
                                  'Browser',
                                  style: TextStyle(
                                    fontSize: 14,
                                    fontWeight: FontWeight.w600,
                                    color: t.text,
                                  ),
                                ),
                                const SizedBox(height: 4),
                                Text(
                                  'Starts when the agent uses a browser tool. Stops automatically after ${st.idleTimeoutMinutes > 0 ? st.idleTimeoutMinutes : 15} min idle.',
                                  textAlign: TextAlign.center,
                                  style: TextStyle(
                                    fontSize: 12,
                                    color: t.textMuted,
                                    height: 1.4,
                                  ),
                                ),
                                if (st.error != null &&
                                    st.error!.isNotEmpty) ...[
                                  const SizedBox(height: 10),
                                  Container(
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 10,
                                      vertical: 6,
                                    ),
                                    decoration: BoxDecoration(
                                      color: const Color(0x1AF43F5E),
                                      borderRadius: BorderRadius.circular(8),
                                      border: Border.all(
                                        color: const Color(0x4DF43F5E),
                                      ),
                                    ),
                                    child: Text(
                                      st.error!,
                                      textAlign: TextAlign.center,
                                      style: const TextStyle(
                                        fontSize: 11,
                                        color: Color(0xFFFB7185),
                                      ),
                                    ),
                                  ),
                                ],
                                const SizedBox(height: 14),
                                FilledButton.icon(
                                  onPressed: _busyAction != null
                                      ? null
                                      : _handleStart,
                                  style: FilledButton.styleFrom(
                                    backgroundColor: t.text,
                                    foregroundColor: t.bg,
                                    shape: RoundedRectangleBorder(
                                      borderRadius: BorderRadius.circular(8),
                                    ),
                                    fixedSize: const Size.fromHeight(32),
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 14,
                                    ),
                                    minimumSize: const Size(0, 32),
                                  ),
                                  icon: _busyAction == 'start'
                                      ? SizedBox(
                                          width: 13,
                                          height: 13,
                                          child: CircularProgressIndicator(
                                            strokeWidth: 1.8,
                                            color: t.bg,
                                          ),
                                        )
                                      : const Icon(LucideIcons.play, size: 13.5),
                                  label: const Text(
                                    'Launch Browser',
                                    style: TextStyle(
                                      fontSize: 12,
                                      fontWeight: FontWeight.w500,
                                      height: 1.0,
                                    ),
                                  ),
                                ),
                              ],
                            ),
                          ),
                        )
                      : st.isStarting
                          ? Column(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                CircularProgressIndicator(
                                  strokeWidth: 2,
                                  color: t.textSecondary,
                                ),
                                const SizedBox(height: 10),
                                Text(
                                  'Starting Chromium container…',
                                  style: TextStyle(
                                    fontSize: 12,
                                    color: t.textSecondary,
                                  ),
                                ),
                              ],
                            )
                          : st.status == 'error'
                              ? Padding(
                                  padding: const EdgeInsets.all(24),
                                  child: ConstrainedBox(
                                    constraints:
                                        const BoxConstraints(maxWidth: 320),
                                    child: Column(
                                      mainAxisSize: MainAxisSize.min,
                                      children: [
                                        Container(
                                          width: 48,
                                          height: 48,
                                          decoration: BoxDecoration(
                                            color: const Color(0x1AF43F5E),
                                            borderRadius:
                                                BorderRadius.circular(14),
                                            border: Border.all(
                                              color: const Color(0x4DF43F5E),
                                            ),
                                          ),
                                          child: const Icon(
                                            LucideIcons.globe,
                                            size: 24,
                                            color: Color(0xFFFB7185),
                                          ),
                                        ),
                                        const SizedBox(height: 12),
                                        Container(
                                          padding: const EdgeInsets.symmetric(
                                            horizontal: 12,
                                            vertical: 8,
                                          ),
                                          decoration: BoxDecoration(
                                            color: const Color(0x1AF43F5E),
                                            borderRadius:
                                                BorderRadius.circular(8),
                                            border: Border.all(
                                              color: const Color(0x4DF43F5E),
                                            ),
                                          ),
                                          child: Text(
                                            st.error ?? 'Browser failed to start',
                                            textAlign: TextAlign.center,
                                            style: const TextStyle(
                                              fontSize: 12,
                                              color: Color(0xFFFB7185),
                                            ),
                                          ),
                                        ),
                                        const SizedBox(height: 12),
                                        FilledButton.icon(
                                          onPressed: _busyAction != null
                                              ? null
                                              : _handleStart,
                                          style: FilledButton.styleFrom(
                                            backgroundColor: t.text,
                                            foregroundColor: t.bg,
                                            shape: RoundedRectangleBorder(
                                              borderRadius:
                                                  BorderRadius.circular(8),
                                            ),
                                            fixedSize:
                                                const Size.fromHeight(32),
                                            padding: const EdgeInsets.symmetric(
                                              horizontal: 14,
                                            ),
                                            minimumSize: const Size(0, 32),
                                          ),
                                          icon: _busyAction == 'start'
                                              ? SizedBox(
                                                  width: 13,
                                                  height: 13,
                                                  child:
                                                      CircularProgressIndicator(
                                                    strokeWidth: 1.8,
                                                    color: t.bg,
                                                  ),
                                                )
                                              : const Icon(
                                                  LucideIcons.rotateCw,
                                                  size: 13.5,
                                                ),
                                          label: const Text(
                                            'Retry Launch',
                                            style: TextStyle(
                                              fontSize: 12,
                                              fontWeight: FontWeight.w500,
                                              height: 1.0,
                                            ),
                                          ),
                                        ),
                                      ],
                                    ),
                                  ),
                                )
                              : Stack(
                                  fit: StackFit.expand,
                                  children: [
                                    if (_frameBytes != null)
                                      Center(
                                        child: Listener(
                                          onPointerDown: (e) {
                                            if (!_interactive) return;
                                            _viewportFocus.requestFocus();
                                            final pt =
                                                _mapGlobalToViewport(e.position);
                                            if (e.kind ==
                                                PointerDeviceKind.touch) {
                                              _touchStart = pt;
                                              _touchLast = pt;
                                              _touchMoved = false;
                                              return;
                                            }
                                            _sendCmd({
                                              'type': 'mouse',
                                              'eventType': 'mousePressed',
                                              'x': pt.dx.round(),
                                              'y': pt.dy.round(),
                                              'button':
                                                  _mouseButtonFor(e.buttons),
                                              'buttons': e.buttons == 0
                                                  ? 1
                                                  : e.buttons,
                                              'clickCount': 1,
                                            });
                                          },
                                          onPointerMove: (e) {
                                            if (!_interactive) return;
                                            final pt =
                                                _mapGlobalToViewport(e.position);
                                            if (e.kind ==
                                                    PointerDeviceKind.touch &&
                                                _touchStart != null &&
                                                _touchLast != null) {
                                              if (!_touchMoved &&
                                                  ((pt.dx - _touchStart!.dx)
                                                              .abs() >
                                                          8 ||
                                                      (pt.dy - _touchStart!.dy)
                                                              .abs() >
                                                          8)) {
                                                _touchMoved = true;
                                              }
                                              if (_touchMoved) {
                                                final dx = (_touchLast!.dx -
                                                        pt.dx)
                                                    .round();
                                                final dy = (_touchLast!.dy -
                                                        pt.dy)
                                                    .round();
                                                if (dx != 0 || dy != 0) {
                                                  _sendCmd({
                                                    'type': 'mouse',
                                                    'eventType': 'mouseWheel',
                                                    'x': pt.dx.round(),
                                                    'y': pt.dy.round(),
                                                    'deltaX': dx,
                                                    'deltaY': dy,
                                                  });
                                                }
                                              }
                                              _touchLast = pt;
                                              return;
                                            }
                                            _sendCmd({
                                              'type': 'mouse',
                                              'eventType': 'mouseMoved',
                                              'x': pt.dx.round(),
                                              'y': pt.dy.round(),
                                              'button': 'left',
                                              'buttons': e.buttons,
                                              'clickCount': 0,
                                            });
                                          },
                                          onPointerHover: (e) {
                                            if (!_interactive) return;
                                            final pt =
                                                _mapGlobalToViewport(e.position);
                                            _sendCmd({
                                              'type': 'mouse',
                                              'eventType': 'mouseMoved',
                                              'x': pt.dx.round(),
                                              'y': pt.dy.round(),
                                              'button': 'left',
                                              'buttons': e.buttons,
                                              'clickCount': 0,
                                            });
                                          },
                                          onPointerUp: (e) {
                                            if (!_interactive) return;
                                            final pt =
                                                _mapGlobalToViewport(e.position);
                                            if (e.kind ==
                                                PointerDeviceKind.touch) {
                                              final wasMoved = _touchMoved;
                                              _touchStart = null;
                                              _touchLast = null;
                                              _touchMoved = false;
                                              if (!wasMoved) {
                                                _sendCmd({
                                                  'type': 'mouse',
                                                  'eventType': 'mouseMoved',
                                                  'x': pt.dx.round(),
                                                  'y': pt.dy.round(),
                                                  'button': 'left',
                                                  'buttons': 0,
                                                  'clickCount': 0,
                                                });
                                                _sendCmd({
                                                  'type': 'mouse',
                                                  'eventType': 'mousePressed',
                                                  'x': pt.dx.round(),
                                                  'y': pt.dy.round(),
                                                  'button': 'left',
                                                  'buttons': 1,
                                                  'clickCount': 1,
                                                });
                                                _sendCmd({
                                                  'type': 'mouse',
                                                  'eventType': 'mouseReleased',
                                                  'x': pt.dx.round(),
                                                  'y': pt.dy.round(),
                                                  'button': 'left',
                                                  'buttons': 0,
                                                  'clickCount': 1,
                                                });
                                              }
                                              return;
                                            }
                                            _sendCmd({
                                              'type': 'mouse',
                                              'eventType': 'mouseReleased',
                                              'x': pt.dx.round(),
                                              'y': pt.dy.round(),
                                              'button':
                                                  _mouseButtonFor(e.buttons),
                                              'buttons': e.buttons,
                                              'clickCount': 1,
                                            });
                                          },
                                          onPointerSignal: (signal) {
                                            if (!_interactive ||
                                                signal
                                                    is! PointerScrollEvent) {
                                              return;
                                            }
                                            final pt = _mapGlobalToViewport(
                                              signal.position,
                                            );
                                            _sendCmd({
                                              'type': 'mouse',
                                              'eventType': 'mouseWheel',
                                              'x': pt.dx.round(),
                                              'y': pt.dy.round(),
                                              'deltaX': signal
                                                  .scrollDelta.dx
                                                  .round(),
                                              'deltaY': signal
                                                  .scrollDelta.dy
                                                  .round(),
                                            });
                                          },
                                          child: MouseRegion(
                                            cursor: _interactive
                                                ? SystemMouseCursors.click
                                                : SystemMouseCursors.basic,
                                            child: Image.memory(
                                              _frameBytes!,
                                              key: _imageKey,
                                              fit: BoxFit.contain,
                                              gaplessPlayback: true,
                                            ),
                                          ),
                                        ),
                                      )
                                    else
                                      Center(
                                        child: Column(
                                          mainAxisSize: MainAxisSize.min,
                                          children: [
                                            CircularProgressIndicator(
                                              strokeWidth: 2,
                                              color: t.textSecondary,
                                            ),
                                            const SizedBox(height: 10),
                                            Text(
                                              _wsStatus == 'connecting'
                                                  ? 'Connecting to live browser view…'
                                                  : 'Waiting for first frame…',
                                              style: TextStyle(
                                                fontSize: 12,
                                                color: t.textSecondary,
                                              ),
                                            ),
                                          ],
                                        ),
                                      ),
                                    if (_wsError != null)
                                      Positioned(
                                        left: 12,
                                        right: 12,
                                        bottom: 12,
                                        child: Container(
                                          padding: const EdgeInsets.symmetric(
                                            horizontal: 10,
                                            vertical: 6,
                                          ),
                                          decoration: BoxDecoration(
                                            color: const Color(0xCC000000),
                                            borderRadius:
                                                BorderRadius.circular(8),
                                            border: Border.all(
                                              color: const Color(0x4DF43F5E),
                                            ),
                                          ),
                                          child: Text(
                                            _wsError!,
                                            style: const TextStyle(
                                              fontSize: 11,
                                              color: Color(0xFFFDA4AF),
                                            ),
                                          ),
                                        ),
                                      ),
                                  ],
                                ),
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _BrowserHeaderIconBtn extends StatefulWidget {
  const _BrowserHeaderIconBtn({
    required this.tooltip,
    required this.onTap,
    required this.child,
    this.bgColor,
    this.borderColor,
    this.hoverColor,
    this.hoverBorderColor,
  });

  final String tooltip;
  final VoidCallback? onTap;
  final Widget child;
  final Color? bgColor;
  final Color? borderColor;
  final Color? hoverColor;
  final Color? hoverBorderColor;

  @override
  State<_BrowserHeaderIconBtn> createState() => _BrowserHeaderIconBtnState();
}

class _BrowserHeaderIconBtnState extends State<_BrowserHeaderIconBtn> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final t = context.tokens;
    final enabled = widget.onTap != null;
    final bg = _hovered && enabled
        ? (widget.hoverColor ?? t.surfaceHover)
        : (widget.bgColor ?? t.bg);
    final border = _hovered && enabled
        ? (widget.hoverBorderColor ?? t.border)
        : (widget.borderColor ?? t.border);

    return Tooltip(
      message: widget.tooltip,
      child: Opacity(
        opacity: enabled ? 1.0 : 0.4,
        child: MouseRegion(
          onEnter: (_) => setState(() => _hovered = true),
          onExit: (_) => setState(() => _hovered = false),
          child: InkWell(
            mouseCursor:
                enabled ? SystemMouseCursors.click : SystemMouseCursors.basic,
            onTap: widget.onTap,
            borderRadius: BorderRadius.circular(8),
            child: AnimatedContainer(
              duration: const Duration(milliseconds: 120),
              width: 32,
              height: 32,
              decoration: BoxDecoration(
                color: bg,
                borderRadius: BorderRadius.circular(8),
                border: Border.all(color: border),
              ),
              child: Center(child: widget.child),
            ),
          ),
        ),
      ),
    );
  }
}
