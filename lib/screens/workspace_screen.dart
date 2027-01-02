import 'dart:async';
import 'dart:math';
import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show ScrollDirection;
import 'package:flutter/services.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import '../models/ensemble_types.dart';
import '../state/app_controller.dart';
import '../theme/ensemble_theme.dart';
import '../widgets/artifact_viewer.dart';
import '../widgets/browser_viewer.dart';
import '../widgets/composer.dart';
import '../widgets/container_progress_banner.dart';
import '../widgets/device_activity_log.dart';
import '../widgets/device_approval_dialog.dart';
import '../widgets/device_control_banner.dart';
import '../services/audio_route_service.dart';
import '../widgets/live_call_banner.dart';
import '../widgets/message_item.dart';
import '../widgets/model_picker.dart';
import '../widgets/ports_sheet.dart';
import '../widgets/settings_modal.dart';
import '../widgets/share_dialog.dart';
import '../widgets/sidebar.dart';
import '../widgets/smooth_scroll.dart';
import '../widgets/spring_animations.dart';
import '../widgets/update_banner.dart';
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
  bool _composerMaximized = false;
  bool _didInitLayout = false;
  bool _showScrollToBottom = false;
  bool _shouldAutoScroll = true;
  final GlobalKey _chatBeforeSliverKey = GlobalKey();
  final GlobalKey _chatAfterSliverKey = GlobalKey();
  late final SmoothScrollController _scrollCtrl = SmoothScrollController(
    beforeSliverKey: _chatBeforeSliverKey,
    afterSliverKey: _chatAfterSliverKey,
  );
  final FocusNode _composerFocusNode = FocusNode();
  final GlobalKey<ModelPickerTriggerState> _modelPickerKey =
      GlobalKey<ModelPickerTriggerState>();
  double _newChatPullDy = 0.0;
  bool _newChatPullTriggered = false;
  int _sidebarSearchNonce = 0;
  String? _pendingEditMessageId;
  int _editRequestNonce = 0;

  late final AnimationController _assistantRevealCtrl;
  late final AnimationController _drawerCtrl;
  late final AnimationController _workspaceCtrl;
  late final AnimationController _artifactCtrl;
  late final AnimationController _composerDockCtrl;
  late final AnimationController _composerMaxCtrl;
  late final AnimationController _messageRevealCtrl;
  double _lastNormalComposerHeight = 112.0;
  ArtifactItem? _lastArtifact;
  bool _lastRightPanelWasBrowser = false;
  int _lastLaunchNonce = 0;
  WorkspaceFileRequest? _workspaceFileRequest;
  int _workspaceFileNonce = 0;

  static const ValueKey<String> _kChatAnchorKey =
      ValueKey<String>('chat_scroll_anchor');
  final Set<String> _playedEntranceIds = <String>{};
  String _lastAutoScrollConvId = '';
  int _lastAutoScrollMsgCount = 0;
  ChatMessage? _lastAutoScrollLastMsg;
  int _chatAnchorIndex = 0;
  bool _autoScrollScheduled = false;
  bool _lastIsEmpty = true;
  double _lastScrollPixels = 0.0;
  double? _lastAutoScrollTarget;
  bool _programmaticScrollInFlight = false;
  bool _approvalDialogOpen = false;
  bool _approvalDialogScheduled = false;
  bool _approvalDialogPopping = false;
  bool _shareDeviceArmedForNewChat = false;
  bool _hoveringArtifactResize = false;
  bool _draggingArtifactResize = false;
  double _artifactDragStartX = 0.0;
  double _artifactDragStartPct = 48.0;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _scrollCtrl.addListener(_onScroll);
    _lastIsEmpty = ctrl.messages.isEmpty;
    _lastAutoScrollConvId = ctrl.activeConversationId;
    _lastAutoScrollMsgCount = ctrl.messages.length;
    _lastAutoScrollLastMsg = ctrl.messages.isEmpty ? null : ctrl.messages.last;
    _chatAnchorIndex = ctrl.messages.isNotEmpty && ctrl.messages.last.isStreaming
        ? ctrl.messages.length - 1
        : ctrl.messages.length;
    if (ctrl.messages.isNotEmpty && ctrl.messages.last.isStreaming) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted || !_scrollCtrl.hasClients || !_shouldAutoScroll) return;
        final pos = _scrollCtrl.position;
        if (pos.pixels != pos.maxScrollExtent) {
          _scrollCtrl.jumpTo(pos.maxScrollExtent);
          _lastScrollPixels = _scrollCtrl.position.pixels;
        }
      });
    }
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
    _composerMaxCtrl = AnimationController.unbounded(
      vsync: this,
      value: 0.0,
    );
    _messageRevealCtrl = AnimationController.unbounded(
      vsync: this,
      value: _lastIsEmpty ? 0.0 : 1.0,
    );
    ctrl.assistantListenable.addListener(_onAssistantChanged);
    ctrl.conversationsListenable.addListener(_onConversationsChanged);
    ctrl.artifactsListenable.addListener(_onArtifactsChanged);
    ctrl.browserListenable.addListener(_onBrowserChanged);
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
      if (!widget.controller.wsConnected) {
        widget.controller.reconnectNow();
      } else {
        widget.controller.syncFromBackground(quiet: true);
      }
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
      _lastRightPanelWasBrowser = false;
      if (_artifactCtrl.value < 1.0) {
        _artifactCtrl.animateSpringTo(1.0, spring: EnsembleSprings.sheet);
      }
    } else if (!ctrl.browserPanelOpen && _artifactCtrl.value > 0.0) {
      _artifactCtrl
          .animateSpringTo(0.0, spring: EnsembleSprings.sheet)
          .whenCompleteOrCancel(() {
        if (mounted &&
            widget.controller.activeArtifact == null &&
            !widget.controller.browserPanelOpen &&
            _artifactCtrl.value <= 0.001) {
          setState(() {
            _lastArtifact = null;
            _lastRightPanelWasBrowser = false;
          });
        }
      });
    }
  }

  void _onBrowserChanged() {
    final open = ctrl.browserPanelOpen && ctrl.activeConversationId.isNotEmpty;
    if (open) {
      if (_workspaceOpen) {
        _setWorkspaceOpen(false);
      }
      _lastRightPanelWasBrowser = true;
      if (_artifactCtrl.value < 1.0) {
        _artifactCtrl.animateSpringTo(1.0, spring: EnsembleSprings.sheet);
      }
    } else if (ctrl.activeArtifact == null && _artifactCtrl.value > 0.0) {
      _artifactCtrl
          .animateSpringTo(0.0, spring: EnsembleSprings.sheet)
          .whenCompleteOrCancel(() {
        if (mounted &&
            widget.controller.activeArtifact == null &&
            !widget.controller.browserPanelOpen &&
            _artifactCtrl.value <= 0.001) {
          setState(() => _lastRightPanelWasBrowser = false);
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
      // Anchor static history above the bottom edge (before sliver, reversed)
      // and place any live streaming message in the forward-growing after sliver
      // so growth never shifts the viewport when the user unsticks and scrolls up.
      _chatAnchorIndex =
          msgs.isNotEmpty && msgs.last.isStreaming ? msgs.length - 1 : msgs.length;
      if (_scrollCtrl.hasClients && _scrollCtrl.offset != 0.0) {
        _scrollCtrl.jumpTo(0.0);
      }
      _lastScrollPixels = 0.0;
      _lastAutoScrollTarget = null;
      _programmaticScrollInFlight = false;
      _shouldAutoScroll = true;
      if (_showScrollToBottom) {
        setState(() => _showScrollToBottom = false);
      }
      if (msgs.isNotEmpty && msgs.last.isStreaming) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (!mounted || !_scrollCtrl.hasClients || !_shouldAutoScroll) return;
          final pos = _scrollCtrl.position;
          if (pos.pixels != pos.maxScrollExtent) {
            _scrollCtrl.jumpTo(pos.maxScrollExtent);
            _lastScrollPixels = _scrollCtrl.position.pixels;
          }
        });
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

    if (appendedNew && lastMsg != null && lastMsg.role == 'user') {
      _shouldAutoScroll = true;
      if (_showScrollToBottom) {
        setState(() => _showScrollToBottom = false);
      }
    }

    if (!convChanged &&
        _shouldAutoScroll &&
        !_autoScrollScheduled &&
        msgs.isNotEmpty) {
      _autoScrollScheduled = true;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        _autoScrollScheduled = false;
        if (!mounted || !_scrollCtrl.hasClients || !_shouldAutoScroll) return;
        final pos = _scrollCtrl.position;
        final wheelTarget = _scrollCtrl.activeWheelTarget;
        if (wheelTarget != null && wheelTarget < pos.maxScrollExtent - 2.0) {
          return;
        }
        final distanceFromBottom =
            (pos.maxScrollExtent - pos.pixels).clamp(0.0, double.infinity);
        if (distanceFromBottom <= 0.5) return;

        final target = pos.maxScrollExtent;
        if (!appendedNew && (lastMsg?.isStreaming ?? false)) {
          // Stay glued to the bottom during streaming without restarting
          // overlapping animations that can fall behind fast token batches.
          _programmaticScrollInFlight = false;
          _lastAutoScrollTarget = null;
          _scrollCtrl.jumpTo(target);
          _lastScrollPixels = _scrollCtrl.position.pixels;
          return;
        }
        if (_lastAutoScrollTarget != null &&
            (_lastAutoScrollTarget! - target).abs() < 1.0 &&
            _programmaticScrollInFlight) {
          return;
        }
        _lastAutoScrollTarget = target;
        _programmaticScrollInFlight = true;
        final dur = appendedNew
            ? const Duration(milliseconds: 220)
            : const Duration(milliseconds: 140);
        _scrollCtrl
            .animateTo(
              target,
              duration: dur,
              curve: EnsembleSprings.appleEase,
            )
            .whenComplete(() {
          if (_lastAutoScrollTarget == target) {
            _programmaticScrollInFlight = false;
          }
        });
      });
    }
  }

  void _onScroll() {
    if (!_scrollCtrl.hasClients) return;
    final pos = _scrollCtrl.position;
    final wheelTarget = _scrollCtrl.activeWheelTarget;
    final distanceFromBottom =
        (pos.maxScrollExtent - pos.pixels).clamp(0.0, double.infinity);
    final effectiveDist = (pos.maxScrollExtent - _scrollCtrl.effectivePixels)
        .clamp(0.0, double.infinity);
    final wheelMovingUp =
        wheelTarget != null && wheelTarget < pos.maxScrollExtent - 2.0;
    final movingUpAwayFromBottom =
        pos.userScrollDirection == ScrollDirection.forward ||
            wheelMovingUp ||
            pos.pixels < _lastScrollPixels - 0.5;
    _lastScrollPixels = pos.pixels;

    if (movingUpAwayFromBottom) {
      _shouldAutoScroll = false;
      _programmaticScrollInFlight = false;
      _lastAutoScrollTarget = null;
    } else if (distanceFromBottom <= 2.0 && !wheelMovingUp) {
      _shouldAutoScroll = true;
    } else if (pos.userScrollDirection == ScrollDirection.reverse &&
        effectiveDist <= 80.0) {
      _shouldAutoScroll = true;
    }

    final totalExtent = pos.maxScrollExtent - pos.minScrollExtent;
    final show = distanceFromBottom > 80.0 && totalExtent > 120.0;
    if (show != _showScrollToBottom) {
      setState(() => _showScrollToBottom = show);
    }
  }

  void _onChatPointerSignal(PointerSignalEvent event) {
    if (event is PointerScrollEvent && event.scrollDelta.dy < 0.0) {
      _shouldAutoScroll = false;
      _programmaticScrollInFlight = false;
      _lastAutoScrollTarget = null;
      _scrollCtrl.cancelProgrammaticScroll();
    }
  }

  void _toggleComposerMaximized() {
    final next = !_composerMaximized;
    setState(() => _composerMaximized = next);
    _composerMaxCtrl.animateSpringTo(
      next ? 1.0 : 0.0,
      spring: EnsembleSprings.drawer,
    );
  }

  void _scrollToBottom() {
    if (!_scrollCtrl.hasClients) return;
    _shouldAutoScroll = true;
    setState(() => _showScrollToBottom = false);
    final target = _scrollCtrl.position.maxScrollExtent;
    _lastAutoScrollTarget = target;
    _programmaticScrollInFlight = true;
    _scrollCtrl
        .animateTo(
          target,
          duration: const Duration(milliseconds: 280),
          curve: EnsembleSprings.appleEase,
        )
        .whenComplete(() {
      if (_lastAutoScrollTarget == target) {
        _programmaticScrollInFlight = false;
      }
    });
  }

  void _openWorkspaceFile(String path, {int? line}) {
    if (widget.controller.activeConversationId.isEmpty) return;
    if (widget.controller.activeArtifact != null) {
      widget.controller.closeArtifact();
    }
    if (widget.controller.browserPanelOpen) {
      widget.controller.closeBrowserPanel();
    }
    setState(() {
      _workspaceFileRequest = WorkspaceFileRequest(
        path: path,
        line: line,
        nonce: ++_workspaceFileNonce,
      );
    });
    _setWorkspaceOpen(true);
  }

  void _openSettings({bool scrollToShortcuts = false, int initialTab = 0}) {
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
              initialTab: initialTab,
            )
          : Center(
              child: SettingsModal(
                controller: widget.controller,
                initialScrollToShortcuts: scrollToShortcuts,
                initialTab: initialTab,
              ),
            ),
    ).then((_) {
      if (mounted) {
        unawaited(ctrl.refreshPromptsAndSkills());
        unawaited(ctrl.refreshMcpServers());
      }
    });
  }

  int _settingsTabIndexFor(String label) {
    final labels = <String>[
      'General',
      'Models',
      if (ctrl.chatSharingEnabled) 'Shared',
      'Remote Control',
      'Prompts',
      'Skills',
      'MCP',
    ];
    final idx = labels.indexOf(label);
    return idx >= 0 ? idx : 0;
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
    if (ctrl.browserPanelOpen) {
      ctrl.closeBrowserPanel();
      return true;
    }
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
        final primaryFocus = FocusManager.instance.primaryFocus;
        final inEditable =
            primaryFocus?.context?.widget is EditableText;
        if (!inEditable && !ctrl.isStreaming) {
          _editLastUserMessage();
          return KeyEventResult.handled;
        }
        return KeyEventResult.ignored;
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
    ctrl.browserListenable.removeListener(_onBrowserChanged);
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
    _composerMaxCtrl.dispose();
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
        return EnsembleSidebar(
          user: user,
          models: ctrl.models,
          conversations: ctrl.conversations,
          activeConversationId: ctrl.activeConversationId,
          darkMode: ctrl.darkMode,
          chatCollaborationEnabled: ctrl.chatCollaborationEnabled,
          draftsByConversation: ctrl.draftsByConversation,
          newChatDraft: ctrl.newChatDraft,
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
          runningConversationIds: ctrl.runningConversationIds,
          onDiscardNewChatDraft: ctrl.discardNewChatDraft,
        );
      },
    );

    final composerArea = AnimatedBuilder(
      animation: _composerMaxCtrl,
      builder: (context, _) {
        final maxV = _composerMaxCtrl.value.clamp(0.0, 1.0);
        final expandFill = _composerMaximized || maxV > 0.001;
        return Padding(
          padding: EdgeInsets.fromLTRB(
            12,
            12.0 * maxV,
            12,
            0,
          ),
          child: LayoutBuilder(
            builder: (context, areaConstraints) {
              final fullW = max(0.0, areaConstraints.maxWidth);
              final baseW = min(768.0, fullW);
              final animW = baseW + (fullW - baseW) * maxV;
              return Center(
                heightFactor: expandFill ? null : 1.0,
                child: ConstrainedBox(
                  constraints: BoxConstraints(
                    maxWidth: animW,
                  ),
                  child: Column(
                    mainAxisSize:
                        expandFill ? MainAxisSize.max : MainAxisSize.min,
                    children: [
              ListenableBuilder(
                listenable: ctrl.updater,
                builder: (_, _) => UpdateBanner(
                  state: ctrl.updater.state,
                  onDownload: () => unawaited(ctrl.updater.downloadUpdate()),
                  onInstall: () =>
                      unawaited(ctrl.updater.installDownloadedUpdate()),
                  onOpenPermissionSettings: () => unawaited(
                    ctrl.updater.openInstallPermissionSettings(),
                  ),
                  onDismiss: ctrl.updater.dismissBanner,
                ),
              ),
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
              Flexible(
                fit: expandFill ? FlexFit.tight : FlexFit.loose,
                child: ListenableBuilder(
                  listenable: Listenable.merge([
                    ctrl.composerListenable,
                    ctrl.runtimeListenable,
                    ctrl.conversationsListenable,
                    ctrl.authListenable,
                    ctrl.deviceControl,
                  ]),
                  builder: (_, _) {
                    final queued = ctrl.queuedPrompts;
                    return Column(
                      mainAxisSize:
                          expandFill ? MainAxisSize.max : MainAxisSize.min,
                    children: [
                      if (queued.isNotEmpty)
                        Container(
                          margin: const EdgeInsets.only(bottom: 8),
                          padding: const EdgeInsets.fromLTRB(12, 8, 12, 8),
                          decoration: BoxDecoration(
                            color: t.surface.withValues(alpha: 0.9),
                            borderRadius: BorderRadius.circular(16),
                            border: Border.all(color: t.border),
                          ),
                          child: Column(
                            mainAxisSize: MainAxisSize.min,
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Row(
                                children: [
                                  const Icon(
                                    LucideIcons.listPlus,
                                    size: 13.5,
                                    color: EnsembleTokens.mint,
                                  ),
                                  const SizedBox(width: 6),
                                  Text(
                                    'Queued prompts (${queued.length})',
                                    style: TextStyle(
                                      fontSize: 11,
                                      fontWeight: FontWeight.w600,
                                      color: t.textSecondary,
                                    ),
                                  ),
                                  const Spacer(),
                                  Text(
                                    'Runs next',
                                    style: TextStyle(
                                      fontSize: 10.5,
                                      color: t.textMuted,
                                    ),
                                  ),
                                ],
                              ),
                              const SizedBox(height: 6),
                              ConstrainedBox(
                                constraints:
                                    const BoxConstraints(maxHeight: 120),
                                child: ListView.separated(
                                  shrinkWrap: true,
                                  itemCount: queued.length,
                                  separatorBuilder: (_, _) =>
                                      const SizedBox(height: 4),
                                  itemBuilder: (_, idx) {
                                    final item = queued[idx];
                                    return Container(
                                      padding: const EdgeInsets.fromLTRB(
                                        10,
                                        5,
                                        6,
                                        5,
                                      ),
                                      decoration: BoxDecoration(
                                        color: t.bg.withValues(alpha: 0.75),
                                        borderRadius: BorderRadius.circular(10),
                                        border: Border.all(color: t.border),
                                      ),
                                      child: Row(
                                        children: [
                                          Text(
                                            '#${idx + 1}',
                                            style: TextStyle(
                                              fontFamily: 'JetBrainsMono',
                                              fontSize: 10.5,
                                              color: t.textMuted,
                                            ),
                                          ),
                                          const SizedBox(width: 8),
                                          Expanded(
                                            child: Text(
                                              item.content,
                                              maxLines: 1,
                                              overflow: TextOverflow.ellipsis,
                                              style: TextStyle(
                                                fontSize: 12,
                                                color: t.text,
                                              ),
                                            ),
                                          ),
                                          const SizedBox(width: 6),
                                          Tooltip(
                                            message: ctrl.isStreaming
                                                ? 'Interrupt & steer now'
                                                : 'Run now',
                                            child: InkWell(
                                              onTap: () => ctrl.runQueuedPrompt(
                                                item.id,
                                              ),
                                              borderRadius:
                                                  BorderRadius.circular(7),
                                              child: Container(
                                                padding:
                                                    const EdgeInsets.symmetric(
                                                  horizontal: 7,
                                                  vertical: 3,
                                                ),
                                                decoration: BoxDecoration(
                                                  border: Border.all(
                                                    color: t.border,
                                                  ),
                                                  borderRadius:
                                                      BorderRadius.circular(7),
                                                ),
                                                child: Row(
                                                  mainAxisSize:
                                                      MainAxisSize.min,
                                                  children: [
                                                    Icon(
                                                      LucideIcons
                                                          .cornerDownRight,
                                                      size: 11.5,
                                                      color: t.textSecondary,
                                                    ),
                                                    const SizedBox(width: 4),
                                                    Text(
                                                      'Steer',
                                                      style: TextStyle(
                                                        fontSize: 10.5,
                                                        fontWeight:
                                                            FontWeight.w500,
                                                        color: t.textSecondary,
                                                      ),
                                                    ),
                                                  ],
                                                ),
                                              ),
                                            ),
                                          ),
                                          const SizedBox(width: 4),
                                          Tooltip(
                                            message: 'Remove from queue',
                                            child: InkWell(
                                              onTap: () => ctrl
                                                  .cancelQueuedPrompt(item.id),
                                              borderRadius:
                                                  BorderRadius.circular(7),
                                              child: Padding(
                                                padding:
                                                    const EdgeInsets.all(4),
                                                child: Icon(
                                                  LucideIcons.x,
                                                  size: 12.5,
                                                  color: t.textMuted,
                                                ),
                                              ),
                                            ),
                                          ),
                                        ],
                                      ),
                                    );
                                  },
                                ),
                              ),
                            ],
                          ),
                        ),
                      Flexible(
                        fit: expandFill ? FlexFit.tight : FlexFit.loose,
                        child: Builder(
                          builder: (_) {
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
                            isMaximized: _composerMaximized,
                            expandFill: expandFill,
                            onToggleMaximize: _toggleComposerMaximized,
                            onEditLastUserMessage: _editLastUserMessage,
                            markdownAutoFormatEnabled:
                                ctrl.markdownAutoFormatEnabled,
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
                            contextIndicatorEnabled:
                                ctrl.authStatus?.contextIndicatorEnabled ??
                                    true,
                            maxUploadSizeMb: ctrl.authStatus?.maxUploadSizeMb,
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
                            chatCollaborationEnabled:
                                ctrl.chatCollaborationEnabled,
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
                            customPrompts: ctrl.customPrompts,
                            customPromptsEnabled: ctrl.customPromptsEnabled,
                            customSkills: ctrl.customSkills,
                            customSkillsEnabled: ctrl.customSkillsEnabled,
                            onOpenPromptsSettings: () => _openSettings(
                              initialTab: _settingsTabIndexFor('Prompts'),
                            ),
                            onOpenSkillsSettings: () => _openSettings(
                              initialTab: _settingsTabIndexFor('Skills'),
                            ),
                            onToggleShareDevice: () {
                              if (activeConvId.isEmpty) {
                                final nextArmed = !_shareDeviceArmedForNewChat;
                                setState(
                                  () => _shareDeviceArmedForNewChat = nextArmed,
                                );
                                if (nextArmed && !dc.registered) {
                                  unawaited(dc.updateSettings(dc.settings));
                                }
                                return;
                              }
                              final nextAttached = !isDeviceShared;
                              if (nextAttached && !dc.registered) {
                                unawaited(dc.updateSettings(dc.settings));
                              }
                              unawaited(
                                dc.setAttached(activeConvId, nextAttached),
                              );
                            },
                            onInputChanged: ctrl.setComposerInput,
                            onSend: (text, {deliveryMode = 'steer'}) =>
                                ctrl.sendPrompt(
                                  text,
                                  deliveryMode: deliveryMode,
                                ),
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
                      ),
                    ],
                  );
                },
                ),
              ),
            ],
          ),
        ),
              );
            },
          ),
        );
      },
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
                ctrl.browserListenable,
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
                final showBrowserControl = ctrl.browserEnabledByAdmin &&
                    ctrl.activeConversationId.isNotEmpty;
                final browserState = ctrl.browserState;
                final browserRunning = browserState?.isRunning == true;
                final browserAgentActive = browserState?.agentActive == true;
                final browserOpen = ctrl.browserPanelOpen;
                final showArtifactsControl =
                    (ctrl.authStatus?.artifactsEnabled ?? true) &&
                        ctrl.artifacts.isNotEmpty;

                return Container(
                  height: 56,
                  padding: const EdgeInsets.symmetric(horizontal: 10),
                  decoration: BoxDecoration(
                    border: isDesktop
                        ? null
                        : Border(bottom: BorderSide(color: t.border)),
                  ),
                  child: Row(
                    children: [
                      if (showLeftMenuButton) ...[
                        _HeaderIconButton(
                          tooltip: 'Open sidebar',
                          onPressed: () => _setSidebarOpen(true),
                          icon: LucideIcons.panelLeft,
                        ),
                        const SizedBox(width: 2),
                        if (isDesktop)
                          _HeaderIconButton(
                            tooltip: 'New chat',
                            onPressed: () {
                              _setWorkspaceOpen(false);
                              ctrl.startNewChat();
                            },
                            icon: LucideIcons.squarePen,
                          ),
                      ],
                      Expanded(
                        child: Align(
                          alignment: Alignment.centerLeft,
                          child: ModelPickerTrigger(
                            key: _modelPickerKey,
                            models: ctrl.models,
                            selectedModelId: ctrl.selectedModelId,
                            thinkingLevel: ctrl.thinkingLevel,
                            splitByProvider:
                                ctrl.authStatus?.modelPickerSplitByProvider ??
                                    true,
                            onSelectModel: ctrl.selectModel,
                            onSelectThinkingLevel: ctrl.selectThinkingLevel,
                            onManageVisibility: () =>
                                _openSettings(initialTab: 1),
                          ),
                        ),
                      ),
                      if (isDesktop) ...[
                        if (ctrl.chatSharingEnabled && activeConv != null) ...[
                          _HeaderIconButton(
                            tooltip: 'Share chat',
                            onPressed: () => showShareDialog(
                              context,
                              controller: ctrl,
                              conversation: activeConv,
                            ),
                            icon: LucideIcons.share2,
                            color: (activeConv.shareToken?.isNotEmpty ?? false)
                                ? EnsembleTokens.cyan
                                : t.textSecondary,
                          ),
                          const SizedBox(width: 4),
                        ],
                        if (showArtifactsControl) ...[
                          _HeaderChipButton(
                            tooltip: 'Artifacts (${ctrl.artifacts.length})',
                            active: activeArtifact != null && !browserOpen,
                            onPressed: () {
                              if (activeArtifact != null && !browserOpen) {
                                ctrl.closeArtifact();
                              } else {
                                ctrl.openArtifact(ctrl.artifacts.first);
                              }
                            },
                            icon: LucideIcons.sparkles,
                            label: 'Artifacts (${ctrl.artifacts.length})',
                          ),
                          const SizedBox(width: 4),
                        ],
                        if (showBrowserControl) ...[
                          _HeaderChipButton(
                            tooltip: 'Browser',
                            active: browserOpen,
                            onPressed: ctrl.toggleBrowserPanel,
                            icon: LucideIcons.globe,
                            label: 'Browser',
                            dotColor: browserAgentActive
                                ? const Color(0xFF38BDF8)
                                : browserRunning
                                    ? EnsembleTokens.mint
                                    : null,
                          ),
                          const SizedBox(width: 4),
                        ],
                        if (containerActive)
                          _HeaderIconButton(
                            tooltip: 'End chat container',
                            onPressed: _confirmEndChat,
                            icon: LucideIcons.power,
                          ),
                      ] else ...[
                        _HeaderIconButton(
                          tooltip: 'New chat',
                          onPressed: () {
                            _setWorkspaceOpen(false);
                            ctrl.startNewChat();
                          },
                          icon: LucideIcons.squarePen,
                        ),
                        if (showArtifactsControl) ...[
                          const SizedBox(width: 2),
                          _HeaderIconButton(
                            tooltip: 'Artifacts (${ctrl.artifacts.length})',
                            active: activeArtifact != null && !browserOpen,
                            badgeCount: ctrl.artifacts.length,
                            onPressed: () {
                              if (activeArtifact != null && !browserOpen) {
                                ctrl.closeArtifact();
                              } else {
                                ctrl.openArtifact(ctrl.artifacts.first);
                              }
                            },
                            icon: LucideIcons.sparkles,
                          ),
                        ],
                        if (ctrl.chatSharingEnabled && activeConv != null) ...[
                          const SizedBox(width: 2),
                          _HeaderIconButton(
                            tooltip: 'Share chat',
                            onPressed: () => showShareDialog(
                              context,
                              controller: ctrl,
                              conversation: activeConv,
                            ),
                            icon: LucideIcons.share2,
                            color: (activeConv.shareToken?.isNotEmpty ?? false)
                                ? EnsembleTokens.cyan
                                : t.textSecondary,
                          ),
                        ],
                        const SizedBox(width: 2),
                        PopupMenuButton<String>(
                          tooltip: 'More actions',
                          color: t.popover,
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(12),
                            side: BorderSide(color: t.border),
                          ),
                          onSelected: (val) {
                            if (val == 'workspace') {
                              if (ctrl.activeConversationId.isEmpty) {
                                ctrl.showToast('Start a chat to open Workspace');
                              } else if (_workspaceOpen) {
                                _setWorkspaceOpen(false);
                              } else {
                                if (ctrl.activeArtifact != null) {
                                  ctrl.closeArtifact();
                                }
                                if (ctrl.browserPanelOpen) {
                                  ctrl.closeBrowserPanel();
                                }
                                _setWorkspaceOpen(true);
                              }
                            } else if (val == 'ports') {
                              if (ctrl.activeConversationId.isEmpty) {
                                ctrl.showToast('Start a chat to manage ports');
                              } else {
                                showPortsModal(
                                  context,
                                  controller: ctrl,
                                  conversationId: ctrl.activeConversationId,
                                );
                              }
                            } else if (val == 'browser') {
                              ctrl.toggleBrowserPanel();
                            } else if (val == 'end') {
                              _confirmEndChat();
                            }
                          },
                          itemBuilder: (_) => [
                            PopupMenuItem<String>(
                              value: 'workspace',
                              child: Row(
                                children: [
                                  Icon(
                                    LucideIcons.squareTerminal,
                                    size: 16,
                                    color: _workspaceOpen
                                        ? t.text
                                        : t.textSecondary,
                                  ),
                                  const SizedBox(width: 10),
                                  Expanded(
                                    child: Text(
                                      _workspaceOpen
                                          ? 'Back to Chat'
                                          : 'Workspace',
                                      style: TextStyle(
                                        fontSize: 13,
                                        fontWeight: FontWeight.w500,
                                        color: ctrl.activeConversationId.isEmpty
                                            ? t.textMuted
                                            : t.text,
                                      ),
                                    ),
                                  ),
                                ],
                              ),
                            ),
                            PopupMenuItem<String>(
                              value: 'ports',
                              child: Row(
                                children: [
                                  Icon(
                                    LucideIcons.network,
                                    size: 16,
                                    color: t.textSecondary,
                                  ),
                                  const SizedBox(width: 10),
                                  Expanded(
                                    child: Text(
                                      'Ports',
                                      style: TextStyle(
                                        fontSize: 13,
                                        fontWeight: FontWeight.w500,
                                        color: ctrl.activeConversationId.isEmpty
                                            ? t.textMuted
                                            : t.text,
                                      ),
                                    ),
                                  ),
                                ],
                              ),
                            ),
                            if (showBrowserControl)
                              PopupMenuItem<String>(
                                value: 'browser',
                                child: Row(
                                  children: [
                                    Icon(
                                      LucideIcons.globe,
                                      size: 16,
                                      color: t.textSecondary,
                                    ),
                                    const SizedBox(width: 10),
                                    Expanded(
                                      child: Text(
                                        'Browser',
                                        style: TextStyle(
                                          fontSize: 13,
                                          fontWeight: FontWeight.w500,
                                          color: t.text,
                                        ),
                                      ),
                                    ),
                                    if (browserAgentActive || browserRunning)
                                      Container(
                                        width: 7,
                                        height: 7,
                                        decoration: BoxDecoration(
                                          color: browserAgentActive
                                              ? const Color(0xFF38BDF8)
                                              : EnsembleTokens.mint,
                                          shape: BoxShape.circle,
                                        ),
                                      ),
                                  ],
                                ),
                              ),
                            if (containerActive)
                              const PopupMenuItem<String>(
                                value: 'end',
                                child: Row(
                                  children: [
                                    Icon(
                                      LucideIcons.power,
                                      size: 16,
                                      color: Color(0xFFFB7185),
                                    ),
                                    SizedBox(width: 10),
                                    Expanded(
                                      child: Text(
                                        'End chat container',
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        style: TextStyle(
                                          fontSize: 13,
                                          fontWeight: FontWeight.w500,
                                          color: Color(0xFFFB7185),
                                        ),
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                          ],
                          child: Container(
                            width: 36,
                            height: 36,
                            decoration: BoxDecoration(
                              color: _workspaceOpen
                                  ? t.surface
                                  : Colors.transparent,
                              borderRadius: BorderRadius.circular(8),
                            ),
                            child: Stack(
                              alignment: Alignment.center,
                              children: [
                                Icon(
                                  LucideIcons.ellipsis,
                                  size: 18,
                                  color: _workspaceOpen
                                      ? t.text
                                      : t.textSecondary,
                                ),
                                if (browserAgentActive || browserRunning)
                                  Positioned(
                                    top: 7,
                                    right: 7,
                                    child: Container(
                                      width: 6,
                                      height: 6,
                                      decoration: BoxDecoration(
                                        color: browserAgentActive
                                            ? const Color(0xFF38BDF8)
                                            : EnsembleTokens.mint,
                                        shape: BoxShape.circle,
                                      ),
                                    ),
                                  ),
                              ],
                            ),
                          ),
                        ),
                      ],
                    ],
                  ),
                );
              },
            ),
          ),
        ),

        // Connection lost / reconnecting banner
        ListenableBuilder(
          listenable: ctrl.authListenable,
          builder: (context, _) {
            return SpringCollapse(
              visible: ctrl.showConnectionLostBanner,
              child: Padding(
                padding: const EdgeInsets.fromLTRB(12, 6, 12, 6),
                child: Container(
                  key: const ValueKey('connection-lost-banner'),
                  padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                  decoration: BoxDecoration(
                    color: t.popover,
                    borderRadius: BorderRadius.circular(8),
                    border: Border.all(color: t.border),
                  ),
                  child: Row(
                    children: [
                      Container(
                        width: 7,
                        height: 7,
                        decoration: const BoxDecoration(
                          color: Color(0xFFF59E0B),
                          shape: BoxShape.circle,
                        ),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          'Connection lost — reconnecting and syncing chats…',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 12,
                            color: t.text,
                          ),
                        ),
                      ),
                      const SizedBox(width: 8),
                      InkWell(
                        onTap: ctrl.reconnectNow,
                        borderRadius: BorderRadius.circular(6),
                        child: Container(
                          height: 28,
                          padding: const EdgeInsets.symmetric(horizontal: 10),
                          alignment: Alignment.center,
                          decoration: BoxDecoration(
                            color: t.bg,
                            borderRadius: BorderRadius.circular(6),
                            border: Border.all(color: t.border),
                          ),
                          child: Text(
                            'Retry',
                            style: TextStyle(
                              fontSize: 11.5,
                              fontWeight: FontWeight.w500,
                              color: t.text,
                              height: 1.0,
                            ),
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            );
          },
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
                  _composerMaxCtrl,
                  _messageRevealCtrl,
                ]),
                builder: (context, child) {
                  final v = _composerDockCtrl.value;
                  final maxV = _composerMaxCtrl.value.clamp(0.0, 1.0);
                  final bgFade = (1.0 - maxV * 1.4).clamp(0.0, 1.0);
                  final revealV = _messageRevealCtrl.value.clamp(0.0, 1.0);
                  final emptyOpacity =
                      (1.0 - v * 2.2).clamp(0.0, 1.0) * bgFade;
                  final dockedOpacity = v.clamp(0.0, 1.0) * bgFade;
                  final messagesOpacity = min(dockedOpacity, revealV);
                  final hideEmpty =
                      maxV >= 0.999 || (v >= 0.999 && !_lastIsEmpty);
                  final hideDocked =
                      maxV >= 0.999 ||
                          (dockedOpacity <= 0.001 && _lastIsEmpty);

                  return GestureDetector(
                    behavior: HitTestBehavior.translucent,
                    onVerticalDragStart: (_) {
                      _newChatPullDy = 0.0;
                      _newChatPullTriggered = false;
                    },
                    onVerticalDragUpdate: (details) {
                      if (_newChatPullTriggered) return;
                      if (ctrl.activeConversationId.isNotEmpty ||
                          ctrl.messages.isNotEmpty) {
                        return;
                      }
                      final delta = details.primaryDelta ?? 0.0;
                      if (delta > 0) {
                        _newChatPullDy += delta;
                        if (_newChatPullDy >= 64.0) {
                          _newChatPullTriggered = true;
                          _modelPickerKey.currentState?.openPicker();
                        }
                      } else if (delta < -6.0) {
                        _newChatPullDy = 0.0;
                      }
                    },
                    onVerticalDragEnd: (details) {
                      if (!_newChatPullTriggered &&
                          ctrl.activeConversationId.isEmpty &&
                          ctrl.messages.isEmpty &&
                          _newChatPullDy >= 24.0 &&
                          (details.primaryVelocity ?? 0.0) >= 420.0) {
                        _modelPickerKey.currentState?.openPicker();
                      }
                      _newChatPullDy = 0.0;
                      _newChatPullTriggered = false;
                    },
                    child: CustomMultiChildLayout(
                      delegate: _ChatBodyLayoutDelegate(
                        dockProgress: v,
                        maximizeProgress: maxV,
                        isMaximizing: _composerMaximized || maxV > 0.001,
                        normalComposerHeight: _lastNormalComposerHeight,
                        onNormalHeightMeasured: (h) {
                          _lastNormalComposerHeight = h;
                        },
                      ),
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
                                    final anchorIdx =
                                        _chatAnchorIndex.clamp(0, msgs.length);
                                    final beforeCount = anchorIdx;
                                    final afterCount = msgs.length - anchorIdx;

                                    Widget buildMsgItem(ChatMessage msg,
                                        {double topPad = 0,
                                        double bottomPad = 0}) {
                                      final shouldAnimate =
                                          ctrl.shouldAnimateMessageEntrance(
                                                  msg.id) &&
                                              _playedEntranceIds.add(msg.id);
                                      if (shouldAnimate) {
                                        ctrl.markMessageEntrancePlayed(msg.id);
                                      }
                                      return Padding(
                                        padding: EdgeInsets.fromLTRB(
                                            16, topPad, 16, bottomPad),
                                        child: Center(
                                          child: ConstrainedBox(
                                            constraints: const BoxConstraints(
                                                maxWidth: 768),
                                            child: MessageItemView(
                                              key: ValueKey(msg.id),
                                              message: msg,
                                              editRequestNonce:
                                                  msg.id == _pendingEditMessageId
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
                                              resolveDownloadUrl: (cid, p) =>
                                                  ctrl.workspaceDownloadUrl(
                                                cid,
                                                p,
                                                inline: true,
                                              ),
                                              fetchBytes: ctrl
                                                  .downloadAuthenticatedBytes,
                                              downloadToFile:
                                                  ctrl.downloadToFile,
                                              onOpenArtifact: ctrl.openArtifact,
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
                                                  ? () => ctrl
                                                      .regenerateMessage(msg)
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
                                              onSwitchVersion:
                                                  msg.role == 'user'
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
                                                conversationId: conversationId,
                                                filename: filename,
                                                mimeType: mimeType,
                                                bytes: bytes,
                                              ),
                                            ),
                                          ),
                                        ),
                                      );
                                    }

                                    return Stack(
                                      children: [
                                        Listener(
                                          behavior: HitTestBehavior.translucent,
                                          onPointerSignal: _onChatPointerSignal,
                                          child: SelectionArea(
                                            child: CustomScrollView(
                                            key: const ValueKey(
                                                'chat_message_list'),
                                            controller: _scrollCtrl,
                                            anchor: 1.0,
                                            center: _kChatAnchorKey,
                                            slivers: [
                                              if (beforeCount > 0)
                                                SliverList(
                                                  key: _chatBeforeSliverKey,
                                                  delegate:
                                                      SliverChildBuilderDelegate(
                                                    (_, idx) {
                                                      final msgIdx =
                                                          beforeCount - 1 - idx;
                                                      final msg = msgs[msgIdx];
                                                      final isVeryTop =
                                                          msgIdx == 0;
                                                      final isLastOverall =
                                                          msgIdx ==
                                                              msgs.length - 1;
                                                      return buildMsgItem(
                                                        msg,
                                                        topPad: isVeryTop
                                                            ? 12
                                                            : 22,
                                                        bottomPad: isLastOverall
                                                            ? 20
                                                            : 0,
                                                      );
                                                    },
                                                    childCount: beforeCount,
                                                  ),
                                                ),
                                              const SliverToBoxAdapter(
                                                key: _kChatAnchorKey,
                                                child: SizedBox.shrink(),
                                              ),
                                              if (afterCount > 0)
                                                SliverList(
                                                  key: _chatAfterSliverKey,
                                                  delegate:
                                                      SliverChildBuilderDelegate(
                                                    (_, idx) {
                                                      final msgIdx =
                                                          anchorIdx + idx;
                                                      final msg = msgs[msgIdx];
                                                      final isVeryTop =
                                                          msgIdx == 0;
                                                      final isLastOverall =
                                                          msgIdx ==
                                                              msgs.length - 1;
                                                      return buildMsgItem(
                                                        msg,
                                                        topPad: isVeryTop
                                                            ? 12
                                                            : 22,
                                                        bottomPad: isLastOverall
                                                            ? 20
                                                            : 0,
                                                      );
                                                    },
                                                    childCount: afterCount,
                                                  ),
                                                ),
                                            ],
                                          ),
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
                                                shape: RoundedRectangleBorder(
                                                  borderRadius:
                                                      BorderRadius.circular(8),
                                                  side: BorderSide(
                                                      color: t.border),
                                                ),
                                                elevation: 6,
                                                child: InkWell(
                                                  mouseCursor:
                                                      SystemMouseCursors.click,
                                                  onTap: _scrollToBottom,
                                                  borderRadius:
                                                      BorderRadius.circular(8),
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
                    ),
                  );
                },
                child: composerArea,
              ),

              // Top Toast Notification
              ValueListenableBuilder<String?>(
                valueListenable: ctrl.toastNotifier,
                builder: (_, toast, _) {
                  if (toast == null) return const SizedBox.shrink();
                  final toastConvId = ctrl.toastConversationIdNotifier.value;
                  final isClickable =
                      toastConvId != null && toastConvId.isNotEmpty;
                  final isError = toast.toLowerCase().contains('fail') ||
                      toast.toLowerCase().contains('error') ||
                      toast.toLowerCase().contains('exceed');
                  return Positioned(
                    top: 12,
                    left: 16,
                    right: 16,
                    child: Semantics(
                      liveRegion: true,
                      button: isClickable,
                      child: Center(
                        child: SpringEntrance(
                          offsetY: -10,
                          duration: const Duration(milliseconds: 220),
                          child: Material(
                            color: Colors.transparent,
                            child: InkWell(
                              borderRadius: BorderRadius.circular(10),
                              onTap: isClickable
                                  ? () {
                                      ctrl.dismissToast();
                                      _setWorkspaceOpen(false);
                                      unawaited(
                                        ctrl.openConversation(toastConvId),
                                      );
                                    }
                                  : null,
                              child: Container(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 14,
                                  vertical: 8,
                                ),
                                decoration: BoxDecoration(
                                  color: t.popover.withValues(alpha: 0.96),
                                  borderRadius: BorderRadius.circular(10),
                                  border: Border.all(color: t.border),
                                  boxShadow: const [
                                    BoxShadow(
                                      color: Color(0x33000000),
                                      blurRadius: 16,
                                      offset: Offset(0, 6),
                                    ),
                                  ],
                                ),
                                child: Row(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    Icon(
                                      isError
                                          ? LucideIcons.info
                                          : LucideIcons.circleCheck,
                                      size: 14.5,
                                      color: isError
                                          ? const Color(0xFFF59E0B)
                                          : EnsembleTokens.mint,
                                    ),
                                    const SizedBox(width: 8),
                                    Flexible(
                                      child: Text(
                                        toast,
                                        maxLines: 2,
                                        overflow: TextOverflow.ellipsis,
                                        style: TextStyle(
                                          fontSize: 12.5,
                                          fontWeight: FontWeight.w500,
                                          color: t.text,
                                        ),
                                      ),
                                    ),
                                    if (isClickable) ...[
                                      const SizedBox(width: 4),
                                      Icon(
                                        LucideIcons.chevronRight,
                                        size: 14,
                                        color: t.textMuted,
                                      ),
                                    ],
                                  ],
                                ),
                              ),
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
                          maxUploadSizeMb: ctrl.authStatus?.maxUploadSizeMb,
                          onShowToast: ctrl.showToast,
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
              ctrl.browserListenable,
              ctrl.artifactWidthPctNotifier,
            ]),
            builder: (_, _) {
              final activeArtifact = ctrl.activeArtifact;
              final browserOpen =
                  ctrl.browserPanelOpen && ctrl.activeConversationId.isNotEmpty;
              final showBrowser = browserOpen ||
                  (activeArtifact == null && _lastRightPanelWasBrowser);
              final anyOpen = activeArtifact != null || browserOpen;
              return AnimatedBuilder(
                animation: _artifactCtrl,
                builder: (_, _) {
                  final art = activeArtifact ?? _lastArtifact;
                  final v = _artifactCtrl.value.clamp(0.0, 1.0);
                  if ((!showBrowser && art == null) ||
                      (v <= 0.001 && !anyOpen)) {
                    return const SizedBox.shrink();
                  }
                  final panelW = max(
                    320.0,
                    screenWidth * (ctrl.artifactWidthPct / 100.0),
                  );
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
                            child: Stack(
                              children: [
                                if (showBrowser &&
                                    ctrl.activeConversationId.isNotEmpty)
                                  BrowserViewerPanel(
                                    conversationId: ctrl.activeConversationId,
                                    state: ctrl.browserState ??
                                        BrowserSessionState.stopped(
                                          ctrl.activeConversationId,
                                        ),
                                    apiClient: ctrl.apiClient,
                                    onStart: ctrl.startBrowserSession,
                                    onStop: ctrl.stopBrowserSession,
                                    onClose: ctrl.closeBrowserPanel,
                                  )
                                else if (art != null)
                                  ArtifactViewerPanel(
                                    artifact: art,
                                    artifacts: ctrl.artifacts,
                                    onSelectArtifact: ctrl.openArtifact,
                                    onRefresh: ctrl.refreshArtifact,
                                    onClose: ctrl.closeArtifact,
                                    conversationId: ctrl.activeConversationId,
                                    resolveDownloadUrl: (cid, p) =>
                                        ctrl.workspaceDownloadUrl(
                                          cid,
                                          p,
                                          inline: true,
                                        ),
                                    fetchBytes: ctrl.downloadAuthenticatedBytes,
                                    onOpenWorkspaceFile: _openWorkspaceFile,
                                  ),
                                Positioned(
                                  top: 0,
                                  bottom: 0,
                                  left: 0,
                                  width: 8,
                                  child: MouseRegion(
                                    cursor: SystemMouseCursors.resizeColumn,
                                    onEnter: (_) => setState(
                                      () => _hoveringArtifactResize = true,
                                    ),
                                    onExit: (_) => setState(
                                      () => _hoveringArtifactResize = false,
                                    ),
                                    child: GestureDetector(
                                      behavior: HitTestBehavior.translucent,
                                      onHorizontalDragStart: (d) {
                                        _artifactDragStartX =
                                            d.globalPosition.dx;
                                        _artifactDragStartPct =
                                            ctrl.artifactWidthPct;
                                        setState(
                                          () => _draggingArtifactResize = true,
                                        );
                                      },
                                      onHorizontalDragUpdate: (d) {
                                        final deltaPct =
                                            ((_artifactDragStartX -
                                                        d.globalPosition.dx) /
                                                    max(1.0, screenWidth)) *
                                                100.0;
                                        ctrl.setArtifactWidthPct(
                                          _artifactDragStartPct + deltaPct,
                                        );
                                      },
                                      onHorizontalDragEnd: (_) {
                                        setState(
                                          () => _draggingArtifactResize = false,
                                        );
                                        ctrl.persistArtifactWidthPct();
                                      },
                                      onHorizontalDragCancel: () {
                                        setState(
                                          () => _draggingArtifactResize = false,
                                        );
                                        ctrl.persistArtifactWidthPct();
                                      },
                                      onDoubleTap: () {
                                        ctrl.setArtifactWidthPct(
                                          48.0,
                                          persist: true,
                                        );
                                      },
                                      child: Center(
                                        child: AnimatedContainer(
                                          duration: const Duration(
                                            milliseconds: 140,
                                          ),
                                          width: _draggingArtifactResize ? 3 : 2,
                                          height:
                                              _draggingArtifactResize ? 56 : 36,
                                          decoration: BoxDecoration(
                                            color: _draggingArtifactResize
                                                ? t.text
                                                : _hoveringArtifactResize
                                                    ? t.textMuted.withValues(
                                                        alpha: 0.6,
                                                      )
                                                    : Colors.transparent,
                                            borderRadius:
                                                BorderRadius.circular(999),
                                          ),
                                        ),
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
              ctrl.browserListenable,
            ]),
            builder: (context, _) {
              final drawerW =
                  min(max(ctrl.sidebarWidth, 280.0), screenWidth * 0.84);
              final activeArtifact = ctrl.activeArtifact;
              final browserOpen =
                  ctrl.browserPanelOpen && ctrl.activeConversationId.isNotEmpty;
              return Stack(
                children: [
                  // Anywhere horizontal swipe opens sidebar cleanly
                  GestureDetector(
                    behavior: HitTestBehavior.translucent,
                    onHorizontalDragUpdate: (details) {
                      if (_sidebarOpen ||
                          activeArtifact != null ||
                          browserOpen ||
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
                          browserOpen ||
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
                                    maxUploadSizeMb:
                                        ctrl.authStatus?.maxUploadSizeMb,
                                    onShowToast: ctrl.showToast,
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
                      final showBrowser = browserOpen ||
                          (activeArtifact == null && _lastRightPanelWasBrowser);
                      final anyOpen = activeArtifact != null || browserOpen;
                      final v = _artifactCtrl.value;
                      if ((!showBrowser && art == null) ||
                          (v <= 0.001 && !anyOpen)) {
                        return const SizedBox.shrink();
                      }
                      return Positioned.fill(
                        child: IgnorePointer(
                          ignoring: !anyOpen,
                          child: Transform.translate(
                            offset: Offset(screenWidth * (1.0 - v), 0),
                            child: SafeArea(
                              child: (showBrowser &&
                                      ctrl.activeConversationId.isNotEmpty)
                                  ? BrowserViewerPanel(
                                      conversationId: ctrl.activeConversationId,
                                      state: ctrl.browserState ??
                                          BrowserSessionState.stopped(
                                            ctrl.activeConversationId,
                                          ),
                                      apiClient: ctrl.apiClient,
                                      onStart: ctrl.startBrowserSession,
                                      onStop: ctrl.stopBrowserSession,
                                      onClose: ctrl.closeBrowserPanel,
                                    )
                                  : ArtifactViewerPanel(
                                      artifact: art!,
                                      artifacts: ctrl.artifacts,
                                      onSelectArtifact: ctrl.openArtifact,
                                      onRefresh: ctrl.refreshArtifact,
                                      onClose: ctrl.closeArtifact,
                                      conversationId: ctrl.activeConversationId,
                                      resolveDownloadUrl: (cid, p) =>
                                          ctrl.workspaceDownloadUrl(
                                            cid,
                                            p,
                                            inline: true,
                                          ),
                                      fetchBytes:
                                          ctrl.downloadAuthenticatedBytes,
                                      onOpenWorkspaceFile: _openWorkspaceFile,
                                    ),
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
          borderRadius: BorderRadius.circular(8),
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
  _ChatBodyLayoutDelegate({
    required this.dockProgress,
    this.maximizeProgress = 0.0,
    this.isMaximizing = false,
    this.normalComposerHeight = 112.0,
    this.onNormalHeightMeasured,
  });

  final double dockProgress;
  final double maximizeProgress;
  final bool isMaximizing;
  final double normalComposerHeight;
  final ValueChanged<double>? onNormalHeightMeasured;

  @override
  void performLayout(Size size) {
    final widthConstraints = BoxConstraints(
      minWidth: size.width,
      maxWidth: size.width,
      maxHeight: size.height,
    );

    final footerSize = layoutChild(_ChatSlot.footer, widthConstraints);
    final maxComposerH = max(0.0, size.height - footerSize.height);
    final maxV = maximizeProgress.clamp(0.0, 1.0);
    final targetExpandedH = max(0.0, maxComposerH - 6.0);

    final Size composerSize;
    final double baseH;
    if (!isMaximizing && maxV <= 0.001) {
      composerSize = layoutChild(
        _ChatSlot.composer,
        BoxConstraints(
          minWidth: size.width,
          maxWidth: size.width,
          maxHeight: maxComposerH,
        ),
      );
      baseH = composerSize.height;
      onNormalHeightMeasured?.call(baseH);
    } else {
      baseH = min(normalComposerHeight, targetExpandedH);
      final animH = (baseH + (targetExpandedH - baseH) * maxV)
          .clamp(baseH, maxComposerH);
      composerSize = layoutChild(
        _ChatSlot.composer,
        BoxConstraints.tightFor(
          width: size.width,
          height: animH,
        ),
      );
    }

    final headingSize = layoutChild(_ChatSlot.heading, widthConstraints);
    final chipsSize = layoutChild(_ChatSlot.chips, widthConstraints);

    final dockedY = max(0.0, size.height - footerSize.height - 6.0 - baseH);
    final totalEmptyH =
        headingSize.height + 22.0 + baseH + 16.0 + chipsSize.height;
    final availableCenterH = max(0.0, size.height - footerSize.height);
    final maxEmptyTop = max(8.0, dockedY - headingSize.height - 22.0);
    final emptyTop = ((availableCenterH - (totalEmptyH + 24.0)) / 2.0)
        .clamp(8.0, maxEmptyTop);
    final minCenteredY = min(8.0, dockedY);
    final centeredY =
        (emptyTop + headingSize.height + 22.0).clamp(minCenteredY, dockedY);
    final normalY = centeredY + (dockedY - centeredY) * dockProgress;
    final composerY = (normalY + (0.0 - normalY) * maxV)
        .clamp(0.0, max(0.0, size.height - footerSize.height))
        .toDouble();

    final messagesH = max(0.0, normalY - 4.0);
    layoutChild(
      _ChatSlot.messages,
      BoxConstraints.tightFor(width: size.width, height: messagesH),
    );

    positionChild(_ChatSlot.messages, Offset.zero);
    positionChild(_ChatSlot.composer, Offset(0, composerY));
    positionChild(
      _ChatSlot.heading,
      Offset(0, normalY - 22.0 - headingSize.height),
    );
    positionChild(
      _ChatSlot.chips,
      Offset(0, normalY + baseH + 16.0),
    );
    positionChild(
      _ChatSlot.footer,
      Offset(0, size.height - footerSize.height),
    );
  }

  @override
  bool shouldRelayout(covariant _ChatBodyLayoutDelegate oldDelegate) =>
      oldDelegate.dockProgress != dockProgress ||
      oldDelegate.maximizeProgress != maximizeProgress ||
      oldDelegate.isMaximizing != isMaximizing ||
      oldDelegate.normalComposerHeight != normalComposerHeight;
}

class _HeaderIconButton extends StatelessWidget {
  const _HeaderIconButton({
    required this.tooltip,
    required this.icon,
    required this.onPressed,
    this.active = false,
    this.color,
    this.badgeCount,
  });

  final String tooltip;
  final IconData icon;
  final VoidCallback onPressed;
  final bool active;
  final Color? color;
  final int? badgeCount;

  @override
  Widget build(BuildContext context) {
    final t = context.tokens;
    final fg = color ?? (active ? t.text : t.textSecondary);
    return Tooltip(
      message: tooltip,
      child: InkWell(
        mouseCursor: SystemMouseCursors.click,
        onTap: onPressed,
        borderRadius: BorderRadius.circular(10),
        hoverColor: t.surface.withValues(alpha: 0.9),
        child: Container(
          width: 36,
          height: 36,
          decoration: BoxDecoration(
            color: active ? t.surface : Colors.transparent,
            borderRadius: BorderRadius.circular(10),
          ),
          child: Stack(
            alignment: Alignment.center,
            children: [
              Icon(icon, size: 17.5, color: fg),
              if (badgeCount != null && badgeCount! > 0)
                Positioned(
                  top: 4,
                  right: 4,
                  child: Container(
                    constraints: const BoxConstraints(minWidth: 15, minHeight: 15),
                    padding: const EdgeInsets.symmetric(horizontal: 4),
                    decoration: BoxDecoration(
                      color: t.text,
                      borderRadius: BorderRadius.circular(999),
                    ),
                    child: Center(
                      child: Text(
                        '$badgeCount',
                        style: TextStyle(
                          fontSize: 9.5,
                          height: 1.1,
                          fontWeight: FontWeight.w600,
                          color: t.bg,
                        ),
                      ),
                    ),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

class _HeaderChipButton extends StatelessWidget {
  const _HeaderChipButton({
    required this.tooltip,
    required this.icon,
    required this.label,
    required this.onPressed,
    this.active = false,
    this.dotColor,
  });

  final String tooltip;
  final IconData icon;
  final String label;
  final VoidCallback onPressed;
  final bool active;
  final Color? dotColor;

  @override
  Widget build(BuildContext context) {
    final t = context.tokens;
    final fg = active ? t.text : t.textSecondary;
    return Tooltip(
      message: tooltip,
      child: InkWell(
        mouseCursor: SystemMouseCursors.click,
        onTap: onPressed,
        borderRadius: BorderRadius.circular(10),
        hoverColor: t.surface.withValues(alpha: 0.9),
        child: Container(
          height: 36,
          padding: const EdgeInsets.symmetric(horizontal: 10),
          decoration: BoxDecoration(
            color: active ? t.surface : Colors.transparent,
            borderRadius: BorderRadius.circular(10),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(icon, size: 15.5, color: fg),
              const SizedBox(width: 6),
              Text(
                label,
                style: TextStyle(
                  fontSize: 12.5,
                  fontWeight: FontWeight.w500,
                  color: fg,
                ),
              ),
              if (dotColor != null) ...[
                const SizedBox(width: 6),
                Container(
                  width: 6,
                  height: 6,
                  decoration: BoxDecoration(
                    color: dotColor,
                    shape: BoxShape.circle,
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}
