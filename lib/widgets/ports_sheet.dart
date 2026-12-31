import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:url_launcher/url_launcher.dart';
import '../models/ensemble_types.dart';
import '../state/app_controller.dart';
import '../theme/ensemble_theme.dart';
import 'spring_animations.dart';

Future<void> showPortsModal(
  BuildContext context, {
  required AppController controller,
  required String conversationId,
}) {
  final isWide = MediaQuery.sizeOf(context).width >= 600;
  if (isWide) {
    return showDialog<void>(
      context: context,
      barrierColor: Colors.black.withValues(alpha: 0.55),
      builder: (ctx) => Dialog(
        backgroundColor: Colors.transparent,
        insetPadding: const EdgeInsets.all(20),
        child: ConstrainedBox(
          constraints: BoxConstraints(
            maxWidth: 460,
            maxHeight: MediaQuery.sizeOf(ctx).height * 0.85,
          ),
          child: _PortsModalBody(
            controller: controller,
            conversationId: conversationId,
            asSheet: false,
          ),
        ),
      ),
    );
  }
  return showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    backgroundColor: Colors.transparent,
    builder: (ctx) => SafeArea(
      top: false,
      child: Padding(
        padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(ctx).bottom),
        child: ConstrainedBox(
          constraints: BoxConstraints(
            maxHeight: MediaQuery.sizeOf(ctx).height * 0.85,
          ),
          child: _PortsModalBody(
            controller: controller,
            conversationId: conversationId,
            asSheet: true,
          ),
        ),
      ),
    ),
  );
}

class _PortsModalBody extends StatefulWidget {
  const _PortsModalBody({
    required this.controller,
    required this.conversationId,
    required this.asSheet,
  });

  final AppController controller;
  final String conversationId;
  final bool asSheet;

  @override
  State<_PortsModalBody> createState() => _PortsModalBodyState();
}

class _PortsModalBodyState extends State<_PortsModalBody> {
  final TextEditingController _portCtrl = TextEditingController(text: '4173');
  final TextEditingController _labelCtrl = TextEditingController();

  List<PortForward> _forwards = const [];
  List<DetectedContainerPort> _detected = const [];
  bool _loadingForwards = true;
  bool _scanning = false;
  bool _busyAdd = false;
  bool _publicAccess = false;
  int? _exposingPort;
  String? _busyForwardId;
  String? _copiedId;
  String? _error;

  @override
  void initState() {
    super.initState();
    _loadAll();
  }

  @override
  void dispose() {
    _portCtrl.dispose();
    _labelCtrl.dispose();
    super.dispose();
  }

  Future<void> _loadAll() async {
    await Future.wait([
      _loadForwards(),
      _scanPorts(),
    ]);
  }

  Future<void> _loadForwards() async {
    setState(() {
      _loadingForwards = true;
      _error = null;
    });
    try {
      final list =
          await widget.controller.apiClient.fetchPortForwards(widget.conversationId);
      if (!mounted) return;
      setState(() => _forwards = list);
    } catch (e) {
      if (!mounted) return;
      setState(() => _error = 'Failed to load forwarded ports: $e');
    } finally {
      if (mounted) setState(() => _loadingForwards = false);
    }
  }

  Future<void> _scanPorts() async {
    setState(() => _scanning = true);
    try {
      final list = await widget.controller.apiClient
          .scanConversationPorts(widget.conversationId);
      if (!mounted) return;
      setState(() => _detected = list);
    } catch (_) {
      // Container may not be running yet; keep UI quiet.
    } finally {
      if (mounted) setState(() => _scanning = false);
    }
  }

  Future<void> _addForward() async {
    final port = int.tryParse(_portCtrl.text.trim());
    if (port == null || port < 1 || port > 65535) {
      setState(() => _error = 'Enter a valid port (1–65535)');
      return;
    }
    setState(() {
      _busyAdd = true;
      _error = null;
    });
    try {
      final created = await widget.controller.apiClient.createPortForward(
        widget.conversationId,
        port: port,
        label: _labelCtrl.text.trim().isNotEmpty
            ? _labelCtrl.text.trim()
            : 'Port $port',
        publicAccess: _publicAccess,
      );
      if (!mounted) return;
      setState(() {
        _forwards = [created, ..._forwards.where((f) => f.id != created.id)];
        _labelCtrl.clear();
      });
    } catch (e) {
      if (!mounted) return;
      setState(() => _error = 'Failed to forward port: $e');
    } finally {
      if (mounted) setState(() => _busyAdd = false);
    }
  }

  Future<void> _exposeDetected(DetectedContainerPort item) async {
    setState(() {
      _exposingPort = item.port;
      _error = null;
    });
    try {
      final label = (item.title != null && item.title!.trim().isNotEmpty)
          ? item.title!.trim()
          : (item.processName.isNotEmpty
              ? '${item.processName} (${item.port})'
              : 'Port ${item.port}');
      final created = await widget.controller.apiClient.createPortForward(
        widget.conversationId,
        port: item.port,
        label: label,
        publicAccess: _publicAccess,
      );
      if (!mounted) return;
      setState(() {
        _forwards = [created, ..._forwards.where((f) => f.id != created.id)];
      });
      await _scanPorts();
    } catch (e) {
      if (!mounted) return;
      setState(() => _error = 'Failed to expose port ${item.port}: $e');
    } finally {
      if (mounted) setState(() => _exposingPort = null);
    }
  }

  Future<void> _togglePublic(PortForward f, bool next) async {
    setState(() {
      _busyForwardId = f.id;
      _error = null;
    });
    try {
      final updated = await widget.controller.apiClient.updatePortForward(
        f.id,
        publicAccess: next,
      );
      if (!mounted) return;
      setState(() {
        _forwards = _forwards.map((item) => item.id == f.id ? updated : item).toList();
      });
    } catch (e) {
      if (!mounted) return;
      setState(() => _error = 'Failed to update port visibility: $e');
    } finally {
      if (mounted) setState(() => _busyForwardId = null);
    }
  }

  Future<void> _deleteForward(PortForward f) async {
    setState(() {
      _busyForwardId = f.id;
      _error = null;
    });
    try {
      await widget.controller.apiClient.deletePortForward(f.id);
      if (!mounted) return;
      setState(() {
        _forwards = _forwards.where((item) => item.id != f.id).toList();
      });
      await _scanPorts();
    } catch (e) {
      if (!mounted) return;
      setState(() => _error = 'Failed to remove port forward: $e');
    } finally {
      if (mounted) setState(() => _busyForwardId = null);
    }
  }

  Future<void> _copyUrl(PortForward f) async {
    final url = widget.controller.apiClient.buildPortProxyUrl(f);
    await Clipboard.setData(ClipboardData(text: url));
    if (!mounted) return;
    setState(() => _copiedId = f.id);
    widget.controller.showToast('Copied port URL');
    Future.delayed(const Duration(seconds: 2), () {
      if (mounted && _copiedId == f.id) {
        setState(() => _copiedId = null);
      }
    });
  }

  Future<void> _openUrl(PortForward f) async {
    final url = widget.controller.apiClient.buildPortProxyUrl(f);
    final uri = Uri.tryParse(url);
    if (uri == null) return;
    final ok = await launchUrl(uri, mode: LaunchMode.externalApplication);
    if (!ok && mounted) {
      widget.controller.showToast('Could not open $url');
    }
  }

  @override
  Widget build(BuildContext context) {
    final t = context.tokens;
    final activeCount = _forwards.where((f) => f.isActive).length;
    final unexposed = _detected
        .where((p) => !_forwards.any((f) => f.containerPort == p.port))
        .toList();

    return Material(
      color: t.popover,
      shape: RoundedRectangleBorder(
        borderRadius: widget.asSheet
            ? const BorderRadius.vertical(top: Radius.circular(14))
            : BorderRadius.circular(14),
        side: BorderSide(color: t.border),
      ),
      clipBehavior: Clip.antiAlias,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          // Header
          Container(
            padding: const EdgeInsets.fromLTRB(16, 12, 12, 12),
            decoration: BoxDecoration(
              color: t.sidebar,
              border: Border(bottom: BorderSide(color: t.border)),
            ),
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
                  child: Icon(LucideIcons.network, size: 16, color: t.text),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Row(
                    children: [
                      Text(
                        'Ports',
                        style: TextStyle(
                          fontSize: 14,
                          fontWeight: FontWeight.w600,
                          color: t.text,
                          height: 1.0,
                        ),
                      ),
                      if (activeCount > 0) ...[
                        const SizedBox(width: 8),
                        Flexible(
                          child: Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 6,
                              vertical: 3,
                            ),
                            decoration: BoxDecoration(
                              color: t.bg,
                              borderRadius: BorderRadius.circular(6),
                              border: Border.all(color: t.border),
                            ),
                            child: Text(
                              '$activeCount active',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                fontSize: 10.5,
                                fontWeight: FontWeight.w500,
                                color: EnsembleTokens.mint,
                                height: 1.0,
                              ),
                            ),
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
                _PortsIconBtn(
                  tooltip: 'Refresh ports',
                  onTap: _scanning ? null : _loadAll,
                  child: _scanning
                      ? SizedBox(
                          width: 13,
                          height: 13,
                          child: CircularProgressIndicator(
                            strokeWidth: 1.8,
                            color: t.textSecondary,
                          ),
                        )
                      : Icon(
                          LucideIcons.refreshCw,
                          size: 14,
                          color: t.textSecondary,
                        ),
                ),
                const SizedBox(width: 6),
                _PortsIconBtn(
                  tooltip: 'Close',
                  onTap: () => Navigator.of(context).pop(),
                  child: Icon(
                    LucideIcons.x,
                    size: 15,
                    color: t.textSecondary,
                  ),
                ),
              ],
            ),
          ),

          // Scrollable content
          Flexible(
            child: SingleChildScrollView(
              padding: const EdgeInsets.all(14),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  if (_error != null) ...[
                    Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 10,
                        vertical: 8,
                      ),
                      margin: const EdgeInsets.only(bottom: 12),
                      decoration: BoxDecoration(
                        color: const Color(0x1AF43F5E),
                        borderRadius: BorderRadius.circular(8),
                        border: Border.all(color: const Color(0x4DF43F5E)),
                      ),
                      child: Text(
                        _error!,
                        style: const TextStyle(
                          fontSize: 12,
                          color: Color(0xFFFB7185),
                        ),
                      ),
                    ),
                  ],

                  // Manual port forward form
                  Container(
                    padding: const EdgeInsets.all(12),
                    decoration: BoxDecoration(
                      color: t.surface,
                      borderRadius: BorderRadius.circular(10),
                      border: Border.all(color: t.border),
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Row(
                          children: [
                            SizedBox(
                              width: 84,
                              child: _PortsInput(
                                controller: _portCtrl,
                                hintText: '4173',
                                keyboardType: TextInputType.number,
                              ),
                            ),
                            const SizedBox(width: 8),
                            Expanded(
                              child: _PortsInput(
                                controller: _labelCtrl,
                                hintText: 'Label (optional)',
                              ),
                            ),
                            const SizedBox(width: 8),
                            FilledButton(
                              onPressed: _busyAdd ? null : _addForward,
                              style: FilledButton.styleFrom(
                                backgroundColor: t.text,
                                foregroundColor: t.bg,
                                minimumSize: const Size(0, 32),
                                fixedSize: const Size.fromHeight(32),
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 12,
                                ),
                                shape: RoundedRectangleBorder(
                                  borderRadius: BorderRadius.circular(8),
                                ),
                              ),
                              child: _busyAdd
                                  ? SizedBox(
                                      width: 13,
                                      height: 13,
                                      child: CircularProgressIndicator(
                                        strokeWidth: 1.8,
                                        color: t.bg,
                                      ),
                                    )
                                  : const Text(
                                      'Add',
                                      style: TextStyle(
                                        fontSize: 12,
                                        fontWeight: FontWeight.w500,
                                        height: 1.0,
                                      ),
                                    ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 10),
                        Row(
                          children: [
                            Icon(
                              _publicAccess
                                  ? LucideIcons.globe
                                  : LucideIcons.lock,
                              size: 13.5,
                              color: t.textSecondary,
                            ),
                            const SizedBox(width: 6),
                            Expanded(
                              child: Text(
                                _publicAccess
                                    ? 'Public link (no token required)'
                                    : 'Private link (requires token)',
                                style: TextStyle(
                                  fontSize: 12,
                                  color: t.textSecondary,
                                ),
                              ),
                            ),
                            SpringSwitch(
                              value: _publicAccess,
                              onChanged: (v) =>
                                  setState(() => _publicAccess = v),
                            ),
                          ],
                        ),
                      ],
                    ),
                  ),

                  // Detected container ports
                  if (unexposed.isNotEmpty) ...[
                    const SizedBox(height: 14),
                    Text(
                      'DETECTED IN CONTAINER',
                      style: TextStyle(
                        fontSize: 10.5,
                        fontWeight: FontWeight.w600,
                        letterSpacing: 0.6,
                        color: t.textMuted,
                      ),
                    ),
                    const SizedBox(height: 6),
                    for (final item in unexposed)
                      Container(
                        margin: const EdgeInsets.only(bottom: 6),
                        padding: const EdgeInsets.symmetric(
                          horizontal: 10,
                          vertical: 8,
                        ),
                        decoration: BoxDecoration(
                          color: t.bg,
                          borderRadius: BorderRadius.circular(8),
                          border: Border.all(color: t.border),
                        ),
                        child: Row(
                          children: [
                            Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 6,
                                vertical: 3,
                              ),
                              decoration: BoxDecoration(
                                color: t.surface,
                                borderRadius: BorderRadius.circular(6),
                                border: Border.all(color: t.border),
                              ),
                              child: Text(
                                ':${item.port}',
                                style: TextStyle(
                                  fontFamily: 'JetBrainsMono',
                                  fontSize: 11,
                                  color: t.text,
                                  height: 1.0,
                                ),
                              ),
                            ),
                            const SizedBox(width: 8),
                            Expanded(
                              child: Text(
                                (item.title != null && item.title!.isNotEmpty)
                                    ? item.title!
                                    : (item.processName.isNotEmpty
                                        ? item.processName
                                        : 'Listening port'),
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  fontSize: 12.5,
                                  color: t.textSecondary,
                                ),
                              ),
                            ),
                            const SizedBox(width: 8),
                            OutlinedButton(
                              onPressed: _exposingPort != null
                                  ? null
                                  : () => _exposeDetected(item),
                              style: OutlinedButton.styleFrom(
                                foregroundColor: t.text,
                                side: BorderSide(color: t.border),
                                backgroundColor: t.surface,
                                minimumSize: const Size(0, 32),
                                fixedSize: const Size.fromHeight(32),
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 10,
                                ),
                                shape: RoundedRectangleBorder(
                                  borderRadius: BorderRadius.circular(8),
                                ),
                              ),
                              child: _exposingPort == item.port
                                  ? SizedBox(
                                      width: 12,
                                      height: 12,
                                      child: CircularProgressIndicator(
                                        strokeWidth: 1.8,
                                        color: t.textSecondary,
                                      ),
                                    )
                                  : const Text(
                                      'Expose',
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
                  ],

                  // Forwarded ports list
                  const SizedBox(height: 14),
                  Text(
                    'FORWARDED PORTS',
                    style: TextStyle(
                      fontSize: 10.5,
                      fontWeight: FontWeight.w600,
                      letterSpacing: 0.6,
                      color: t.textMuted,
                    ),
                  ),
                  const SizedBox(height: 6),
                  if (_loadingForwards)
                    Padding(
                      padding: const EdgeInsets.symmetric(vertical: 20),
                      child: Center(
                        child: SizedBox(
                          width: 18,
                          height: 18,
                          child: CircularProgressIndicator(
                            strokeWidth: 2,
                            color: t.textSecondary,
                          ),
                        ),
                      ),
                    )
                  else if (_forwards.isEmpty)
                    Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 14,
                        vertical: 18,
                      ),
                      decoration: BoxDecoration(
                        color: t.bg,
                        borderRadius: BorderRadius.circular(8),
                        border: Border.all(color: t.border),
                      ),
                      child: Text(
                        'No ports forwarded for this chat yet.',
                        textAlign: TextAlign.center,
                        style: TextStyle(fontSize: 12.5, color: t.textMuted),
                      ),
                    )
                  else
                    for (final f in _forwards)
                      Container(
                        margin: const EdgeInsets.only(bottom: 8),
                        padding: const EdgeInsets.all(10),
                        decoration: BoxDecoration(
                          color: t.bg,
                          borderRadius: BorderRadius.circular(8),
                          border: Border.all(color: t.border),
                        ),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            Row(
                              children: [
                                Container(
                                  width: 7,
                                  height: 7,
                                  decoration: BoxDecoration(
                                    color: f.isActive
                                        ? EnsembleTokens.mint
                                        : t.textMuted,
                                    shape: BoxShape.circle,
                                  ),
                                ),
                                const SizedBox(width: 8),
                                Expanded(
                                  child: Text(
                                    f.label.isNotEmpty
                                        ? f.label
                                        : 'Port ${f.containerPort}',
                                    overflow: TextOverflow.ellipsis,
                                    style: TextStyle(
                                      fontSize: 13,
                                      fontWeight: FontWeight.w500,
                                      color: t.text,
                                    ),
                                  ),
                                ),
                                const SizedBox(width: 6),
                                Container(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 6,
                                    vertical: 3,
                                  ),
                                  decoration: BoxDecoration(
                                    color: t.surface,
                                    borderRadius: BorderRadius.circular(6),
                                    border: Border.all(color: t.border),
                                  ),
                                  child: Text(
                                    ':${f.containerPort}',
                                    style: TextStyle(
                                      fontFamily: 'JetBrainsMono',
                                      fontSize: 10.5,
                                      color: t.textSecondary,
                                      height: 1.0,
                                    ),
                                  ),
                                ),
                              ],
                            ),
                            const SizedBox(height: 8),
                            Row(
                              children: [
                                _PortsIconBtn(
                                  tooltip: f.publicAccess
                                      ? 'Make private'
                                      : 'Make public',
                                  onTap: _busyForwardId == f.id
                                      ? null
                                      : () => _togglePublic(f, !f.publicAccess),
                                  child: Icon(
                                    f.publicAccess
                                        ? LucideIcons.globe
                                        : LucideIcons.lock,
                                    size: 13.5,
                                    color: f.publicAccess
                                        ? EnsembleTokens.mint
                                        : t.textSecondary,
                                  ),
                                ),
                                const SizedBox(width: 6),
                                _PortsIconBtn(
                                  tooltip: 'Copy link',
                                  onTap: () => _copyUrl(f),
                                  child: Icon(
                                    _copiedId == f.id
                                        ? LucideIcons.check
                                        : LucideIcons.copy,
                                    size: 13.5,
                                    color: _copiedId == f.id
                                        ? EnsembleTokens.mint
                                        : t.textSecondary,
                                  ),
                                ),
                                const SizedBox(width: 6),
                                _PortsIconBtn(
                                  tooltip: 'Open in browser',
                                  onTap: () => _openUrl(f),
                                  child: Icon(
                                    LucideIcons.externalLink,
                                    size: 13.5,
                                    color: t.textSecondary,
                                  ),
                                ),
                                const Spacer(),
                                _PortsIconBtn(
                                  tooltip: 'Delete forward',
                                  onTap: _busyForwardId == f.id
                                      ? null
                                      : () => _deleteForward(f),
                                  hoverColor: const Color(0x1AF43F5E),
                                  child: Icon(
                                    LucideIcons.trash2,
                                    size: 13.5,
                                    color: const Color(0xFFFB7185),
                                  ),
                                ),
                              ],
                            ),
                          ],
                        ),
                      ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _PortsInput extends StatelessWidget {
  const _PortsInput({
    required this.controller,
    required this.hintText,
    this.keyboardType,
  });

  final TextEditingController controller;
  final String hintText;
  final TextInputType? keyboardType;

  @override
  Widget build(BuildContext context) {
    final t = context.tokens;
    return Container(
      height: 32,
      alignment: Alignment.center,
      padding: const EdgeInsets.symmetric(horizontal: 10),
      decoration: BoxDecoration(
        color: t.bg,
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: t.border),
      ),
      child: TextField(
        controller: controller,
        keyboardType: keyboardType,
        maxLines: 1,
        style: TextStyle(fontSize: 12.5, color: t.text, height: 1.2),
        decoration: InputDecoration(
          isCollapsed: true,
          border: InputBorder.none,
          hintText: hintText,
          hintStyle: TextStyle(fontSize: 12.5, color: t.textMuted, height: 1.2),
        ),
      ),
    );
  }
}

class _PortsIconBtn extends StatefulWidget {
  const _PortsIconBtn({
    required this.tooltip,
    required this.onTap,
    required this.child,
    this.hoverColor,
  });

  final String tooltip;
  final VoidCallback? onTap;
  final Widget child;
  final Color? hoverColor;

  @override
  State<_PortsIconBtn> createState() => _PortsIconBtnState();
}

class _PortsIconBtnState extends State<_PortsIconBtn> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final t = context.tokens;
    final enabled = widget.onTap != null;
    return Tooltip(
      message: widget.tooltip,
      child: Opacity(
        opacity: enabled ? 1.0 : 0.4,
        child: MouseRegion(
          onEnter: (_) => setState(() => _hovered = true),
          onExit: (_) => setState(() => _hovered = false),
          child: InkWell(
            onTap: widget.onTap,
            borderRadius: BorderRadius.circular(8),
            child: AnimatedContainer(
              duration: const Duration(milliseconds: 120),
              width: 32,
              height: 32,
              decoration: BoxDecoration(
                color: _hovered && enabled
                    ? (widget.hoverColor ?? t.surfaceHover)
                    : t.bg,
                borderRadius: BorderRadius.circular(8),
                border: Border.all(color: t.border),
              ),
              child: Center(child: widget.child),
            ),
          ),
        ),
      ),
    );
  }
}
