import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import '../models/ensemble_types.dart';
import '../theme/ensemble_theme.dart';
import 'brand_icons.dart';
import 'smooth_scroll.dart';
import 'spring_animations.dart';

/// Groups conversations in the exact display order used by [EnsembleSidebar]
/// (Pinned -> Today -> Yesterday -> Previous 7 Days -> Older).
List<Conversation> orderedSidebarConversations(List<Conversation> items) {
  final now = DateTime.now();
  final startOfToday =
      DateTime(now.year, now.month, now.day).millisecondsSinceEpoch;
  final startOfYesterday = startOfToday - 86400000;
  final startOfWeek = startOfToday - 6 * 86400000;

  final pinned = <Conversation>[];
  final today = <Conversation>[];
  final yesterday = <Conversation>[];
  final week = <Conversation>[];
  final older = <Conversation>[];

  for (final c in items) {
    if (c.pinned) {
      pinned.add(c);
    } else if (c.updatedAt >= startOfToday) {
      today.add(c);
    } else if (c.updatedAt >= startOfYesterday) {
      yesterday.add(c);
    } else if (c.updatedAt >= startOfWeek) {
      week.add(c);
    } else {
      older.add(c);
    }
  }

  return [...pinned, ...today, ...yesterday, ...week, ...older];
}

class EnsembleSidebar extends StatefulWidget {
  const EnsembleSidebar({
    super.key,
    required this.user,
    required this.models,
    required this.conversations,
    required this.activeConversationId,
    required this.darkMode,
    required this.draftsByConversation,
    required this.newChatDraft,
    required this.sidebarWidth,
    required this.isMobileDrawer,
    required this.onResizeWidth,
    this.onResizeEnd,
    required this.onSelectConversation,
    required this.onNewChat,
    required this.onDeleteConversation,
    required this.onTogglePin,
    this.sharingEnabled = true,
    this.chatCollaborationEnabled = true,
    this.onShareConversation,
    required this.onToggleTheme,
    required this.onOpenSettings,
    this.onOpenShortcuts,
    required this.onLogout,
    required this.onClose,
    this.searchOpenNonce = 0,
    this.runningConversationIds = const {},
    this.onDiscardNewChatDraft,
  });

  final UserPublic user;
  final List<UserModelOption> models;
  final List<Conversation> conversations;
  final String activeConversationId;
  final bool darkMode;
  final Map<String, String> draftsByConversation;
  final String newChatDraft;
  final double sidebarWidth;
  final bool isMobileDrawer;
  final ValueChanged<double> onResizeWidth;
  final VoidCallback? onResizeEnd;
  final ValueChanged<String> onSelectConversation;
  final VoidCallback onNewChat;
  final ValueChanged<Conversation> onDeleteConversation;
  final ValueChanged<Conversation> onTogglePin;
  final bool sharingEnabled;
  final bool chatCollaborationEnabled;
  final ValueChanged<Conversation>? onShareConversation;
  final VoidCallback onToggleTheme;
  final VoidCallback onOpenSettings;
  final VoidCallback? onOpenShortcuts;
  final VoidCallback onLogout;
  final VoidCallback onClose;
  final int searchOpenNonce;
  final Set<String> runningConversationIds;
  final VoidCallback? onDiscardNewChatDraft;

  @override
  State<EnsembleSidebar> createState() => _EnsembleSidebarState();
}

class _EnsembleSidebarState extends State<EnsembleSidebar> {
  bool _searchOpen = false;
  final _searchCtrl = TextEditingController();
  final _searchFocusNode = FocusNode();
  final _listScrollCtrl = SmoothScrollController();
  bool _accountMenuOpen = false;
  bool _draggingWidth = false;
  bool _hoveringResize = false;
  double _dragStartGlobalX = 0.0;
  double _dragStartWidth = 0.0;

  void _focusAndSelectSearch() {
    _searchFocusNode.requestFocus();
    if (_searchCtrl.text.isNotEmpty) {
      _searchCtrl.selection = TextSelection(
        baseOffset: 0,
        extentOffset: _searchCtrl.text.length,
      );
    }
  }

  @override
  void initState() {
    super.initState();
    if (widget.searchOpenNonce > 0) {
      _searchOpen = true;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _focusAndSelectSearch();
      });
    }
  }

  @override
  void didUpdateWidget(covariant EnsembleSidebar oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.searchOpenNonce != oldWidget.searchOpenNonce &&
        widget.searchOpenNonce > 0) {
      if (!_searchOpen) {
        setState(() => _searchOpen = true);
      }
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _focusAndSelectSearch();
      });
    }
  }

  @override
  void dispose() {
    _searchCtrl.dispose();
    _searchFocusNode.dispose();
    _listScrollCtrl.dispose();
    super.dispose();
  }

  List<({String label, List<Conversation> items})> _groupConversations(
    List<Conversation> items,
  ) {
    final now = DateTime.now();
    final startOfToday = DateTime(now.year, now.month, now.day).millisecondsSinceEpoch;
    final startOfYesterday = startOfToday - 86400000;
    final startOfWeek = startOfToday - 6 * 86400000;

    final pinned = <Conversation>[];
    final today = <Conversation>[];
    final yesterday = <Conversation>[];
    final week = <Conversation>[];
    final older = <Conversation>[];

    for (final c in items) {
      if (c.pinned) {
        pinned.add(c);
      } else if (c.updatedAt >= startOfToday) {
        today.add(c);
      } else if (c.updatedAt >= startOfYesterday) {
        yesterday.add(c);
      } else if (c.updatedAt >= startOfWeek) {
        week.add(c);
      } else {
        older.add(c);
      }
    }

    return [
      if (pinned.isNotEmpty) (label: 'Pinned', items: pinned),
      if (today.isNotEmpty) (label: 'Today', items: today),
      if (yesterday.isNotEmpty) (label: 'Yesterday', items: yesterday),
      if (week.isNotEmpty) (label: 'Previous 7 Days', items: week),
      if (older.isNotEmpty) (label: 'Older', items: older),
    ];
  }

  @override
  Widget build(BuildContext context) {
    final t = context.tokens;
    final q = _searchCtrl.text.trim().toLowerCase();
    final filtered = q.isEmpty
        ? widget.conversations
        : widget.conversations
            .where((c) => c.title.toLowerCase().contains(q))
            .toList();
    final groups = _groupConversations(filtered);

    final modelIcons = {
      for (final m in widget.models) m.id: m.iconKey,
    };

    final listItems = <_SidebarListItem>[];
    if (widget.newChatDraft.trim().isNotEmpty &&
        (q.isEmpty || widget.newChatDraft.toLowerCase().contains(q))) {
      listItems.add(
        _SidebarDraftItem(
          widget.newChatDraft.trim().replaceAll(RegExp(r'\s+'), ' '),
        ),
      );
    }
    if (groups.isEmpty) {
      listItems.add(const _SidebarEmptyItem());
    } else {
      for (final g in groups) {
        listItems.add(_SidebarGroupHeaderItem(g.label));
        for (final conv in g.items) {
          listItems.add(_SidebarConversationItem(conv));
        }
      }
    }

    final content = SizedBox(
      width: widget.isMobileDrawer ? 280 : widget.sidebarWidth,
      child: Material(
        color: t.sidebar,
        child: DecoratedBox(
          decoration: BoxDecoration(
            border: Border(right: BorderSide(color: t.border)),
          ),
          child: SafeArea(
        right: false,
        child: Stack(
          children: [
            Column(
              children: [
                // Header — preserves original comfortable button inset from edges;
                // falls back to icon-only Ensemble logo when space is too narrow for the wordmark.
                SizedBox(
                  height: 56,
                  child: Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 10),
                    child: Row(
                      children: [
                        IconButton(
                          onPressed: widget.onClose,
                          tooltip: 'Close sidebar',
                          icon: Icon(
                            LucideIcons.panelLeftClose,
                            size: 19,
                            color: t.textSecondary,
                          ),
                        ),
                        Expanded(
                          child: LayoutBuilder(
                            builder: (context, constraints) {
                              final showWordmark = constraints.maxWidth >= 96;
                              return Align(
                                alignment: Alignment.centerLeft,
                                child: Tooltip(
                                  message: 'Ensemble',
                                  child: InkWell(
                                    mouseCursor: SystemMouseCursors.click,
                                    hoverColor:
                                        t.surfaceHover.withValues(alpha: 0.85),
                                    onTap: () {
                                      widget.onNewChat();
                                      if (widget.isMobileDrawer) {
                                        widget.onClose();
                                      }
                                    },
                                    borderRadius: BorderRadius.circular(8),
                                    child: Padding(
                                      padding: const EdgeInsets.symmetric(
                                        horizontal: 4,
                                        vertical: 4,
                                      ),
                                      child: Row(
                                        mainAxisSize: MainAxisSize.min,
                                        children: [
                                          const ModelIcon(
                                            iconKey: ModelIconKey.ensemble,
                                            size: 20,
                                          ),
                                          if (showWordmark) ...[
                                            const SizedBox(width: 6),
                                            Flexible(
                                              child: Text(
                                                'Ensemble',
                                                maxLines: 1,
                                                softWrap: false,
                                                overflow: TextOverflow.clip,
                                                style: TextStyle(
                                                  fontSize: 14,
                                                  fontWeight: FontWeight.w600,
                                                  letterSpacing: -0.2,
                                                  color: t.text,
                                                ),
                                              ),
                                            ),
                                          ],
                                        ],
                                      ),
                                    ),
                                  ),
                                ),
                              );
                            },
                          ),
                        ),
                        IconButton(
                          onPressed: () {
                            setState(() {
                              _searchOpen = !_searchOpen;
                              if (!_searchOpen) {
                                _searchCtrl.clear();
                              } else {
                                WidgetsBinding.instance
                                    .addPostFrameCallback((_) {
                                  if (mounted) _searchFocusNode.requestFocus();
                                });
                              }
                            });
                          },
                          tooltip: 'Search chats',
                          icon: Icon(
                            LucideIcons.search,
                            size: 18,
                            color: t.textSecondary,
                          ),
                        ),
                        IconButton(
                          onPressed: () {
                            widget.onNewChat();
                            if (widget.isMobileDrawer) widget.onClose();
                          },
                          tooltip: 'New chat',
                          icon: Icon(
                            LucideIcons.squarePen,
                            size: 18,
                            color: t.textSecondary,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),

                // New Chat & Workspace action rows
                Padding(
                  padding: const EdgeInsets.fromLTRB(8, 0, 8, 6),
                  child: Column(
                    children: [
                      InkWell(
                        mouseCursor: SystemMouseCursors.click,
                        hoverColor: t.surfaceHover.withValues(alpha: 0.85),
                        onTap: () {
                          widget.onNewChat();
                          if (widget.isMobileDrawer) widget.onClose();
                        },
                        borderRadius: BorderRadius.circular(10),
                        child: Padding(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 10,
                            vertical: 10,
                          ),
                          child: Row(
                            children: [
                              Icon(
                                LucideIcons.squarePen,
                                size: 16,
                                color: t.textSecondary,
                              ),
                              const SizedBox(width: 10),
                              Flexible(
                                child: Text(
                                  'New chat',
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(fontSize: 14, color: t.text),
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ],
                  ),
                ),

                // Collapsible Search
                SpringCollapse(
                  visible: _searchOpen,
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(10, 0, 10, 8),
                    child: Focus(
                      onKeyEvent: (_, event) {
                        if (event is KeyDownEvent &&
                            event.logicalKey == LogicalKeyboardKey.escape) {
                          _searchCtrl.clear();
                          setState(() => _searchOpen = false);
                          _searchFocusNode.unfocus();
                          return KeyEventResult.handled;
                        }
                        return KeyEventResult.ignored;
                      },
                      child: TextField(
                        controller: _searchCtrl,
                        focusNode: _searchFocusNode,
                        autofocus: true,
                        onChanged: (_) => setState(() {}),
                        style: TextStyle(fontSize: 13.5, color: t.text),
                        decoration: InputDecoration(
                          isDense: true,
                          hintText: 'Search chats...',
                          hintStyle: TextStyle(color: t.textMuted),
                          prefixIcon: Icon(
                            LucideIcons.search,
                            size: 14,
                            color: t.textMuted,
                          ),
                          suffixIcon: q.isNotEmpty
                              ? IconButton(
                                  tooltip: 'Clear search',
                                  onPressed: () {
                                    _searchCtrl.clear();
                                    setState(() {});
                                  },
                                  icon: Icon(
                                    LucideIcons.x,
                                    size: 13,
                                    color: t.textMuted,
                                  ),
                                )
                              : null,
                          filled: true,
                          fillColor: t.bg,
                          contentPadding: const EdgeInsets.symmetric(
                            horizontal: 10,
                            vertical: 9,
                          ),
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
                    ),
                  ),
                ),

                // Conversations list (lazily built)
                Expanded(
                  child: ListView.builder(
                    controller: _listScrollCtrl,
                    padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                    itemCount: listItems.length,
                    itemBuilder: (_, idx) {
                      final item = listItems[idx];
                      switch (item) {
                        case _SidebarDraftItem(:final snippet):
                          return _NewChatDraftRow(
                            snippet: snippet,
                            isActive: widget.activeConversationId.isEmpty,
                            onTap: () {
                              widget.onNewChat();
                              if (widget.isMobileDrawer) widget.onClose();
                            },
                            onDiscard: widget.onDiscardNewChatDraft,
                          );
                        case _SidebarEmptyItem():
                          return Padding(
                            padding: const EdgeInsets.symmetric(vertical: 32),
                            child: Center(
                              child: Text(
                                q.isNotEmpty
                                    ? 'No matching chats'
                                    : 'No chats yet',
                                style: TextStyle(fontSize: 12, color: t.textMuted),
                              ),
                            ),
                          );
                        case _SidebarGroupHeaderItem(:final label):
                          return Padding(
                            padding: const EdgeInsets.fromLTRB(10, 10, 10, 4),
                            child: Text(
                              label,
                              style: TextStyle(
                                fontSize: 11.5,
                                fontWeight: FontWeight.w500,
                                color: t.textMuted,
                              ),
                            ),
                          );
                        case _SidebarConversationItem(:final conv):
                          final row = RepaintBoundary(
                            child: _ConversationRow(
                              key: ValueKey(conv.id),
                              conv: conv,
                              iconKey: modelIcons[conv.modelEntryId] ??
                                  ModelIconKey.ensemble,
                              isRunning: conv.isRunning ||
                                  widget.runningConversationIds
                                      .contains(conv.id),
                              isActive: conv.id == widget.activeConversationId,
                              isMobile: widget.isMobileDrawer,
                              draftText:
                                  widget.draftsByConversation[conv.id] ?? '',
                              onSelect: () {
                                widget.onSelectConversation(conv.id);
                                if (widget.isMobileDrawer) widget.onClose();
                              },
                              onTogglePin: () => widget.onTogglePin(conv),
                              onShare: widget.sharingEnabled &&
                                      widget.onShareConversation != null
                                  ? () => widget.onShareConversation!(conv)
                                  : null,
                              onDelete: () => widget.onDeleteConversation(conv),
                            ),
                          );
                          if (!widget.chatCollaborationEnabled ||
                              widget.isMobileDrawer) {
                            return row;
                          }
                          return Draggable<String>(
                            data: conv.id,
                            feedback: Material(
                              color: Colors.transparent,
                              child: Container(
                                constraints:
                                    const BoxConstraints(maxWidth: 260),
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 12,
                                  vertical: 8,
                                ),
                                decoration: BoxDecoration(
                                  color: t.popover,
                                  borderRadius: BorderRadius.circular(12),
                                  border: Border.all(
                                    color: EnsembleTokens.mint
                                        .withValues(alpha: 0.6),
                                  ),
                                  boxShadow: const [
                                    BoxShadow(
                                      color: Color(0x40000000),
                                      blurRadius: 16,
                                      offset: Offset(0, 6),
                                    ),
                                  ],
                                ),
                                child: Row(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    Icon(
                                      LucideIcons.messageSquarePlus,
                                      size: 14,
                                      color: EnsembleTokens.mint,
                                    ),
                                    const SizedBox(width: 8),
                                    Flexible(
                                      child: Text(
                                        conv.title,
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        style: TextStyle(
                                          fontSize: 12.5,
                                          fontWeight: FontWeight.w500,
                                          color: t.text,
                                        ),
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            ),
                            childWhenDragging: Opacity(
                              opacity: 0.45,
                              child: row,
                            ),
                            child: row,
                          );
                      }
                    },
                  ),
                ),

                // Account Popover Menu
                if (_accountMenuOpen)
                  TapRegion(
                    onTapOutside: (_) {
                      if (_accountMenuOpen) {
                        setState(() => _accountMenuOpen = false);
                      }
                    },
                    child: SpringEntrance(
                    offsetY: 8,
                    initialScale: 0.97,
                    duration: const Duration(milliseconds: 200),
                    child: Container(
                      margin: const EdgeInsets.fromLTRB(8, 0, 8, 6),
                      decoration: BoxDecoration(
                        borderRadius: BorderRadius.circular(16),
                        border: Border.all(color: t.border),
                        boxShadow: const [
                          BoxShadow(
                            color: Color(0x40000000),
                            blurRadius: 24,
                            offset: Offset(0, 8),
                          ),
                        ],
                      ),
                      clipBehavior: Clip.antiAlias,
                      child: Material(
                        color: t.popover,
                        child: Padding(
                          padding: const EdgeInsets.all(6),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: [
                          Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 10,
                              vertical: 8,
                            ),
                            decoration: BoxDecoration(
                              border: Border(bottom: BorderSide(color: t.border)),
                            ),
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  widget.user.username,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    fontSize: 13,
                                    fontWeight: FontWeight.w600,
                                    color: t.text,
                                  ),
                                ),
                                Text(
                                  widget.user.email,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    fontSize: 11,
                                    color: t.textMuted,
                                  ),
                                ),
                              ],
                            ),
                          ),
                          const SizedBox(height: 4),
                          _AccountMenuItem(
                            icon: LucideIcons.settings,
                            label: 'Settings',
                            onTap: () {
                              setState(() => _accountMenuOpen = false);
                              if (widget.isMobileDrawer) widget.onClose();
                              widget.onOpenSettings();
                            },
                          ),
                          if (widget.onOpenShortcuts != null)
                            _AccountMenuItem(
                              icon: LucideIcons.keyboard,
                              label: 'Keyboard Shortcuts',
                              onTap: () {
                                setState(() => _accountMenuOpen = false);
                                if (widget.isMobileDrawer) widget.onClose();
                                widget.onOpenShortcuts!();
                              },
                            ),
                          _AccountMenuItem(
                            icon: widget.darkMode
                                ? LucideIcons.sun
                                : LucideIcons.moon,
                            label: widget.darkMode ? 'Light mode' : 'Dark mode',
                            onTap: () {
                              setState(() => _accountMenuOpen = false);
                              widget.onToggleTheme();
                            },
                          ),
                          Divider(color: t.border, height: 10),
                          _AccountMenuItem(
                            icon: LucideIcons.logOut,
                            label: 'Sign out',
                            color: const Color(0xFFFB7185),
                            onTap: () {
                              setState(() => _accountMenuOpen = false);
                              widget.onLogout();
                            },
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
                  ),
              ),

                // Bottom Account Button
                Container(
                  padding: const EdgeInsets.all(8),
                  decoration: BoxDecoration(
                    border: Border(top: BorderSide(color: t.border)),
                  ),
                  child: InkWell(
                    mouseCursor: SystemMouseCursors.click,
                    hoverColor: t.surfaceHover.withValues(alpha: 0.85),
                    onTap: () =>
                        setState(() => _accountMenuOpen = !_accountMenuOpen),
                    borderRadius: BorderRadius.circular(12),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 10,
                        vertical: 8,
                      ),
                      child: Row(
                        children: [
                          Container(
                            width: 32,
                            height: 32,
                            decoration: BoxDecoration(
                              color: t.surface,
                              shape: BoxShape.circle,
                            ),
                            child: Center(
                              child: Text(
                                widget.user.username.isNotEmpty
                                    ? widget.user.username[0].toUpperCase()
                                    : 'U',
                                style: TextStyle(
                                  fontSize: 12,
                                  fontWeight: FontWeight.w600,
                                  color: t.text,
                                ),
                              ),
                            ),
                          ),
                          const SizedBox(width: 10),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  widget.user.username,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    fontSize: 13,
                                    fontWeight: FontWeight.w500,
                                    color: t.text,
                                  ),
                                ),
                                Text(
                                  widget.user.role.isEmpty
                                      ? 'User'
                                      : '${widget.user.role[0].toUpperCase()}${widget.user.role.substring(1)}',
                                  style: TextStyle(
                                    fontSize: 11,
                                    color: t.textMuted,
                                  ),
                                ),
                              ],
                            ),
                          ),
                          AnimatedRotation(
                            turns: _accountMenuOpen ? 0.5 : 0.0,
                            duration: const Duration(milliseconds: 200),
                            child: Icon(
                              LucideIcons.chevronUp,
                              size: 16,
                              color: t.textMuted,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ],
            ),

            // Desktop resize drag handle
            if (!widget.isMobileDrawer)
              Positioned(
                top: 0,
                bottom: 0,
                right: 0,
                width: 7,
                child: MouseRegion(
                  cursor: SystemMouseCursors.resizeColumn,
                  onEnter: (_) => setState(() => _hoveringResize = true),
                  onExit: (_) => setState(() => _hoveringResize = false),
                  child: GestureDetector(
                    behavior: HitTestBehavior.translucent,
                    onHorizontalDragStart: (d) {
                      _dragStartGlobalX = d.globalPosition.dx;
                      _dragStartWidth = widget.sidebarWidth;
                      setState(() => _draggingWidth = true);
                    },
                    onHorizontalDragUpdate: (d) => widget.onResizeWidth(
                      _dragStartWidth +
                          (d.globalPosition.dx - _dragStartGlobalX),
                    ),
                    onHorizontalDragEnd: (_) {
                      setState(() => _draggingWidth = false);
                      widget.onResizeEnd?.call();
                    },
                    onHorizontalDragCancel: () {
                      setState(() => _draggingWidth = false);
                      widget.onResizeEnd?.call();
                    },
                    onDoubleTap: () {
                      widget.onResizeWidth(260.0);
                      widget.onResizeEnd?.call();
                    },
                    child: Center(
                      child: AnimatedContainer(
                        duration: const Duration(milliseconds: 140),
                        width: _draggingWidth ? 3 : 2,
                        height: _draggingWidth ? 56 : 36,
                        decoration: BoxDecoration(
                          color: _draggingWidth
                              ? t.text
                              : _hoveringResize
                                  ? t.textMuted.withValues(alpha: 0.6)
                                  : Colors.transparent,
                          borderRadius: BorderRadius.circular(999),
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
    );

    return content;
  }
}

class _NewChatDraftRow extends StatelessWidget {
  const _NewChatDraftRow({
    required this.snippet,
    required this.isActive,
    required this.onTap,
    this.onDiscard,
  });

  final String snippet;
  final bool isActive;
  final VoidCallback onTap;
  final VoidCallback? onDiscard;

  @override
  Widget build(BuildContext context) {
    final t = context.tokens;
    return Container(
      margin: const EdgeInsets.only(bottom: 4),
      decoration: BoxDecoration(
        color: isActive ? t.surface : t.surface.withValues(alpha: 0.45),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: t.border),
      ),
      child: Material(
        type: MaterialType.transparency,
        child: InkWell(
          mouseCursor: SystemMouseCursors.click,
          hoverColor: t.surfaceHover.withValues(alpha: 0.7),
          onTap: onTap,
          borderRadius: BorderRadius.circular(10),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Padding(
                padding: EdgeInsets.only(top: 2),
                child: Icon(
                  LucideIcons.penLine,
                  size: 15,
                  color: Color(0xFFF59E0B),
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'Unsent Draft',
                      style: TextStyle(
                        fontSize: 13.5,
                        fontWeight: FontWeight.w500,
                        color: t.text,
                      ),
                    ),
                    Text(
                      snippet,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 11.5,
                        color: t.textSecondary,
                      ),
                    ),
                  ],
                ),
              ),
              if (onDiscard != null)
                Tooltip(
                  message: 'Discard draft',
                  child: InkWell(
                    mouseCursor: SystemMouseCursors.click,
                    onTap: onDiscard,
                    borderRadius: BorderRadius.circular(6),
                    child: Padding(
                      padding: const EdgeInsets.all(4),
                      child: Icon(
                        LucideIcons.x,
                        size: 13.5,
                        color: t.textMuted,
                      ),
                    ),
                  ),
                ),
            ],
          ),
        ),
      ),
      ),
    );
  }
}

class _ConversationRow extends StatefulWidget {
  const _ConversationRow({
    super.key,
    required this.conv,
    required this.iconKey,
    this.isRunning = false,
    required this.isActive,
    required this.isMobile,
    required this.draftText,
    required this.onSelect,
    required this.onTogglePin,
    this.onShare,
    required this.onDelete,
  });

  final Conversation conv;
  final ModelIconKey iconKey;
  final bool isRunning;
  final bool isActive;
  final bool isMobile;
  final String draftText;
  final VoidCallback onSelect;
  final VoidCallback onTogglePin;
  final VoidCallback? onShare;
  final VoidCallback onDelete;

  @override
  State<_ConversationRow> createState() => _ConversationRowState();
}

class _ConversationRowState extends State<_ConversationRow> {
  bool _hovered = false;
  bool _trashHovered = false;

  @override
  Widget build(BuildContext context) {
    final t = context.tokens;
    final hasDraft = widget.draftText.trim().isNotEmpty;
    final showActions = widget.isMobile || widget.isActive || _hovered;

    return MouseRegion(
      cursor: SystemMouseCursors.click,
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
      child: Container(
        margin: const EdgeInsets.only(bottom: 2),
        decoration: BoxDecoration(
          color: widget.isActive
              ? t.surface
              : _hovered
                  ? t.surfaceHover.withValues(alpha: 0.7)
                  : Colors.transparent,
          borderRadius: BorderRadius.circular(10),
          border: hasDraft ? Border.all(color: t.border) : null,
        ),
        child: Material(
          type: MaterialType.transparency,
          child: InkWell(
            mouseCursor: SystemMouseCursors.click,
            onTap: widget.onSelect,
            borderRadius: BorderRadius.circular(10),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
              child: ConstrainedBox(
                constraints: const BoxConstraints(minHeight: 30),
                child: Row(
                  children: [
                    ModelIcon(iconKey: widget.iconKey, size: 16),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Column(
                        mainAxisAlignment: MainAxisAlignment.center,
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Row(
                            children: [
                              Expanded(
                                child: Text(
                                  widget.conv.title,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    fontSize: 13.5,
                                    fontWeight: widget.isActive
                                        ? FontWeight.w500
                                        : FontWeight.w400,
                                    color: t.text,
                                  ),
                                ),
                              ),
                              if (hasDraft)
                                Container(
                                  margin: const EdgeInsets.only(left: 5),
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 5,
                                    vertical: 1,
                                  ),
                                  decoration: BoxDecoration(
                                    color: const Color(0x1AF59E0B),
                                    borderRadius: BorderRadius.circular(4),
                                  ),
                                  child: const Text(
                                    'Draft',
                                    style: TextStyle(
                                      fontSize: 9.5,
                                      fontWeight: FontWeight.w600,
                                      color: Color(0xFFF59E0B),
                                    ),
                                  ),
                                ),
                              if (widget.isRunning)
                                Padding(
                                  padding: const EdgeInsets.only(left: 6),
                                  child: SizedBox(
                                    width: 12,
                                    height: 12,
                                    child: CircularProgressIndicator(
                                      strokeWidth: 1.8,
                                      color: t.textSecondary,
                                    ),
                                  ),
                                ),
                            ],
                          ),
                          if (hasDraft)
                            Text(
                              widget.draftText
                                  .trim()
                                  .replaceAll(RegExp(r'\s+'), ' '),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                fontSize: 11,
                                color: t.textSecondary,
                              ),
                            ),
                        ],
                      ),
                    ),
                    if (!showActions &&
                        (widget.conv.pinned ||
                            (widget.conv.shareToken?.isNotEmpty ?? false))) ...[
                      const SizedBox(width: 4),
                      if (widget.conv.pinned)
                        const Icon(
                          LucideIcons.pin,
                          size: 12,
                          color: EnsembleTokens.mint,
                        ),
                      if (widget.conv.shareToken?.isNotEmpty ?? false)
                        const Padding(
                          padding: EdgeInsets.only(left: 4),
                          child: Icon(
                            LucideIcons.share2,
                            size: 11.5,
                            color: EnsembleTokens.cyan,
                          ),
                        ),
                    ],
                    if (showActions) ...[
                      const SizedBox(width: 2),
                      Tooltip(
                        message: widget.conv.pinned ? 'Unpin chat' : 'Pin chat',
                        child: InkWell(
                          mouseCursor: SystemMouseCursors.click,
                          onTap: widget.onTogglePin,
                          borderRadius: BorderRadius.circular(8),
                          child: SizedBox(
                            width: 30,
                            height: 30,
                            child: Center(
                              child: Container(
                                width: 24,
                                height: 24,
                                decoration: BoxDecoration(
                                  color: widget.conv.pinned
                                      ? t.surfaceHover
                                      : Colors.transparent,
                                  borderRadius: BorderRadius.circular(6),
                                ),
                                child: Icon(
                                  LucideIcons.pin,
                                  size: 13.5,
                                  color: widget.conv.pinned
                                      ? EnsembleTokens.mint
                                      : t.textMuted.withValues(alpha: 0.78),
                                ),
                              ),
                            ),
                          ),
                        ),
                      ),
                      if (widget.onShare != null)
                        Tooltip(
                          message: 'Share chat',
                          child: InkWell(
                            mouseCursor: SystemMouseCursors.click,
                            onTap: widget.onShare,
                            borderRadius: BorderRadius.circular(8),
                            child: SizedBox(
                              width: 28,
                              height: 30,
                              child: Center(
                                child: Container(
                                  width: 24,
                                  height: 24,
                                  decoration: BoxDecoration(
                                    color: (widget.conv.shareToken?.isNotEmpty ??
                                            false)
                                        ? t.surfaceHover
                                        : Colors.transparent,
                                    borderRadius: BorderRadius.circular(6),
                                  ),
                                  child: Icon(
                                    LucideIcons.share2,
                                    size: 13,
                                    color: (widget.conv.shareToken?.isNotEmpty ??
                                            false)
                                        ? EnsembleTokens.cyan
                                        : t.textMuted.withValues(alpha: 0.78),
                                  ),
                                ),
                              ),
                            ),
                          ),
                        ),
                      Tooltip(
                        message: 'Delete chat',
                        child: MouseRegion(
                          onEnter: (_) => setState(() => _trashHovered = true),
                          onExit: (_) => setState(() => _trashHovered = false),
                          child: InkWell(
                            mouseCursor: SystemMouseCursors.click,
                            hoverColor: const Color(0x1AF43F5E),
                            onTap: widget.onDelete,
                            borderRadius: BorderRadius.circular(8),
                            child: SizedBox(
                              width: 30,
                              height: 30,
                              child: Center(
                                child: Icon(
                                  LucideIcons.trash2,
                                  size: 13.5,
                                  color: _trashHovered
                                      ? const Color(0xFFFB7185)
                                      : t.textMuted.withValues(alpha: 0.78),
                                ),
                              ),
                            ),
                          ),
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _AccountMenuItem extends StatelessWidget {
  const _AccountMenuItem({
    required this.icon,
    required this.label,
    required this.onTap,
    this.color,
  });

  final IconData icon;
  final String label;
  final VoidCallback onTap;
  final Color? color;

  @override
  Widget build(BuildContext context) {
    final t = context.tokens;
    return InkWell(
      mouseCursor: SystemMouseCursors.click,
      hoverColor: t.surfaceHover.withValues(alpha: 0.85),
      onTap: onTap,
      borderRadius: BorderRadius.circular(10),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
        child: Row(
          children: [
            Icon(icon, size: 15.5, color: color ?? t.textSecondary),
            const SizedBox(width: 10),
            Text(
              label,
              style: TextStyle(fontSize: 13, color: color ?? t.text),
            ),
          ],
        ),
      ),
    );
  }
}

sealed class _SidebarListItem {
  const _SidebarListItem();
}

class _SidebarDraftItem extends _SidebarListItem {
  const _SidebarDraftItem(this.snippet);
  final String snippet;
}

class _SidebarEmptyItem extends _SidebarListItem {
  const _SidebarEmptyItem();
}

class _SidebarGroupHeaderItem extends _SidebarListItem {
  const _SidebarGroupHeaderItem(this.label);
  final String label;
}

class _SidebarConversationItem extends _SidebarListItem {
  const _SidebarConversationItem(this.conv);
  final Conversation conv;
}
