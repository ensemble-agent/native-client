import 'dart:async';
import 'dart:io';
import 'package:file_selector/file_selector.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:url_launcher/url_launcher.dart';
import '../models/device_protocol.dart';
import '../models/ensemble_types.dart';
import '../services/app_logger.dart';
import '../services/app_updater.dart';
import '../services/device/device_executor.dart';
import '../services/notification_service.dart';
import '../state/app_controller.dart';
import '../state/device_control_controller.dart';
import '../theme/ensemble_theme.dart';
import 'brand_icons.dart';
import 'device_activity_log.dart';
import 'settings_extensions_tabs.dart';
import 'share_dialog.dart';
import 'shared_chat_view.dart';
import 'smooth_scroll.dart';
import 'spring_animations.dart';
import 'swipe_dismiss_sheet.dart';
import 'themed_select.dart';

class SettingsModal extends StatefulWidget {
  const SettingsModal({
    super.key,
    required this.controller,
    this.initialScrollToShortcuts = false,
    this.initialTab = 0,
    @visibleForTesting this.forceAssistantTab = false,
  });
  final AppController controller;
  final bool initialScrollToShortcuts;
  final int initialTab;
  final bool forceAssistantTab;

  @override
  State<SettingsModal> createState() => _SettingsModalState();
}

class _SettingsModalState extends State<SettingsModal>
    with WidgetsBindingObserver {
  static const _assistantChannel =
      MethodChannel('dev.ensemble.ensemble_client/assistant');

  int _tab = 0; // 0 = General, 1 = Models, 2 = Shared, 3 = Remote Control, 4 = Prompts, 5 = Skills, 6 = MCP, 7 = Assistant
  int _slideDir = 1;
  List<UserModelOption>? _allModels;
  bool _loadingModels = false;
  List<Conversation> _sharedLinks = [];
  bool _loadingShares = false;
  String? _copiedShareId;
  bool _isDefaultAssistant = false;
  final SmoothScrollController _generalScrollCtrl = SmoothScrollController();
  final SmoothScrollController _modelsScrollCtrl = SmoothScrollController();
  final SmoothScrollController _sharesScrollCtrl = SmoothScrollController();
  final SmoothScrollController _remoteScrollCtrl = SmoothScrollController();
  final SmoothScrollController _promptsScrollCtrl = SmoothScrollController();
  final SmoothScrollController _skillsScrollCtrl = SmoothScrollController();
  final SmoothScrollController _mcpScrollCtrl = SmoothScrollController();
  final SmoothScrollController _assistantScrollCtrl = SmoothScrollController();
  final GlobalKey _shortcutsSectionKey = GlobalKey();
  final TextEditingController _deviceNameCtrl = TextEditingController();
  final FocusNode _deviceNameFocus = FocusNode();
  final TextEditingController _allowlistInputCtrl = TextEditingController();
  final TextEditingController _modelSearchCtrl = TextEditingController();
  final TextEditingController _assistantPrefixCtrl = TextEditingController();
  bool _showHiddenModels = false;
  bool _deviceNameDirty = false;
  bool _assistantPrefixDirty = false;

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _generalScrollCtrl.dispose();
    _modelsScrollCtrl.dispose();
    _sharesScrollCtrl.dispose();
    _remoteScrollCtrl.dispose();
    _promptsScrollCtrl.dispose();
    _skillsScrollCtrl.dispose();
    _mcpScrollCtrl.dispose();
    _assistantScrollCtrl.dispose();
    _deviceNameCtrl.dispose();
    _deviceNameFocus.removeListener(_onDeviceNameFocusChange);
    _deviceNameFocus.dispose();
    _allowlistInputCtrl.dispose();
    _modelSearchCtrl.dispose();
    _assistantPrefixCtrl.dispose();
    super.dispose();
  }

  @override
  void initState() {
    super.initState();
    _tab = widget.initialTab.clamp(0, 7);
    WidgetsBinding.instance.addObserver(this);
    _deviceNameCtrl.text =
        widget.controller.deviceControl.settings.deviceName;
    _assistantPrefixCtrl.text = widget.controller.assistantPromptPrefix;
    _deviceNameFocus.addListener(_onDeviceNameFocusChange);
    _loadAllModels();
    _loadSharedLinks();
    _checkAndroidAssistantStatus();
    if (widget.initialScrollToShortcuts) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        final ctx = _shortcutsSectionKey.currentContext;
        if (ctx != null) {
          Scrollable.ensureVisible(
            ctx,
            duration: const Duration(milliseconds: 280),
            curve: Curves.easeOutCubic,
          );
          return;
        }
        // Section sits past the lazy ListView cacheExtent: scroll near it first,
        // then align precisely once built.
        if (_generalScrollCtrl.hasClients) {
          _generalScrollCtrl.jumpTo(_generalScrollCtrl.position.maxScrollExtent);
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (!mounted) return;
            final lazyCtx = _shortcutsSectionKey.currentContext;
            if (lazyCtx != null) {
              Scrollable.ensureVisible(
                lazyCtx,
                duration: const Duration(milliseconds: 240),
                curve: Curves.easeOutCubic,
              );
            }
          });
        }
      });
    }
  }

  void _onDeviceNameFocusChange() {
    if (!_deviceNameFocus.hasFocus && _deviceNameDirty) {
      _commitDeviceName();
    }
  }

  Future<void> _commitDeviceName() async {
    final dc = widget.controller.deviceControl;
    final trimmed = _deviceNameCtrl.text.trim();
    if (trimmed.isEmpty) {
      _deviceNameCtrl.text = dc.settings.deviceName;
      if (mounted) setState(() => _deviceNameDirty = false);
      return;
    }
    if (trimmed != dc.settings.deviceName) {
      await dc.updateSettings(dc.settings.copyWith(deviceName: trimmed));
    }
    if (mounted) setState(() => _deviceNameDirty = false);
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
    } catch (_) {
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

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      _checkAndroidAssistantStatus();
    }
  }

  Future<void> _openAssistantSettings() async {
    if (!Platform.isAndroid) return;
    try {
      final opened = await _assistantChannel.invokeMethod<bool>(
        'openAssistantSettings',
      );
      if (opened == false && mounted) {
        widget.controller.showToast(
          'Could not open Android Digital Assistant settings.',
        );
      }
    } catch (e) {
      debugPrint('openAssistantSettings failed: $e');
      if (mounted) {
        widget.controller.showToast(
          'Could not open Android Digital Assistant settings.',
        );
      }
    }
  }

  Future<void> _openVoiceInputSettings() async {
    if (!Platform.isAndroid) return;
    try {
      final opened = await _assistantChannel.invokeMethod<bool>(
        'openVoiceInputSettings',
      );
      if (opened == false && mounted) {
        widget.controller.showToast(
          'Could not open Android Digital Assistant settings.',
        );
      }
    } catch (e) {
      debugPrint('openVoiceInputSettings failed: $e');
      if (mounted) {
        widget.controller.showToast(
          'Could not open Android Digital Assistant settings.',
        );
      }
    }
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
      (label: 'Remote Control', icon: LucideIcons.monitorSmartphone),
      (label: 'Prompts', icon: LucideIcons.fileText),
      (label: 'Skills', icon: LucideIcons.zap),
      (label: 'MCP', icon: LucideIcons.plug),
      if (Platform.isAndroid || widget.forceAssistantTab)
        (label: 'Assistant', icon: LucideIcons.sparkles),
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
          // Header (and mobile drag handle)
          SwipeDismissHandle(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (isMobile) ...[
                  const SizedBox(height: 8),
                  Center(
                    child: Container(
                      key: const ValueKey('settings-mobile-drag-handle'),
                      width: 36,
                      height: 4,
                      decoration: BoxDecoration(
                        color: t.border,
                        borderRadius: BorderRadius.circular(999),
                      ),
                    ),
                  ),
                ],
                Padding(
                  padding: EdgeInsets.fromLTRB(
                    20,
                    isMobile ? 10 : 16,
                    12,
                    12,
                  ),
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
                        borderRadius: BorderRadius.circular(8),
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

                // Ensemble single-line sliding pill tab bar
                Padding(
                  padding: EdgeInsets.fromLTRB(
                    isMobile ? 12 : 20,
                    0,
                    isMobile ? 12 : 20,
                    12,
                  ),
                  child: Container(
                    width: double.infinity,
                    padding: const EdgeInsets.all(3),
                    decoration: BoxDecoration(
                      color: t.surface,
                      borderRadius: BorderRadius.circular(12),
                      border: Border.all(color: t.border),
                    ),
                    child: LayoutBuilder(
                      builder: (_, constraints) {
                        final slotW = constraints.maxWidth / tabs.length;
                        final useSegmentedRow = !isMobile && slotW >= 105;
                        if (!useSegmentedRow) {
                          return _SingleLineSlidingTabBar(
                            tabs: tabs,
                            activeIndex: clampedTab,
                            maxWidth: constraints.maxWidth,
                            tokens: t,
                            onSelect: (i) {
                              if (i == clampedTab) return;
                              setState(() {
                                _slideDir = i > clampedTab ? 1 : -1;
                                _tab = i;
                              });
                            },
                          );
                        }

                        return SizedBox(
                          height: 34,
                          child: Stack(
                            children: [
                              SpringSegmentedIndicator(
                                activeIndex: clampedTab,
                                slotWidth: slotW,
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
                                                _slideDir =
                                                    i > clampedTab ? 1 : -1;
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
                                                      maxLines: 1,
                                                      softWrap: false,
                                                      overflow:
                                                          TextOverflow.ellipsis,
                                                      style: TextStyle(
                                                        fontSize: 12,
                                                        height: 1.0,
                                                        fontWeight:
                                                            clampedTab == i
                                                                ? FontWeight
                                                                    .w600
                                                                : FontWeight
                                                                    .w500,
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
                          ),
                        );
                      },
                    ),
                  ),
                ),
              ],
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
                            : selectedLabel == 'Remote Control'
                                ? _buildRemoteControlTab(t)
                                : selectedLabel == 'Prompts'
                                    ? SettingsPromptsTab(
                                        key: const ValueKey('settings-prompts-host'),
                                        apiClient: widget.controller.apiClient,
                                        scrollController: _promptsScrollCtrl,
                                        onNotify: widget.controller.showToast,
                                      )
                                    : selectedLabel == 'Skills'
                                        ? SettingsSkillsTab(
                                            key: const ValueKey('settings-skills-host'),
                                            apiClient: widget.controller.apiClient,
                                            scrollController: _skillsScrollCtrl,
                                            onNotify: widget.controller.showToast,
                                          )
                                        : selectedLabel == 'MCP'
                                            ? SettingsMcpTab(
                                                key: const ValueKey('settings-mcp-host'),
                                                apiClient: widget.controller.apiClient,
                                                scrollController: _mcpScrollCtrl,
                                                onNotify: widget.controller.showToast,
                                              )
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
          child: SwipeDismissSheet(
            key: const ValueKey('settings-mobile-swipe-sheet'),
            allowSwipeDown: true,
            allowSwipeUp: false,
            resetKey: selectedLabel,
            isAtTop: () {
              final ctrl = _activeScrollController(selectedLabel);
              return !ctrl.hasClients || ctrl.offset <= 0.5;
            },
            onDismiss: () => Navigator.of(context).maybePop(),
            child: sheet,
          ),
        ),
      );
    }

    return Center(
      child: Material(
        color: Colors.transparent,
        child: sheet,
      ),
    );
  }

  SmoothScrollController _activeScrollController(String selectedLabel) {
    if (selectedLabel == 'General') return _generalScrollCtrl;
    if (selectedLabel == 'Models') return _modelsScrollCtrl;
    if (selectedLabel == 'Shared') return _sharesScrollCtrl;
    if (selectedLabel == 'Remote Control') return _remoteScrollCtrl;
    if (selectedLabel == 'Prompts') return _promptsScrollCtrl;
    if (selectedLabel == 'Skills') return _skillsScrollCtrl;
    if (selectedLabel == 'MCP') return _mcpScrollCtrl;
    return _assistantScrollCtrl;
  }

  String _activeTabKey(String selectedLabel) {
    if (selectedLabel == 'General') return 'settings-general';
    if (selectedLabel == 'Models') {
      return _loadingModels ? 'settings-models-loading' : 'settings-models';
    }
    if (selectedLabel == 'Shared') {
      return _loadingShares ? 'settings-shares-loading' : 'settings-shares';
    }
    if (selectedLabel == 'Remote Control') return 'settings-remote-control';
    if (selectedLabel == 'Prompts') return 'settings-prompts-host';
    if (selectedLabel == 'Skills') return 'settings-skills-host';
    if (selectedLabel == 'MCP') return 'settings-mcp-host';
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
      controller: _sharesScrollCtrl,
      physics: const FluidClampingScrollPhysics(),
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
                        'Removing a link revokes access immediately.',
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
                                child: EnsembleHorizontalScroll(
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
      controller: _generalScrollCtrl,
      physics: const FluidClampingScrollPhysics(),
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
            _ResponsiveSettingsRow(
              icon: LucideIcons.sparkles,
              title: 'Default model (this device)',
              subtitle: 'Used when starting a new chat here.',
              trailing: EnsembleThemedDropdown<String>(
                selectedValue: ctrl.defaultModelId ?? '',
                minWidth: 210,
                maxWidth: 260,
                targetAnchor: Alignment.bottomRight,
                followerAnchor: Alignment.topRight,
                offset: const Offset(0, 6),
                options: [
                  ThemedSelectOption<String>(
                    value: '',
                    label: 'Use last selected',
                    leading: Icon(
                      LucideIcons.sparkles,
                      size: 14,
                      color: t.textMuted,
                    ),
                  ),
                  for (final group in groupModelsByProvider(ctrl.models))
                    for (final m in group.models)
                      ThemedSelectOption<String>(
                        value: m.id,
                        label: m.displayName,
                        leading: ModelIcon(iconKey: m.iconKey, size: 16),
                        groupLabel: group.label,
                        groupLeading: ModelIcon(iconKey: group.iconKey, size: 12),
                      ),
                ],
                onSelected: (picked) async {
                  await ctrl.setDefaultModelId(picked.isEmpty ? null : picked);
                  if (mounted) setState(() {});
                },
                triggerBuilder: (_, toggle, _) {
                  final defId = ctrl.defaultModelId;
                  final defModel = (defId == null || defId.isEmpty)
                      ? null
                      : ctrl.models.where((m) => m.id == defId).firstOrNull;
                  final defLabel = defModel?.displayName ?? 'Use last selected';
                  return _buildSelectTrigger(
                    t,
                    defLabel,
                    toggle,
                    leading: defModel != null
                        ? ModelIcon(iconKey: defModel.iconKey, size: 15)
                        : null,
                  );
                },
              ),
            ),
            Divider(height: 20, color: t.border),
            _ResponsiveSettingsRow(
              icon: LucideIcons.shield,
              title: 'Default permission policy',
              subtitle: 'Default approval mode for new chats.',
              trailing: EnsembleThemedDropdown<PermissionPolicy>(
                selectedValue: ctrl.defaultPermissionPolicy,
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
                  ctrl.setDefaultPermissionPolicy(picked);
                  setState(() {});
                },
                triggerBuilder: (_, toggle, _) => _buildSelectTrigger(
                  t,
                  ctrl.defaultPermissionPolicy.label,
                  toggle,
                ),
              ),
            ),
          ],
        ),
        if (ctrl.notificationsEnabledByAdmin) ...[
          const SizedBox(height: 18),
          _SettingsSectionLabel(label: 'NOTIFICATIONS'),
          const SizedBox(height: 8),
          _SettingsCard(
            children: [
              _ResponsiveSettingsRow(
                icon: LucideIcons.bell,
                title: 'Notifications',
                subtitle: 'Alerts for inactive chats while running.',
                trailing: _EnsembleSwitch(
                  key: const ValueKey('notifications-switch'),
                  value: ctrl.notificationsEnabled,
                  onChanged: (next) async {
                    await ctrl.setNotificationsEnabled(next);
                    if (mounted) setState(() {});
                  },
                ),
              ),
              for (final (kind, icon, title, subtitle) in const [
                (
                  ChatNotificationKind.responseReady,
                  LucideIcons.circleCheck,
                  'Response finished',
                  'A response is ready to read',
                ),
                (
                  ChatNotificationKind.turnError,
                  LucideIcons.circleAlert,
                  'Response errors',
                  'A turn ended with an error',
                ),
                (
                  ChatNotificationKind.permissionNeeded,
                  LucideIcons.shieldAlert,
                  'Permission needed',
                  'A tool is waiting for your approval',
                ),
              ]) ...[
                Divider(height: 18, color: t.border),
                _ResponsiveSettingsRow(
                  icon: icon,
                  title: title,
                  subtitle: subtitle,
                  trailing: _EnsembleSwitch(
                    key: ValueKey('notify-${kind.name}-switch'),
                    value: ctrl.isNotificationKindEnabled(kind),
                    onChanged: ctrl.notificationsEnabled
                        ? (next) async {
                            await ctrl.setNotificationKindEnabled(kind, next);
                            if (mounted) setState(() {});
                          }
                        : null,
                  ),
                ),
              ],
              Divider(height: 18, color: t.border),
              _ResponsiveSettingsRow(
                icon: LucideIcons.volume2,
                title: 'Notification sound',
                subtitle: 'Play a sound with each notification',
                trailing: _EnsembleSwitch(
                  value: ctrl.notificationSoundEnabled,
                  onChanged: ctrl.notificationsEnabled
                      ? (next) async {
                          await ctrl.setNotificationSoundEnabled(next);
                          if (mounted) setState(() {});
                        }
                      : null,
                ),
              ),
            ],
          ),
        ],
        const SizedBox(height: 18),
        _SettingsSectionLabel(label: 'PROMPT EDITOR'),
        const SizedBox(height: 8),
        _SettingsCard(
          children: [
            _ResponsiveSettingsRow(
              icon: LucideIcons.code,
              title: 'Markdown auto-formatting',
              subtitle:
                  'Auto-close code blocks and continue lists/quotes on Enter.',
              trailing: _EnsembleSwitch(
                value: ctrl.markdownAutoFormatEnabled,
                onChanged: (next) async {
                  await ctrl.setMarkdownAutoFormatEnabled(next);
                  if (mounted) setState(() {});
                },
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
                  '${ctrl.user?.username ?? ''} (${ctrl.user?.email ?? ''})${ctrl.user?.role == 'admin' ? ' · Admin' : ''}',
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
        const SizedBox(height: 18),
        _SettingsSectionLabel(label: 'UPDATES'),
        const SizedBox(height: 8),
        _UpdatesCard(updater: ctrl.updater),
        const SizedBox(height: 18),
        _SettingsSectionLabel(label: 'DIAGNOSTICS'),
        const SizedBox(height: 8),
        const _DiagnosticsCard(),
        const SizedBox(height: 18),
        Container(
          key: _shortcutsSectionKey,
          child: _SettingsSectionLabel(label: 'KEYBOARD SHORTCUTS'),
        ),
        const SizedBox(height: 8),
        _SettingsCard(
          children: [
            for (var i = 0; i < _kKeyboardShortcuts.length; i++) ...[
              if (i > 0) Divider(height: 16, color: t.border),
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          _kKeyboardShortcuts[i].label,
                          style: TextStyle(
                            fontSize: 13,
                            fontWeight: FontWeight.w500,
                            color: t.text,
                          ),
                        ),
                        const SizedBox(height: 2),
                        Text(
                          _kKeyboardShortcuts[i].description,
                          style: TextStyle(
                            fontSize: 11.5,
                            color: t.textMuted,
                            height: 1.3,
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(width: 12),
                  Wrap(
                    spacing: 4,
                    runSpacing: 4,
                    alignment: WrapAlignment.end,
                    children: [
                      for (final keyLabel in _kKeyboardShortcuts[i].keys)
                        Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 6,
                            vertical: 2.5,
                          ),
                          decoration: BoxDecoration(
                            color: t.bg,
                            borderRadius: BorderRadius.circular(6),
                            border: Border.all(color: t.border),
                          ),
                          child: Text(
                            keyLabel,
                            style: TextStyle(
                              fontFamily: 'JetBrainsMono',
                              fontSize: 10,
                              fontWeight: FontWeight.w500,
                              color: t.text,
                            ),
                          ),
                        ),
                    ],
                  ),
                ],
              ),
            ],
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
    final hiddenCount = list.where((m) => m.isHidden).length;
    final q = _modelSearchCtrl.text.trim().toLowerCase();
    final filtered = list.where((m) {
      if (!_showHiddenModels && m.isHidden) return false;
      if (q.isEmpty) return true;
      final groupLabel = resolveModelProviderGroup(m).label.toLowerCase();
      return m.displayName.toLowerCase().contains(q) ||
          (m.description?.toLowerCase().contains(q) ?? false) ||
          groupLabel.contains(q);
    }).toList();

    return ListView(
      key: const ValueKey('settings-models'),
      controller: _modelsScrollCtrl,
      physics: const FluidClampingScrollPhysics(),
      padding: const EdgeInsets.all(20),
      children: [
        Row(
          children: [
            Expanded(
              child: Text(
                'Toggle which models appear in the picker.',
                style: TextStyle(fontSize: 12.5, color: t.textSecondary),
              ),
            ),
            if (hiddenCount > 0)
              TextButton(
                onPressed: () =>
                    setState(() => _showHiddenModels = !_showHiddenModels),
                child: Text(
                  _showHiddenModels
                      ? 'Hide hidden'
                      : 'Show all ($hiddenCount hidden)',
                  style: const TextStyle(fontSize: 11.5),
                ),
              ),
          ],
        ),
        const SizedBox(height: 8),
        TextField(
          controller: _modelSearchCtrl,
          onChanged: (_) => setState(() {}),
          style: TextStyle(fontSize: 13, color: t.text),
          decoration: InputDecoration(
            isDense: true,
            hintText: 'Search models or providers...',
            hintStyle: TextStyle(fontSize: 12.5, color: t.textMuted),
            prefixIcon: Icon(LucideIcons.search, size: 14, color: t.textMuted),
            suffixIcon: q.isNotEmpty
                ? IconButton(
                    onPressed: () {
                      _modelSearchCtrl.clear();
                      setState(() {});
                    },
                    icon: Icon(LucideIcons.x, size: 13, color: t.textMuted),
                  )
                : null,
            filled: true,
            fillColor: t.bg,
            contentPadding:
                const EdgeInsets.symmetric(horizontal: 10, vertical: 9),
            border: OutlineInputBorder(
              borderRadius: BorderRadius.circular(10),
              borderSide: BorderSide(color: t.border),
            ),
            enabledBorder: OutlineInputBorder(
              borderRadius: BorderRadius.circular(10),
              borderSide: BorderSide(color: t.border),
            ),
            focusedBorder: OutlineInputBorder(
              borderRadius: BorderRadius.circular(10),
              borderSide: BorderSide(color: t.textMuted),
            ),
          ),
        ),
        const SizedBox(height: 12),
        if (filtered.isEmpty)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 28),
            child: Center(
              child: Text(
                q.isNotEmpty
                    ? 'No models match "$q".'
                    : 'All models are hidden. Tap "Show all" above to restore them.',
                style: TextStyle(fontSize: 12.5, color: t.textMuted),
              ),
            ),
          )
        else
          _SettingsCard(
            children: [
              for (var i = 0; i < filtered.length; i++) ...[
                if (i > 0) Divider(height: 18, color: t.border),
                Builder(
                  builder: (_) {
                    final m = filtered[i];
                    final groupLabel = resolveModelProviderGroup(m).label;
                    return Row(
                      children: [
                        ModelIcon(iconKey: m.iconKey, size: 18),
                        const SizedBox(width: 12),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Wrap(
                                spacing: 6,
                                runSpacing: 3,
                                crossAxisAlignment: WrapCrossAlignment.center,
                                children: [
                                  Text(
                                    m.displayName,
                                    style: TextStyle(
                                      fontSize: 13.5,
                                      fontWeight: FontWeight.w500,
                                      color: m.isHidden ? t.textMuted : t.text,
                                    ),
                                  ),
                                  Container(
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 5,
                                      vertical: 1,
                                    ),
                                    decoration: BoxDecoration(
                                      color: t.bg,
                                      borderRadius: BorderRadius.circular(5),
                                      border: Border.all(color: t.border),
                                    ),
                                    child: Text(
                                      groupLabel,
                                      style: TextStyle(
                                        fontSize: 9.5,
                                        color: t.textMuted,
                                      ),
                                    ),
                                  ),
                                  if (m.maxPermissionPolicy != null &&
                                      m.maxPermissionPolicy !=
                                          PermissionPolicy.autoAll)
                                    Container(
                                      padding: const EdgeInsets.symmetric(
                                        horizontal: 5,
                                        vertical: 1,
                                      ),
                                      decoration: BoxDecoration(
                                        color: const Color(0x1AF59E0B),
                                        borderRadius: BorderRadius.circular(5),
                                      ),
                                      child: Text(
                                        'max: ${m.maxPermissionPolicy!.wire}',
                                        style: const TextStyle(
                                          fontSize: 9.5,
                                          fontWeight: FontWeight.w600,
                                          color: Color(0xFFF59E0B),
                                        ),
                                      ),
                                    ),
                                ],
                              ),
                              if (m.description?.isNotEmpty == true)
                                Text(
                                  m.description!,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    fontSize: 11.5,
                                    color: t.textMuted,
                                  ),
                                ),
                            ],
                          ),
                        ),
                        const SizedBox(width: 10),
                        _EnsembleSwitch(
                          value: !m.isHidden,
                          onChanged: (visible) async {
                            await ctrl.toggleHiddenModel(m.id, !visible);
                            await _loadAllModels();
                          },
                        ),
                      ],
                    );
                  },
                ),
              ],
            ],
          ),
      ],
    );
  }

  Widget _buildSelectTrigger(
    EnsembleTokens t,
    String label,
    VoidCallback onTap, {
    Widget? leading,
  }) {
    return InkWell(
      mouseCursor: SystemMouseCursors.click,
      onTap: onTap,
      borderRadius: BorderRadius.circular(10),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
        decoration: BoxDecoration(
          color: t.popover,
          borderRadius: BorderRadius.circular(10),
          border: Border.all(color: t.border),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (leading != null) ...[
              leading,
              const SizedBox(width: 7),
            ],
            Flexible(
              child: Text(
                label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 12.5,
                  fontWeight: FontWeight.w500,
                  color: t.text,
                ),
              ),
            ),
            const SizedBox(width: 6),
            Icon(LucideIcons.chevronDown, size: 13, color: t.textMuted),
          ],
        ),
      ),
    );
  }

  String _approvalModeLabel(ApprovalMode mode) {
    switch (mode) {
      case ApprovalMode.confirmRisky:
        return 'Confirm risky';
      case ApprovalMode.approveAll:
        return 'Approve every action';
      case ApprovalMode.fullTrust:
        return 'Full trust while enabled';
    }
  }

  String _approvalModeDescription(ApprovalMode mode) {
    switch (mode) {
      case ApprovalMode.confirmRisky:
        return 'Confirm dangerous shell, deletes, installs, and outside-workspace writes';
      case ApprovalMode.approveAll:
        return 'Ask before every tool call except basic device info';
      case ApprovalMode.fullTrust:
        return 'Run enabled tools without prompting; banner Stop still applies';
    }
  }

  String _capabilityLabel(DeviceCapability cap) {
    switch (cap) {
      case DeviceCapability.shell:
        return 'Run commands';
      case DeviceCapability.files:
        return 'Files';
      case DeviceCapability.screen:
        return 'Screen';
      case DeviceCapability.input:
        return 'Input';
      case DeviceCapability.uiTree:
        return 'Accessibility UI tree';
      case DeviceCapability.apps:
        return 'Apps';
      case DeviceCapability.info:
        return 'Device info';
    }
  }

  Future<void> _pickWorkingDirectory(DeviceControlController dc) async {
    final path = await getDirectoryPath(
      initialDirectory: dc.settings.workingDirectory,
      confirmButtonText: 'Select',
    );
    if (path != null && path.isNotEmpty) {
      await dc.updateSettings(dc.settings.copyWith(workingDirectory: path));
    }
  }

  Future<void> _addAllowlistCommand(DeviceControlController dc) async {
    final raw = _allowlistInputCtrl.text.trim();
    if (raw.isEmpty) return;
    final token = raw.split(RegExp(r'\s+')).first;
    if (token.isEmpty) return;
    _allowlistInputCtrl.clear();
    if (dc.settings.commandAllowlist.contains(token)) return;
    await dc.updateSettings(
      dc.settings.copyWith(
        commandAllowlist: [...dc.settings.commandAllowlist, token],
      ),
    );
  }

  Widget _buildRemoteControlTab(EnsembleTokens t) {
    final ctrl = widget.controller;
    final dc = ctrl.deviceControl;
    return ListenableBuilder(
      key: const ValueKey('settings-remote-control'),
      listenable: dc,
      builder: (context, _) {
        final s = dc.settings;
        if (!_deviceNameFocus.hasFocus &&
            !_deviceNameDirty &&
            _deviceNameCtrl.text != s.deviceName) {
          _deviceNameCtrl.text = s.deviceName;
        }

        final isAndroid =
            Platform.isAndroid || dc.platform == DevicePlatform.android;
        final caps = s.capabilityEnabled;
        final capStatus = dc.capabilityStatus;

        final hasError =
            dc.registrationError != null && dc.registrationError!.isNotEmpty;
        final statusText = !s.enabled
            ? 'Disabled'
            : hasError
                ? dc.registrationError!
                : dc.registered
                    ? 'Registered (${dc.attachedConversationIds.length} attached)'
                    : 'Not registered';
        final statusColor = !s.enabled
            ? t.textMuted
            : hasError
                ? (t.isDark ? const Color(0xFFFB7185) : const Color(0xFFE11D48))
                : dc.registered
                    ? EnsembleTokens.mint
                    : const Color(0xFFF59E0B);

        bool isUnsupported(DeviceCapability cap) =>
            capStatus[cap]?.state == CapabilityState.unsupported;

        final inputUnsupported =
            isUnsupported(DeviceCapability.input) &&
            (capStatus[DeviceCapability.uiTree]?.state ==
                    CapabilityState.unsupported ||
                !capStatus.containsKey(DeviceCapability.uiTree));
        final inputEnabled =
            (caps[DeviceCapability.input] ?? true) ||
            (caps[DeviceCapability.uiTree] ?? true);

        final capSwitches = <({
          String keyId,
          IconData icon,
          String title,
          String subtitle,
          bool value,
          bool unsupported,
          ValueChanged<bool> onChanged,
        })>[
          (
            keyId: 'shell',
            icon: LucideIcons.terminal,
            title: 'Run commands',
            subtitle: 'Execute shell commands on this device',
            value: caps[DeviceCapability.shell] ?? true,
            unsupported: isUnsupported(DeviceCapability.shell),
            onChanged: (v) {
              final next = Map<DeviceCapability, bool>.from(caps)
                ..[DeviceCapability.shell] = v;
              dc.updateSettings(s.copyWith(capabilityEnabled: next));
            },
          ),
          (
            keyId: 'files',
            icon: LucideIcons.folderOpen,
            title: 'Files',
            subtitle: 'List, read, write, delete, and download files',
            value: caps[DeviceCapability.files] ?? true,
            unsupported: isUnsupported(DeviceCapability.files),
            onChanged: (v) {
              final next = Map<DeviceCapability, bool>.from(caps)
                ..[DeviceCapability.files] = v;
              dc.updateSettings(s.copyWith(capabilityEnabled: next));
            },
          ),
          (
            keyId: 'screen',
            icon: LucideIcons.monitor,
            title: 'Screen',
            subtitle: 'Capture screenshots of your display',
            value: caps[DeviceCapability.screen] ?? true,
            unsupported: isUnsupported(DeviceCapability.screen),
            onChanged: (v) {
              final next = Map<DeviceCapability, bool>.from(caps)
                ..[DeviceCapability.screen] = v;
              dc.updateSettings(s.copyWith(capabilityEnabled: next));
            },
          ),
          (
            keyId: 'input',
            icon: LucideIcons.mousePointerClick,
            title: 'Input / Accessibility',
            subtitle: 'Simulate pointer/keyboard input and read UI elements',
            value: inputEnabled,
            unsupported: inputUnsupported,
            onChanged: (v) {
              final next = Map<DeviceCapability, bool>.from(caps)
                ..[DeviceCapability.input] = v
                ..[DeviceCapability.uiTree] = v;
              dc.updateSettings(s.copyWith(capabilityEnabled: next));
            },
          ),
          (
            keyId: 'apps',
            icon: LucideIcons.appWindow,
            title: 'Apps',
            subtitle: 'Launch apps or install packages',
            value: caps[DeviceCapability.apps] ?? true,
            unsupported: isUnsupported(DeviceCapability.apps),
            onChanged: (v) {
              final next = Map<DeviceCapability, bool>.from(caps)
                ..[DeviceCapability.apps] = v;
              dc.updateSettings(s.copyWith(capabilityEnabled: next));
            },
          ),
        ];

        final allowlistDiffers = !listEquals(
          s.commandAllowlist,
          kDefaultCommandAllowlist,
        );

        return ListView(
          controller: _remoteScrollCtrl,
          physics: const FluidClampingScrollPhysics(),
          padding: const EdgeInsets.all(20),
          children: [
            _SettingsSectionLabel(label: 'REMOTE DEVICE CONTROL'),
            const SizedBox(height: 8),
            _SettingsCard(
              children: [
                _SettingsRow(
                  icon: isAndroid
                      ? LucideIcons.smartphone
                      : LucideIcons.laptop,
                  title: 'Allow this device to be controlled',
                  subtitle:
                      'Off by default. Only attached chats can call tools.',
                  trailing: _EnsembleSwitch(
                    key: const ValueKey('remote-master-switch'),
                    value: s.enabled,
                    onChanged: (v) =>
                        dc.updateSettings(s.copyWith(enabled: v)),
                  ),
                ),
                Divider(height: 20, color: t.border),
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Padding(
                      padding: const EdgeInsets.only(top: 1),
                      child: Icon(
                        LucideIcons.radio,
                        size: 15,
                        color: t.textSecondary,
                      ),
                    ),
                    const SizedBox(width: 10),
                    Text(
                      'Registration',
                      style: TextStyle(fontSize: 13, color: t.textSecondary),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Text(
                        statusText,
                        textAlign: TextAlign.end,
                        style: TextStyle(
                          fontFamily: 'JetBrainsMono',
                          fontSize: 12,
                          color: statusColor,
                        ),
                      ),
                    ),
                  ],
                ),
                if (!dc.supported) ...[
                  const SizedBox(height: 8),
                  Text(
                    'Device execution backend is inactive in this session.',
                    style: TextStyle(fontSize: 11.5, color: t.textMuted),
                  ),
                ],
                Divider(height: 20, color: t.border),
                Text(
                  'Device name',
                  style: TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w500,
                    color: t.text,
                  ),
                ),
                const SizedBox(height: 6),
                Row(
                  children: [
                    Expanded(
                      child: TextField(
                        controller: _deviceNameCtrl,
                        focusNode: _deviceNameFocus,
                        onChanged: (_) {
                          final dirty = _deviceNameCtrl.text.trim() !=
                              s.deviceName;
                          if (dirty != _deviceNameDirty) {
                            setState(() => _deviceNameDirty = dirty);
                          }
                        },
                        onSubmitted: (_) => _commitDeviceName(),
                        style: TextStyle(fontSize: 13, color: t.text),
                        decoration: InputDecoration(
                          isDense: true,
                          filled: true,
                          fillColor: t.popover,
                          hintText: 'My workstation',
                          hintStyle: TextStyle(color: t.textMuted),
                          contentPadding: const EdgeInsets.symmetric(
                            horizontal: 12,
                            vertical: 10,
                          ),
                          enabledBorder: OutlineInputBorder(
                            borderRadius: BorderRadius.circular(10),
                            borderSide: BorderSide(color: t.border),
                          ),
                          focusedBorder: OutlineInputBorder(
                            borderRadius: BorderRadius.circular(10),
                            borderSide: BorderSide(color: t.text),
                          ),
                        ),
                      ),
                    ),
                    if (_deviceNameDirty) ...[
                      const SizedBox(width: 8),
                      FilledButton(
                        onPressed: _commitDeviceName,
                        style: FilledButton.styleFrom(
                          backgroundColor: t.text,
                          foregroundColor: t.bg,
                          padding: const EdgeInsets.symmetric(
                            horizontal: 12,
                            vertical: 10,
                          ),
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(10),
                          ),
                        ),
                        child: const Text(
                          'Save',
                          style: TextStyle(
                            fontSize: 12.5,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                    ],
                  ],
                ),
              ],
            ),
            const SizedBox(height: 18),
            _SettingsSectionLabel(label: 'APPROVAL & WORKSPACE'),
            const SizedBox(height: 8),
            _SettingsCard(
              children: [
                _ResponsiveSettingsRow(
                  icon: LucideIcons.shieldCheck,
                  title: 'Approval mode',
                  subtitle: _approvalModeDescription(s.approvalMode),
                  trailing: EnsembleThemedDropdown<ApprovalMode>(
                    selectedValue: s.approvalMode,
                    minWidth: 240,
                    maxWidth: 300,
                    targetAnchor: Alignment.bottomRight,
                    followerAnchor: Alignment.topRight,
                    offset: const Offset(0, 6),
                    options: [
                      for (final mode in ApprovalMode.values)
                        ThemedSelectOption<ApprovalMode>(
                          value: mode,
                          label: _approvalModeLabel(mode),
                          description: _approvalModeDescription(mode),
                          icon: mode == ApprovalMode.fullTrust
                              ? LucideIcons.zap
                              : mode == ApprovalMode.approveAll
                                  ? LucideIcons.shieldAlert
                                  : LucideIcons.shieldCheck,
                        ),
                    ],
                    onSelected: (picked) =>
                        dc.updateSettings(s.copyWith(approvalMode: picked)),
                    triggerBuilder: (_, toggle, _) => _buildSelectTrigger(
                      t,
                      _approvalModeLabel(s.approvalMode),
                      toggle,
                    ),
                  ),
                ),
                if (!isAndroid) ...[
                  Divider(height: 20, color: t.border),
                  Row(
                    children: [
                      Icon(
                        LucideIcons.folder,
                        size: 17,
                        color: t.textSecondary,
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              'Working directory',
                              style: TextStyle(
                                fontSize: 13.5,
                                fontWeight: FontWeight.w500,
                                color: t.text,
                              ),
                            ),
                            Text(
                              s.workingDirectory ?? 'Default (user home)',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                fontFamily: s.workingDirectory != null
                                    ? 'JetBrainsMono'
                                    : null,
                                fontSize: 11.5,
                                color: t.textMuted,
                              ),
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(width: 8),
                      if (s.workingDirectory != null) ...[
                        InkWell(
                          mouseCursor: SystemMouseCursors.click,
                          onTap: () => dc.updateSettings(
                            s.copyWith(clearWorkingDirectory: true),
                          ),
                          borderRadius: BorderRadius.circular(8),
                          child: Container(
                            width: 30,
                            height: 30,
                            decoration: BoxDecoration(
                              color: t.popover,
                              borderRadius: BorderRadius.circular(8),
                              border: Border.all(color: t.border),
                            ),
                            child: Icon(
                              LucideIcons.x,
                              size: 13.5,
                              color: t.textSecondary,
                            ),
                          ),
                        ),
                        const SizedBox(width: 6),
                      ],
                      OutlinedButton(
                        onPressed: () => _pickWorkingDirectory(dc),
                        style: OutlinedButton.styleFrom(
                          foregroundColor: t.text,
                          side: BorderSide(color: t.border),
                          backgroundColor: t.popover,
                          padding: const EdgeInsets.symmetric(
                            horizontal: 10,
                            vertical: 6,
                          ),
                          minimumSize: Size.zero,
                          tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(9),
                          ),
                        ),
                        child: const Text(
                          'Choose',
                          style: TextStyle(
                            fontSize: 12,
                            fontWeight: FontWeight.w500,
                          ),
                        ),
                      ),
                    ],
                  ),
                ],
              ],
            ),
            const SizedBox(height: 18),
            _SettingsSectionLabel(label: 'CAPABILITIES'),
            const SizedBox(height: 8),
            _SettingsCard(
              children: [
                for (var i = 0; i < capSwitches.length; i++) ...[
                  if (i > 0) Divider(height: 18, color: t.border),
                  Opacity(
                    opacity: capSwitches[i].unsupported ? 0.5 : 1.0,
                    child: _SettingsRow(
                      icon: capSwitches[i].icon,
                      title: capSwitches[i].title,
                      subtitle: capSwitches[i].unsupported
                          ? 'Unsupported on this device'
                          : capSwitches[i].subtitle,
                      trailing: _EnsembleSwitch(
                        key: ValueKey('cap-switch-${capSwitches[i].keyId}'),
                        value: !capSwitches[i].unsupported &&
                            capSwitches[i].value,
                        onChanged: capSwitches[i].unsupported
                            ? null
                            : capSwitches[i].onChanged,
                      ),
                    ),
                  ),
                ],
              ],
            ),
            const SizedBox(height: 18),
            _SettingsSectionLabel(label: 'COMMAND ALLOWLIST'),
            const SizedBox(height: 8),
            _SettingsCard(
              children: [
                Row(
                  children: [
                    Expanded(
                      child: Text(
                        'Commands allowed without prompting in Confirm risky mode.',
                        style: TextStyle(fontSize: 12, color: t.textSecondary),
                      ),
                    ),
                    if (allowlistDiffers)
                      TextButton(
                        onPressed: () => dc.updateSettings(
                          s.copyWith(
                            commandAllowlist: List<String>.from(
                              kDefaultCommandAllowlist,
                            ),
                          ),
                        ),
                        style: TextButton.styleFrom(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 8,
                            vertical: 4,
                          ),
                          minimumSize: Size.zero,
                          tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                        ),
                        child: Text(
                          'Reset',
                          style: TextStyle(fontSize: 11.5, color: t.textMuted),
                        ),
                      ),
                  ],
                ),
                const SizedBox(height: 10),
                Wrap(
                  spacing: 6,
                  runSpacing: 6,
                  children: [
                    for (final cmd in s.commandAllowlist)
                      Container(
                        padding: const EdgeInsets.fromLTRB(9, 4, 5, 4),
                        decoration: BoxDecoration(
                          color: t.popover,
                          borderRadius: BorderRadius.circular(999),
                          border: Border.all(color: t.border),
                        ),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Flexible(
                              child: Text(
                                cmd,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  fontFamily: 'JetBrainsMono',
                                  fontSize: 11.5,
                                  color: t.text,
                                ),
                              ),
                            ),
                            const SizedBox(width: 4),
                            InkWell(
                              mouseCursor: SystemMouseCursors.click,
                              onTap: () {
                                final next = s.commandAllowlist
                                    .where((c) => c != cmd)
                                    .toList();
                                dc.updateSettings(
                                  s.copyWith(commandAllowlist: next),
                                );
                              },
                              borderRadius: BorderRadius.circular(6),
                              child: Padding(
                                padding: const EdgeInsets.all(2),
                                child: Icon(
                                  LucideIcons.x,
                                  size: 11,
                                  color: t.textMuted,
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                  ],
                ),
                const SizedBox(height: 10),
                Row(
                  children: [
                    Expanded(
                      child: TextField(
                        controller: _allowlistInputCtrl,
                        onSubmitted: (_) => _addAllowlistCommand(dc),
                        style: TextStyle(
                          fontFamily: 'JetBrainsMono',
                          fontSize: 12.5,
                          color: t.text,
                        ),
                        decoration: InputDecoration(
                          isDense: true,
                          filled: true,
                          fillColor: t.popover,
                          hintText: 'Add command (e.g. pytest)',
                          hintStyle: TextStyle(
                            fontFamily: 'Inter',
                            fontSize: 12,
                            color: t.textMuted,
                          ),
                          contentPadding: const EdgeInsets.symmetric(
                            horizontal: 10,
                            vertical: 9,
                          ),
                          enabledBorder: OutlineInputBorder(
                            borderRadius: BorderRadius.circular(10),
                            borderSide: BorderSide(color: t.border),
                          ),
                          focusedBorder: OutlineInputBorder(
                            borderRadius: BorderRadius.circular(10),
                            borderSide: BorderSide(color: t.text),
                          ),
                        ),
                      ),
                    ),
                    const SizedBox(width: 8),
                    OutlinedButton.icon(
                      onPressed: () => _addAllowlistCommand(dc),
                      style: OutlinedButton.styleFrom(
                        foregroundColor: t.text,
                        side: BorderSide(color: t.border),
                        backgroundColor: t.popover,
                        padding: const EdgeInsets.symmetric(
                          horizontal: 12,
                          vertical: 9,
                        ),
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(10),
                        ),
                      ),
                      icon: const Icon(LucideIcons.plus, size: 13.5),
                      label: const Text(
                        'Add',
                        style: TextStyle(
                          fontSize: 12.5,
                          fontWeight: FontWeight.w500,
                        ),
                      ),
                    ),
                  ],
                ),
              ],
            ),
            const SizedBox(height: 18),
            if (isAndroid) ...[
              const _SettingsSectionLabel(label: 'SHIZUKU (ADB SHELL)'),
              const SizedBox(height: 8),
              Builder(
                builder: (_) {
                  final shz = dc.shizukuStatus;
                  final badgeLabel = shz.granted
                      ? (shz.uid == 0 ? 'Root' : 'Granted')
                      : !shz.installed
                          ? 'Not installed'
                          : !shz.running
                              ? 'Not running'
                              : 'Permission needed';
                  final badgeColor = shz.granted
                      ? EnsembleTokens.mint
                      : shz.installed
                          ? const Color(0xFFF59E0B)
                          : t.textMuted;
                  final hint = shz.hint ??
                      'Install Shizuku to run ADB shell commands without a computer.';
                  return _SettingsCard(
                    children: [
                      Row(
                        children: [
                          Icon(
                            LucideIcons.terminal,
                            size: 16,
                            color: shz.granted
                                ? EnsembleTokens.mint
                                : t.textSecondary,
                          ),
                          const SizedBox(width: 10),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  'Shizuku ADB shell',
                                  style: TextStyle(
                                    fontSize: 13,
                                    fontWeight: FontWeight.w500,
                                    color: t.text,
                                  ),
                                ),
                                const SizedBox(height: 2),
                                Text(
                                  hint,
                                  style: TextStyle(
                                    fontSize: 11.5,
                                    color: t.textMuted,
                                  ),
                                ),
                              ],
                            ),
                          ),
                          const SizedBox(width: 8),
                          _SettingsShareBadge(
                            label: badgeLabel,
                            tint: shz.granted || shz.installed
                                ? badgeColor
                                : null,
                          ),
                          if (!shz.granted && shz.installed) ...[
                            const SizedBox(width: 6),
                            SizedBox(
                              height: 32,
                              child: FilledButton(
                                key: const ValueKey('remote-shizuku-action'),
                                onPressed: shz.running
                                    ? dc.requestShizukuPermission
                                    : dc.openShizukuApp,
                                style: FilledButton.styleFrom(
                                  backgroundColor: t.text,
                                  foregroundColor: t.bg,
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 10,
                                  ),
                                  minimumSize: Size.zero,
                                  tapTargetSize:
                                      MaterialTapTargetSize.shrinkWrap,
                                  shape: RoundedRectangleBorder(
                                    borderRadius: BorderRadius.circular(8),
                                  ),
                                ),
                                child: Text(
                                  shz.running ? 'Grant' : 'Open',
                                  style: const TextStyle(
                                    fontSize: 12,
                                    fontWeight: FontWeight.w600,
                                  ),
                                ),
                              ),
                            ),
                          ],
                        ],
                      ),
                      Divider(height: 18, color: t.border),
                      _SettingsRow(
                        icon: LucideIcons.shieldCheck,
                        title: 'Use Shizuku for shell commands',
                        subtitle:
                            'Route shell_exec through Shizuku (UID 2000 ADB shell) when granted',
                        trailing: _EnsembleSwitch(
                          key: const ValueKey('remote-shizuku-switch'),
                          value: s.useShizukuForShell,
                          onChanged: (v) => dc.updateSettings(
                            s.copyWith(useShizukuForShell: v),
                          ),
                        ),
                      ),
                    ],
                  );
                },
              ),
              const SizedBox(height: 18),
              const _SettingsSectionLabel(label: 'VISUAL INDICATORS'),
              const SizedBox(height: 8),
              _SettingsCard(
                children: [
                  _SettingsRow(
                    icon: LucideIcons.mousePointer2,
                    title: 'Agent tap cursor',
                    subtitle:
                        'Show a cursor and ripple wherever the agent taps, drags, or scrolls',
                    trailing: _EnsembleSwitch(
                      key: const ValueKey('remote-cursor-switch'),
                      value: s.showAgentCursor,
                      onChanged: (v) => dc.updateSettings(
                        s.copyWith(showAgentCursor: v),
                      ),
                    ),
                  ),
                  Divider(height: 18, color: t.border),
                  _SettingsRow(
                    icon: LucideIcons.scan,
                    title: 'Breathing screen border',
                    subtitle:
                        'Pulse softly around the screen edges while the agent is working',
                    trailing: _EnsembleSwitch(
                      key: const ValueKey('remote-border-switch'),
                      value: s.showWorkingBorder,
                      onChanged: (v) => dc.updateSettings(
                        s.copyWith(showWorkingBorder: v),
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 18),
            ],
            Row(
              children: [
                const Expanded(
                  child: _SettingsSectionLabel(label: 'PERMISSIONS & STATUS'),
                ),
                const SizedBox(width: 8),
                InkWell(
                  mouseCursor: SystemMouseCursors.click,
                  onTap: dc.refreshCapabilities,
                  borderRadius: BorderRadius.circular(8),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 6,
                      vertical: 3,
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(
                          LucideIcons.refreshCw,
                          size: 12,
                          color: t.textSecondary,
                        ),
                        const SizedBox(width: 4),
                        Text(
                          'Refresh',
                          style: TextStyle(
                            fontSize: 11.5,
                            fontWeight: FontWeight.w500,
                            color: t.textSecondary,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 8),
            _SettingsCard(
              children: [
                if (capStatus.isEmpty)
                  Row(
                    children: [
                      Icon(
                        LucideIcons.shield,
                        size: 16,
                        color: t.textMuted,
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Text(
                          'No permission status entries reported yet.',
                          style: TextStyle(
                            fontSize: 12.5,
                            color: t.textSecondary,
                          ),
                        ),
                      ),
                    ],
                  )
                else
                  for (var i = 0;
                      i <
                          DeviceCapability.values
                              .where(capStatus.containsKey)
                              .length;
                      i++) ...[
                    if (i > 0) Divider(height: 18, color: t.border),
                    Builder(
                      builder: (_) {
                        final cap = DeviceCapability.values
                            .where(capStatus.containsKey)
                            .elementAt(i);
                        final st = capStatus[cap]!;
                        final isGranted = st.state == CapabilityState.granted;
                        final isMissing = st.state == CapabilityState.missing;
                        final badgeColor = isGranted
                            ? EnsembleTokens.mint
                            : isMissing
                                ? const Color(0xFFF59E0B)
                                : t.textMuted;
                        final badgeLabel = isGranted
                            ? 'Granted'
                            : isMissing
                                ? 'Missing'
                                : 'Unsupported';

                        return LayoutBuilder(
                          builder: (_, rowConstraints) => Row(
                            children: [
                              Expanded(
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Text(
                                      _capabilityLabel(cap),
                                      style: TextStyle(
                                        fontSize: 13,
                                        fontWeight: FontWeight.w500,
                                        color: t.text,
                                      ),
                                    ),
                                    if (st.hint != null && st.hint!.isNotEmpty)
                                      Text(
                                        st.hint!,
                                        style: TextStyle(
                                          fontSize: 11.5,
                                          color: t.textMuted,
                                        ),
                                      ),
                                  ],
                                ),
                              ),
                              const SizedBox(width: 8),
                              ConstrainedBox(
                                constraints: BoxConstraints(
                                  maxWidth: rowConstraints.maxWidth * 0.52,
                                ),
                                child: Wrap(
                                  spacing: 6,
                                  runSpacing: 4,
                                  crossAxisAlignment: WrapCrossAlignment.center,
                                  alignment: WrapAlignment.end,
                                  children: [
                                    _SettingsShareBadge(
                                      label: badgeLabel,
                                      tint: isGranted || isMissing
                                          ? badgeColor
                                          : null,
                                    ),
                                    if (isMissing)
                                      FilledButton(
                                        onPressed: () =>
                                            dc.requestCapability(cap),
                                        style: FilledButton.styleFrom(
                                          backgroundColor: t.text,
                                          foregroundColor: t.bg,
                                          padding: const EdgeInsets.symmetric(
                                            horizontal: 10,
                                            vertical: 6,
                                          ),
                                          minimumSize: Size.zero,
                                          tapTargetSize:
                                              MaterialTapTargetSize.shrinkWrap,
                                          shape: RoundedRectangleBorder(
                                            borderRadius:
                                                BorderRadius.circular(8),
                                          ),
                                        ),
                                        child: const Text(
                                          'Grant',
                                          style: TextStyle(
                                            fontSize: 12,
                                            fontWeight: FontWeight.w600,
                                          ),
                                        ),
                                      ),
                                  ],
                                ),
                              ),
                            ],
                          ),
                        );
                      },
                    ),
                  ],
              ],
            ),
            const SizedBox(height: 18),
            LayoutBuilder(
              builder: (_, constraints) {
                final activityBtn = OutlinedButton.icon(
                  onPressed: () => showDeviceActivityLogDialog(
                    context,
                    controller: dc,
                    conversations: ctrl.conversations,
                  ),
                  style: OutlinedButton.styleFrom(
                    foregroundColor: t.text,
                    side: BorderSide(color: t.border),
                    backgroundColor: t.surface,
                    padding: const EdgeInsets.symmetric(vertical: 12),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(12),
                    ),
                  ),
                  icon: const Icon(LucideIcons.activity, size: 15),
                  label: const Text(
                    'Activity log',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 13,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                );

                final stopBtn = FilledButton.icon(
                  onPressed: () => dc.stopAll(),
                  style: FilledButton.styleFrom(
                    backgroundColor: const Color(0xFFE11D48),
                    foregroundColor: Colors.white,
                    padding: const EdgeInsets.symmetric(vertical: 12),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(12),
                    ),
                  ),
                  icon: const Icon(LucideIcons.square, size: 14),
                  label: const Text(
                    'Stop all',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 13,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                );

                if (constraints.maxWidth < 330) {
                  return Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      activityBtn,
                      const SizedBox(height: 8),
                      stopBtn,
                    ],
                  );
                }

                return Row(
                  children: [
                    Expanded(child: activityBtn),
                    const SizedBox(width: 10),
                    Expanded(child: stopBtn),
                  ],
                );
              },
            ),
          ],
        );
      },
    );
  }

  Widget _buildAssistantTab(EnsembleTokens t) {
    final ctrl = widget.controller;
    final isConfigured = ctrl.user != null && ctrl.serverUrl.isNotEmpty;
    final overrideId = ctrl.assistantModelIdOverride;
    final appDefaultId = ctrl.defaultModelId;
    final appDefaultModel = (appDefaultId == null || appDefaultId.isEmpty)
        ? null
        : ctrl.models.where((m) => m.id == appDefaultId).firstOrNull;
    final overrideModel = (overrideId == null || overrideId.isEmpty)
        ? null
        : ctrl.models.where((m) => m.id == overrideId).firstOrNull;
    final followLabel = appDefaultModel != null
        ? 'Follow app default (${appDefaultModel.displayName})'
        : 'Follow app default';

    return ListView(
      key: const ValueKey('settings-assistant'),
      controller: _assistantScrollCtrl,
      physics: const FluidClampingScrollPhysics(),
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
                    borderRadius: BorderRadius.circular(8),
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
                        'Open Ensemble via power button or corner swipe.',
                        style: TextStyle(
                          fontSize: 12,
                          height: 1.35,
                          color: t.textSecondary,
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(width: 8),
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 8,
                    vertical: 4,
                  ),
                  decoration: BoxDecoration(
                    color: _isDefaultAssistant
                        ? EnsembleTokens.mint.withValues(alpha: 0.14)
                        : t.popover,
                    borderRadius: BorderRadius.circular(6),
                    border: Border.all(
                      color: _isDefaultAssistant
                          ? EnsembleTokens.mint.withValues(alpha: 0.4)
                          : t.border,
                    ),
                  ),
                  child: Text(
                    _isDefaultAssistant ? 'Active' : 'Inactive',
                    style: TextStyle(
                      fontSize: 11,
                      fontWeight: FontWeight.w600,
                      color: _isDefaultAssistant
                          ? EnsembleTokens.mint
                          : t.textMuted,
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 14),
            _AssistantChecklistRow(
              ok: _isDefaultAssistant,
              label: 'Default digital assistant role',
              detail: _isDefaultAssistant
                  ? 'Assigned to Ensemble'
                  : 'Required for system gesture launch',
            ),
            const SizedBox(height: 6),
            _AssistantChecklistRow(
              ok: isConfigured,
              label: 'Server & account signed in',
              detail: isConfigured
                  ? 'Ready to send prompts from anywhere'
                  : 'Sign in once to enable the overlay',
            ),
            const SizedBox(height: 14),
            Row(
              children: [
                Expanded(
                  child: SizedBox(
                    height: 32,
                    child: FilledButton.icon(
                      onPressed: _openAssistantSettings,
                      style: FilledButton.styleFrom(
                        backgroundColor: t.text,
                        foregroundColor: t.bg,
                        padding: const EdgeInsets.symmetric(horizontal: 12),
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(8),
                        ),
                      ),
                      icon: const Icon(LucideIcons.sparkles, size: 14),
                      label: const Text(
                        'Choose Digital Assistant',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 12.5,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                Tooltip(
                  message: 'Open Android Assist settings',
                  child: InkWell(
                    mouseCursor: SystemMouseCursors.click,
                    onTap: _openVoiceInputSettings,
                    borderRadius: BorderRadius.circular(8),
                    child: Container(
                      width: 32,
                      height: 32,
                      decoration: BoxDecoration(
                        color: t.popover,
                        borderRadius: BorderRadius.circular(8),
                        border: Border.all(color: t.border),
                      ),
                      child: Icon(
                        LucideIcons.slidersHorizontal,
                        size: 14,
                        color: t.textSecondary,
                      ),
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                Tooltip(
                  message: 'Refresh assistant status',
                  child: InkWell(
                    mouseCursor: SystemMouseCursors.click,
                    onTap: _checkAndroidAssistantStatus,
                    borderRadius: BorderRadius.circular(8),
                    child: Container(
                      width: 32,
                      height: 32,
                      decoration: BoxDecoration(
                        color: t.popover,
                        borderRadius: BorderRadius.circular(8),
                        border: Border.all(color: t.border),
                      ),
                      child: Icon(
                        LucideIcons.refreshCw,
                        size: 14,
                        color: t.textSecondary,
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ],
        ),
        const SizedBox(height: 18),
        _SettingsSectionLabel(label: 'MODEL & HANDOFF'),
        const SizedBox(height: 8),
        _SettingsCard(
          children: [
            _ResponsiveSettingsRow(
              icon: LucideIcons.cpu,
              title: 'Assistant model',
              subtitle: 'Pick a dedicated model or follow your app default.',
              trailing: EnsembleThemedDropdown<String>(
                selectedValue: overrideId ?? '',
                minWidth: 210,
                maxWidth: 260,
                targetAnchor: Alignment.bottomRight,
                followerAnchor: Alignment.topRight,
                offset: const Offset(0, 6),
                options: [
                  ThemedSelectOption<String>(
                    value: '',
                    label: followLabel,
                    leading: Icon(
                      LucideIcons.sparkles,
                      size: 14,
                      color: t.textMuted,
                    ),
                  ),
                  for (final group in groupModelsByProvider(ctrl.models))
                    for (final m in group.models)
                      ThemedSelectOption<String>(
                        value: m.id,
                        label: m.displayName,
                        leading: ModelIcon(iconKey: m.iconKey, size: 16),
                        groupLabel: group.label,
                        groupLeading: ModelIcon(iconKey: group.iconKey, size: 12),
                      ),
                ],
                onSelected: (picked) async {
                  await ctrl.setAssistantModelIdOverride(
                    picked.isEmpty ? null : picked,
                  );
                  if (mounted) setState(() {});
                },
                triggerBuilder: (_, toggle, _) {
                  final label = overrideModel?.displayName ?? followLabel;
                  return _buildSelectTrigger(
                    t,
                    label,
                    toggle,
                    leading: overrideModel != null
                        ? ModelIcon(iconKey: overrideModel.iconKey, size: 15)
                        : null,
                  );
                },
              ),
            ),
            Divider(height: 20, color: t.border),
            _SettingsRow(
              icon: LucideIcons.messageSquarePlus,
              title: 'Continue active chat',
              subtitle: 'Append assistant prompts to your current chat instead of starting a new one.',
              trailing: _EnsembleSwitch(
                value: ctrl.assistantContinueCurrentChat,
                onChanged: (v) async {
                  await ctrl.setAssistantContinueCurrentChat(v);
                  if (mounted) setState(() {});
                },
              ),
            ),
            Divider(height: 20, color: t.border),
            _SettingsRow(
              icon: LucideIcons.send,
              title: 'Send immediately',
              subtitle: 'Turn off to open the composer with your prompt ready to review first.',
              trailing: _EnsembleSwitch(
                value: ctrl.assistantAutoSend,
                onChanged: (v) async {
                  await ctrl.setAssistantAutoSend(v);
                  if (mounted) setState(() {});
                },
              ),
            ),
          ],
        ),
        const SizedBox(height: 18),
        _SettingsSectionLabel(label: 'OVERLAY & SCREEN CAPTURE'),
        const SizedBox(height: 8),
        _SettingsCard(
          children: [
            _SettingsRow(
              icon: LucideIcons.scan,
              title: 'Auto-attach screen',
              subtitle: 'Attach the current screen automatically when Android provides it.',
              trailing: _EnsembleSwitch(
                value: ctrl.assistantAutoAttachScreen,
                onChanged: (v) async {
                  await ctrl.setAssistantAutoAttachScreen(v);
                  if (mounted) setState(() {});
                },
              ),
            ),
            Divider(height: 20, color: t.border),
            _SettingsRow(
              icon: LucideIcons.zap,
              title: 'Quick prompt chips',
              subtitle: 'Show one-tap Summarize, Explain, Translate, and Action items chips.',
              trailing: _EnsembleSwitch(
                value: ctrl.assistantQuickChipsEnabled,
                onChanged: (v) async {
                  await ctrl.setAssistantQuickChipsEnabled(v);
                  if (mounted) setState(() {});
                },
              ),
            ),
            Divider(height: 20, color: t.border),
            _SettingsRow(
              icon: LucideIcons.keyboard,
              title: 'Auto-focus keyboard',
              subtitle: 'Raise the keyboard automatically when the overlay opens.',
              trailing: _EnsembleSwitch(
                value: ctrl.assistantAutoFocusKeyboard,
                onChanged: (v) async {
                  await ctrl.setAssistantAutoFocusKeyboard(v);
                  if (mounted) setState(() {});
                },
              ),
            ),
            Divider(height: 20, color: t.border),
            _SettingsRow(
              icon: LucideIcons.vibrate,
              title: 'Haptic feedback',
              subtitle: 'Light vibration feedback on screen capture and quick chips.',
              trailing: _EnsembleSwitch(
                value: ctrl.assistantHapticsEnabled,
                onChanged: (v) async {
                  await ctrl.setAssistantHapticsEnabled(v);
                  if (mounted) setState(() {});
                },
              ),
            ),
          ],
        ),
        const SizedBox(height: 18),
        _SettingsSectionLabel(label: 'DEFAULT PROMPT PREFIX'),
        const SizedBox(height: 8),
        _SettingsCard(
          children: [
            Text(
              'Optional instruction prepended to prompts sent from the Assistant overlay.',
              style: TextStyle(
                fontSize: 12,
                height: 1.35,
                color: t.textSecondary,
              ),
            ),
            const SizedBox(height: 10),
            TextField(
              key: const ValueKey('assistant-prompt-prefix-input'),
              controller: _assistantPrefixCtrl,
              minLines: 2,
              maxLines: 4,
              onChanged: (val) {
                final dirty = val.trim() != ctrl.assistantPromptPrefix.trim();
                if (dirty != _assistantPrefixDirty) {
                  setState(() => _assistantPrefixDirty = dirty);
                }
              },
              style: TextStyle(fontSize: 13, color: t.text),
              decoration: InputDecoration(
                isDense: true,
                hintText: 'e.g. Answer concisely in bullet points.',
                hintStyle: TextStyle(fontSize: 12.5, color: t.textMuted),
                filled: true,
                fillColor: t.bg,
                contentPadding: const EdgeInsets.symmetric(
                  horizontal: 12,
                  vertical: 10,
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
                  borderSide: BorderSide(color: t.textSecondary),
                ),
              ),
            ),
            const SizedBox(height: 10),
            Row(
              mainAxisAlignment: MainAxisAlignment.end,
              children: [
                if (_assistantPrefixCtrl.text.trim().isNotEmpty ||
                    ctrl.assistantPromptPrefix.isNotEmpty)
                  Padding(
                    padding: const EdgeInsets.only(right: 8),
                    child: SizedBox(
                      height: 32,
                      child: OutlinedButton(
                        onPressed: () async {
                          _assistantPrefixCtrl.clear();
                          await ctrl.setAssistantPromptPrefix('');
                          if (mounted) {
                            setState(() => _assistantPrefixDirty = false);
                          }
                        },
                        style: OutlinedButton.styleFrom(
                          foregroundColor: t.textSecondary,
                          side: BorderSide(color: t.border),
                          padding: const EdgeInsets.symmetric(horizontal: 12),
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(8),
                          ),
                        ),
                        child: const Text(
                          'Clear',
                          style: TextStyle(
                            fontSize: 12.5,
                            fontWeight: FontWeight.w500,
                          ),
                        ),
                      ),
                    ),
                  ),
                SizedBox(
                  height: 32,
                  child: FilledButton(
                    onPressed: _assistantPrefixDirty
                        ? () async {
                            await ctrl.setAssistantPromptPrefix(
                              _assistantPrefixCtrl.text,
                            );
                            if (mounted) {
                              setState(() => _assistantPrefixDirty = false);
                              ctrl.showToast('Assistant prompt prefix saved.');
                            }
                          }
                        : null,
                    style: FilledButton.styleFrom(
                      backgroundColor: t.text,
                      foregroundColor: t.bg,
                      disabledBackgroundColor: t.surfaceHover,
                      disabledForegroundColor: t.textMuted,
                      padding: const EdgeInsets.symmetric(horizontal: 12),
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(8),
                      ),
                    ),
                    child: const Text(
                      'Save prefix',
                      style: TextStyle(
                        fontSize: 12.5,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ],
        ),
        const SizedBox(height: 18),
        _SettingsSectionLabel(label: 'HOW TO INVOKE & TIPS'),
        const SizedBox(height: 8),
        _SettingsCard(
          children: [
            _AssistantTipRow(
              icon: LucideIcons.smartphone,
              title: 'Corner swipe or power button',
              detail: 'Swipe up diagonally from either bottom corner, or hold the power button depending on your Android gesture settings.',
            ),
            Divider(height: 18, color: t.border),
            _AssistantTipRow(
              icon: LucideIcons.image,
              title: 'Enable screen context',
              detail: 'If screenshot capture says unavailable, turn on "Use screenshot" in Android\'s Digital Assistant app settings.',
            ),
            const SizedBox(height: 12),
            SizedBox(
              height: 32,
              child: OutlinedButton.icon(
                onPressed: _openVoiceInputSettings,
                style: OutlinedButton.styleFrom(
                  foregroundColor: t.text,
                  side: BorderSide(color: t.border),
                  padding: const EdgeInsets.symmetric(horizontal: 12),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(8),
                  ),
                ),
                icon: const Icon(LucideIcons.externalLink, size: 13.5),
                label: const Text(
                  'Open Android Assist settings',
                  style: TextStyle(
                    fontSize: 12.5,
                    fontWeight: FontWeight.w500,
                  ),
                ),
              ),
            ),
          ],
        ),
      ],
    );
  }
}

class _AssistantChecklistRow extends StatelessWidget {
  const _AssistantChecklistRow({
    required this.ok,
    required this.label,
    required this.detail,
  });

  final bool ok;
  final String label;
  final String detail;

  @override
  Widget build(BuildContext context) {
    final t = context.tokens;
    return Row(
      children: [
        Icon(
          ok ? LucideIcons.checkCircle2 : LucideIcons.circle,
          size: 14,
          color: ok ? EnsembleTokens.mint : t.textMuted,
        ),
        const SizedBox(width: 8),
        Expanded(
          child: Text(
            label,
            style: TextStyle(
              fontSize: 12.5,
              fontWeight: FontWeight.w500,
              color: t.text,
            ),
          ),
        ),
        Flexible(
          child: Text(
            detail,
            textAlign: TextAlign.right,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(fontSize: 11.5, color: t.textMuted),
          ),
        ),
      ],
    );
  }
}

class _AssistantTipRow extends StatelessWidget {
  const _AssistantTipRow({
    required this.icon,
    required this.title,
    required this.detail,
  });

  final IconData icon;
  final String title;
  final String detail;

  @override
  Widget build(BuildContext context) {
    final t = context.tokens;
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Icon(icon, size: 15, color: t.textSecondary),
        const SizedBox(width: 10),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                title,
                style: TextStyle(
                  fontSize: 12.5,
                  fontWeight: FontWeight.w600,
                  color: t.text,
                ),
              ),
              const SizedBox(height: 2),
              Text(
                detail,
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
    );
  }
}

class _ShortcutInfo {
  const _ShortcutInfo(this.label, this.description, this.keys);
  final String label;
  final String description;
  final List<String> keys;
}

const List<_ShortcutInfo> _kKeyboardShortcuts = [
  _ShortcutInfo(
    'New chat',
    'Start a fresh conversation and focus the message box (also Ctrl/Cmd+Shift+O)',
    ['Ctrl/Cmd', 'N'],
  ),
  _ShortcutInfo(
    'Search chats',
    'Open the sidebar and jump to chat search',
    ['Ctrl/Cmd', 'K'],
  ),
  _ShortcutInfo(
    'Toggle sidebar',
    'Show or hide the conversation sidebar',
    ['Ctrl/Cmd', 'B'],
  ),
  _ShortcutInfo(
    'Switch chats',
    'Move to the previous or next chat (also Ctrl/Cmd+Shift+[ / ])',
    ['Alt', '↑ / ↓'],
  ),
  _ShortcutInfo(
    'Jump to chat',
    'Open chats 1 through 9 in sidebar order',
    ['Ctrl/Cmd', '1–9'],
  ),
  _ShortcutInfo(
    'Edit last prompt',
    'Open inline editing on your latest message',
    ['Ctrl/Cmd', 'Shift', 'E'],
  ),
  _ShortcutInfo(
    'Edit last prompt (empty)',
    'Press Up arrow when the composer is empty and idle',
    ['↑'],
  ),
  _ShortcutInfo(
    'Focus message box',
    'Move cursor straight into the composer',
    ['Ctrl/Cmd', 'L'],
  ),
  _ShortcutInfo(
    'Paste attachment',
    'Attach an image or file from the clipboard in the composer',
    ['Ctrl/Cmd', 'V'],
  ),
  _ShortcutInfo(
    'Queue while streaming',
    'Queue follow-up while agent is running (Ctrl+Enter)',
    ['Ctrl', 'Enter'],
  ),
  _ShortcutInfo(
    'Open settings',
    'Open the Settings modal',
    ['Ctrl/Cmd', ','],
  ),
  _ShortcutInfo(
    'Keyboard shortcuts',
    'Open Settings scrolled to this shortcuts guide',
    ['Ctrl/Cmd', '/'],
  ),
  _ShortcutInfo(
    'Close or cancel',
    'Dismiss modal, artifact, workspace, sidebar, or stop streaming',
    ['Esc'],
  ),
];

class _UpdatesCard extends StatelessWidget {
  const _UpdatesCard({required this.updater});
  final AppUpdater updater;

  String _formatLastChecked(DateTime? dt) {
    if (dt == null) return 'Never checked';
    final diff = DateTime.now().difference(dt);
    if (diff.inMinutes < 1) return 'Checked just now';
    if (diff.inHours < 1) return 'Checked ${diff.inMinutes}m ago';
    if (diff.inDays < 1) return 'Checked ${diff.inHours}h ago';
    return 'Checked ${diff.inDays}d ago';
  }

  String _statusText(AppUpdateState s) {
    final ver = s.currentVersion.isNotEmpty ? 'v${s.currentVersion}' : 'Current';
    final checked = _formatLastChecked(s.lastCheckedAt);
    final relTag = s.release?.tagName;
    final prefix = s.isRollback ? 'Rollback ' : 'Update ';
    return switch (s.stage) {
      UpdateStage.checking => s.isRollback
          ? '$ver · Finding latest stable release…'
          : '$ver · Checking GitHub Releases…',
      UpdateStage.upToDate => '$ver · Up to date · $checked',
      UpdateStage.available => '$ver · $prefix$relTag available',
      UpdateStage.downloading => s.totalBytes > 0
          ? 'Downloading $relTag… ${(s.progress * 100).round()}%'
          : 'Downloading $relTag…',
      UpdateStage.verifying => 'Verifying $relTag checksum…',
      UpdateStage.readyToInstall => s.isRollback
          ? 'Stable $relTag verified and ready to roll back'
          : '$relTag verified and ready to install',
      UpdateStage.needsPermission =>
        'Allow "Install unknown apps" to install $relTag',
      UpdateStage.installing => s.isRollback
          ? 'Rolling back to $relTag…'
          : 'Installing $relTag…',
      UpdateStage.error => s.errorMessage ?? 'Update check failed',
      UpdateStage.idle => '$ver · $checked',
    };
  }

  @override
  Widget build(BuildContext context) {
    final t = context.tokens;
    return ListenableBuilder(
      listenable: updater,
      builder: (_, _) {
        final s = updater.state;
        final isBusy = s.stage == UpdateStage.checking ||
            s.stage == UpdateStage.downloading ||
            s.stage == UpdateStage.verifying ||
            s.stage == UpdateStage.installing;
        final release = s.release;
        final isReady = s.stage == UpdateStage.readyToInstall;
        final needsPerm = s.stage == UpdateStage.needsPermission;
        final hasAvailableAsset =
            s.stage == UpdateStage.available && s.asset != null;
        final showRollback = s.isOnPrerelease || s.testUpdatesEnabled;

        final btnShape = RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(8),
        );

        return _SettingsCard(
          children: [
            _ResponsiveSettingsRow(
              icon: LucideIcons.circleArrowUp,
              title: 'Automatic updates',
              subtitle:
                  'Automatically check and download updates from GitHub Releases.',
              trailing: _EnsembleSwitch(
                key: const ValueKey('auto-updates-switch'),
                value: s.autoUpdatesEnabled,
                onChanged: (next) =>
                    unawaited(updater.setAutoUpdatesEnabled(next)),
              ),
            ),
            Divider(height: 18, color: t.border),
            _ResponsiveSettingsRow(
              icon: LucideIcons.flaskConical,
              title: 'Test releases',
              subtitle:
                  'Include prerelease test builds published on GitHub Releases.',
              trailing: _EnsembleSwitch(
                key: const ValueKey('test-updates-switch'),
                value: s.testUpdatesEnabled,
                onChanged: (next) =>
                    unawaited(updater.setTestUpdatesEnabled(next)),
              ),
            ),
            Divider(height: 18, color: t.border),
            Row(
              children: [
                Expanded(
                  child: Text(
                    _statusText(s),
                    style: TextStyle(
                      fontSize: 12,
                      color: s.stage == UpdateStage.error
                          ? const Color(0xFFFB7185)
                          : isReady
                              ? EnsembleTokens.mint
                              : needsPerm
                                  ? const Color(0xFFF59E0B)
                                  : t.textSecondary,
                    ),
                  ),
                ),
                if (s.isOnPrerelease) ...[
                  const SizedBox(width: 8),
                  const _SettingsShareBadge(
                    label: 'Test build',
                    tint: Color(0xFFF59E0B),
                  ),
                ],
              ],
            ),
            if (s.stage == UpdateStage.downloading ||
                s.stage == UpdateStage.verifying ||
                s.stage == UpdateStage.installing) ...[
              const SizedBox(height: 8),
              ClipRRect(
                borderRadius: BorderRadius.circular(999),
                child: LinearProgressIndicator(
                  minHeight: 3,
                  value: s.stage == UpdateStage.downloading && s.totalBytes > 0
                      ? s.progress
                      : null,
                  backgroundColor: t.surfaceHover,
                  valueColor:
                      const AlwaysStoppedAnimation<Color>(EnsembleTokens.cyan),
                ),
              ),
            ],
            const SizedBox(height: 10),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                SizedBox(
                  height: 32,
                  child: OutlinedButton(
                    style: OutlinedButton.styleFrom(
                      shape: btnShape,
                      padding: const EdgeInsets.symmetric(horizontal: 12),
                      minimumSize: Size.zero,
                    ),
                    onPressed: isBusy
                        ? null
                        : () =>
                            unawaited(updater.checkForUpdates(manual: true)),
                    child: Text(
                      s.stage == UpdateStage.checking
                          ? 'Checking…'
                          : 'Check now',
                      style: TextStyle(fontSize: 12.5, color: t.text),
                    ),
                  ),
                ),
                if (showRollback)
                  SizedBox(
                    height: 32,
                    child: OutlinedButton.icon(
                      key: const ValueKey('rollback-stable-button'),
                      style: OutlinedButton.styleFrom(
                        shape: btnShape,
                        padding: const EdgeInsets.symmetric(horizontal: 12),
                        minimumSize: Size.zero,
                        side: const BorderSide(color: Color(0x4DF59E0B)),
                      ),
                      onPressed: isBusy
                          ? null
                          : () => unawaited(updater.rollbackToStable()),
                      icon: const Icon(
                        LucideIcons.rotateCcw,
                        size: 13.5,
                        color: Color(0xFFF59E0B),
                      ),
                      label: Text(
                        'Roll back to stable',
                        style: TextStyle(fontSize: 12.5, color: t.text),
                      ),
                    ),
                  ),
                if (isReady)
                  SizedBox(
                    height: 32,
                    child: FilledButton(
                      style: FilledButton.styleFrom(
                        backgroundColor: EnsembleTokens.mint,
                        foregroundColor: EnsembleTokens.ink,
                        shape: btnShape,
                        padding: const EdgeInsets.symmetric(horizontal: 12),
                        minimumSize: Size.zero,
                      ),
                      onPressed: () =>
                          unawaited(updater.installDownloadedUpdate()),
                      child: const Text(
                        'Install & Restart',
                        style: TextStyle(fontSize: 12.5),
                      ),
                    ),
                  )
                else if (needsPerm) ...[
                  SizedBox(
                    height: 32,
                    child: FilledButton(
                      style: FilledButton.styleFrom(
                        backgroundColor: const Color(0xFFF59E0B),
                        foregroundColor: EnsembleTokens.ink,
                        shape: btnShape,
                        padding: const EdgeInsets.symmetric(horizontal: 12),
                        minimumSize: Size.zero,
                      ),
                      onPressed: () =>
                          unawaited(updater.openInstallPermissionSettings()),
                      child: const Text(
                        'Allow installs',
                        style: TextStyle(fontSize: 12.5),
                      ),
                    ),
                  ),
                  SizedBox(
                    height: 32,
                    child: OutlinedButton(
                      style: OutlinedButton.styleFrom(
                        shape: btnShape,
                        padding: const EdgeInsets.symmetric(horizontal: 12),
                        minimumSize: Size.zero,
                      ),
                      onPressed: () =>
                          unawaited(updater.installDownloadedUpdate()),
                      child: Text(
                        'Retry install',
                        style: TextStyle(fontSize: 12.5, color: t.text),
                      ),
                    ),
                  ),
                ] else if (hasAvailableAsset)
                  SizedBox(
                    height: 32,
                    child: FilledButton(
                      style: FilledButton.styleFrom(
                        backgroundColor: EnsembleTokens.cyan,
                        foregroundColor: EnsembleTokens.ink,
                        shape: btnShape,
                        padding: const EdgeInsets.symmetric(horizontal: 12),
                        minimumSize: Size.zero,
                      ),
                      onPressed: () => unawaited(
                        updater.downloadUpdate(autoInstallAfter: true),
                      ),
                      child: const Text(
                        'Download & Install',
                        style: TextStyle(fontSize: 12.5),
                      ),
                    ),
                  ),
                if (release != null)
                  SizedBox(
                    height: 32,
                    child: OutlinedButton(
                      style: OutlinedButton.styleFrom(
                        shape: btnShape,
                        padding: const EdgeInsets.symmetric(horizontal: 12),
                        minimumSize: Size.zero,
                      ),
                      onPressed: () {
                        final uri = Uri.tryParse(release.htmlUrl);
                        if (uri != null) {
                          unawaited(
                            launchUrl(
                              uri,
                              mode: LaunchMode.externalApplication,
                            ),
                          );
                        }
                      },
                      child: Text(
                        'Release notes',
                        style: TextStyle(fontSize: 12.5, color: t.text),
                      ),
                    ),
                  ),
              ],
            ),
          ],
        );
      },
    );
  }
}

class _DiagnosticsCard extends StatelessWidget {
  const _DiagnosticsCard();

  Future<void> _copy(BuildContext context, String text) async {
    await Clipboard.setData(ClipboardData(text: text));
  }

  Future<void> _openFolder(String path) async {
    try {
      if (await launchUrl(Uri.directory(path))) return;
      AppLogger.instance.warn('Could not open log folder');
    } catch (e) {
      AppLogger.instance.warn(
        'Could not open log folder: ${AppLogger.describeError(e)}',
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final t = context.tokens;
    final path = AppLogger.instance.directoryPath;
    // Android keeps app storage private, so there is no folder to open there.
    final canOpen = Platform.isLinux || Platform.isWindows || Platform.isMacOS;
    return _SettingsCard(
      children: [
        _SettingsRow(
          icon: LucideIcons.fileText,
          title: 'Log files',
          subtitle: path ?? 'Log files are unavailable on this device',
          trailing: const SizedBox.shrink(),
        ),
        const SizedBox(height: 10),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            if (path != null && canOpen)
              OutlinedButton(
                onPressed: () => _openFolder(path),
                child: Text('Open folder', style: TextStyle(color: t.text)),
              ),
            if (path != null)
              OutlinedButton(
                onPressed: () => _copy(context, path),
                child: Text('Copy path', style: TextStyle(color: t.text)),
              ),
            OutlinedButton(
              onPressed: () async {
                final logs = await AppLogger.instance.readAll();
                if (context.mounted) await _copy(context, logs);
              },
              child: Text('Copy logs', style: TextStyle(color: t.text)),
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

/// Settings row that stacks its trailing control below on narrow viewports.
class _ResponsiveSettingsRow extends StatelessWidget {
  const _ResponsiveSettingsRow({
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
    return LayoutBuilder(
      builder: (_, constraints) {
        if (constraints.maxWidth < 380) {
          return Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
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
                ],
              ),
              const SizedBox(height: 10),
              Align(alignment: Alignment.centerRight, child: trailing),
            ],
          );
        }
        return _SettingsRow(
          icon: icon,
          title: title,
          subtitle: subtitle,
          trailing: trailing,
        );
      },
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
    super.key,
    required this.value,
    required this.onChanged,
  });

  final bool value;
  final ValueChanged<bool>? onChanged;

  @override
  Widget build(BuildContext context) =>
      SpringSwitch(value: value, onChanged: onChanged);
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

class _SingleLineSlidingTabBar extends StatefulWidget {
  const _SingleLineSlidingTabBar({
    required this.tabs,
    required this.activeIndex,
    required this.maxWidth,
    required this.tokens,
    required this.onSelect,
  });

  final List<({String label, IconData icon})> tabs;
  final int activeIndex;
  final double maxWidth;
  final EnsembleTokens tokens;
  final ValueChanged<int> onSelect;

  @override
  State<_SingleLineSlidingTabBar> createState() =>
      _SingleLineSlidingTabBarState();
}

class _SingleLineSlidingTabBarState extends State<_SingleLineSlidingTabBar>
    with TickerProviderStateMixin {
  final ScrollController _scrollCtrl = ScrollController();
  late final AnimationController _leftCtrl;
  late final AnimationController _widthCtrl;
  bool _initialized = false;
  List<double> _cachedWidths = const [];
  List<double> _cachedLefts = const [];

  @override
  void initState() {
    super.initState();
    _leftCtrl = AnimationController.unbounded(vsync: this, value: 0.0);
    _widthCtrl = AnimationController.unbounded(vsync: this, value: 0.0);
  }

  @override
  void didUpdateWidget(covariant _SingleLineSlidingTabBar oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.activeIndex != widget.activeIndex ||
        oldWidget.tabs.length != widget.tabs.length) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        _animateIndicatorToActive();
        _ensureActiveVisible();
      });
    }
  }

  @override
  void dispose() {
    _scrollCtrl.dispose();
    _leftCtrl.dispose();
    _widthCtrl.dispose();
    super.dispose();
  }

  void _animateIndicatorToActive() {
    if (_cachedWidths.isEmpty) return;
    final idx = widget.activeIndex.clamp(0, _cachedWidths.length - 1);
    final targetLeft = _cachedLefts[idx];
    final targetWidth = _cachedWidths[idx];
    if (!_initialized) {
      _initialized = true;
      _leftCtrl.value = targetLeft;
      _widthCtrl.value = targetWidth;
      return;
    }
    _leftCtrl.animateSpringTo(targetLeft, spring: EnsembleSprings.pill);
    _widthCtrl.animateSpringTo(targetWidth, spring: EnsembleSprings.pill);
  }

  void _ensureActiveVisible() {
    if (!_scrollCtrl.hasClients || _cachedWidths.isEmpty) return;
    final idx = widget.activeIndex.clamp(0, _cachedWidths.length - 1);
    final tabLeft = _cachedLefts[idx];
    final tabRight = tabLeft + _cachedWidths[idx];
    final vp = _scrollCtrl.position.viewportDimension;
    final current = _scrollCtrl.offset;
    double? target;
    if (tabLeft < current) {
      target = tabLeft;
    } else if (tabRight > current + vp) {
      target = tabRight - vp;
    }
    if (target != null) {
      _scrollCtrl.animateTo(
        target.clamp(0.0, _scrollCtrl.position.maxScrollExtent),
        duration: const Duration(milliseconds: 220),
        curve: EnsembleSprings.appleEase,
      );
    }
  }

  List<double> _measureTabWidths(BuildContext context, bool compact) {
    final textScaler = MediaQuery.textScalerOf(context);
    final direction = Directionality.of(context);
    final fontSize = compact ? 11.0 : 11.5;
    final iconSize = compact ? 12.0 : 13.0;
    final iconGap = compact ? 3.5 : 4.0;
    final hPad = compact ? 7.0 : 10.0;
    final style = DefaultTextStyle.of(context).style.copyWith(
      fontSize: fontSize,
      height: 1.0,
      fontWeight: FontWeight.w600,
    );

    final widths = <double>[];
    for (final tab in widget.tabs) {
      final tp = TextPainter(
        text: TextSpan(text: tab.label, style: style),
        maxLines: 1,
        textDirection: direction,
        textScaler: textScaler,
      )..layout();
      widths.add(tp.width.ceilToDouble() + iconSize + iconGap + hPad * 2 + 2.0);
      tp.dispose();
    }
    return widths;
  }

  @override
  Widget build(BuildContext context) {
    final t = widget.tokens;
    final compact = widget.maxWidth < 460;
    final fontSize = compact ? 11.0 : 11.5;
    final iconSize = compact ? 12.0 : 13.0;
    final iconGap = compact ? 3.5 : 4.0;

    var widths = _measureTabWidths(context, compact);
    var totalW = widths.fold<double>(0.0, (a, b) => a + b);

    // If all tabs fit cleanly on a single line within maxWidth, distribute any
    // extra horizontal space evenly so the segmented bar feels balanced.
    final fitsWithoutScroll = totalW <= widget.maxWidth;
    if (fitsWithoutScroll && widths.isNotEmpty) {
      final extraPerTab = (widget.maxWidth - totalW) / widths.length;
      widths = [for (final w in widths) w + extraPerTab];
      totalW = widget.maxWidth;
    }

    final lefts = <double>[];
    var cursor = 0.0;
    for (final w in widths) {
      lefts.add(cursor);
      cursor += w;
    }

    final idx = widget.activeIndex.clamp(0, widths.length - 1);
    final layoutChanged = _cachedWidths.length != widths.length ||
        !listEquals(_cachedWidths, widths);
    _cachedWidths = widths;
    _cachedLefts = lefts;

    if (!_initialized || layoutChanged) {
      _initialized = true;
      _leftCtrl.value = lefts[idx];
      _widthCtrl.value = widths[idx];
    }

    final bar = SizedBox(
      width: totalW,
      height: 32,
      child: Stack(
        children: [
          AnimatedBuilder(
            animation: Listenable.merge([_leftCtrl, _widthCtrl]),
            builder: (_, child) => Positioned(
              left: _leftCtrl.value,
              top: 0,
              bottom: 0,
              width: _widthCtrl.value.clamp(0.0, totalW),
              child: child!,
            ),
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
          Row(
            children: [
              for (var i = 0; i < widget.tabs.length; i++)
                SizedBox(
                  width: widths[i],
                  height: 32,
                  child: MouseRegion(
                    cursor: SystemMouseCursors.click,
                    child: GestureDetector(
                      behavior: HitTestBehavior.opaque,
                      onTap: () => widget.onSelect(i),
                      child: Center(
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          crossAxisAlignment: CrossAxisAlignment.center,
                          children: [
                            Icon(
                              widget.tabs[i].icon,
                              size: iconSize,
                              color: idx == i ? t.text : t.textSecondary,
                            ),
                            SizedBox(width: iconGap),
                            Text(
                              widget.tabs[i].label,
                              maxLines: 1,
                              softWrap: false,
                              style: TextStyle(
                                fontSize: fontSize,
                                height: 1.0,
                                fontWeight: idx == i
                                    ? FontWeight.w600
                                    : FontWeight.w500,
                                color: idx == i ? t.text : t.textSecondary,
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
        ],
      ),
    );

    if (fitsWithoutScroll) return bar;

    return SingleChildScrollView(
      key: const ValueKey('settings-mobile-tabs-scroll'),
      controller: _scrollCtrl,
      scrollDirection: Axis.horizontal,
      physics: const FluidClampingScrollPhysics(),
      child: bar,
    );
  }
}
