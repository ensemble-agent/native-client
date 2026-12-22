import 'dart:async';
import 'dart:math';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show ScrollDirection;
import 'package:flutter/services.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import '../models/ensemble_types.dart';
import '../state/app_controller.dart';
import '../theme/ensemble_theme.dart';
import '../widgets/artifact_viewer.dart';
import '../widgets/composer.dart';
import '../widgets/container_progress_banner.dart';
import '../widgets/device_activity_log.dart';
import '../widgets/device_approval_dialog.dart';
import '../widgets/device_control_banner.dart';
import '../services/audio_route_service.dart';
import '../widgets/live_call_banner.dart';
import '../widgets/message_item.dart';
import '../widgets/model_picker.dart';
import '../widgets/settings_modal.dart';
import '../widgets/share_dialog.dart';
import '../widgets/sidebar.dart';
import '../widgets/smooth_scroll.dart';
import '../widgets/spring_animations.dart';
import '../widgets/workspace_panel.dart';

class WorkspaceScreen extends StatefulWidget {
  const WorkspaceScreen({super.key, required this.controller});
  final AppController controller;

  @override
  State<WorkspaceScreen> createState() => _WorkspaceScreenState();
}

class _WorkspaceScreenState extends State<WorkspaceScreen>
    with TickerProviderStateMixin, WidgetsBindingObserver {
  bool _sidebarOpen = true;
  bool _workspaceOpen = false;
  bool _didInitLayout = false;
  bool _showScrollToBottom = false;
  bool _shouldAutoScroll = true;
  final SmoothScrollController _scrollCtrl = SmoothScrollController();
  final FocusNode _composerFocusNode = FocusNode();
  int _sidebarSearchNonce = 0;
  String? _pendingEditMessageId;
  int _editRequestNonce = 0;

  late final AnimationController _assistantRevealCtrl;
  late final AnimationController _drawerCtrl;
  late final AnimationController _workspaceCtrl;
  late final AnimationController _artifactCtrl;
  late final AnimationController _composerDockCtrl;
  late final AnimationController _messageRevealCtrl;
  ArtifactItem? _lastArtifact;
  int _lastLaunchNonce = 0;
  WorkspaceFileRequest? _workspaceFileRequest;
  int _workspaceFileNonce = 0;

  final Set<String> _playedEntranceIds = <String>{};
  String _lastAutoScrollConvId = '';
  int _lastAutoScrollMsgCount = 0;
  ChatMessage? _lastAutoScrollLastMsg;
  bool _autoScrollScheduled = false;
  bool _lastIsEmpty = true;
  double _lastScrollPixels = 0.0;
  bool _approvalDialogOpen = false;
  bool _approvalDialogScheduled = false;
  bool _approvalDialogPopping = false;
  bool _shareDeviceArmedForNewChat = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _scrollCtrl.addListener(_onScroll);
    _lastIsEmpty = ctrl.messages.isEmpty;
    _lastAutoScrollConvId = ctrl.activeConversationId;
    _lastAutoScrollMsgCount = ctrl.messages.length;
    _lastAutoScrollLastMsg = ctrl.messages.isEmpty ? null : ctrl.messages.last;
    _assistantRevealCtrl = AnimationController.unbounded(
      vsync: this,
      value: 1.0,
    );
    _drawerCtrl = AnimationController.unbounded(
      vsync: this,
      value: 0.0,
    );
    _workspaceCtrl = AnimationController.unbounded(
      vsync: this,
      value: 0.0,
    );
    _artifactCtrl = AnimationController.unbounded(
      vsync: this,
      value: 0.0,
    );
    _composerDockCtrl = AnimationController.unbounded(
      vsync: this,
      value: _lastIsEmpty ? 0.0 : 1.0,
    );
    _messageRevealCtrl = AnimationController.unbounded(
      vsync: this,
      value: _lastIsEmpty ? 0.0 : 1.0,
    );
    ctrl.assistantListenable.addListener(_onAssistantChanged);
    ctrl.conversationsListenable.addListener(_onConversationsChanged);
    ctrl.artifactsListenable.addListener(_onArtifactsChanged);
    ctrl.messagesListenable.addListener(_onMessagesChanged);
    ctrl.deviceControl.addListener(_onDeviceControlChanged);
    _onDeviceControlChanged();
  }

  AppController get ctrl => widget.controller;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (!_didInitLayout) {
      _didInitLayout = true;
      final isDesktop = MediaQuery.sizeOf(context).width >= 768;
      _sidebarOpen = isDesktop;
      _drawerCtrl.value = isDesktop ? 1.0 : 0.0;
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    widget.controller.setAppInBackground(state != AppLifecycleState.resumed);
    if (state == AppLifecycleState.resumed) {
      widget.controller.syncFromBackground(quiet: true);
    }
  }

  void _setSidebarOpen(bool open, {double? flingVelocity}) {
    if (_sidebarOpen != open) {
      setState(() {
        _sidebarOpen = open;
        if (!open) {
          _sidebarSearchNonce = 0;
        }
      });
    }
    final screenW = MediaQuery.sizeOf(context).width;
    final drawerW =
        max(1.0, min(max(ctrl.sidebarWidth, 280.0), screenW * 0.84));
    final normalizedVel = flingVelocity != null ? flingVelocity / drawerW : null;
    _drawerCtrl.animateSpringTo(
      open ? 1.0 : 0.0,
      spring: EnsembleSprings.drawer,
      velocity: normalizedVel,
    );
  }

  void _setWorkspaceOpen(bool open) {
    if (_workspaceOpen != open) {
      setState(() => _workspaceOpen = open);
    }
    _workspaceCtrl.animateSpringTo(
      open ? 1.0 : 0.0,
      spring: EnsembleSprings.sheet,
    );
  }

  void _onAssistantChanged() {
    if (ctrl.assistantLaunchNonce != _lastLaunchNonce) {
      _lastLaunchNonce = ctrl.assistantLaunchNonce;
      _setWorkspaceOpen(false);
      _assistantRevealCtrl.value = 0.0;
      _assistantRevealCtrl.animateSpringTo(1.0, spring: EnsembleSprings.ui);
    }
  }

  void _onConversationsChanged() {
    final activeConvId = ctrl.activeConversationId;
    if (activeConvId.isEmpty && _workspaceOpen) {
      _setWorkspaceOpen(false);
    }
    if (activeConvId.isNotEmpty && _shareDeviceArmedForNewChat) {
      _shareDeviceArmedForNewChat = false;
      final dc = ctrl.deviceControl;
      if (dc.settings.enabled && dc.registrationError != 'disabled_by_admin') {
        unawaited(dc.setAttached(activeConvId, true));
      }
    }
  }

  void _onArtifactsChanged() {
    final activeArt = ctrl.activeArtifact;
    if (activeArt != null) {
      if (_workspaceOpen) {
        _setWorkspaceOpen(false);
      }
      _lastArtifact = activeArt;
      if (_artifactCtrl.value < 1.0) {
        _artifactCtrl.animateSpringTo(1.0, spring: EnsembleSprings.sheet);
      }
    } else if (_artifactCtrl.value > 0.0) {
      _artifactCtrl
          .animateSpringTo(0.0, spring: EnsembleSprings.sheet)
          .whenCompleteOrCancel(() {
        if (mounted &&
            widget.controller.activeArtifact == null &&
            _artifactCtrl.value <= 0.001) {
          setState(() => _lastArtifact = null);
        }
      });
    }
  }

  void _onMessagesChanged() {
    final convId = ctrl.activeConversationId;
    final msgs = ctrl.messages;
    final convChanged = convId != _lastAutoScrollConvId;
    final nowEmpty = msgs.isEmpty;
    final becameNonEmpty = _lastIsEmpty && !nowEmpty;

    if (convChanged) {
      _lastAutoScrollConvId = convId;
      _shouldAutoScroll = true;
      _playedEntranceIds.clear();
      if (_showScrollToBottom) {
        setState(() => _showScrollToBottom = false);
      }
    }

    if (nowEmpty != _lastIsEmpty) {
      _lastIsEmpty = nowEmpty;
      _composerDockCtrl.animateSpringTo(
        nowEmpty ? 0.0 : 1.0,
        spring: EnsembleSprings.ui,
      );
    }

    if ((convChanged || becameNonEmpty) && !nowEmpty) {
      // Bottom-anchored ListView (reverse: true): offset 0.0 is the bottom.
      // Reset synchronously before the new history lays out so Frame 1 paints
      // from the bottom with the entrance reveal starting at 0.0 (no flash/jump).
      if (_scrollCtrl.hasClients && _scrollCtrl.offset != 0.0) {
        _scrollCtrl.jumpTo(0.0);
      }
      _lastScrollPixels = 0.0;
      _shouldAutoScroll = true;
      if (_showScrollToBottom) {
        setState(() => _showScrollToBottom = false);
      }
      _messageRevealCtrl.stop();
      _messageRevealCtrl.value = 0.0;
      _messageRevealCtrl.animateSpringTo(1.0, spring: EnsembleSprings.ui);
    }

    final lastMsg = msgs.isEmpty ? null : msgs.last;
    final changed = convChanged ||
        msgs.length != _lastAutoScrollMsgCount ||
        !identical(lastMsg, _lastAutoScrollLastMsg);
    if (!changed) return;

    final appendedNew = !convChanged && msgs.length > _lastAutoScrollMsgCount;
    _lastAutoScrollMsgCount = msgs.length;
    _lastAutoScrollLastMsg = lastMsg;

    if (!convChanged &&
        _shouldAutoScroll &&
        !_autoScrollScheduled &&
        msgs.isNotEmpty) {
      _autoScrollScheduled = true;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        _autoScrollScheduled = false;
        if (!mounted || !_scrollCtrl.hasClients || !_shouldAutoScroll) return;
        if (_scrollCtrl.isWheelScrolling) return;
        final pos = _scrollCtrl.position;
        if (pos.pixels > 0.0 && _scrollCtrl.effectivePixels <= 80.0) {
          if (appendedNew) {
            _scrollCtrl.animateTo(
              0.0,
              duration: const Duration(milliseconds: 220),
              curve: EnsembleSprings.appleEase,
            );
          } else {
            _scrollCtrl.jumpTo(0.0);
          }
        }
      });
    }
  }

  void _onScroll() {
    if (!_scrollCtrl.hasClients) return;
    final pos = _scrollCtrl.position;
    final wheelTarget = _scrollCtrl.activeWheelTarget;
    final movingAwayFromBottom =
        pos.userScrollDirection == ScrollDirection.reverse ||
        (wheelTarget != null && wheelTarget > _lastScrollPixels + 0.5) ||
        pos.pixels > _lastScrollPixels + 0.5;
    _lastScrollPixels = pos.pixels;

    if (movingAwayFromBottom) {
      _shouldAutoScroll = false;
    } else if (pos.pixels <= 2.0) {
      _shouldAutoScroll = true;
    } else if (pos.userScrollDirection == ScrollDirection.forward &&
        _scrollCtrl.effectivePixels <= 80.0) {
      _shouldAutoScroll = true;
    }

    final show = pos.pixels > 80 && pos.maxScrollExtent > 120;
    if (show != _showScrollToBottom) {
      setState(() => _showScrollToBottom = show);
    }
  }

  void _scrollToBottom() {
    if (!_scrollCtrl.hasClients) return;
    _shouldAutoScroll = true;
    setState(() => _showScrollToBottom = false);
    _scrollCtrl.animateTo(
      0.0,
      duration: const Duration(milliseconds: 280),
      curve: EnsembleSprings.appleEase,
    );
  }

  void _openWorkspaceFile(String path, {int? line}) {
    if (widget.controller.activeConversationId.isEmpty) return;
    setState(() {
      _workspaceFileRequest = WorkspaceFileRequest(
        path: path,
        line: line,
        nonce: ++_workspaceFileNonce,
      );
    });
    _setWorkspaceOpen(true);
  }

  void _openSettings({bool scrollToShortcuts = false}) {
    final isMobile = MediaQuery.sizeOf(context).width < 640;
    showGeneralDialog<void>(
      context: context,
      barrierDismissible: true,
      barrierLabel: 'Settings',
      barrierColor: Colors.black54,
      transitionDuration: const Duration(milliseconds: 220),
      transitionBuilder: ensembleDialogTransitionBuilder(
        alignment: isMobile ? Alignment.bottomCenter : Alignment.center,
        initialScale: isMobile ? 0.98 : 0.96,
        offsetY: isMobile ? 24.0 : 8.0,
      ),
      pageBuilder: (_, _, _) => isMobile
          ? SettingsModal(
              controller: widget.controller,
              initialScrollToShortcuts: scrollToShortcuts,
            )
          : Center(
              child: SettingsModal(
                controller: widget.controller,
                initialScrollToShortcuts: scrollToShortcuts,
              ),
            ),
    );
  }

  void _startNewChatAndFocus() {
    _shareDeviceArmedForNewChat = false;
    _setWorkspaceOpen(false);
    final isDesktop = MediaQuery.sizeOf(context).width >= 768;
    if (!isDesktop && _sidebarOpen) {
      _setSidebarOpen(false);
    }
    ctrl.startNewChat();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _composerFocusNode.requestFocus();
    });
  }

  void _focusComposer() {
    final isDesktop = MediaQuery.sizeOf(context).width >= 768;
    if (!isDesktop && _sidebarOpen) {
      _setSidebarOpen(false);
    }
    if (!isDesktop && _workspaceOpen) {
      _setWorkspaceOpen(false);
    }
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _composerFocusNode.requestFocus();
    });
  }

  void _focusSidebarSearch() {
    if (!_sidebarOpen) {
      _setSidebarOpen(true);
    }
    setState(() => _sidebarSearchNonce++);
  }

  void _switchChatByDelta(int delta) {
    final ordered = orderedSidebarConversations(ctrl.conversations);
    if (ordered.isEmpty) return;
    final currentIdx =
        ordered.indexWhere((c) => c.id == ctrl.activeConversationId);
    final int nextIdx;
    if (currentIdx < 0) {
      nextIdx = delta >= 0 ? 0 : ordered.length - 1;
    } else {
      nextIdx = (currentIdx + delta).clamp(0, ordered.length - 1);
    }
    final target = ordered[nextIdx];
    if (target.id == ctrl.activeConversationId) return;
    _shareDeviceArmedForNewChat = false;
    _setWorkspaceOpen(false);
    ctrl.openConversation(target.id);
  }

  void _switchChatByIndex(int index) {
    final ordered = orderedSidebarConversations(ctrl.conversations);
    if (index < 0 || index >= ordered.length) return;
    final target = ordered[index];
    if (target.id == ctrl.activeConversationId) return;
    _shareDeviceArmedForNewChat = false;
    _setWorkspaceOpen(false);
    ctrl.openConversation(target.id);
  }

  void _editLastUserMessage() {
    final msgs = ctrl.messages;
    ChatMessage? lastUser;
    var lastUserIdx = -1;
    for (var i = msgs.length - 1; i >= 0; i--) {
      if (msgs[i].role == 'user') {
        lastUser = msgs[i];
        lastUserIdx = i;
        break;
      }
    }
    if (lastUser == null) return;
    if (lastUserIdx >= msgs.length - 2 && _scrollCtrl.hasClients) {
      _scrollToBottom();
    }
    setState(() {
      _pendingEditMessageId = lastUser!.id;
      _editRequestNonce++;
    });
  }

  bool _handleEscapeShortcut() {
    final isDesktop = MediaQuery.sizeOf(context).width >= 768;
    if (ctrl.activeArtifact != null) {
      ctrl.closeArtifact();
      return true;
    }
    if (_workspaceOpen) {
      _setWorkspaceOpen(false);
      return true;
    }
    if (!isDesktop && _sidebarOpen) {
      _setSidebarOpen(false);
      return true;
    }
    if (ctrl.isStreaming) {
      ctrl.cancelTurn();
      return true;
    }
    return false;
  }

  KeyEventResult _handleWorkspaceKeyEvent(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent) return KeyEventResult.ignored;
    final route = ModalRoute.of(context);
    if (route != null && !route.isCurrent) return KeyEventResult.ignored;

    final hw = HardwareKeyboard.instance;
    final key = event.logicalKey;
    final isMac = defaultTargetPlatform == TargetPlatform.macOS;
    final hasPrimary = isMac
        ? (hw.isMetaPressed && !hw.isControlPressed && !hw.isAltPressed)
        : (hw.isControlPressed && !hw.isMetaPressed && !hw.isAltPressed);
    final hasShift = hw.isShiftPressed;
    final hasAltOnly =
        hw.isAltPressed && !hw.isControlPressed && !hw.isMetaPressed && !hasShift;
    final noMods = !hw.isControlPressed &&
        !hw.isMetaPressed &&
        !hw.isAltPressed &&
        !hasShift;

    // Escape: close artifact/workspace/mobile sidebar or cancel active turn.
    if (noMods && key == LogicalKeyboardKey.escape) {
      return _handleEscapeShortcut()
          ? KeyEventResult.handled
          : KeyEventResult.ignored;
    }

    // Alt+Up / Alt+Down: switch previous / next chat.
    if (hasAltOnly && key == LogicalKeyboardKey.arrowUp) {
      _switchChatByDelta(-1);
      return KeyEventResult.handled;
    }
    if (hasAltOnly && key == LogicalKeyboardKey.arrowDown) {
      _switchChatByDelta(1);
      return KeyEventResult.handled;
    }

    if (!hasPrimary) return KeyEventResult.ignored;

    // Primary+Shift shortcuts
    if (hasShift) {
      if (key == LogicalKeyboardKey.keyO) {
        _startNewChatAndFocus();
        return KeyEventResult.handled;
      }
      if (key == LogicalKeyboardKey.keyE) {
        _editLastUserMessage();
        return KeyEventResult.handled;
      }
      if (key == LogicalKeyboardKey.bracketLeft ||
          key == LogicalKeyboardKey.braceLeft) {
        _switchChatByDelta(-1);
        return KeyEventResult.handled;
      }
      if (key == LogicalKeyboardKey.bracketRight ||
          key == LogicalKeyboardKey.braceRight) {
        _switchChatByDelta(1);
        return KeyEventResult.handled;
      }
      return KeyEventResult.ignored;
    }

    // Primary-only shortcuts (do not conflict with text editing / selection)
    if (key == LogicalKeyboardKey.keyN) {
      _startNewChatAndFocus();
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.keyB) {
      _setSidebarOpen(!_sidebarOpen);
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.keyK) {
      _focusSidebarSearch();
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.keyL) {
      _focusComposer();
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.comma) {
      _openSettings();
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.slash) {
      _openSettings(scrollToShortcuts: true);
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.braceLeft) {
      _switchChatByDelta(-1);
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.braceRight) {
      _switchChatByDelta(1);
      return KeyEventResult.handled;
    }

    const digitKeys = <LogicalKeyboardKey>[
      LogicalKeyboardKey.digit1,
      LogicalKeyboardKey.digit2,
      LogicalKeyboardKey.digit3,
      LogicalKeyboardKey.digit4,
      LogicalKeyboardKey.digit5,
      LogicalKeyboardKey.digit6,
      LogicalKeyboardKey.digit7,
      LogicalKeyboardKey.digit8,
      LogicalKeyboardKey.digit9,
    ];
    final digitIdx = digitKeys.indexOf(key);
    if (digitIdx >= 0) {
      _switchChatByIndex(digitIdx);
      return KeyEventResult.handled;
    }

    return KeyEventResult.ignored;
  }

  void _onDeviceControlChanged() {
    if (!mounted) return;
    final dc = ctrl.deviceControl;
    if (_shareDeviceArmedForNewChat &&
        (!dc.settings.enabled || dc.registrationError == 'disabled_by_admin')) {
      setState(() => _shareDeviceArmedForNewChat = false);
    }
    if (dc.pendingApprovals.isNotEmpty &&
        !_approvalDialogOpen &&
        !_approvalDialogScheduled) {
      _approvalDialogScheduled = true;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        _approvalDialogScheduled = false;
        if (!mounted) return;
        _presentPendingApprovalQueue();
      });
    }
  }

  void _presentPendingApprovalQueue() {
    final dc = ctrl.deviceControl;
    if (_approvalDialogOpen || dc.pendingApprovals.isEmpty) return;
    _approvalDialogOpen = true;
    _approvalDialogPopping = false;

    showGeneralDialog<void>(
      context: context,
      barrierDismissible: false,
      barrierLabel: 'Device action approval',
      barrierColor: Colors.black54,
      transitionDuration: const Duration(milliseconds: 200),
      transitionBuilder: ensembleDialogTransitionBuilder(
        alignment: Alignment.center,
        initialScale: 0.96,
        offsetY: 8.0,
      ),
      pageBuilder: (dialogCtx, _, _) => ListenableBuilder(
        listenable: dc,
        builder: (_, _) {
          final queue = dc.pendingApprovals;
          if (queue.isEmpty) {
            if (!_approvalDialogPopping) {
              _approvalDialogPopping = true;
              WidgetsBinding.instance.addPostFrameCallback((_) {
                final nav = Navigator.maybeOf(dialogCtx);
                if (nav != null && nav.canPop()) {
                  nav.pop();
                }
              });
            }
            return const SizedBox.shrink();
          }
          final current = queue.first;
          String? fallbackTitle;
          for (final conv in ctrl.conversations) {
            if (conv.id == current.conversationId) {
              fallbackTitle = conv.title;
              break;
            }
          }
          return Center(
            child: DeviceApprovalDialog(
              key: ValueKey(current.id),
              approval: current,
              fallbackConversationTitle: fallbackTitle,
              queueLength: queue.length,
              onResolve: (decision) => dc.resolveApproval(current.id, decision),
            ),
          );
        },
      ),
    ).whenComplete(() {
      _approvalDialogOpen = false;
      _approvalDialogPopping = false;
      if (mounted && ctrl.deviceControl.pendingApprovals.isNotEmpty) {
        _onDeviceControlChanged();
      }
    });
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    ctrl.assistantListenable.removeListener(_onAssistantChanged);
    ctrl.conversationsListenable.removeListener(_onConversationsChanged);
    ctrl.artifactsListenable.removeListener(_onArtifactsChanged);
    ctrl.messagesListenable.removeListener(_onMessagesChanged);
    ctrl.deviceControl.removeListener(_onDeviceControlChanged);
    _scrollCtrl.removeListener(_onScroll);
    _scrollCtrl.dispose();
    _composerFocusNode.dispose();
    _assistantRevealCtrl.dispose();
    _drawerCtrl.dispose();
    _workspaceCtrl.dispose();
    _artifactCtrl.dispose();
    _composerDockCtrl.dispose();
    _messageRevealCtrl.dispose();
    super.dispose();
  }

  Future<void> _confirmDeleteConversation(Conversation conv) async {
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
          'Delete chat?',
          style: TextStyle(
            fontSize: 16,
            fontWeight: FontWeight.w600,
            color: t.text,
          ),
        ),
        content: Text(
          'This will permanently delete "${conv.title}" and its container.',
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
            child: const Text('Delete'),
          ),
        ],
      ),
    );
    if (confirmed == true) {
      await widget.controller.deleteConversation(conv.id);
    }
  }

  Future<void> _confirmEndChat() async {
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
          'End active chat container?',
          style: TextStyle(
            fontSize: 16,
            fontWeight: FontWeight.w600,
            color: t.text,
          ),
        ),
        content: Text(
          "This stops your chat's Docker container now. Your workspace files and chat history are preserved.",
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
              backgroundColor: t.text,
              foregroundColor: t.bg,
            ),
            child: const Text('End Chat'),
          ),
        ],
      ),
    );
    if (confirmed == true) {
      await widget.controller.endChatSession();
    }
  }

  @override
  Widget build(BuildContext context) {
    final ctrl = widget.controller;
    final t = context.tokens;
    final screenWidth = MediaQuery.sizeOf(context).width;
    final isDesktop = screenWidth >= 768;

    final sidebarWidget = ListenableBuilder(
      listenable: Listenable.merge([
        ctrl.conversationsListenable,
        ctrl.sidebarWidthNotifier,
        ctrl.darkModeNotifier,
        ctrl.authListenable,
      ]),
      builder: (context, _) {
        final user = ctrl.user;
        if (user == null) return const SizedBox.shrink();
        final drawerW = min(max(ctrl.sidebarWidth, 280.0), screenWidth * 0.84);
        final workspaceExplorerEnabled =
            ctrl.authStatus?.workspaceExplorerEnabled ?? true;
        return EnsembleSidebar(
          user: user,
          models: ctrl.models,
          conversations: ctrl.conversations,
          activeConversationId: ctrl.activeConversationId,
          darkMode: ctrl.darkMode,
          chatCollaborationEnabled: ctrl.chatCollaborationEnabled,
          draftsByConversation: ctrl.draftsByConversation,
          newChatDraft: ctrl.newChatDraft,
          workspaceExplorerEnabled: workspaceExplorerEnabled,
          sidebarWidth: isDesktop ? ctrl.sidebarWidth : drawerW,
          isMobileDrawer: !isDesktop,
          onResizeWidth: ctrl.setSidebarWidth,
          onResizeEnd: ctrl.persistSidebarWidth,
          onSelectConversation: (id) {
            _shareDeviceArmedForNewChat = false;
            _setWorkspaceOpen(false);
            ctrl.openConversation(id);
          },
          onNewChat: () {
            _shareDeviceArmedForNewChat = false;
            _setWorkspaceOpen(false);
            ctrl.startNewChat();
          },
          onOpenWorkspace: () => _setWorkspaceOpen(true),
          onDeleteConversation: _confirmDeleteConversation,
          onTogglePin: ctrl.togglePinConversation,
          sharingEnabled: ctrl.chatSharingEnabled,
          onShareConversation: (conv) =>
              showShareDialog(context, controller: ctrl, conversation: conv),
          onToggleTheme: ctrl.toggleTheme,
          onOpenSettings: _openSettings,
          onOpenShortcuts: () => _openSettings(scrollToShortcuts: true),
          onLogout: ctrl.logout,
          onClose: () => _setSidebarOpen(false),
          searchOpenNonce: _sidebarSearchNonce,
        );
      },
    );

    final composerArea = Padding(
      padding: const EdgeInsets.symmetric(horizontal: 12),
      child: Center(
        heightFactor: 1.0,
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 768),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              ListenableBuilder(
                listenable: Listenable.merge([
                  ctrl.deviceControl,
                  ctrl.conversationsListenable,
                ]),
                builder: (_, _) {
                  final dc = ctrl.deviceControl;
                  if (dc.attachedConversationIds.isEmpty) {
                    return const SizedBox.shrink();
                  }
                  return DeviceControlBanner(
                    attachedCount: dc.attachedConversationIds.length,
                    currentActivity: dc.currentActivity,
                    deviceName: dc.settings.deviceName,
                    onStop: dc.stopAll,
                    onOpenLog: () => showDeviceActivityLogDialog(
                      context,
                      controller: dc,
                      conversations: ctrl.conversations,
                    ),
                  );
                },
              ),
              ValueListenableBuilder<LiveVoiceState?>(
                valueListenable: ctrl.liveVoiceNotifier,
                builder: (_, liveState, _) {
                  if (liveState == null) return const SizedBox.shrink();
                  return ValueListenableBuilder<AudioRouteState>(
                    valueListenable: ctrl.audioRouteNotifier,
                    builder: (_, routeState, _) {
                      return LiveCallBanner(
                        state: liveState,
                        audioRoute: routeState,
                        onToggleSpeaker: ctrl.toggleLiveCallSpeaker,
                        onSelectAudioRoute: ctrl.setLiveCallAudioRoute,
                        onToggleMute: ctrl.toggleLiveCallMute,
                        onInterrupt: ctrl.interruptLiveCall,
                        onEndCall: ctrl.stopLiveVoiceCall,
                      );
                    },
                  );
                },
              ),
              ListenableBuilder(
                listenable: Listenable.merge([
                  ctrl.composerListenable,
                  ctrl.runtimeListenable,
                  ctrl.conversationsListenable,
                  ctrl.authListenable,
                  ctrl.deviceControl,
                ]),
                builder: (_, _) {
                  final maxAllowedPerm =
                      ctrl.selectedModel?.maxPermissionPolicy ??
                          PermissionPolicy.autoAll;
                  final dc = ctrl.deviceControl;
                  final activeConvId = ctrl.activeConversationId;
                  final canShareDevice = dc.settings.enabled &&
                      dc.registrationError != 'disabled_by_admin';
                  final isDeviceShared = activeConvId.isNotEmpty
                      ? dc.isAttached(activeConvId)
                      : _shareDeviceArmedForNewChat;
                  return ComposerBox(
                    focusNode: _composerFocusNode,
                    onEditLastUserMessage: _editLastUserMessage,
                    markdownAutoFormatEnabled: ctrl.markdownAutoFormatEnabled,
                    input: ctrl.composerInput,
                    inputRevision: ctrl.composerTextRevision,
                    isStreaming: ctrl.isStreaming,
                    isSending: ctrl.isSendingPrompt,
                    fileUploadsEnabled:
                        ctrl.authStatus?.fileUploadsEnabled ?? true,
                    voiceInputEnabled:
                        ctrl.authStatus?.voiceInputEnabled ?? true,
                    liveVoiceEnabled:
                        ctrl.authStatus?.liveVoiceEnabled ?? true,
                    isRecordingVoice: ctrl.isRecordingVoice,
                    transcribingVoice: ctrl.transcribingVoice,
                    isLiveCallActive: ctrl.isLiveCallActive,
                    pendingAttachments: ctrl.pendingAttachments,
                    permissionPolicy: ctrl.permissionPolicy,
                    maxPermissionPolicy: maxAllowedPerm,
                    runtimeState: ctrl.runtimeState,
                    contextUsage: ctrl.contextUsage,
                    autoCompactEnabled:
                        ctrl.authStatus?.autoCompactEnabled ?? true,
                    hasConversation: activeConvId.isNotEmpty,
                    canShareDevice: canShareDevice,
                    isDeviceShared: isDeviceShared,
                    chatCollaborationEnabled: ctrl.chatCollaborationEnabled,
                    conversations: ctrl.conversations,
                    activeConversationId: activeConvId,
                    referencedChatIds: ctrl.referencedChatIds,
                    onAddReferencedChat: ctrl.addReferencedChat,
                    onToggleReferencedChat: ctrl.toggleReferencedChat,
                    onRemoveReferencedChat: ctrl.removeReferencedChat,
                    customMcpEnabled: ctrl.customMcpEnabled,
                    userMcpServers: ctrl.userMcpServers,
                    chatMcpOverride: ctrl.chatMcpOverride,
                    effectiveChatMcpSet: ctrl.effectiveChatMcpSet,
                    onToggleChatMcpServer: ctrl.toggleChatMcpServer,
                    onResetChatMcpServers: ctrl.resetChatMcpServers,
                    onToggleShareDevice: () {
                      if (activeConvId.isEmpty) {
                        final nextArmed = !_shareDeviceArmedForNewChat;
                        setState(() => _shareDeviceArmedForNewChat = nextArmed);
                        if (nextArmed && !dc.registered) {
                          unawaited(dc.updateSettings(dc.settings));
                        }
                        return;
                      }
                      final nextAttached = !isDeviceShared;
                      if (nextAttached && !dc.registered) {
                        unawaited(dc.updateSettings(dc.settings));
                      }
                      unawaited(dc.setAttached(activeConvId, nextAttached));
                    },
                    onInputChanged: ctrl.setComposerInput,
                    onSend: (text, {deliveryMode = 'steer'}) =>
                        ctrl.sendPrompt(text, deliveryMode: deliveryMode),
                    onCancelTurn: ctrl.cancelTurn,
                    onChangePermissionPolicy: ctrl.setPermissionPolicy,
                    onChangeMode: ctrl.setSessionMode,
                    onAttachBytes: ctrl.stageAttachmentBytes,
                    onRemoveAttachment: ctrl.removePendingAttachment,
                    onCompactContext: ctrl.compactActiveConversation,
                    onToggleVoiceInput: ctrl.toggleVoiceDictation,
                    onToggleLiveCall: ctrl.toggleLiveVoiceCall,
                  );
                },
              ),
            ],
          ),
        ),
      ),
    );

    final showLeftMenuButton = !isDesktop || !_sidebarOpen;

    final mainColumn = Column(
      children: [
        // Top Header Bar (stable alignment so model picker never jolts)
        SafeArea(
          bottom: false,
          child: Material(
            type: MaterialType.transparency,
            child: ListenableBuilder(
              listenable: Listenable.merge([
                ctrl.runtimeListenable,
                ctrl.conversationsListenable,
                ctrl.artifactsListenable,
                ctrl.authListenable,
              ]),
              builder: (context, _) {
                final activeConv = ctrl.activeConversation;
                final containerStatus = ctrl.runtimeState?.containerStatus ??
                    activeConv?.containerStatus ??
                    'none';
                final containerActive = containerStatus == 'ready' ||
                    containerStatus == 'provisioning' ||
                    containerStatus == 'starting' ||
                    containerStatus == 'initializing';
                final activeArtifact = ctrl.activeArtifact;
                final workspaceExplorerEnabled =
                    ctrl.authStatus?.workspaceExplorerEnabled ?? true;

                return Container(
                  height: 56,
                  padding: const EdgeInsets.symmetric(horizontal: 8),
                  decoration: BoxDecoration(
                    border: isDesktop
                        ? null
                        : Border(bottom: BorderSide(color: t.border)),
                  ),
                  child: Row(
                    children: [
                      if (showLeftMenuButton) ...[
                        IconButton(
                          tooltip: 'Open sidebar',
                          onPressed: () => _setSidebarOpen(true),
                          icon: Icon(
                            LucideIcons.panelLeft,
                            size: 20,
                            color: t.textSecondary,
                          ),
                        ),
                        if (isDesktop)
                          IconButton(
                            tooltip: 'New chat',
                            onPressed: () {
                              _setWorkspaceOpen(false);
                              ctrl.startNewChat();
                            },
                            icon: Icon(
                              LucideIcons.squarePen,
                              size: 18,
                              color: t.textSecondary,
                            ),
                          ),
                      ],
                      Expanded(
                        child: Align(
                          alignment: Alignment.centerLeft,
                          child: ModelPickerTrigger(
                            models: ctrl.models,
                            selectedModelId: ctrl.selectedModelId,
                            thinkingLevel: ctrl.thinkingLevel,
                            splitByProvider:
                                ctrl.authStatus?.modelPickerSplitByProvider ??
                                    true,
                            onSelectModel: ctrl.selectModel,
                            onSelectThinkingLevel: ctrl.selectThinkingLevel,
                            onManageVisibility: _openSettings,
                          ),
                        ),
                      ),
                      if (!isDesktop)
                        IconButton(
                          tooltip: 'New chat',
                          onPressed: () {
                            _setWorkspaceOpen(false);
                            ctrl.startNewChat();
                          },
                          icon: Icon(
                            LucideIcons.squarePen,
                            size: 18,
                            color: t.textSecondary,
                          ),
                        ),
                      if (ctrl.chatSharingEnabled && activeConv != null)
                        IconButton(
                          tooltip: 'Share chat',
                          onPressed: () => showShareDialog(
                            context,
                            controller: ctrl,
                            conversation: activeConv,
                          ),
                          icon: Icon(
                            LucideIcons.share2,
                            size: 17.5,
                            color: (activeConv.shareToken?.isNotEmpty ?? false)
                                ? EnsembleTokens.cyan
                                : t.textSecondary,
                          ),
                        ),
                      if (workspaceExplorerEnabled &&
                          ctrl.activeConversationId.isNotEmpty)
                        IconButton(
                          tooltip: 'Files & Terminal',
                          onPressed: () => _setWorkspaceOpen(!_workspaceOpen),
                          icon: Icon(
                            LucideIcons.folderCode,
                            size: 18,
                            color: _workspaceOpen
                                ? EnsembleTokens.mint
                                : t.textSecondary,
                          ),
                        ),
                      if ((ctrl.authStatus?.artifactsEnabled ?? true) &&
                          ctrl.artifacts.isNotEmpty)
                        Padding(
                          padding: const EdgeInsets.only(right: 2),
                          child: TextButton.icon(
                            onPressed: () {
                              if (activeArtifact != null) {
                                ctrl.closeArtifact();
                              } else {
                                ctrl.openArtifact(ctrl.artifacts.first);
                              }
                            },
                            style: TextButton.styleFrom(
                              padding:
                                  const EdgeInsets.symmetric(horizontal: 8),
                              minimumSize: Size.zero,
                              tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                              backgroundColor: activeArtifact != null
                                  ? t.surface
                                  : Colors.transparent,
                              foregroundColor: activeArtifact != null
                                  ? t.text
                                  : t.textSecondary,
                              shape: RoundedRectangleBorder(
                                borderRadius: BorderRadius.circular(10),
                              ),
                            ),
                            icon: const Icon(LucideIcons.sparkles, size: 15),
                            label: Text(
                              isDesktop
                                  ? 'Artifacts (${ctrl.artifacts.length})'
                                  : '${ctrl.artifacts.length}',
                              style: const TextStyle(fontSize: 12.5),
                            ),
                          ),
                        ),
                      if (containerActive)
                        IconButton(
                          tooltip: 'End chat container',
                          onPressed: _confirmEndChat,
                          icon: Icon(
                            LucideIcons.power,
                            size: 17,
                            color: t.textSecondary,
                          ),
                        ),
                    ],
                  ),
                );
              },
            ),
          ),
        ),

        // Container Progress Banner & Stopped container hint
        ListenableBuilder(
          listenable: Listenable.merge([
            ctrl.runtimeListenable,
            ctrl.conversationsListenable,
          ]),
          builder: (context, _) {
            final activeConv = ctrl.activeConversation;
            return Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                ContainerProgressBanner(
                  progress: ctrl.containerProgress,
                  notice: ctrl.runtimeState?.notice,
                ),
                SpringCollapse(
                  visible: activeConv?.containerStatus == 'stopped' &&
                      ctrl.containerProgress == null,
                  child: Padding(
                    padding: const EdgeInsets.only(bottom: 6),
                    child: Text(
                      'Chat container stopped — workspace files persist across sessions. Send a message to resume.',
                      textAlign: TextAlign.center,
                      style: TextStyle(fontSize: 11.5, color: t.textMuted),
                    ),
                  ),
                ),
              ],
            );
          },
        ),

        // Chat Body + Single Animated Composer (center <-> bottom dock)
        Expanded(
          child: Stack(
            children: [
              AnimatedBuilder(
                animation: Listenable.merge([
                  _composerDockCtrl,
                  _messageRevealCtrl,
                ]),
                builder: (context, child) {
                  final v = _composerDockCtrl.value;
                  final revealV = _messageRevealCtrl.value.clamp(0.0, 1.0);
                  final emptyOpacity = (1.0 - v * 2.2).clamp(0.0, 1.0);
                  final dockedOpacity = v.clamp(0.0, 1.0);
                  final messagesOpacity = min(dockedOpacity, revealV);
                  final hideEmpty = v >= 0.999 && !_lastIsEmpty;
                  final hideDocked =
                      dockedOpacity <= 0.001 && _lastIsEmpty;

                  return CustomMultiChildLayout(
                    delegate: _ChatBodyLayoutDelegate(dockProgress: v),
                    children: [
                      LayoutId(
                        id: _ChatSlot.messages,
                        child: Offstage(
                          offstage: hideDocked,
                          child: IgnorePointer(
                            ignoring: hideDocked,
                            child: Transform.translate(
                              offset: Offset(0, 10.0 * (1.0 - revealV)),
                              child: Opacity(
                                opacity: messagesOpacity,
                                child: ListenableBuilder(
                                  listenable: Listenable.merge([
                                    ctrl.messagesListenable,
                                    ctrl.artifactsListenable,
                                    ctrl.authListenable,
                                  ]),
                                  builder: (context, _) {
                                    final msgs = ctrl.messages;
                                    if (msgs.isEmpty) {
                                      return const SizedBox.shrink();
                                    }
                                    final modelIcons = {
                                      for (final m in ctrl.models) m.id: m.iconKey,
                                    };
                                    return Stack(
                                      children: [
                                        SelectionArea(
                                          child: ListView.separated(
                                            key: const ValueKey(
                                                'chat_message_list'),
                                          controller: _scrollCtrl,
                                          reverse: true,
                                          padding: const EdgeInsets.fromLTRB(
                                              16, 12, 16, 20),
                                          itemCount: msgs.length,
                                          separatorBuilder: (_, _) =>
                                              const SizedBox(height: 22),
                                          itemBuilder: (_, idx) {
                                            final msg =
                                                msgs[msgs.length - 1 - idx];
                                          final shouldAnimate =
                                              ctrl.shouldAnimateMessageEntrance(
                                                      msg.id) &&
                                                  _playedEntranceIds.add(msg.id);
                                          if (shouldAnimate) {
                                            ctrl.markMessageEntrancePlayed(
                                                msg.id);
                                          }
                                          return Center(
                                            child: ConstrainedBox(
                                              constraints: const BoxConstraints(
                                                  maxWidth: 768),
                                              child: MessageItemView(
                                                key: ValueKey(msg.id),
                                                message: msg,
                                                editRequestNonce:
                                                    msg.id ==
                                                            _pendingEditMessageId
                                                        ? _editRequestNonce
                                                        : 0,
                                                animateEntrance: shouldAnimate,
                                                isStreaming: ctrl.isStreaming,
                                                fileUploadsEnabled: ctrl
                                                        .authStatus
                                                        ?.fileUploadsEnabled ??
                                                    true,
                                                modelIcon: modelIcons[
                                                        msg.modelEntryId ??
                                                            ctrl.selectedModelId] ??
                                                    ModelIconKey.spark,
                                                artifacts: ctrl.artifacts,
                                                activeArtifactId:
                                                    ctrl.activeArtifactId,
                                                tasksEnabled: ctrl.authStatus
                                                        ?.tasksEnabled ??
                                                    true,
                                                resolveDownloadUrl:
                                                    ctrl.workspaceDownloadUrl,
                                                fetchBytes: ctrl
                                                    .downloadAuthenticatedBytes,
                                                downloadToFile:
                                                    ctrl.downloadToFile,
                                                onOpenArtifact:
                                                    ctrl.openArtifact,
                                                onOpenWorkspaceFile:
                                                    _openWorkspaceFile,
                                                onResolvePermission: (reqId,
                                                        {optionId,
                                                        cancelled = false}) =>
                                                    ctrl.resolvePermission(
                                                  reqId,
                                                  optionId: optionId,
                                                  cancelled: cancelled,
                                                ),
                                                onRegenerate: msg.role ==
                                                        'assistant'
                                                    ? () =>
                                                        ctrl.regenerateMessage(
                                                            msg)
                                                    : null,
                                                onEditUserMessageWithAttachments:
                                                    msg.role == 'user'
                                                        ? (newText,
                                                                attachments) =>
                                                            ctrl.editUserMessage(
                                                              msg,
                                                              newText,
                                                              attachments:
                                                                  attachments,
                                                            )
                                                        : null,
                                                onSwitchVersion: msg.role ==
                                                        'user'
                                                    ? (targetId) => ctrl
                                                        .switchMessageVersion(
                                                            targetId)
                                                    : null,
                                                onUploadAttachment: ({
                                                  required conversationId,
                                                  required filename,
                                                  required mimeType,
                                                  required bytes,
                                                }) =>
                                                    ctrl.apiClient
                                                        .uploadAttachment(
                                                  conversationId:
                                                      conversationId,
                                                  filename: filename,
                                                  mimeType: mimeType,
                                                  bytes: bytes,
                                                ),
                                              ),
                                            ),
                                          );
                                        },
                                      ),
                                        ),
                                      if (_showScrollToBottom)
                                        Positioned(
                                          bottom: 12,
                                          left: 0,
                                          right: 0,
                                          child: Center(
                                            child: SpringEntrance(
                                              offsetY: 6,
                                              child: Material(
                                                color: t.popover,
                                                shape: CircleBorder(
                                                  side: BorderSide(
                                                      color: t.border),
                                                ),
                                                elevation: 6,
                                                child: InkWell(
                                                  mouseCursor:
                                                      SystemMouseCursors.click,
                                                  onTap: _scrollToBottom,
                                                  customBorder:
                                                      const CircleBorder(),
                                                  child: SizedBox(
                                                    width: 36,
                                                    height: 36,
                                                    child: Icon(
                                                      LucideIcons.arrowDown,
                                                      size: 16,
                                                      color: t.text,
                                                    ),
                                                  ),
                                                ),
                                              ),
                                            ),
                                          ),
                                        ),
                                    ],
                                  );
                                },
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                      LayoutId(
                        id: _ChatSlot.heading,
                        child: Offstage(
                          offstage: hideEmpty,
                          child: IgnorePointer(
                            ignoring: hideEmpty,
                            child: Opacity(
                              opacity: emptyOpacity,
                              child: Padding(
                                padding:
                                    const EdgeInsets.symmetric(horizontal: 14),
                                child: Text(
                                  'What can I help with?',
                                  textAlign: TextAlign.center,
                                  style: TextStyle(
                                    fontSize: isDesktop ? 32 : 24,
                                    fontWeight: FontWeight.w600,
                                    letterSpacing: -0.5,
                                    color: t.text,
                                  ),
                                ),
                              ),
                            ),
                          ),
                        ),
                      ),
                      LayoutId(
                        id: _ChatSlot.chips,
                        child: Offstage(
                          offstage: hideEmpty,
                          child: IgnorePointer(
                            ignoring: hideEmpty,
                            child: Opacity(
                              opacity: emptyOpacity,
                              child: Padding(
                                padding:
                                    const EdgeInsets.symmetric(horizontal: 14),
                                child: _StarterChipsRow(
                                  compact: !isDesktop,
                                  onSelectPrompt: ctrl.sendPrompt,
                                ),
                              ),
                            ),
                          ),
                        ),
                      ),
                      LayoutId(
                        id: _ChatSlot.footer,
                        child: SafeArea(
                          top: false,
                          child: Padding(
                            padding: const EdgeInsets.only(bottom: 8),
                            child: isDesktop
                                ? Opacity(
                                    opacity: dockedOpacity,
                                    child: Text(
                                      'Each chat runs in an isolated container with persistent workspace storage.',
                                      textAlign: TextAlign.center,
                                      style: TextStyle(
                                        fontSize: 11.5,
                                        color: t.textMuted,
                                      ),
                                    ),
                                  )
                                : const SizedBox.shrink(),
                          ),
                        ),
                      ),
                      LayoutId(
                        id: _ChatSlot.composer,
                        child: child!,
                      ),
                    ],
                  );
                },
                child: composerArea,
              ),

              // Top Toast Notification
              ValueListenableBuilder<String?>(
                valueListenable: ctrl.toastNotifier,
                builder: (_, toast, _) {
                  if (toast == null) return const SizedBox.shrink();
                  return Positioned(
                    top: 12,
                    left: 0,
                    right: 0,
                    child: Center(
                      child: SpringEntrance(
                        offsetY: -10,
                        duration: const Duration(milliseconds: 220),
                        child: Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 14,
                            vertical: 8,
                          ),
                          decoration: BoxDecoration(
                            color: t.popover,
                            borderRadius: BorderRadius.circular(999),
                            border: Border.all(color: t.border),
                            boxShadow: const [
                              BoxShadow(
                                color: Color(0x33000000),
                                blurRadius: 16,
                                offset: Offset(0, 6),
                              ),
                            ],
                          ),
                          child: Text(
                            toast,
                            style: TextStyle(
                              fontSize: 12.5,
                              fontWeight: FontWeight.w500,
                              color: t.text,
                            ),
                          ),
                        ),
                      ),
                    ),
                  );
                },
              ),
            ],
          ),
        ),
      ],
    );

    final bodyContent = Row(
      children: [
        if (isDesktop)
          AnimatedBuilder(
            animation: _drawerCtrl,
            builder: (_, child) {
              final v = _drawerCtrl.value.clamp(0.0, 1.0);
              if (v <= 0.001 && !_sidebarOpen) {
                return const SizedBox.shrink();
              }
              return ClipRect(
                child: Align(
                  alignment: Alignment.centerRight,
                  widthFactor: v,
                  child: child,
                ),
              );
            },
            child: RepaintBoundary(child: sidebarWidget),
          ),
        Expanded(child: mainColumn),
        if (isDesktop)
          ListenableBuilder(
            listenable: ctrl.conversationsListenable,
            builder: (_, _) {
              final convId = ctrl.activeConversationId;
              return AnimatedBuilder(
                animation: _workspaceCtrl,
                builder: (_, child) {
                  final v = _workspaceCtrl.value.clamp(0.0, 1.0);
                  if (v <= 0.001 && !_workspaceOpen) {
                    return const SizedBox.shrink();
                  }
                  final panelW = max(360.0, screenWidth * 0.44);
                  return ClipRect(
                    child: Align(
                      alignment: Alignment.centerLeft,
                      widthFactor: v,
                      child: Transform.translate(
                        offset: Offset(24.0 * (1.0 - _workspaceCtrl.value), 0),
                        child: Opacity(
                          opacity: v,
                          child: SizedBox(width: panelW, child: child),
                        ),
                      ),
                    ),
                  );
                },
                child: (convId.isNotEmpty &&
                        (_workspaceOpen || _workspaceCtrl.value > 0.001))
                    ? Container(
                        decoration: BoxDecoration(
                          border: Border(left: BorderSide(color: t.border)),
                        ),
                        child: WorkspacePanel(
                          conversationId: convId,
                          apiClient: ctrl.apiClient,
                          requestedFile: _workspaceFileRequest,
                          onClose: () => _setWorkspaceOpen(false),
                          onArtifactPresented: (art) {
                            ctrl.openArtifact(art);
                            unawaited(ctrl.syncFromBackground(quiet: true));
                          },
                        ),
                      )
                    : const SizedBox.shrink(),
              );
            },
          ),
        if (isDesktop && !_workspaceOpen)
          ListenableBuilder(
            listenable: Listenable.merge([
              ctrl.artifactsListenable,
              ctrl.artifactWidthPctNotifier,
            ]),
            builder: (_, _) {
              final activeArtifact = ctrl.activeArtifact;
              return AnimatedBuilder(
                animation: _artifactCtrl,
                builder: (_, _) {
                  final art = activeArtifact ?? _lastArtifact;
                  final v = _artifactCtrl.value.clamp(0.0, 1.0);
                  if (art == null || (v <= 0.001 && activeArtifact == null)) {
                    return const SizedBox.shrink();
                  }
                  final panelW =
                      max(320.0, screenWidth * (ctrl.artifactWidthPct / 100.0));
                  return ClipRect(
                    child: Align(
                      alignment: Alignment.centerLeft,
                      widthFactor: v,
                      child: Transform.translate(
                        offset: Offset(24.0 * (1.0 - _artifactCtrl.value), 0),
                        child: Opacity(
                          opacity: v,
                          child: SizedBox(
                            width: panelW,
                            child: ArtifactViewerPanel(
                              artifact: art,
                              artifacts: ctrl.artifacts,
                              onSelectArtifact: ctrl.openArtifact,
                              onRefresh: ctrl.refreshArtifact,
                              onClose: ctrl.closeArtifact,
                            ),
                          ),
                        ),
                      ),
                    ),
                  );
                },
              );
            },
          ),
      ],
    );

    final wrappedWithMobileDrawer = isDesktop
        ? bodyContent
        : ListenableBuilder(
            listenable: Listenable.merge([
              ctrl.sidebarWidthNotifier,
              ctrl.conversationsListenable,
              ctrl.artifactsListenable,
            ]),
            builder: (context, _) {
              final drawerW =
                  min(max(ctrl.sidebarWidth, 280.0), screenWidth * 0.84);
              final activeArtifact = ctrl.activeArtifact;
              return Stack(
                children: [
                  // Anywhere horizontal swipe opens sidebar cleanly
                  GestureDetector(
                    behavior: HitTestBehavior.translucent,
                    onHorizontalDragUpdate: (details) {
                      if (_sidebarOpen ||
                          activeArtifact != null ||
                          _workspaceOpen) {
                        return;
                      }
                      final next =
                          (_drawerCtrl.value + details.delta.dx / drawerW)
                              .clamp(0.0, 1.0);
                      _drawerCtrl.value = next;
                    },
                    onHorizontalDragEnd: (details) {
                      if (_sidebarOpen ||
                          activeArtifact != null ||
                          _workspaceOpen) {
                        return;
                      }
                      final vx = details.primaryVelocity ?? 0;
                      final open =
                          vx > 220 || (vx > -220 && _drawerCtrl.value > 0.28);
                      _setSidebarOpen(open, flingVelocity: vx);
                    },
                    child: bodyContent,
                  ),
                  // Animated mobile drawer + backdrop
                  AnimatedBuilder(
                    animation: _drawerCtrl,
                    builder: (_, _) {
                      final v = _drawerCtrl.value.clamp(0.0, 1.0);
                      if (v <= 0.001) return const SizedBox.shrink();
                      return Stack(
                        children: [
                          GestureDetector(
                            onTap: () => _setSidebarOpen(false),
                            onHorizontalDragUpdate: (details) {
                              final next = (_drawerCtrl.value +
                                      details.delta.dx / drawerW)
                                  .clamp(0.0, 1.0);
                              _drawerCtrl.value = next;
                            },
                            onHorizontalDragEnd: (details) {
                              final vx = details.primaryVelocity ?? 0;
                              final open = vx > 220 ||
                                  (vx > -220 && _drawerCtrl.value > 0.5);
                              final clampedVx =
                                  (open && _drawerCtrl.value >= 1.0 && vx > 0)
                                      ? 0.0
                                      : vx;
                              _setSidebarOpen(open, flingVelocity: clampedVx);
                            },
                            child: Container(
                              color: Colors.black.withValues(
                                alpha: (0.52 * v).clamp(0.0, 0.52),
                              ),
                            ),
                          ),
                          Transform.translate(
                            offset: Offset(-drawerW * (1.0 - v), 0),
                            child: GestureDetector(
                              onHorizontalDragUpdate: (details) {
                                final next = (_drawerCtrl.value +
                                        details.delta.dx / drawerW)
                                    .clamp(0.0, 1.0);
                                _drawerCtrl.value = next;
                              },
                              onHorizontalDragEnd: (details) {
                                final vx = details.primaryVelocity ?? 0;
                                final open = vx > 220 ||
                                    (vx > -220 && _drawerCtrl.value > 0.5);
                                final clampedVx =
                                    (open && _drawerCtrl.value >= 1.0 && vx > 0)
                                        ? 0.0
                                        : vx;
                                _setSidebarOpen(open, flingVelocity: clampedVx);
                              },
                              child: SizedBox(
                                width: drawerW,
                                child: RepaintBoundary(child: sidebarWidget),
                              ),
                            ),
                          ),
                        ],
                      );
                    },
                  ),
                  AnimatedBuilder(
                    animation: _workspaceCtrl,
                    builder: (_, _) {
                      final v = _workspaceCtrl.value;
                      if (ctrl.activeConversationId.isEmpty ||
                          (v <= 0.001 && !_workspaceOpen)) {
                        return const SizedBox.shrink();
                      }
                      return Positioned.fill(
                        child: IgnorePointer(
                          ignoring: !_workspaceOpen,
                          child: Stack(
                            children: [
                              GestureDetector(
                                onTap: () => _setWorkspaceOpen(false),
                                child: Container(
                                  color: Colors.black.withValues(
                                    alpha: (0.45 * v).clamp(0.0, 0.45),
                                  ),
                                ),
                              ),
                              Transform.translate(
                                offset: Offset(screenWidth * (1.0 - v), 0),
                                child: SafeArea(
                                  child: WorkspacePanel(
                                    conversationId: ctrl.activeConversationId,
                                    apiClient: ctrl.apiClient,
                                    requestedFile: _workspaceFileRequest,
                                    onClose: () => _setWorkspaceOpen(false),
                                    onArtifactPresented: (art) {
                                      ctrl.openArtifact(art);
                                      unawaited(
                                        ctrl.syncFromBackground(quiet: true),
                                      );
                                    },
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
                      );
                    },
                  ),
                  AnimatedBuilder(
                    animation: _artifactCtrl,
                    builder: (_, _) {
                      final art = activeArtifact ?? _lastArtifact;
                      final v = _artifactCtrl.value;
                      if (art == null ||
                          (v <= 0.001 && activeArtifact == null)) {
                        return const SizedBox.shrink();
                      }
                      return Positioned.fill(
                        child: IgnorePointer(
                          ignoring: activeArtifact == null,
                          child: Transform.translate(
                            offset: Offset(screenWidth * (1.0 - v), 0),
                            child: ArtifactViewerPanel(
                              artifact: art,
                              artifacts: ctrl.artifacts,
                              onSelectArtifact: ctrl.openArtifact,
                              onRefresh: ctrl.refreshArtifact,
                              onClose: ctrl.closeArtifact,
                            ),
                          ),
                        ),
                      );
                    },
                  ),
                ],
              );
            },
          );

    // Smooth Apple-like scale/fade reveal when opened from Android Assistant
    return ScrollConfiguration(
      behavior: const EnsembleScrollBehavior(),
      child: SmoothWheelScrollScope(
        child: Focus(
          autofocus: true,
          skipTraversal: true,
          onKeyEvent: _handleWorkspaceKeyEvent,
          child: Scaffold(
            backgroundColor: t.bg,
            body: AnimatedBuilder(
              animation: _assistantRevealCtrl,
              builder: (context, child) {
                final v = _assistantRevealCtrl.value;
                final scale = 0.96 + 0.04 * v;
                return Opacity(
                  opacity: v.clamp(0.0, 1.0),
                  child: Transform.scale(scale: scale, child: child),
                );
              },
              child: wrappedWithMobileDrawer,
            ),
          ),
        ),
      ),
    );
  }
}

class _StarterChipSpec {
  const _StarterChipSpec(this.label, this.shortLabel, this.icon, this.prompt);
  final String label;
  final String shortLabel;
  final IconData icon;
  final String prompt;
}

const _starterChips = [
  _StarterChipSpec(
    'Inspect workspace',
    'Inspect workspace',
    LucideIcons.fileSearch,
    '/inspect Check persistent workspace files inside my container.',
  ),
  _StarterChipSpec(
    'Create execution plan',
    'Create plan',
    LucideIcons.listChecks,
    '/plan Create a step-by-step plan inside this isolated session.',
  ),
  _StarterChipSpec(
    'Start preview server',
    'Start preview',
    LucideIcons.globe,
    '/serve Start a demo web server inside my container so I can forward its port.',
  ),
  _StarterChipSpec(
    'Test permission prompt',
    'Test permissions',
    LucideIcons.shieldCheck,
    '/permission Demonstrate the interactive permission approval sheet.',
  ),
];

class _StarterChipsRow extends StatelessWidget {
  const _StarterChipsRow({
    required this.compact,
    required this.onSelectPrompt,
  });

  final bool compact;
  final ValueChanged<String> onSelectPrompt;

  @override
  Widget build(BuildContext context) {
    if (compact) {
      // Strictly 2 rows of 2 pills on mobile phones, matching Ensemble web's 2-line chip grid
      return Center(
        heightFactor: 1.0,
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 420),
          child: Wrap(
            alignment: WrapAlignment.center,
            spacing: 8,
            runSpacing: 8,
            children: [
              for (final chip in _starterChips)
                _StarterChipButton(
                  icon: chip.icon,
                  label: chip.shortLabel,
                  compact: true,
                  onTap: () => onSelectPrompt(chip.prompt),
                ),
            ],
          ),
        ),
      );
    }

    return Center(
      heightFactor: 1.0,
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 768),
        child: Wrap(
          alignment: WrapAlignment.center,
          spacing: 8,
          runSpacing: 8,
          children: [
            for (final chip in _starterChips)
              _StarterChipButton(
                icon: chip.icon,
                label: chip.label,
                compact: false,
                onTap: () => onSelectPrompt(chip.prompt),
              ),
          ],
        ),
      ),
    );
  }
}

class _StarterChipButton extends StatelessWidget {
  const _StarterChipButton({
    required this.icon,
    required this.label,
    required this.compact,
    required this.onTap,
  });

  final IconData icon;
  final String label;
  final bool compact;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final t = context.tokens;
    return SpringTapScale(
      onTap: onTap,
      child: Container(
        padding: EdgeInsets.symmetric(
          horizontal: compact ? 11 : 14,
          vertical: compact ? 6.5 : 8,
        ),
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(999),
          border: Border.all(color: t.border),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: compact ? 13 : 14, color: t.textSecondary),
            const SizedBox(width: 6),
            Text(
              label,
              style: TextStyle(
                fontSize: compact ? 12 : 13,
                color: t.textSecondary,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

enum _ChatSlot { messages, heading, chips, footer, composer }

class _ChatBodyLayoutDelegate extends MultiChildLayoutDelegate {
  _ChatBodyLayoutDelegate({required this.dockProgress});

  final double dockProgress;

  @override
  void performLayout(Size size) {
    final widthConstraints = BoxConstraints(
      minWidth: size.width,
      maxWidth: size.width,
      maxHeight: size.height,
    );

    final footerSize = layoutChild(_ChatSlot.footer, widthConstraints);
    final maxComposerH = max(0.0, size.height - footerSize.height);
    final composerSize = layoutChild(
      _ChatSlot.composer,
      BoxConstraints(
        minWidth: size.width,
        maxWidth: size.width,
        maxHeight: maxComposerH,
      ),
    );
    final headingSize = layoutChild(_ChatSlot.heading, widthConstraints);
    final chipsSize = layoutChild(_ChatSlot.chips, widthConstraints);

    final dockedY =
        max(0.0, size.height - footerSize.height - 6.0 - composerSize.height);
    final totalEmptyH =
        headingSize.height + 22.0 + composerSize.height + 16.0 + chipsSize.height;
    final availableCenterH = max(0.0, size.height - footerSize.height);
    final maxEmptyTop = max(8.0, dockedY - headingSize.height - 22.0);
    final emptyTop = ((availableCenterH - (totalEmptyH + 24.0)) / 2.0)
        .clamp(8.0, maxEmptyTop);
    final minCenteredY = min(8.0, dockedY);
    final centeredY =
        (emptyTop + headingSize.height + 22.0).clamp(minCenteredY, dockedY);
    final composerY = centeredY + (dockedY - centeredY) * dockProgress;

    final messagesH = max(0.0, composerY - 4.0);
    layoutChild(
      _ChatSlot.messages,
      BoxConstraints.tightFor(width: size.width, height: messagesH),
    );

    positionChild(_ChatSlot.messages, Offset.zero);
    positionChild(_ChatSlot.composer, Offset(0, composerY));
    positionChild(
      _ChatSlot.heading,
      Offset(0, composerY - 22.0 - headingSize.height),
    );
    positionChild(
      _ChatSlot.chips,
      Offset(0, composerY + composerSize.height + 16.0),
    );
    positionChild(
      _ChatSlot.footer,
      Offset(0, size.height - footerSize.height),
    );
  }

  @override
  bool shouldRelayout(covariant _ChatBodyLayoutDelegate oldDelegate) =>
      oldDelegate.dockProgress != dockProgress;
}
