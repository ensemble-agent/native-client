import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import '../models/ensemble_types.dart';
import '../state/app_controller.dart';
import '../theme/ensemble_theme.dart';
import 'shared_chat_view.dart';
import 'spring_animations.dart';

class ShareDialog extends StatefulWidget {
  const ShareDialog({
    super.key,
    required this.controller,
    required this.conversation,
  });

  final AppController controller;
  final Conversation conversation;

  @override
  State<ShareDialog> createState() => _ShareDialogState();
}

class _ShareDialogState extends State<ShareDialog> {
  late Conversation _conv;
  late ChatShareMode _selectedMode;
  late bool _oneTime;
  int? _expiresAt;
  bool _saving = false;
  bool _copied = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    _initFromConversation(widget.conversation);
  }

  void _initFromConversation(Conversation conv) {
    _conv = conv;
    _oneTime = conv.shareOneTime;
    _expiresAt = conv.shareExpiresAt;
    final allowPublic = widget.controller.allowPublicChatSharing;
    _selectedMode = _oneTime
        ? ChatShareMode.public
        : conv.shareMode ??
            (allowPublic ? ChatShareMode.public : ChatShareMode.registered);
  }

  String _formatDateTime(int ts) {
    final d = DateTime.fromMillisecondsSinceEpoch(ts).toLocal();
    String two(int v) => v.toString().padLeft(2, '0');
    return '${d.year}-${two(d.month)}-${two(d.day)} ${two(d.hour)}:${two(d.minute)}';
  }

  Future<void> _pickExpirationDateTime() async {
    if (_saving) return;
    final t = context.tokens;
    final now = DateTime.now();
    final initial = _expiresAt != null
        ? DateTime.fromMillisecondsSinceEpoch(_expiresAt!).toLocal()
        : now.add(const Duration(days: 7));

    final date = await showDatePicker(
      context: context,
      initialDate: initial.isAfter(now) ? initial : now,
      firstDate: DateTime(now.year, now.month, now.day),
      lastDate: now.add(const Duration(days: 365 * 5)),
      builder: (ctx, child) => Theme(
        data: Theme.of(ctx).copyWith(
          colorScheme: ColorScheme(
            brightness: t.isDark ? Brightness.dark : Brightness.light,
            primary: EnsembleTokens.mint,
            onPrimary: Colors.white,
            secondary: EnsembleTokens.cyan,
            onSecondary: Colors.white,
            error: const Color(0xFFF43F5E),
            onError: Colors.white,
            surface: t.popover,
            onSurface: t.text,
          ),
        ),
        child: child!,
      ),
    );
    if (date == null || !mounted) return;

    final time = await showTimePicker(
      context: context,
      initialTime: TimeOfDay.fromDateTime(initial),
      builder: (ctx, child) => Theme(
        data: Theme.of(ctx).copyWith(
          colorScheme: ColorScheme(
            brightness: t.isDark ? Brightness.dark : Brightness.light,
            primary: EnsembleTokens.mint,
            onPrimary: Colors.white,
            secondary: EnsembleTokens.cyan,
            onSecondary: Colors.white,
            error: const Color(0xFFF43F5E),
            onError: Colors.white,
            surface: t.popover,
            onSurface: t.text,
          ),
        ),
        child: child!,
      ),
    );
    if (time == null || !mounted) return;

    final chosen = DateTime(date.year, date.month, date.day, time.hour, time.minute);
    setState(() {
      _expiresAt = chosen.millisecondsSinceEpoch;
      _error = null;
    });
  }

  Future<void> _apply() async {
    if (_saving) return;
    final nowMs = DateTime.now().millisecondsSinceEpoch;
    if (_expiresAt != null && _expiresAt! <= nowMs) {
      setState(() => _error = 'Expiration date must be in the future.');
      return;
    }
    final accessMode = _oneTime ? ChatShareMode.public : _selectedMode;

    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      final updated = await widget.controller.updateConversationShare(
        _conv.id,
        mode: accessMode.wire,
        expiresAt: _expiresAt,
        includeExpiresAt: true,
        oneTime: _oneTime,
      );
      if (!mounted) return;
      setState(() {
        _conv = updated;
        _oneTime = updated.shareOneTime;
        _expiresAt = updated.shareExpiresAt;
        _selectedMode = accessMode;
        _copied = false;
        _saving = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = e.toString();
        _saving = false;
      });
    }
  }

  Future<void> _stopSharing() async {
    if (_saving) return;
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      final updated = await widget.controller.updateConversationShare(
        _conv.id,
        mode: 'off',
      );
      if (!mounted) return;
      setState(() {
        _conv = updated;
        _copied = false;
        _saving = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = e.toString();
        _saving = false;
      });
    }
  }

  Future<void> _copyShareUrl(String url) async {
    await Clipboard.setData(ClipboardData(text: url));
    if (!mounted) return;
    setState(() => _copied = true);
    Timer(const Duration(milliseconds: 1600), () {
      if (mounted) setState(() => _copied = false);
    });
  }

  @override
  Widget build(BuildContext context) {
    final t = context.tokens;
    final ctrl = widget.controller;
    final screen = MediaQuery.sizeOf(context);
    final isMobile = screen.width < 640;
    final allowPublic = ctrl.allowPublicChatSharing;

    final accessMode = _oneTime ? ChatShareMode.public : _selectedMode;
    final isShared = _conv.shareMode != null && (_conv.shareToken?.isNotEmpty ?? false);
    final shareUrl = (_conv.shareToken?.isNotEmpty ?? false)
        ? ctrl.shareUrlForToken(_conv.shareToken!)
        : '';
    final isExpired = isShared &&
        _conv.shareExpiresAt != null &&
        _conv.shareExpiresAt! <= DateTime.now().millisecondsSinceEpoch;

    int? normMin(int? ts) => ts == null ? null : (ts ~/ 60000) * 60000;
    final isDirty = _conv.shareMode != accessMode ||
        _conv.shareOneTime != _oneTime ||
        normMin(_expiresAt) != normMin(_conv.shareExpiresAt);

    final body = Container(
      width: isMobile ? screen.width : 512,
      constraints: BoxConstraints(
        maxHeight: isMobile ? screen.height * 0.88 : screen.height * 0.88,
      ),
      decoration: BoxDecoration(
        color: t.popover,
        borderRadius: isMobile
            ? const BorderRadius.vertical(top: Radius.circular(24))
            : BorderRadius.circular(20),
        border: Border.all(color: t.border),
        boxShadow: const [
          BoxShadow(
            color: Color(0x55000000),
            blurRadius: 36,
            offset: Offset(0, 14),
          ),
        ],
      ),
      clipBehavior: Clip.antiAlias,
      child: SafeArea(
        top: false,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            // Header
            Padding(
              padding: const EdgeInsets.fromLTRB(18, 16, 12, 14),
              child: Row(
                children: [
                  Container(
                    width: 36,
                    height: 36,
                    decoration: BoxDecoration(
                      color: t.surface,
                      borderRadius: BorderRadius.circular(11),
                      border: Border.all(color: t.border),
                    ),
                    child: Icon(LucideIcons.share2, size: 16, color: t.text),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          'Share chat',
                          style: TextStyle(
                            fontSize: 16,
                            fontWeight: FontWeight.w600,
                            letterSpacing: -0.25,
                            color: t.text,
                          ),
                        ),
                        Text(
                          _conv.title,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(fontSize: 12, color: t.textSecondary),
                        ),
                      ],
                    ),
                  ),
                  InkWell(
                    mouseCursor: SystemMouseCursors.click,
                    onTap: _saving ? null : () => Navigator.of(context).pop(),
                    borderRadius: BorderRadius.circular(999),
                    child: SizedBox(
                      width: 34,
                      height: 34,
                      child: Icon(
                        LucideIcons.x,
                        size: 17,
                        color: t.textSecondary,
                      ),
                    ),
                  ),
                ],
              ),
            ),

            Container(height: 1, color: t.border),

            // Scrollable options + link body
            Flexible(
              child: SingleChildScrollView(
                padding: const EdgeInsets.fromLTRB(18, 16, 18, 16),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'Who can open this shared chat?',
                      style: TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w500,
                        color: t.textSecondary,
                      ),
                    ),
                    const SizedBox(height: 8),
                    _ShareAccessModeSwitch(
                      mode: accessMode,
                      allowPublic: allowPublic,
                      oneTime: _oneTime,
                      saving: _saving,
                      onChanged: (next) => setState(() => _selectedMode = next),
                    ),
                    const SizedBox(height: 8),
                    Text(
                      accessMode == ChatShareMode.public
                          ? 'Anyone who receives the link can view this chat read-only — no account required.'
                          : 'Only people signed in to a registered account on this site can view this chat read-only.',
                      style: TextStyle(
                        fontSize: 12,
                        height: 1.45,
                        color: t.textSecondary,
                      ),
                    ),
                    if (!allowPublic) ...[
                      const SizedBox(height: 6),
                      Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Padding(
                            padding: const EdgeInsets.only(top: 2),
                            child: Icon(
                              LucideIcons.lock,
                              size: 13,
                              color: t.textMuted,
                            ),
                          ),
                          const SizedBox(width: 6),
                          Expanded(
                            child: Text(
                              'Public no-account links are disabled by the administrator. Sharing is limited to registered users.',
                              style: TextStyle(fontSize: 11.5, color: t.textMuted),
                            ),
                          ),
                        ],
                      ),
                    ],
                    const SizedBox(height: 16),

                    // Options card: One-time link + Expiration
                    Container(
                      padding: const EdgeInsets.all(14),
                      decoration: BoxDecoration(
                        color: t.surface.withValues(alpha: 0.65),
                        borderRadius: BorderRadius.circular(14),
                        border: Border.all(color: t.border),
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Row(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Expanded(
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Text(
                                      'One-time link',
                                      style: TextStyle(
                                        fontSize: 12.5,
                                        fontWeight: FontWeight.w500,
                                        color: t.text,
                                      ),
                                    ),
                                    const SizedBox(height: 2),
                                    Text(
                                      'Stops working after the first view. Must be public and cannot be opened while signed in to Ensemble.',
                                      style: TextStyle(
                                        fontSize: 11.5,
                                        height: 1.38,
                                        color: t.textMuted,
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                              const SizedBox(width: 10),
                              Opacity(
                                opacity: (_saving || !allowPublic) ? 0.45 : 1.0,
                                child: MouseRegion(
                                  cursor: (_saving || !allowPublic)
                                      ? SystemMouseCursors.basic
                                      : SystemMouseCursors.click,
                                  child: GestureDetector(
                                    onTap: (_saving || !allowPublic)
                                        ? null
                                        : () {
                                            setState(() {
                                              _oneTime = !_oneTime;
                                              if (_oneTime) {
                                                _selectedMode =
                                                    ChatShareMode.public;
                                              }
                                            });
                                          },
                                  child: AnimatedContainer(
                                    duration: const Duration(milliseconds: 200),
                                    curve: EnsembleSprings.springCurve,
                                    width: 40,
                                    height: 22,
                                    padding: const EdgeInsets.all(2.5),
                                    decoration: BoxDecoration(
                                      color: _oneTime
                                          ? EnsembleTokens.mint
                                          : t.surfaceHover,
                                      borderRadius: BorderRadius.circular(999),
                                      border: Border.all(
                                        color: _oneTime
                                            ? EnsembleTokens.mint
                                            : t.border,
                                      ),
                                    ),
                                    child: AnimatedAlign(
                                      duration: const Duration(milliseconds: 200),
                                      curve: EnsembleSprings.springCurve,
                                      alignment: _oneTime
                                          ? Alignment.centerRight
                                          : Alignment.centerLeft,
                                      child: Container(
                                        width: 16,
                                        height: 16,
                                        decoration: BoxDecoration(
                                          color: _oneTime
                                              ? Colors.white
                                              : t.textSecondary,
                                          shape: BoxShape.circle,
                                        ),
                                      ),
                                    ),
                                  ),
                                ),
                              ),
                            ),
                          ],
                          ),
                          const SizedBox(height: 14),
                          Text(
                            'Expiration date & time (optional)',
                            style: TextStyle(
                              fontSize: 11.5,
                              fontWeight: FontWeight.w500,
                              color: t.textSecondary,
                            ),
                          ),
                          const SizedBox(height: 6),
                          Row(
                            children: [
                              Expanded(
                                child: InkWell(
                                  mouseCursor: _saving
                                      ? SystemMouseCursors.basic
                                      : SystemMouseCursors.click,
                                  onTap: _saving ? null : _pickExpirationDateTime,
                                  borderRadius: BorderRadius.circular(10),
                                  child: Container(
                                    height: 38,
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 10,
                                    ),
                                    decoration: BoxDecoration(
                                      color: t.bg,
                                      borderRadius: BorderRadius.circular(10),
                                      border: Border.all(color: t.border),
                                    ),
                                    child: Row(
                                      children: [
                                        Icon(
                                          LucideIcons.calendarClock,
                                          size: 14,
                                          color: t.textMuted,
                                        ),
                                        const SizedBox(width: 8),
                                        Expanded(
                                          child: Text(
                                            _expiresAt != null
                                                ? _formatDateTime(_expiresAt!)
                                                : 'Select expiration date & time...',
                                            overflow: TextOverflow.ellipsis,
                                            style: TextStyle(
                                              fontSize: 12,
                                              color: _expiresAt != null
                                                  ? t.text
                                                  : t.textMuted,
                                            ),
                                          ),
                                        ),
                                      ],
                                    ),
                                  ),
                                ),
                              ),
                              if (_expiresAt != null) ...[
                                const SizedBox(width: 8),
                                OutlinedButton(
                                  onPressed: _saving
                                      ? null
                                      : () => setState(() => _expiresAt = null),
                                  style: OutlinedButton.styleFrom(
                                    foregroundColor: t.textSecondary,
                                    side: BorderSide(color: t.border),
                                    minimumSize: const Size(0, 38),
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 12,
                                    ),
                                    shape: RoundedRectangleBorder(
                                      borderRadius: BorderRadius.circular(10),
                                    ),
                                  ),
                                  child: const Text(
                                    'Clear',
                                    style: TextStyle(fontSize: 12),
                                  ),
                                ),
                              ],
                            ],
                          ),
                          const SizedBox(height: 5),
                          Text(
                            'Leave empty for a link that never expires.',
                            style: TextStyle(fontSize: 11, color: t.textMuted),
                          ),
                        ],
                      ),
                    ),

                    const SizedBox(height: 14),

                    // Active Share Link Card
                    SpringCollapse(
                      visible: isShared && shareUrl.isNotEmpty,
                      child: Container(
                        padding: const EdgeInsets.all(13),
                        margin: const EdgeInsets.only(bottom: 12),
                        decoration: BoxDecoration(
                          color: t.surface.withValues(alpha: 0.72),
                          borderRadius: BorderRadius.circular(14),
                          border: Border.all(color: t.border),
                        ),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Wrap(
                              spacing: 6,
                              runSpacing: 6,
                              crossAxisAlignment: WrapCrossAlignment.center,
                              children: [
                                Text(
                                  'Share link',
                                  style: TextStyle(
                                    fontSize: 11.5,
                                    fontWeight: FontWeight.w500,
                                    color: t.textSecondary,
                                  ),
                                ),
                                _ShareBadge(
                                  icon: isExpired
                                      ? null
                                      : (_conv.shareMode == ChatShareMode.public
                                          ? LucideIcons.globe
                                          : LucideIcons.lock),
                                  label: isExpired
                                      ? 'Expired'
                                      : (_conv.shareMode == ChatShareMode.public
                                          ? 'Anyone with link'
                                          : 'Registered users'),
                                  tint: isExpired ? const Color(0xFFF43F5E) : null,
                                ),
                                if (_conv.shareOneTime)
                                  const _ShareBadge(
                                    label: 'One-time',
                                    tint: Color(0xFFF59E0B),
                                  ),
                              ],
                            ),
                            const SizedBox(height: 10),
                            Row(
                              children: [
                                Expanded(
                                  child: Container(
                                    height: 38,
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 10,
                                    ),
                                    alignment: Alignment.centerLeft,
                                    decoration: BoxDecoration(
                                      color: t.bg,
                                      borderRadius: BorderRadius.circular(10),
                                      border: Border.all(color: t.border),
                                    ),
                                    child: SingleChildScrollView(
                                      scrollDirection: Axis.horizontal,
                                      child: SelectableText(
                                        shareUrl,
                                        style: TextStyle(
                                          fontFamily: 'JetBrainsMono',
                                          fontSize: 11.5,
                                          color: t.text,
                                        ),
                                      ),
                                    ),
                                  ),
                                ),
                                const SizedBox(width: 6),
                                FilledButton.icon(
                                  onPressed: () => _copyShareUrl(shareUrl),
                                  style: FilledButton.styleFrom(
                                    backgroundColor: t.text,
                                    foregroundColor: t.bg,
                                    minimumSize: const Size(0, 38),
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 12,
                                    ),
                                    shape: RoundedRectangleBorder(
                                      borderRadius: BorderRadius.circular(10),
                                    ),
                                  ),
                                  icon: Icon(
                                    _copied ? LucideIcons.check : LucideIcons.copy,
                                    size: 13.5,
                                  ),
                                  label: Text(
                                    _copied ? 'Copied' : 'Copy',
                                    style: const TextStyle(
                                      fontSize: 12.5,
                                      fontWeight: FontWeight.w600,
                                    ),
                                  ),
                                ),
                                if (!_conv.shareOneTime &&
                                    _conv.shareToken != null) ...[
                                  const SizedBox(width: 6),
                                  InkWell(
                                    mouseCursor: SystemMouseCursors.click,
                                    onTap: () => openSharedChatPreview(
                                      context,
                                      controller: ctrl,
                                      token: _conv.shareToken!,
                                    ),
                                    borderRadius: BorderRadius.circular(10),
                                    child: Container(
                                      width: 38,
                                      height: 38,
                                      decoration: BoxDecoration(
                                        color: t.bg,
                                        borderRadius: BorderRadius.circular(10),
                                        border: Border.all(color: t.border),
                                      ),
                                      child: Icon(
                                        LucideIcons.externalLink,
                                        size: 15,
                                        color: t.textSecondary,
                                      ),
                                    ),
                                  ),
                                ],
                              ],
                            ),
                            const SizedBox(height: 8),
                            Text(
                              '${_conv.shareOneTime ? 'Stops working after the first view.' : 'Can be viewed multiple times.'} · ${_conv.shareExpiresAt != null ? '${isExpired ? 'Expired' : 'Expires'} ${_formatDateTime(_conv.shareExpiresAt!)}' : 'Never expires.'}',
                              style: TextStyle(fontSize: 11, color: t.textMuted),
                            ),
                            if (isDirty) ...[
                              const SizedBox(height: 6),
                              Text(
                                isExpired
                                    ? 'This link has expired — apply a future expiration date or stop sharing.'
                                    : 'Sharing options changed — apply the update to save them.',
                                style: const TextStyle(
                                  fontSize: 11.5,
                                  color: Color(0xFFF59E0B),
                                ),
                              ),
                            ],
                          ],
                        ),
                      ),
                    ),

                    if (!isShared)
                      Container(
                        width: double.infinity,
                        padding: const EdgeInsets.symmetric(
                          horizontal: 13,
                          vertical: 11,
                        ),
                        margin: const EdgeInsets.only(bottom: 12),
                        decoration: BoxDecoration(
                          color: t.surface.withValues(alpha: 0.4),
                          borderRadius: BorderRadius.circular(12),
                          border: Border.all(color: t.border),
                        ),
                        child: Text(
                          'Sharing is off. Choose who can view this chat and link options above, then create a share link.',
                          style: TextStyle(
                            fontSize: 12,
                            height: 1.4,
                            color: t.textSecondary,
                          ),
                        ),
                      ),

                    if (_error != null)
                      Container(
                        width: double.infinity,
                        padding: const EdgeInsets.symmetric(
                          horizontal: 12,
                          vertical: 9,
                        ),
                        margin: const EdgeInsets.only(bottom: 12),
                        decoration: BoxDecoration(
                          color: const Color(0x1AF43F5E),
                          borderRadius: BorderRadius.circular(12),
                          border: Border.all(color: const Color(0x55F43F5E)),
                        ),
                        child: Text(
                          _error!,
                          style: const TextStyle(
                            fontSize: 12,
                            color: Color(0xFFFB7185),
                          ),
                        ),
                      ),

                    Text(
                      'Shared chats are read-only snapshots of the conversation. Workspace files, terminal sessions, and uploaded attachments are not shared.',
                      style: TextStyle(
                        fontSize: 11.5,
                        height: 1.4,
                        color: t.textMuted,
                      ),
                    ),
                  ],
                ),
              ),
            ),

            // Footer
            Container(
              padding: const EdgeInsets.fromLTRB(18, 12, 18, 14),
              decoration: BoxDecoration(
                border: Border(top: BorderSide(color: t.border)),
              ),
              child: Row(
                children: [
                  if (isShared)
                    OutlinedButton(
                      onPressed: _saving ? null : _stopSharing,
                      style: OutlinedButton.styleFrom(
                        foregroundColor: const Color(0xFFFB7185),
                        side: const BorderSide(color: Color(0x66F43F5E)),
                        shape: const StadiumBorder(),
                        padding: const EdgeInsets.symmetric(
                          horizontal: 14,
                          vertical: 10,
                        ),
                      ),
                      child: const Text(
                        'Stop sharing',
                        style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w500),
                      ),
                    ),
                  const Spacer(),
                  OutlinedButton(
                    onPressed:
                        _saving ? null : () => Navigator.of(context).pop(),
                    style: OutlinedButton.styleFrom(
                      foregroundColor: t.text,
                      side: BorderSide(color: t.border),
                      shape: const StadiumBorder(),
                      padding: const EdgeInsets.symmetric(
                        horizontal: 14,
                        vertical: 10,
                      ),
                    ),
                    child: const Text(
                      'Close',
                      style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w500),
                    ),
                  ),
                  const SizedBox(width: 8),
                  FilledButton(
                    onPressed:
                        (_saving || (isShared && !isDirty)) ? null : _apply,
                    style: FilledButton.styleFrom(
                      backgroundColor: t.text,
                      foregroundColor: t.bg,
                      disabledBackgroundColor: t.text.withValues(alpha: 0.3),
                      disabledForegroundColor: t.bg.withValues(alpha: 0.7),
                      shape: const StadiumBorder(),
                      padding: const EdgeInsets.symmetric(
                        horizontal: 16,
                        vertical: 10,
                      ),
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        if (_saving) ...[
                          SizedBox(
                            width: 13,
                            height: 13,
                            child: CircularProgressIndicator(
                              strokeWidth: 2,
                              color: t.bg,
                            ),
                          ),
                          const SizedBox(width: 6),
                        ],
                        Text(
                          isShared ? 'Update access' : 'Create share link',
                          style: const TextStyle(
                            fontSize: 12.5,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );

    if (isMobile) {
      return Scaffold(
        backgroundColor: Colors.transparent,
        body: Align(
          alignment: Alignment.bottomCenter,
          child: SpringEntrance(
            offsetY: 28,
            initialScale: 0.98,
            duration: const Duration(milliseconds: 240),
            child: body,
          ),
        ),
      );
    }

    return Center(
      child: Material(
        color: Colors.transparent,
        child: SpringEntrance(
          offsetY: 12,
          initialScale: 0.96,
          duration: const Duration(milliseconds: 220),
          child: body,
        ),
      ),
    );
  }
}

class _ShareAccessModeSwitch extends StatelessWidget {
  const _ShareAccessModeSwitch({
    required this.mode,
    required this.allowPublic,
    required this.oneTime,
    required this.saving,
    required this.onChanged,
  });

  final ChatShareMode mode;
  final bool allowPublic;
  final bool oneTime;
  final bool saving;
  final ValueChanged<ChatShareMode> onChanged;

  @override
  Widget build(BuildContext context) {
    final t = context.tokens;
    final idx = mode == ChatShareMode.public ? 0 : 1;

    return Container(
      height: 42,
      padding: const EdgeInsets.all(3.5),
      decoration: BoxDecoration(
        color: t.surface,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: t.border),
      ),
      child: LayoutBuilder(
        builder: (_, constraints) {
          final slotW = constraints.maxWidth / 2;
          return Stack(
            children: [
              AnimatedPositioned(
                duration: const Duration(milliseconds: 260),
                curve: EnsembleSprings.springCurve,
                left: slotW * idx,
                top: 0,
                bottom: 0,
                width: slotW,
                child: Container(
                  decoration: BoxDecoration(
                    color: t.text,
                    borderRadius: BorderRadius.circular(9),
                    boxShadow: const [
                      BoxShadow(
                        color: Color(0x1E000000),
                        blurRadius: 4,
                        offset: Offset(0, 1),
                      ),
                    ],
                  ),
                ),
              ),
              SizedBox.expand(
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Expanded(
                      child: Opacity(
                        opacity: (!allowPublic || saving) ? 0.45 : 1.0,
                        child: MouseRegion(
                          cursor: (!allowPublic || saving)
                              ? SystemMouseCursors.basic
                              : SystemMouseCursors.click,
                          child: GestureDetector(
                            behavior: HitTestBehavior.opaque,
                            onTap: (!allowPublic || saving)
                                ? null
                                : () => onChanged(ChatShareMode.public),
                          child: Center(
                            child: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Icon(
                                  LucideIcons.globe,
                                  size: 13.5,
                                  color: idx == 0 ? t.bg : t.textSecondary,
                                ),
                                const SizedBox(width: 6),
                                Text(
                                  'Anyone with link',
                                  style: TextStyle(
                                    fontSize: 12,
                                    height: 1.0,
                                    fontWeight: FontWeight.w500,
                                    color: idx == 0 ? t.bg : t.textSecondary,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                      ),
                    ),
                    ),
                    Expanded(
                      child: Opacity(
                        opacity: (saving || oneTime) ? 0.45 : 1.0,
                        child: MouseRegion(
                          cursor: (saving || oneTime)
                              ? SystemMouseCursors.basic
                              : SystemMouseCursors.click,
                          child: GestureDetector(
                            behavior: HitTestBehavior.opaque,
                            onTap: (saving || oneTime)
                                ? null
                                : () => onChanged(ChatShareMode.registered),
                          child: Center(
                            child: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Icon(
                                  LucideIcons.userCheck,
                                  size: 13.5,
                                  color: idx == 1 ? t.bg : t.textSecondary,
                                ),
                                const SizedBox(width: 6),
                                Text(
                                  'Registered users',
                                  style: TextStyle(
                                    fontSize: 12,
                                    height: 1.0,
                                    fontWeight: FontWeight.w500,
                                    color: idx == 1 ? t.bg : t.textSecondary,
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
              ),
            ],
          );
        },
      ),
    );
  }
}

class _ShareBadge extends StatelessWidget {
  const _ShareBadge({
    this.icon,
    required this.label,
    this.tint,
  });

  final IconData? icon;
  final String label;
  final Color? tint;

  @override
  Widget build(BuildContext context) {
    final t = context.tokens;
    final fg = tint ?? t.textSecondary;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
      decoration: BoxDecoration(
        color: tint != null ? tint!.withValues(alpha: 0.12) : t.bg,
        borderRadius: BorderRadius.circular(999),
        border: Border.all(
          color: tint != null ? tint!.withValues(alpha: 0.35) : t.border,
        ),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (icon != null) ...[
            Icon(icon, size: 11, color: fg),
            const SizedBox(width: 4),
          ],
          Text(
            label,
            style: TextStyle(fontSize: 10.5, fontWeight: FontWeight.w500, color: fg),
          ),
        ],
      ),
    );
  }
}

Future<void> showShareDialog(
  BuildContext context, {
  required AppController controller,
  required Conversation conversation,
}) {
  final isMobile = MediaQuery.sizeOf(context).width < 640;
  return showGeneralDialog<void>(
    context: context,
    barrierDismissible: true,
    barrierLabel: 'Share chat',
    barrierColor: Colors.black54,
    transitionDuration: const Duration(milliseconds: 200),
    pageBuilder: (_, _, _) => isMobile
        ? ShareDialog(controller: controller, conversation: conversation)
        : Center(
            child: ShareDialog(controller: controller, conversation: conversation),
          ),
  );
}
