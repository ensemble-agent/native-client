import 'package:flutter/material.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import '../models/ensemble_types.dart';
import '../theme/ensemble_theme.dart';
import 'brand_icons.dart';
import 'smooth_scroll.dart';
import 'spring_animations.dart';
import 'swipe_dismiss_sheet.dart';

class ModelPickerTrigger extends StatefulWidget {
  const ModelPickerTrigger({
    super.key,
    required this.models,
    required this.selectedModelId,
    required this.thinkingLevel,
    required this.splitByProvider,
    required this.onSelectModel,
    required this.onSelectThinkingLevel,
    this.onManageVisibility,
  });

  final List<UserModelOption> models;
  final String selectedModelId;
  final ThinkingLevel? thinkingLevel;
  final bool splitByProvider;
  final ValueChanged<UserModelOption> onSelectModel;
  final ValueChanged<ThinkingLevel> onSelectThinkingLevel;
  final VoidCallback? onManageVisibility;

  @override
  State<ModelPickerTrigger> createState() => ModelPickerTriggerState();
}

class ModelPickerTriggerState extends State<ModelPickerTrigger> {
  bool _isOpen = false;

  UserModelOption? get _selected {
    if (widget.models.isEmpty) return null;
    for (final m in widget.models) {
      if (m.id == widget.selectedModelId) return m;
    }
    return widget.models.first;
  }

  ThinkingLevel? get _effectiveThinking {
    final s = _selected;
    if (s == null) return null;
    final levels =
        sortThinkingLevels(s.thinkingLevels ?? const <ThinkingLevel>[]);
    if (levels.isEmpty) return null;
    if (widget.thinkingLevel != null && levels.contains(widget.thinkingLevel)) {
      return widget.thinkingLevel;
    }
    if (s.defaultThinkingLevel != null &&
        levels.contains(s.defaultThinkingLevel)) {
      return s.defaultThinkingLevel;
    }
    return levels.first;
  }

  void openPicker() {
    if (!mounted || _isOpen) return;
    _isOpen = true;
    final media = MediaQuery.of(context);
    final width = media.size.width;
    final box = context.findRenderObject() as RenderBox?;
    final origin = box?.localToGlobal(Offset.zero) ??
        Offset(16, media.padding.top + 10);
    final triggerHeight = box?.size.height ?? 38;

    if (width < 640) {
      final topOffset = (origin.dy + triggerHeight + 6)
          .clamp(media.padding.top + 4.0, media.size.height * 0.35)
          .toDouble();

      showGeneralDialog<void>(
        context: context,
        barrierDismissible: true,
        barrierLabel: 'Model picker',
        barrierColor: Colors.black38,
        transitionDuration: const Duration(milliseconds: 220),
        transitionBuilder: ensembleDialogTransitionBuilder(
          alignment: Alignment.topCenter,
          initialScale: 0.98,
          offsetY: -14.0,
        ),
        pageBuilder: (ctx, _, _) {
          return _MobileModelPickerOverlay(
            topOffset: topOffset,
            models: widget.models,
            selectedModelId: widget.selectedModelId,
            thinkingLevel: widget.thinkingLevel,
            splitByProvider: widget.splitByProvider,
            onSelectModel: widget.onSelectModel,
            onSelectThinkingLevel: widget.onSelectThinkingLevel,
            onManageVisibility: widget.onManageVisibility,
            onDismiss: () => Navigator.of(ctx).maybePop(),
          );
        },
      ).whenComplete(() {
        _isOpen = false;
      });
      return;
    }

    showGeneralDialog<void>(
      context: context,
      barrierDismissible: true,
      barrierLabel: 'Model picker',
      barrierColor: Colors.black26,
      transitionDuration: const Duration(milliseconds: 210),
      transitionBuilder: ensembleDialogTransitionBuilder(
        alignment: Alignment.topLeft,
        initialScale: 0.96,
        offsetY: -6.0,
      ),
      pageBuilder: (ctx, _, _) {
        return Stack(
          children: [
            Positioned.fill(
              child: GestureDetector(
                behavior: HitTestBehavior.translucent,
                onTap: () => Navigator.of(ctx).pop(),
              ),
            ),
            Positioned(
              left: origin.dx.clamp(12.0, width - 520.0).toDouble(),
              top: origin.dy + triggerHeight + 6,
              child: Material(
                color: Colors.transparent,
                child: _DesktopModelPickerPopover(
                  models: widget.models,
                  selectedModelId: widget.selectedModelId,
                  thinkingLevel: widget.thinkingLevel,
                  splitByProvider: widget.splitByProvider,
                  onSelectModel: widget.onSelectModel,
                  onSelectThinkingLevel: widget.onSelectThinkingLevel,
                  onManageVisibility: widget.onManageVisibility,
                ),
              ),
            ),
          ],
        );
      },
    ).whenComplete(() {
      _isOpen = false;
    });
  }

  @override
  Widget build(BuildContext context) {
    final t = context.tokens;
    final selected = _selected;
    final effectiveThinking = _effectiveThinking;

    final showThinkingInTrigger = MediaQuery.sizeOf(context).width >= 640;

    return InkWell(
      mouseCursor: SystemMouseCursors.click,
      hoverColor: t.surfaceHover.withValues(alpha: 0.7),
      onTap: openPicker,
      borderRadius: BorderRadius.circular(12),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
        child: AnimatedSwitcher(
          duration: const Duration(milliseconds: 200),
          switchInCurve: EnsembleSprings.appleEase,
          switchOutCurve: EnsembleSprings.appleEase,
          child: Row(
            key: ValueKey(selected?.id ?? 'none'),
            mainAxisSize: MainAxisSize.min,
            children: [
              if (selected != null) ...[
                ModelIcon(iconKey: selected.iconKey, size: 17),
                const SizedBox(width: 8),
              ],
              Flexible(
                child: Text(
                  selected?.displayName ?? 'Select Model',
                  overflow: TextOverflow.ellipsis,
                  maxLines: 1,
                  style: TextStyle(
                    fontSize: 15.5,
                    fontWeight: FontWeight.w600,
                    letterSpacing: -0.25,
                    color: t.text,
                  ),
                ),
              ),
              if (effectiveThinking != null && showThinkingInTrigger) ...[
                const SizedBox(width: 8),
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                  decoration: BoxDecoration(
                    color: t.surface,
                    borderRadius: BorderRadius.circular(8),
                    border: Border.all(color: t.border),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(LucideIcons.brain, size: 12, color: t.textSecondary),
                      const SizedBox(width: 4),
                      Text(
                        effectiveThinking.shortLabel,
                        style: TextStyle(
                          fontSize: 11,
                          fontWeight: FontWeight.w500,
                          color: t.textSecondary,
                        ),
                      ),
                    ],
                  ),
                ),
              ],
              const SizedBox(width: 4),
              Icon(LucideIcons.chevronDown, size: 16, color: t.textMuted),
            ],
          ),
        ),
      ),
    );
  }
}

class _DesktopModelPickerPopover extends StatefulWidget {
  const _DesktopModelPickerPopover({
    required this.models,
    required this.selectedModelId,
    required this.thinkingLevel,
    required this.splitByProvider,
    required this.onSelectModel,
    required this.onSelectThinkingLevel,
    this.onManageVisibility,
  });

  final List<UserModelOption> models;
  final String selectedModelId;
  final ThinkingLevel? thinkingLevel;
  final bool splitByProvider;
  final ValueChanged<UserModelOption> onSelectModel;
  final ValueChanged<ThinkingLevel> onSelectThinkingLevel;
  final VoidCallback? onManageVisibility;

  @override
  State<_DesktopModelPickerPopover> createState() =>
      _DesktopModelPickerPopoverState();
}

class _DesktopModelPickerPopoverState extends State<_DesktopModelPickerPopover> {
  bool _searching = false;

  @override
  Widget build(BuildContext context) {
    final t = context.tokens;
    final groups = groupModelsByProvider(widget.models);
    final isSplit = widget.splitByProvider && groups.length > 1 && !_searching;
    final width = isSplit ? 500.0 : 320.0;

    return AnimatedContainer(
      duration: const Duration(milliseconds: 220),
      curve: EnsembleSprings.appleEase,
      width: width,
      constraints: BoxConstraints(
        maxWidth: MediaQuery.sizeOf(context).width - 24,
        maxHeight: MediaQuery.sizeOf(context).height * 0.72,
      ),
      decoration: BoxDecoration(
        color: t.popover,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: t.border),
        boxShadow: const [
          BoxShadow(
            color: Color(0x55000000),
            blurRadius: 32,
            offset: Offset(0, 14),
          ),
        ],
      ),
      clipBehavior: Clip.antiAlias,
      child: _ModelPickerBody(
        models: widget.models,
        selectedModelId: widget.selectedModelId,
        thinkingLevel: widget.thinkingLevel,
        splitByProvider: widget.splitByProvider,
        isMobile: false,
        onSelectModel: widget.onSelectModel,
        onSelectThinkingLevel: widget.onSelectThinkingLevel,
        onManageVisibility: widget.onManageVisibility,
        onSearchActiveChanged: (active) {
          if (_searching != active) setState(() => _searching = active);
        },
      ),
    );
  }
}

class _MobileModelPickerOverlay extends StatefulWidget {
  const _MobileModelPickerOverlay({
    required this.topOffset,
    required this.models,
    required this.selectedModelId,
    required this.thinkingLevel,
    required this.splitByProvider,
    required this.onSelectModel,
    required this.onSelectThinkingLevel,
    required this.onDismiss,
    this.onManageVisibility,
  });

  final double topOffset;
  final List<UserModelOption> models;
  final String selectedModelId;
  final ThinkingLevel? thinkingLevel;
  final bool splitByProvider;
  final ValueChanged<UserModelOption> onSelectModel;
  final ValueChanged<ThinkingLevel> onSelectThinkingLevel;
  final VoidCallback onDismiss;
  final VoidCallback? onManageVisibility;

  @override
  State<_MobileModelPickerOverlay> createState() =>
      _MobileModelPickerOverlayState();
}

class _MobileModelPickerOverlayState extends State<_MobileModelPickerOverlay> {
  final GlobalKey<SwipeDismissSheetState> _sheetKey =
      GlobalKey<SwipeDismissSheetState>();

  @override
  Widget build(BuildContext context) {
    return Stack(
      children: [
        Positioned.fill(
          child: GestureDetector(
            key: const ValueKey('mobile-model-picker-backdrop'),
            behavior: HitTestBehavior.opaque,
            onTap: widget.onDismiss,
            onVerticalDragStart: (_) =>
                _sheetKey.currentState?.startExternalDrag(),
            onVerticalDragUpdate: (details) => _sheetKey.currentState
                ?.updateExternalDrag(details.delta.dy, upwardOnly: true),
            onVerticalDragEnd: (details) => _sheetKey.currentState
                ?.endExternalDrag(details.velocity.pixelsPerSecond.dy),
            onVerticalDragCancel: () =>
                _sheetKey.currentState?.cancelExternalDrag(),
          ),
        ),
        Positioned(
          left: 0,
          right: 0,
          top: widget.topOffset,
          child: Material(
            color: Colors.transparent,
            child: _MobileModelPickerSheet(
              sheetKey: _sheetKey,
              topOffset: widget.topOffset,
              models: widget.models,
              selectedModelId: widget.selectedModelId,
              thinkingLevel: widget.thinkingLevel,
              splitByProvider: widget.splitByProvider,
              onSelectModel: widget.onSelectModel,
              onSelectThinkingLevel: widget.onSelectThinkingLevel,
              onManageVisibility: widget.onManageVisibility,
            ),
          ),
        ),
      ],
    );
  }
}

class _MobileModelPickerSheet extends StatelessWidget {
  const _MobileModelPickerSheet({
    this.sheetKey,
    required this.topOffset,
    required this.models,
    required this.selectedModelId,
    required this.thinkingLevel,
    required this.splitByProvider,
    required this.onSelectModel,
    required this.onSelectThinkingLevel,
    this.onManageVisibility,
  });

  final GlobalKey<SwipeDismissSheetState>? sheetKey;
  final double topOffset;
  final List<UserModelOption> models;
  final String selectedModelId;
  final ThinkingLevel? thinkingLevel;
  final bool splitByProvider;
  final ValueChanged<UserModelOption> onSelectModel;
  final ValueChanged<ThinkingLevel> onSelectThinkingLevel;
  final VoidCallback? onManageVisibility;

  @override
  Widget build(BuildContext context) {
    final t = context.tokens;
    final media = MediaQuery.of(context);
    final viewInsetsBottom = media.viewInsets.bottom;
    final screenH = media.size.height;
    final availH =
        (screenH - topOffset - viewInsetsBottom - 16.0).clamp(200.0, screenH);

    return SwipeDismissSheet(
      key: sheetKey,
      allowSwipeDown: true,
      allowSwipeUp: true,
      dismissThreshold: 80.0,
      velocityThreshold: 400.0,
      onDismiss: () => Navigator.of(context).maybePop(),
      child: Container(
        key: const ValueKey('mobile-model-picker-sheet'),
        width: double.infinity,
        constraints: BoxConstraints(
          maxHeight: availH * 0.9,
        ),
        decoration: BoxDecoration(
          color: t.popover,
          borderRadius: const BorderRadius.vertical(
            bottom: Radius.circular(22),
          ),
          border: Border(
            top: BorderSide(color: t.border),
            bottom: BorderSide(color: t.border),
            left: BorderSide(color: t.border),
            right: BorderSide(color: t.border),
          ),
          boxShadow: const [
            BoxShadow(
              color: Color(0x45000000),
              blurRadius: 28,
              offset: Offset(0, 10),
            ),
          ],
        ),
        clipBehavior: Clip.antiAlias,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Flexible(
              child: _ModelPickerBody(
                models: models,
                selectedModelId: selectedModelId,
                thinkingLevel: thinkingLevel,
                splitByProvider: splitByProvider,
                isMobile: true,
                onSelectModel: onSelectModel,
                onSelectThinkingLevel: onSelectThinkingLevel,
                onManageVisibility: onManageVisibility,
              ),
            ),
            SwipeDismissHandle(
              child: SizedBox(
                width: double.infinity,
                height: 20,
                child: Center(
                  child: Container(
                    key: const ValueKey('model-picker-mobile-drag-handle'),
                    width: 36,
                    height: 4,
                    decoration: BoxDecoration(
                      color: t.border,
                      borderRadius: BorderRadius.circular(999),
                    ),
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _ModelPickerBody extends StatefulWidget {
  const _ModelPickerBody({
    required this.models,
    required this.selectedModelId,
    required this.thinkingLevel,
    required this.splitByProvider,
    required this.isMobile,
    required this.onSelectModel,
    required this.onSelectThinkingLevel,
    this.onManageVisibility,
    this.onSearchActiveChanged,
  });

  final List<UserModelOption> models;
  final String selectedModelId;
  final ThinkingLevel? thinkingLevel;
  final bool splitByProvider;
  final bool isMobile;
  final ValueChanged<UserModelOption> onSelectModel;
  final ValueChanged<ThinkingLevel> onSelectThinkingLevel;
  final VoidCallback? onManageVisibility;
  final ValueChanged<bool>? onSearchActiveChanged;

  @override
  State<_ModelPickerBody> createState() => _ModelPickerBodyState();
}

class _ModelPickerBodyState extends State<_ModelPickerBody> {
  final _searchCtrl = TextEditingController();
  final Map<String, GlobalKey> _pillKeys = {};
  late String _selectedId;
  late ThinkingLevel? _thinking;
  late String _activeGroupKey;
  int _slideDir = 1;
  bool _wasSearching = false;

  @override
  void initState() {
    super.initState();
    _selectedId = widget.selectedModelId;
    _thinking = widget.thinkingLevel;
    final groups = groupModelsByProvider(widget.models);
    final selected = widget.models
        .where((m) => m.id == _selectedId)
        .firstOrNull;
    _activeGroupKey = selected != null
        ? (groups
                .where((g) => g.models.any((m) => m.id == selected.id))
                .firstOrNull
                ?.key ??
            groups.firstOrNull?.key ??
            '')
        : (groups.firstOrNull?.key ?? '');
    if (widget.isMobile && _activeGroupKey.isNotEmpty) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        final ctx = _pillKeys[_activeGroupKey]?.currentContext;
        if (ctx != null) {
          Scrollable.ensureVisible(
            ctx,
            alignment: 0.45,
            duration: Duration.zero,
          );
        }
      });
    }
  }

  void _notifySearch() {
    final active = _searchCtrl.text.trim().isNotEmpty;
    if (active != _wasSearching) {
      _wasSearching = active;
      widget.onSearchActiveChanged?.call(active);
    }
  }

  @override
  void dispose() {
    _searchCtrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final t = context.tokens;
    final groups = groupModelsByProvider(widget.models);
    final isSplit = widget.splitByProvider && groups.length > 1;
    final q = _searchCtrl.text.trim().toLowerCase();
    final activeGroup =
        groups.where((g) => g.key == _activeGroupKey).firstOrNull ??
            groups.firstOrNull;

    final filtered = q.isEmpty
        ? const <UserModelOption>[]
        : widget.models.where((m) {
            final groupLabel = resolveModelProviderGroup(m).label.toLowerCase();
            return m.displayName.toLowerCase().contains(q) ||
                (m.description?.toLowerCase().contains(q) ?? false) ||
                (m.providerGroup?.toLowerCase().contains(q) ?? false) ||
                groupLabel.contains(q);
          }).toList();

    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        if (widget.models.length > 4)
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
            decoration: BoxDecoration(
              border: Border(bottom: BorderSide(color: t.border)),
            ),
            child: TextField(
              controller: _searchCtrl,
              onChanged: (_) {
                _notifySearch();
                setState(() {});
              },
              style: TextStyle(fontSize: 13, color: t.text),
              decoration: InputDecoration(
                isDense: true,
                hintText: 'Search models or providers...',
                hintStyle: TextStyle(fontSize: 12.5, color: t.textMuted),
                prefixIcon: Icon(LucideIcons.search, size: 14, color: t.textMuted),
                suffixIcon: q.isNotEmpty
                    ? IconButton(
                        icon: Icon(LucideIcons.x, size: 13, color: t.textMuted),
                        onPressed: () {
                          _searchCtrl.clear();
                          _notifySearch();
                          setState(() {});
                        },
                      )
                    : null,
                filled: true,
                fillColor: t.bg.withValues(alpha: 0.7),
                contentPadding: const EdgeInsets.symmetric(
                  horizontal: 10,
                  vertical: 8,
                ),
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(12),
                  borderSide: BorderSide(color: t.border),
                ),
                enabledBorder: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(12),
                  borderSide: BorderSide(color: t.border),
                ),
                focusedBorder: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(12),
                  borderSide: BorderSide(color: t.textMuted),
                ),
              ),
            ),
          ),
        Flexible(
          child: AnimatedSize(
            duration: const Duration(milliseconds: 220),
            curve: EnsembleSprings.appleEase,
            alignment: Alignment.topCenter,
            child: AnimatedSwitcher(
              duration: const Duration(milliseconds: 180),
              switchInCurve: EnsembleSprings.appleEase,
              switchOutCurve: Curves.easeOut,
              layoutBuilder: (currentChild, previousChildren) {
                return Stack(
                  alignment: Alignment.topCenter,
                  clipBehavior: Clip.hardEdge,
                  children: [
                    for (final prev in previousChildren)
                      Positioned(left: 0, right: 0, top: 0, child: prev),
                    ?currentChild,
                  ],
                );
              },
              child: widget.models.isEmpty
                  ? Padding(
                      key: const ValueKey('empty'),
                      padding: const EdgeInsets.all(20),
                      child: Text(
                        'No models enabled yet.',
                        style: TextStyle(fontSize: 12.5, color: t.textMuted),
                      ),
                    )
                  : q.isNotEmpty
                      ? SmoothScrollBuilder(
                          key: ValueKey('search_${filtered.length}'),
                          builder: (_, scrollCtrl) => ListView(
                            controller: scrollCtrl,
                            physics: widget.isMobile
                                ? const FluidClampingScrollPhysics()
                                : null,
                            shrinkWrap: true,
                            padding: const EdgeInsets.all(6),
                            children: [
                              Padding(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 10,
                                  vertical: 4,
                                ),
                                child: Text(
                                  'Matching models (${filtered.length})',
                                  style: TextStyle(fontSize: 11, color: t.textMuted),
                                ),
                              ),
                              if (filtered.isEmpty)
                                Padding(
                                  padding: const EdgeInsets.all(20),
                                  child: Center(
                                    child: Text(
                                      'No models match "${_searchCtrl.text.trim()}".',
                                      style: TextStyle(fontSize: 12, color: t.textMuted),
                                    ),
                                  ),
                                )
                              else
                                for (final m in filtered)
                                  _buildModelRow(m, showProviderBadge: true),
                            ],
                          ),
                        )
                      : isSplit && activeGroup != null
                          ? KeyedSubtree(
                              key: const ValueKey('split'),
                              child: _buildSplitLayout(context, groups, activeGroup),
                            )
                          : SmoothScrollBuilder(
                              key: const ValueKey('flat'),
                              builder: (_, scrollCtrl) => ListView(
                                controller: scrollCtrl,
                                physics: widget.isMobile
                                    ? const FluidClampingScrollPhysics()
                                    : null,
                                shrinkWrap: true,
                                padding: const EdgeInsets.all(6),
                                children: [
                                  Padding(
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 10,
                                      vertical: 4,
                                    ),
                                    child: Text(
                                      'Models (${widget.models.length})',
                                      style: TextStyle(
                                        fontSize: 11,
                                        color: t.textMuted,
                                      ),
                                    ),
                                  ),
                                  for (final m in widget.models)
                                    _buildModelRow(
                                      m,
                                      showProviderBadge: groups.length > 1,
                                    ),
                                ],
                              ),
                            ),
            ),
          ),
        ),
        if (widget.onManageVisibility != null)
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
            decoration: BoxDecoration(
              color: t.bg.withValues(alpha: 0.4),
              border: Border(top: BorderSide(color: t.border)),
            ),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.end,
              children: [
                InkWell(
                  mouseCursor: SystemMouseCursors.click,
                  onTap: () {
                    Navigator.of(context).pop();
                    widget.onManageVisibility!();
                  },
                  borderRadius: BorderRadius.circular(8),
                  hoverColor: t.surfaceHover.withValues(alpha: 0.8),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 8,
                      vertical: 4,
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(
                          LucideIcons.eye,
                          size: 12.5,
                          color: t.textSecondary,
                        ),
                        const SizedBox(width: 5),
                        Text(
                          'Hide Models',
                          style: TextStyle(
                            fontSize: 11,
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
          ),
      ],
    );
  }

  Widget _buildSplitLayout(
    BuildContext context,
    List<ModelProviderGroup> groups,
    ModelProviderGroup activeGroup,
  ) {
    final t = context.tokens;

    void selectGroup(ModelProviderGroup g) {
      if (g.key == activeGroup.key) return;
      final prevIdx = groups.indexWhere((x) => x.key == activeGroup.key);
      final nextIdx = groups.indexWhere((x) => x.key == g.key);
      setState(() {
        _slideDir = nextIdx >= prevIdx ? 1 : -1;
        _activeGroupKey = g.key;
      });
    }

    final activeKey = ValueKey(activeGroup.key);

    final listPane = AnimatedSize(
      duration: const Duration(milliseconds: 220),
      curve: EnsembleSprings.appleEase,
      alignment: Alignment.topCenter,
      child: ClipRect(
        child: AnimatedSwitcher(
          duration: const Duration(milliseconds: 200),
          switchInCurve: EnsembleSprings.appleEase,
          switchOutCurve: Curves.easeOut,
          layoutBuilder: (currentChild, previousChildren) {
            return Stack(
              alignment: Alignment.topCenter,
              clipBehavior: Clip.hardEdge,
              children: [
                for (final prev in previousChildren)
                  Positioned(left: 0, right: 0, top: 0, child: prev),
                if (currentChild != null) currentChild,
              ],
            );
          },
          transitionBuilder: (child, anim) {
            final isIncoming = child.key == activeKey;
            final beginOffset = widget.isMobile
                ? Offset(isIncoming ? _slideDir * 0.12 : -_slideDir * 0.08, 0)
                : Offset(0, isIncoming ? _slideDir * 0.06 : -_slideDir * 0.04);
            final slide = Tween<Offset>(
              begin: beginOffset,
              end: Offset.zero,
            ).animate(CurvedAnimation(parent: anim, curve: EnsembleSprings.appleEase));
            return FadeTransition(
              opacity: anim,
              child: SlideTransition(
                position: slide,
                child: ColoredBox(
                  color: t.popover,
                  child: child,
                ),
              ),
            );
          },
          child: SmoothScrollBuilder(
            key: activeKey,
            builder: (_, scrollCtrl) => ListView(
              controller: scrollCtrl,
              physics: widget.isMobile ? const FluidClampingScrollPhysics() : null,
              shrinkWrap: true,
              padding: const EdgeInsets.all(6),
              children: [
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                  child: Row(
                    children: [
                      Expanded(
                        child: Row(
                          children: [
                            ModelIcon(iconKey: activeGroup.iconKey, size: 14),
                            const SizedBox(width: 6),
                            Flexible(
                              child: Text(
                                activeGroup.label,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  fontSize: 11,
                                  fontWeight: FontWeight.w500,
                                  color: t.textMuted,
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(width: 8),
                      Text(
                        '${activeGroup.models.length} ${activeGroup.models.length == 1 ? 'model' : 'models'}',
                        maxLines: 1,
                        style: TextStyle(fontSize: 11, color: t.textMuted),
                      ),
                    ],
                  ),
                ),
                for (final m in activeGroup.models) _buildModelRow(m),
              ],
            ),
          ),
        ),
      ),
    );

    if (widget.isMobile) {
      return Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            width: double.infinity,
            height: 48,
            decoration: BoxDecoration(
              color: t.bg.withValues(alpha: 0.3),
              border: Border(bottom: BorderSide(color: t.border)),
            ),
            child: EnsembleHorizontalScroll(
              allowMouseDrag: true,
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
              child: Row(
                children: [
                  for (var i = 0; i < groups.length; i++) ...[
                    if (i > 0) const SizedBox(width: 6),
                    Builder(
                      builder: (ctx) {
                        final g = groups[i];
                        final active = g.key == activeGroup.key;
                        final containsSelected =
                            g.models.any((m) => m.id == _selectedId);
                        final pillKey =
                            _pillKeys.putIfAbsent(g.key, GlobalKey.new);
                        return SpringTapScale(
                          key: pillKey,
                          onTap: () => selectGroup(g),
                          child: AnimatedContainer(
                            duration: const Duration(milliseconds: 180),
                            curve: EnsembleSprings.appleEase,
                            height: 34,
                            padding: const EdgeInsets.symmetric(horizontal: 12),
                            decoration: BoxDecoration(
                              color: active ? t.text : t.bg.withValues(alpha: 0.6),
                              borderRadius: BorderRadius.circular(8),
                              border: active ? null : Border.all(color: t.border),
                            ),
                            child: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                ModelIcon(
                                  iconKey: g.iconKey,
                                  size: 14,
                                  colorOverride: active ? t.bg : null,
                                ),
                                const SizedBox(width: 6),
                                Text(
                                  g.label,
                                  maxLines: 1,
                                  softWrap: false,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    fontSize: 12,
                                    fontWeight: FontWeight.w500,
                                    color: active ? t.bg : t.textSecondary,
                                  ),
                                ),
                                if (containsSelected && !active) ...[
                                  const SizedBox(width: 5),
                                  Container(
                                    width: 5,
                                    height: 5,
                                    decoration: BoxDecoration(
                                      color: EnsembleTokens.mint,
                                      shape: BoxShape.circle,
                                    ),
                                  ),
                                ],
                                const SizedBox(width: 5),
                                Text(
                                  '${g.models.length}',
                                  maxLines: 1,
                                  softWrap: false,
                                  style: TextStyle(
                                    fontSize: 10.5,
                                    color: active
                                        ? t.bg.withValues(alpha: 0.75)
                                        : t.textMuted,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        );
                      },
                    ),
                  ],
                ],
              ),
            ),
          ),
          Flexible(child: listPane),
        ],
      );
    }

    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Container(
          width: 172,
          decoration: BoxDecoration(
            color: t.bg.withValues(alpha: 0.3),
            border: Border(right: BorderSide(color: t.border)),
          ),
          child: SmoothScrollBuilder(
            builder: (_, scrollCtrl) => ListView(
              controller: scrollCtrl,
              physics: widget.isMobile ? const FluidClampingScrollPhysics() : null,
              shrinkWrap: true,
              padding: const EdgeInsets.all(6),
              children: [
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                child: Text(
                  'Providers',
                  style: TextStyle(
                    fontSize: 11,
                    fontWeight: FontWeight.w500,
                    color: t.textMuted,
                  ),
                ),
              ),
                for (final g in groups)
                  Padding(
                  padding: const EdgeInsets.only(bottom: 2),
                  child: InkWell(
                    mouseCursor: SystemMouseCursors.click,
                    onTap: () => selectGroup(g),
                    borderRadius: BorderRadius.circular(12),
                    child: AnimatedContainer(
                      duration: const Duration(milliseconds: 180),
                      curve: EnsembleSprings.appleEase,
                      padding: const EdgeInsets.symmetric(
                        horizontal: 10,
                        vertical: 7,
                      ),
                      decoration: BoxDecoration(
                        color: g.key == activeGroup.key
                            ? t.text
                            : Colors.transparent,
                        borderRadius: BorderRadius.circular(12),
                      ),
                      child: Row(
                        children: [
                          ModelIcon(
                            iconKey: g.iconKey,
                            size: 16,
                            colorOverride:
                                g.key == activeGroup.key ? t.bg : null,
                          ),
                          const SizedBox(width: 8),
                          Expanded(
                            child: Text(
                              g.label,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                fontSize: 12.5,
                                fontWeight: FontWeight.w500,
                                color: g.key == activeGroup.key
                                    ? t.bg
                                    : t.textSecondary,
                              ),
                            ),
                          ),
                          if (g.key != activeGroup.key &&
                              g.models.any((m) => m.id == _selectedId)) ...[
                            Container(
                              width: 6,
                              height: 6,
                              margin: const EdgeInsets.only(right: 6),
                              decoration: const BoxDecoration(
                                color: EnsembleTokens.mint,
                                shape: BoxShape.circle,
                              ),
                            ),
                          ],
                          Text(
                            '${g.models.length}',
                            style: TextStyle(
                              fontSize: 11,
                              color: g.key == activeGroup.key
                                  ? t.bg.withValues(alpha: 0.75)
                                  : t.textMuted,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
        Expanded(child: listPane),
      ],
    );
  }

  Widget _buildModelRow(
    UserModelOption model, {
    bool showProviderBadge = false,
  }) {
    final t = context.tokens;
    final active = model.id == _selectedId;
    final levels = sortThinkingLevels(
      model.thinkingLevels ?? const <ThinkingLevel>[],
    );
    final groupLabel =
        showProviderBadge ? resolveModelProviderGroup(model).label : null;
    final isAdminOnly = model.accessScope == 'admin_only';

    return AnimatedContainer(
      duration: const Duration(milliseconds: 180),
      curve: EnsembleSprings.appleEase,
      margin: const EdgeInsets.only(bottom: 2),
      decoration: BoxDecoration(
        color: active ? t.surfaceHover.withValues(alpha: 0.8) : Colors.transparent,
        borderRadius: BorderRadius.circular(12),
      ),
      child: Column(
        children: [
          InkWell(
            mouseCursor: SystemMouseCursors.click,
            onTap: () {
              setState(() {
                _selectedId = model.id;
                if (levels.isNotEmpty) {
                  if (_thinking == null || !levels.contains(_thinking)) {
                    _thinking = model.defaultThinkingLevel ?? levels.first;
                  }
                } else {
                  _thinking = null;
                }
              });
              widget.onSelectModel(model);
            },
            borderRadius: BorderRadius.circular(12),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
              child: Row(
                children: [
                  ModelIcon(iconKey: model.iconKey, size: 16),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            Flexible(
                              child: Text(
                                model.displayName,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  fontSize: 13.5,
                                  fontWeight: FontWeight.w500,
                                  color: t.text,
                                ),
                              ),
                            ),
                            if (groupLabel != null) ...[
                              const SizedBox(width: 6),
                              Container(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 5,
                                  vertical: 1,
                                ),
                                decoration: BoxDecoration(
                                  color: t.surface,
                                  borderRadius: BorderRadius.circular(5),
                                  border: Border.all(color: t.border),
                                ),
                                child: Text(
                                  groupLabel,
                                  style: TextStyle(
                                    fontSize: 9.5,
                                    fontWeight: FontWeight.w500,
                                    color: t.textMuted,
                                  ),
                                ),
                              ),
                            ],
                            if (isAdminOnly) ...[
                              const SizedBox(width: 5),
                              Container(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 5,
                                  vertical: 1,
                                ),
                                decoration: BoxDecoration(
                                  color: const Color(0x1AF59E0B),
                                  borderRadius: BorderRadius.circular(5),
                                  border: Border.all(
                                    color: const Color(0x4DF59E0B),
                                  ),
                                ),
                                child: const Text(
                                  'Admin',
                                  style: TextStyle(
                                    fontSize: 9.5,
                                    fontWeight: FontWeight.w600,
                                    color: Color(0xFFF59E0B),
                                  ),
                                ),
                              ),
                            ],
                          ],
                        ),
                        if (model.description?.isNotEmpty == true)
                          Text(
                            model.description!,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(fontSize: 11.5, color: t.textMuted),
                          ),
                      ],
                    ),
                  ),
                  if (active) Icon(LucideIcons.check, size: 16, color: t.text),
                ],
              ),
            ),
          ),
          SpringCollapse(
            visible: active && levels.isNotEmpty,
            child: Container(
              padding: const EdgeInsets.fromLTRB(12, 8, 12, 10),
              decoration: BoxDecoration(
                border: Border(top: BorderSide(color: t.border)),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Icon(LucideIcons.brain, size: 12, color: t.textMuted),
                      const SizedBox(width: 5),
                      Text(
                        'Thinking level',
                        style: TextStyle(
                          fontSize: 10.5,
                          fontWeight: FontWeight.w500,
                          color: t.textMuted,
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 6),
                  _SlidingThinkingPillRow(
                    levels: levels,
                    selected: _thinking,
                    isMobile: widget.isMobile,
                    onSelect: (lvl) {
                      setState(() => _thinking = lvl);
                      widget.onSelectThinkingLevel(lvl);
                    },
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

class _SlidingThinkingPillRow extends StatelessWidget {
  const _SlidingThinkingPillRow({
    required this.levels,
    required this.selected,
    required this.isMobile,
    required this.onSelect,
  });

  final List<ThinkingLevel> levels;
  final ThinkingLevel? selected;
  final bool isMobile;
  final ValueChanged<ThinkingLevel> onSelect;

  @override
  Widget build(BuildContext context) {
    final t = context.tokens;
    final activeIdx = selected != null ? levels.indexOf(selected!) : 0;
    final idx = activeIdx < 0 ? 0 : activeIdx;

    return Container(
      padding: const EdgeInsets.all(2),
      decoration: BoxDecoration(
        color: t.bg.withValues(alpha: 0.7),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: t.border),
      ),
      child: LayoutBuilder(
        builder: (context, constraints) {
          final count = levels.isEmpty ? 1 : levels.length;
          const minSlotWidth = 52.0;
          final rawSlotWidth = constraints.maxWidth / count;
          final needsScroll = isMobile && rawSlotWidth < minSlotWidth;
          final slotWidth = needsScroll ? minSlotWidth : rawSlotWidth;

          if (!needsScroll) {
            return SizedBox(
              height: 28,
              child: Stack(
                children: [
                  SpringSegmentedIndicator(
                    activeIndex: idx,
                    slotWidth: slotWidth,
                    child: Container(
                      decoration: BoxDecoration(
                        color: t.text,
                        borderRadius: BorderRadius.circular(9),
                        boxShadow: const [
                          BoxShadow(
                            color: Color(0x26000000),
                            blurRadius: 4,
                            offset: Offset(0, 1),
                          ),
                        ],
                      ),
                    ),
                  ),
                  Row(
                    children: [
                      for (final lvl in levels)
                        Expanded(
                          child: MouseRegion(
                            cursor: SystemMouseCursors.click,
                            child: GestureDetector(
                              behavior: HitTestBehavior.opaque,
                              onTap: () => onSelect(lvl),
                              child: Center(
                                child: AnimatedDefaultTextStyle(
                                  duration: const Duration(milliseconds: 180),
                                  style: TextStyle(
                                    fontSize: 11,
                                    fontWeight: FontWeight.w500,
                                    color: selected == lvl
                                        ? t.bg
                                        : t.textSecondary,
                                  ),
                                  child: Text(lvl.shortLabel),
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
          }

          final contentWidth = slotWidth * count;
          return EnsembleHorizontalScroll(
            allowMouseDrag: true,
            child: SizedBox(
              width: contentWidth,
              height: 28,
              child: Stack(
                children: [
                  SpringSegmentedIndicator(
                    activeIndex: idx,
                    slotWidth: slotWidth,
                    child: Container(
                      decoration: BoxDecoration(
                        color: t.text,
                        borderRadius: BorderRadius.circular(9),
                        boxShadow: const [
                          BoxShadow(
                            color: Color(0x26000000),
                            blurRadius: 4,
                            offset: Offset(0, 1),
                          ),
                        ],
                      ),
                    ),
                  ),
                  Row(
                    children: [
                      for (final lvl in levels)
                        SizedBox(
                          width: slotWidth,
                          height: 28,
                          child: MouseRegion(
                            cursor: SystemMouseCursors.click,
                            child: GestureDetector(
                              behavior: HitTestBehavior.opaque,
                              onTap: () => onSelect(lvl),
                              child: Center(
                                child: Padding(
                                  padding: const EdgeInsets.symmetric(horizontal: 4),
                                  child: AnimatedDefaultTextStyle(
                                    duration: const Duration(milliseconds: 180),
                                    style: TextStyle(
                                      fontSize: 11,
                                      fontWeight: FontWeight.w500,
                                      color: selected == lvl
                                          ? t.bg
                                          : t.textSecondary,
                                    ),
                                    child: Text(
                                      lvl.shortLabel,
                                      maxLines: 1,
                                      softWrap: false,
                                      overflow: TextOverflow.ellipsis,
                                    ),
                                  ),
                                ),
                              ),
                            ),
                          ),
                        ),
                    ],
                  ),
                ],
              ),
            ),
          );
        },
      ),
    );
  }
}
