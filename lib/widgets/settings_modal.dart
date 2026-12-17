import 'dart:async';
import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import '../models/ensemble_types.dart';
import '../state/app_controller.dart';
import '../theme/ensemble_theme.dart';
import 'brand_icons.dart';
import 'share_dialog.dart';
import 'shared_chat_view.dart';
import 'spring_animations.dart';
import 'themed_select.dart';

class SettingsModal extends StatefulWidget {
  const SettingsModal({super.key, required this.controller});
  final AppController controller;

  @override
  State<SettingsModal> createState() => _SettingsModalState();
}

class _SettingsModalState extends State<SettingsModal> {
  static const _assistantChannel =
      MethodChannel('dev.ensemble.ensemble_client/assistant');

  int _tab = 0; // 0 = General, 1 = Models, 2 = Shared Links, 3 = Assistant
  int _slideDir = 1;
  List<UserModelOption>? _allModels;
  bool _loadingModels = false;
  List<Conversation> _sharedLinks = [];
  bool _loadingShares = false;
  String? _copiedShareId;
  bool _isDefaultAssistant = false;

  @override
  void initState() {
    super.initState();
    _loadAllModels();
    _loadSharedLinks();
    _checkAndroidAssistantStatus();
  }

  Future<void> _loadSharedLinks() async {
    setState(() => _loadingShares = true);
    try {
      final list = await widget.controller.fetchUserSharedLinks();
      if (mounted) setState(() => _sharedLinks = list);
    } catch (_) {
    } finally {
      if (mounted) setState(() => _loadingShares = false);
    }
  }

  Future<void> _loadAllModels() async {
    setState(() => _loadingModels = true);
    try {
      final list = await widget.controller.fetchAllModelsForSettings();
      if (mounted) setState(() => _allModels = list);
    } finally {
      if (mounted) setState(() => _loadingModels = false);
    }
  }

  Future<void> _checkAndroidAssistantStatus() async {
    if (!Platform.isAndroid) return;
    try {
      final active = await _assistantChannel.invokeMethod<bool>(
        'isDefaultAssistant',
      );
      if (mounted) setState(() => _isDefaultAssistant = active ?? false);
    } catch (_) {}
  }

  Future<void> _openAssistantSettings() async {
    if (!Platform.isAndroid) return;
    try {
      await _assistantChannel.invokeMethod('openAssistantSettings');
    } catch (_) {}
  }

  @override
  Widget build(BuildContext context) {
    final t = context.tokens;
    final screen = MediaQuery.sizeOf(context);
    final isMobile = screen.width < 640;

    final tabs = [
      (label: 'General', icon: LucideIcons.slidersHorizontal),
      (label: 'Models', icon: LucideIcons.cpu),
      if (widget.controller.chatSharingEnabled)
        (label: 'Shared', icon: LucideIcons.share2),
      if (Platform.isAndroid) (label: 'Assistant', icon: LucideIcons.sparkles),
    ];
    final clampedTab = _tab.clamp(0, tabs.length - 1);
    final selectedLabel = tabs[clampedTab].label;

    final sheet = Container(
      width: isMobile ? screen.width : 640,
      height: isMobile ? screen.height * 0.9 : 600,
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
      child: Material(
        type: MaterialType.transparency,
        child: Column(
          children: [
          // Header
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 16, 12, 12),
            child: Row(
              children: [
                Text(
                  'Settings',
                  style: TextStyle(
                    fontSize: 17,
                    fontWeight: FontWeight.w600,
                    letterSpacing: -0.3,
                    color: t.text,
                  ),
                ),
                const Spacer(),
                InkWell(
                  mouseCursor: SystemMouseCursors.click,
                  onTap: () => Navigator.of(context).pop(),
                  borderRadius: BorderRadius.circular(999),
                  child: SizedBox(
                    width: 34,
                    height: 34,
                    child: Icon(
                      LucideIcons.x,
                      size: 18,
                      color: t.textSecondary,
                    ),
                  ),
                ),
              ],
            ),
          ),

          // Ensemble sliding pill tab bar
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 0, 20, 12),
            child: Container(
              height: 40,
              padding: const EdgeInsets.all(3),
              decoration: BoxDecoration(
                color: t.surface,
                borderRadius: BorderRadius.circular(12),
                border: Border.all(color: t.border),
              ),
              child: LayoutBuilder(
                builder: (_, constraints) {
                  final slotW = constraints.maxWidth / tabs.length;
                  return Stack(
                    children: [
                      AnimatedPositioned(
                        duration: const Duration(milliseconds: 280),
                        curve: EnsembleSprings.springCurve,
                        left: slotW * clampedTab,
                        top: 0,
                        bottom: 0,
                        width: slotW,
                        child: Container(
                          decoration: BoxDecoration(
                            color: t.popover,
                            borderRadius: BorderRadius.circular(9),
                            border: Border.all(color: t.border),
                            boxShadow: const [
                              BoxShadow(
                                color: Color(0x18000000),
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
                            for (var i = 0; i < tabs.length; i++)
                              Expanded(
                                child: MouseRegion(
                                  cursor: SystemMouseCursors.click,
                                  child: GestureDetector(
                                    behavior: HitTestBehavior.opaque,
                                    onTap: () {
                                      if (i == clampedTab) return;
                                      setState(() {
                                        _slideDir = i > clampedTab ? 1 : -1;
                                        _tab = i;
                                      });
                                    },
                                  child: Center(
                                    child: Row(
                                      mainAxisSize: MainAxisSize.min,
                                      crossAxisAlignment:
                                          CrossAxisAlignment.center,
                                      children: [
                                        Icon(
                                          tabs[i].icon,
                                          size: 13.5,
                                          color: clampedTab == i
                                              ? t.text
                                              : t.textSecondary,
                                        ),
                                        const SizedBox(width: 5),
                                        Flexible(
                                          child: Text(
                                            tabs[i].label,
                                            overflow: TextOverflow.ellipsis,
                                            style: TextStyle(
                                              fontSize: 12,
                                              height: 1.0,
                                              fontWeight: clampedTab == i
                                                  ? FontWeight.w600
                                                  : FontWeight.w500,
                                              color: clampedTab == i
                                                  ? t.text
                                                  : t.textSecondary,
                                            ),
                                          ),
                                        ),
                                      ],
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
            ),
          ),

          Container(height: 1, color: t.border),

          // Body with clean directional Apple slide transition (zero text ghosting)
          Expanded(
            child: ClipRect(
              child: AnimatedSwitcher(
                duration: const Duration(milliseconds: 240),
                switchInCurve: EnsembleSprings.appleEase,
                switchOutCurve: const Interval(0.45, 1.0, curve: Curves.easeOut),
                layoutBuilder: (currentChild, previousChildren) => Stack(
                  clipBehavior: Clip.hardEdge,
                  children: [
                    ...previousChildren,
                    if (currentChild != null) currentChild,
                  ],
                ),
                transitionBuilder: (child, anim) {
                  final activeTabKey = ValueKey(_activeTabKey(selectedLabel));
                  final isIncoming = child.key == activeTabKey;
                  final slide = Tween<Offset>(
                    begin: Offset(
                      isIncoming ? _slideDir * 0.1 : -_slideDir * 0.06,
                      0,
                    ),
                    end: Offset.zero,
                  ).animate(
                    CurvedAnimation(parent: anim, curve: EnsembleSprings.appleEase),
                  );
                  return FadeTransition(
                    opacity: anim,
                    child: SlideTransition(
                      position: slide,
                      child: Material(
                        color: t.popover,
                        child: child,
                      ),
                    ),
                  );
                },
                child: selectedLabel == 'General'
                    ? _buildGeneralTab(t)
                    : selectedLabel == 'Models'
                        ? _buildModelsTab(t)
                        : selectedLabel == 'Shared'
                            ? _buildSharesTab(t)
                            : _buildAssistantTab(t),
              ),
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
            child: sheet,
          ),
        ),
      );
    }

    return Center(
      child: Material(
        color: Colors.transparent,
        child: SpringEntrance(
          offsetY: 12,
          initialScale: 0.97,
          duration: const Duration(milliseconds: 220),
          child: sheet,
        ),
      ),
    );
  }

  String _activeTabKey(String selectedLabel) {
    if (selectedLabel == 'General') return 'settings-general';
    if (selectedLabel == 'Models') {
      return _loadingModels ? 'settings-models-loading' : 'settings-models';
    }
    if (selectedLabel == 'Shared') {
      return _loadingShares ? 'settings-shares-loading' : 'settings-shares';
    }
    return 'settings-assistant';
  }

  String _formatShareExpiry(int ts) {
    final d = DateTime.fromMillisecondsSinceEpoch(ts).toLocal();
    String two(int v) => v.toString().padLeft(2, '0');
    return '${d.year}-${two(d.month)}-${two(d.day)} ${two(d.hour)}:${two(d.minute)}';
  }

  Future<void> _confirmRemoveShare(Conversation conv) async {
    final t = context.tokens;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: t.popover,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(18),
          side: BorderSide(color: t.border),
        ),
        title: Text(
          'Remove shared link?',
          style: TextStyle(
            fontSize: 16,
            fontWeight: FontWeight.w600,
            color: t.text,
          ),
        ),
        content: Text(
          'The share link for "${conv.title}" will stop working immediately${conv.shareOneTime ? ' and will be deleted.' : '.'}',
          style: TextStyle(fontSize: 13.5, color: t.textSecondary),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: Text('Cancel', style: TextStyle(color: t.textSecondary)),
          ),
          FilledButton(
            onPressed: () => Navigator.of(ctx).pop(true),
            style: FilledButton.styleFrom(
              backgroundColor: const Color(0xFFE11D48),
              foregroundColor: Colors.white,
            ),
            child: const Text('Remove Link'),
          ),
        ],
      ),
    );
    if (confirmed != true) return;
    await widget.controller.updateConversationShare(conv.id, mode: 'off');
    if (mounted) {
      setState(() {
        _sharedLinks = _sharedLinks.where((c) => c.id != conv.id).toList();
      });
    }
  }

  Widget _buildSharesTab(EnsembleTokens t) {
    final ctrl = widget.controller;
    if (_loadingShares) {
      return Center(
        key: const ValueKey('settings-shares-loading'),
        child: CircularProgressIndicator(strokeWidth: 2, color: t.textMuted),
      );
    }
    return ListView(
      key: const ValueKey('settings-shares'),
      padding: const EdgeInsets.all(20),
      children: [
        _SettingsCard(
          children: [
            Row(
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        'Shared Links',
                        style: TextStyle(
                          fontSize: 14,
                          fontWeight: FontWeight.w600,
                          color: t.text,
                        ),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        'All share links you have created. Removing a link immediately stops it from working.',
                        style: TextStyle(fontSize: 12, color: t.textMuted),
                      ),
                    ],
                  ),
                ),
                const SizedBox(width: 8),
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 10,
                    vertical: 4,
                  ),
                  decoration: BoxDecoration(
                    color: t.popover,
                    borderRadius: BorderRadius.circular(999),
                    border: Border.all(color: t.border),
                  ),
                  child: Text(
                    '${_sharedLinks.length} active',
                    style: TextStyle(
                      fontSize: 11.5,
                      fontWeight: FontWeight.w500,
                      color: t.textSecondary,
                    ),
                  ),
                ),
              ],
            ),
          ],
        ),
        const SizedBox(height: 12),
        if (_sharedLinks.isEmpty)
          Container(
            padding: const EdgeInsets.symmetric(vertical: 40, horizontal: 16),
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(16),
              border: Border.all(color: t.border),
            ),
            child: Center(
              child: Text(
                'You have no shared chat links yet.',
                style: TextStyle(fontSize: 12.5, color: t.textMuted),
              ),
            ),
          )
        else
          for (final conv in _sharedLinks) ...[
            _SettingsCard(
              children: [
                Builder(
                  builder: (_) {
                    final url = ctrl.shareUrlForToken(conv.shareToken ?? '');
                    final expired = conv.shareExpiresAt != null &&
                        conv.shareExpiresAt! <=
                            DateTime.now().millisecondsSinceEpoch;
                    final copied = _copiedShareId == conv.id;

                    return Column(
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
                                    conv.title,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: TextStyle(
                                      fontSize: 13.5,
                                      fontWeight: FontWeight.w600,
                                      color: t.text,
                                    ),
                                  ),
                                  const SizedBox(height: 6),
                                  Wrap(
                                    spacing: 6,
                                    runSpacing: 6,
                                    children: [
                                      _SettingsShareBadge(
                                        icon: conv.shareMode == ChatShareMode.public
                                            ? LucideIcons.globe
                                            : LucideIcons.lock,
                                        label: conv.shareMode == ChatShareMode.public
                                            ? 'Anyone with link'
                                            : 'Registered users',
                                      ),
                                      if (conv.shareOneTime)
                                        const _SettingsShareBadge(
                                          icon: LucideIcons.clock,
                                          label: 'One-time',
                                          tint: Color(0xFFF59E0B),
                                        ),
                                      if (expired)
                                        const _SettingsShareBadge(
                                          label: 'Expired',
                                          tint: Color(0xFFF43F5E),
                                        )
                                      else if (conv.shareExpiresAt != null)
                                        _SettingsShareBadge(
                                          icon: LucideIcons.clock,
                                          label:
                                              'Expires ${_formatShareExpiry(conv.shareExpiresAt!)}',
                                          tint: EnsembleTokens.cyan,
                                        )
                                      else
                                        const _SettingsShareBadge(
                                          label: 'Never expires',
                                        ),
                                    ],
                                  ),
                                ],
                              ),
                            ),
                            const SizedBox(width: 8),
                            InkWell(
                              mouseCursor: SystemMouseCursors.click,
                              onTap: () => _confirmRemoveShare(conv),
                              borderRadius: BorderRadius.circular(10),
                              child: Container(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 10,
                                  vertical: 6,
                                ),
                                decoration: BoxDecoration(
                                  color: const Color(0x1AF43F5E),
                                  borderRadius: BorderRadius.circular(10),
                                  border: Border.all(
                                    color: const Color(0x4DF43F5E),
                                  ),
                                ),
                                child: const Row(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    Icon(
                                      LucideIcons.trash2,
                                      size: 13,
                                      color: Color(0xFFFB7185),
                                    ),
                                    SizedBox(width: 5),
                                    Text(
                                      'Remove',
                                      style: TextStyle(
                                        fontSize: 12,
                                        fontWeight: FontWeight.w500,
                                        color: Color(0xFFFB7185),
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 10),
                        Row(
                          children: [
                            Expanded(
                              child: Container(
                                height: 34,
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 10,
                                ),
                                alignment: Alignment.centerLeft,
                                decoration: BoxDecoration(
                                  color: t.popover,
                                  borderRadius: BorderRadius.circular(9),
                                  border: Border.all(color: t.border),
                                ),
                                child: SingleChildScrollView(
                                  scrollDirection: Axis.horizontal,
                                  child: Text(
                                    url,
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
                            InkWell(
                              mouseCursor: SystemMouseCursors.click,
                              onTap: () async {
                                await Clipboard.setData(ClipboardData(text: url));
                                if (!mounted) return;
                                setState(() => _copiedShareId = conv.id);
                                Timer(const Duration(milliseconds: 1600), () {
                                  if (mounted && _copiedShareId == conv.id) {
                                    setState(() => _copiedShareId = null);
                                  }
                                });
                              },
                              borderRadius: BorderRadius.circular(9),
                              child: Container(
                                height: 34,
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 10,
                                ),
                                decoration: BoxDecoration(
                                  color: t.popover,
                                  borderRadius: BorderRadius.circular(9),
                                  border: Border.all(color: t.border),
                                ),
                                child: Row(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    Icon(
                                      copied
                                          ? LucideIcons.check
                                          : LucideIcons.copy,
                                      size: 13.5,
                                      color: copied
                                          ? EnsembleTokens.mint
                                          : t.textSecondary,
                                    ),
                                    const SizedBox(width: 5),
                                    Text(
                                      copied ? 'Copied' : 'Copy',
                                      style: TextStyle(
                                        fontSize: 12,
                                        fontWeight: FontWeight.w500,
                                        color: t.text,
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            ),
                            const SizedBox(width: 6),
                            InkWell(
                              mouseCursor: SystemMouseCursors.click,
                              onTap: () async {
                                await showShareDialog(
                                  context,
                                  controller: ctrl,
                                  conversation: conv,
                                );
                                await _loadSharedLinks();
                              },
                              borderRadius: BorderRadius.circular(9),
                              child: Container(
                                width: 34,
                                height: 34,
                                decoration: BoxDecoration(
                                  color: t.popover,
                                  borderRadius: BorderRadius.circular(9),
                                  border: Border.all(color: t.border),
                                ),
                                child: Icon(
                                  LucideIcons.slidersHorizontal,
                                  size: 14,
                                  color: t.textSecondary,
                                ),
                              ),
                            ),
                            if (!conv.shareOneTime &&
                                (conv.shareToken?.isNotEmpty ?? false)) ...[
                              const SizedBox(width: 6),
                              InkWell(
                                mouseCursor: SystemMouseCursors.click,
                                onTap: () => openSharedChatPreview(
                                  context,
                                  controller: ctrl,
                                  token: conv.shareToken!,
                                ),
                                borderRadius: BorderRadius.circular(9),
                                child: Container(
                                  width: 34,
                                  height: 34,
                                  decoration: BoxDecoration(
                                    color: t.popover,
                                    borderRadius: BorderRadius.circular(9),
                                    border: Border.all(color: t.border),
                                  ),
                                  child: Icon(
                                    LucideIcons.externalLink,
                                    size: 14,
                                    color: t.textSecondary,
                                  ),
                                ),
                              ),
                            ],
                          ],
                        ),
                      ],
                    );
                  },
                ),
              ],
            ),
            const SizedBox(height: 10),
          ],
      ],
    );
  }

  Widget _buildGeneralTab(EnsembleTokens t) {
    final ctrl = widget.controller;
    return ListView(
      key: const ValueKey('settings-general'),
      padding: const EdgeInsets.all(20),
      children: [
        _SettingsSectionLabel(label: 'APPEARANCE & DEFAULTS'),
        const SizedBox(height: 8),
        _SettingsCard(
          children: [
            _SettingsRow(
              icon: ctrl.darkMode ? LucideIcons.moon : LucideIcons.sun,
              title: 'Dark mode',
              subtitle: 'Syncs look and tokens with Ensemble web',
              trailing: _EnsembleSwitch(
                value: ctrl.darkMode,
                onChanged: (_) => ctrl.toggleTheme(),
              ),
            ),
            Divider(height: 20, color: t.border),
            _SettingsRow(
              icon: LucideIcons.shield,
              title: 'Default permission policy',
              subtitle: 'Tool approval mode for new prompts',
              trailing: EnsembleThemedDropdown<PermissionPolicy>(
                selectedValue: ctrl.permissionPolicy,
                minWidth: 210,
                maxWidth: 260,
                targetAnchor: Alignment.bottomRight,
                followerAnchor: Alignment.topRight,
                offset: const Offset(0, 6),
                options: [
                  for (final p in PermissionPolicy.values)
                    ThemedSelectOption(
                      value: p,
                      label: p.label,
                      icon: p == PermissionPolicy.autoAll
                          ? LucideIcons.zap
                          : p == PermissionPolicy.autoRead
                              ? LucideIcons.eye
                              : LucideIcons.shield,
                    ),
                ],
                onSelected: (picked) {
                  ctrl.setPermissionPolicy(picked);
                  setState(() {});
                },
                triggerBuilder: (_, toggle, _) => InkWell(
                  mouseCursor: SystemMouseCursors.click,
                  onTap: toggle,
                  borderRadius: BorderRadius.circular(10),
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 10,
                      vertical: 6,
                    ),
                    decoration: BoxDecoration(
                      color: t.popover,
                      borderRadius: BorderRadius.circular(10),
                      border: Border.all(color: t.border),
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(
                          ctrl.permissionPolicy.label,
                          style: TextStyle(
                            fontSize: 12.5,
                            fontWeight: FontWeight.w500,
                            color: t.text,
                          ),
                        ),
                        const SizedBox(width: 6),
                        Icon(
                          LucideIcons.chevronDown,
                          size: 13,
                          color: t.textMuted,
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ],
        ),
        const SizedBox(height: 18),
        _SettingsSectionLabel(label: 'CONNECTION & ACCOUNT'),
        const SizedBox(height: 8),
        _SettingsCard(
          children: [
            _KeyValueRow(
              icon: LucideIcons.server,
              label: 'Server',
              value: ctrl.serverUrl,
            ),
            Divider(height: 18, color: t.border),
            _KeyValueRow(
              icon: LucideIcons.user,
              label: 'Account',
              value:
                  '${ctrl.user?.username ?? ''} (${ctrl.user?.email ?? ''})',
            ),
            Divider(height: 18, color: t.border),
            _KeyValueRow(
              icon: LucideIcons.radio,
              label: 'Realtime sync',
              value: ctrl.wsConnected ? 'Connected' : 'Reconnecting...',
              valueColor: ctrl.wsConnected
                  ? EnsembleTokens.mint
                  : const Color(0xFFF59E0B),
            ),
          ],
        ),
      ],
    );
  }

  Widget _buildModelsTab(EnsembleTokens t) {
    final ctrl = widget.controller;
    if (_loadingModels) {
      return Center(
        key: const ValueKey('settings-models-loading'),
        child: CircularProgressIndicator(strokeWidth: 2, color: t.textMuted),
      );
    }
    final list = _allModels ?? const <UserModelOption>[];
    return ListView(
      key: const ValueKey('settings-models'),
      padding: const EdgeInsets.all(20),
      children: [
        Text(
          'Toggle which models appear in your model picker across Ensemble.',
          style: TextStyle(fontSize: 12.5, color: t.textSecondary),
        ),
        const SizedBox(height: 12),
        _SettingsCard(
          children: [
            for (var i = 0; i < list.length; i++) ...[
              if (i > 0) Divider(height: 18, color: t.border),
              Row(
                children: [
                  ModelIcon(iconKey: list[i].iconKey, size: 18),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          list[i].displayName,
                          style: TextStyle(
                            fontSize: 13.5,
                            fontWeight: FontWeight.w500,
                            color: t.text,
                          ),
                        ),
                        if (list[i].description?.isNotEmpty == true)
                          Text(
                            list[i].description!,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(fontSize: 11.5, color: t.textMuted),
                          ),
                      ],
                    ),
                  ),
                  const SizedBox(width: 10),
                  _EnsembleSwitch(
                    value: !list[i].isHidden,
                    onChanged: (visible) async {
                      await ctrl.toggleHiddenModel(list[i].id, !visible);
                      await _loadAllModels();
                    },
                  ),
                ],
              ),
            ],
          ],
        ),
      ],
    );
  }

  Widget _buildAssistantTab(EnsembleTokens t) {
    return ListView(
      key: const ValueKey('settings-assistant'),
      padding: const EdgeInsets.all(20),
      children: [
        _SettingsSectionLabel(label: 'ANDROID DIGITAL ASSISTANT'),
        const SizedBox(height: 8),
        _SettingsCard(
          children: [
            Row(
              children: [
                Container(
                  width: 36,
                  height: 36,
                  decoration: BoxDecoration(
                    color: t.popover,
                    borderRadius: BorderRadius.circular(10),
                    border: Border.all(color: t.border),
                  ),
                  child: const Center(
                    child: ModelIcon(iconKey: ModelIconKey.ensemble, size: 20),
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        _isDefaultAssistant
                            ? 'Active as Digital Assistant'
                            : 'Not set as default Assistant',
                        style: TextStyle(
                          fontSize: 13.5,
                          fontWeight: FontWeight.w600,
                          color: _isDefaultAssistant
                              ? EnsembleTokens.mint
                              : t.text,
                        ),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        'Invoke Ensemble anywhere via power button hold or corner swipe, with optional screen capture.',
                        style: TextStyle(
                          fontSize: 12,
                          height: 1.35,
                          color: t.textSecondary,
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
            const SizedBox(height: 14),
            Row(
              children: [
                Expanded(
                  child: FilledButton.icon(
                    onPressed: _openAssistantSettings,
                    style: FilledButton.styleFrom(
                      backgroundColor: t.text,
                      foregroundColor: t.bg,
                      padding: const EdgeInsets.symmetric(vertical: 11),
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(12),
                      ),
                    ),
                    icon: const Icon(LucideIcons.sparkles, size: 15),
                    label: const Text(
                      'Choose Digital Assistant',
                      style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600),
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                InkWell(
                  mouseCursor: SystemMouseCursors.click,
                  onTap: _checkAndroidAssistantStatus,
                  borderRadius: BorderRadius.circular(12),
                  child: Container(
                    width: 40,
                    height: 40,
                    decoration: BoxDecoration(
                      color: t.popover,
                      borderRadius: BorderRadius.circular(12),
                      border: Border.all(color: t.border),
                    ),
                    child: Icon(
                      LucideIcons.refreshCw,
                      size: 16,
                      color: t.textSecondary,
                    ),
                  ),
                ),
              ],
            ),
          ],
        ),
      ],
    );
  }
}

class _SettingsSectionLabel extends StatelessWidget {
  const _SettingsSectionLabel({required this.label});
  final String label;

  @override
  Widget build(BuildContext context) {
    return Text(
      label,
      style: TextStyle(
        fontSize: 11,
        fontWeight: FontWeight.w600,
        letterSpacing: 0.6,
        color: context.tokens.textMuted,
      ),
    );
  }
}

class _SettingsCard extends StatelessWidget {
  const _SettingsCard({required this.children});
  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    final t = context.tokens;
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: t.surface,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: t.border),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: children,
      ),
    );
  }
}

class _SettingsRow extends StatelessWidget {
  const _SettingsRow({
    required this.icon,
    required this.title,
    required this.subtitle,
    required this.trailing,
  });

  final IconData icon;
  final String title;
  final String subtitle;
  final Widget trailing;

  @override
  Widget build(BuildContext context) {
    final t = context.tokens;
    return Row(
      children: [
        Icon(icon, size: 17, color: t.textSecondary),
        const SizedBox(width: 12),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                title,
                style: TextStyle(
                  fontSize: 13.5,
                  fontWeight: FontWeight.w500,
                  color: t.text,
                ),
              ),
              Text(
                subtitle,
                style: TextStyle(fontSize: 11.5, color: t.textMuted),
              ),
            ],
          ),
        ),
        const SizedBox(width: 10),
        trailing,
      ],
    );
  }
}

class _KeyValueRow extends StatelessWidget {
  const _KeyValueRow({
    required this.icon,
    required this.label,
    required this.value,
    this.valueColor,
  });

  final IconData icon;
  final String label;
  final String value;
  final Color? valueColor;

  @override
  Widget build(BuildContext context) {
    final t = context.tokens;
    return Row(
      children: [
        Icon(icon, size: 15, color: t.textSecondary),
        const SizedBox(width: 10),
        Text(
          label,
          style: TextStyle(fontSize: 13, color: t.textSecondary),
        ),
        const SizedBox(width: 12),
        Expanded(
          child: Text(
            value,
            textAlign: TextAlign.end,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              fontFamily: 'JetBrainsMono',
              fontSize: 12,
              color: valueColor ?? t.text,
            ),
          ),
        ),
      ],
    );
  }
}

class _EnsembleSwitch extends StatelessWidget {
  const _EnsembleSwitch({
    required this.value,
    required this.onChanged,
  });

  final bool value;
  final ValueChanged<bool> onChanged;

  @override
  Widget build(BuildContext context) {
    final t = context.tokens;
    return MouseRegion(
      cursor: SystemMouseCursors.click,
      child: GestureDetector(
        onTap: () => onChanged(!value),
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 180),
          curve: EnsembleSprings.appleEase,
          width: 42,
          height: 24,
          padding: const EdgeInsets.all(2.5),
          decoration: BoxDecoration(
            color: value ? t.text : t.border,
            borderRadius: BorderRadius.circular(999),
          ),
          child: AnimatedAlign(
            duration: const Duration(milliseconds: 180),
            curve: EnsembleSprings.appleEase,
            alignment: value ? Alignment.centerRight : Alignment.centerLeft,
            child: Container(
              width: 19,
              height: 19,
              decoration: BoxDecoration(
                color: value ? t.bg : t.popover,
                shape: BoxShape.circle,
                boxShadow: const [
                  BoxShadow(
                    color: Color(0x26000000),
                    blurRadius: 3,
                    offset: Offset(0, 1),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _SettingsShareBadge extends StatelessWidget {
  const _SettingsShareBadge({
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
        color: tint != null ? tint!.withValues(alpha: 0.12) : t.popover,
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
