import 'dart:async';
import 'package:flutter/material.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import '../theme/ensemble_theme.dart';
import 'smooth_scroll.dart';
import 'spring_animations.dart';

class ThemedSelectOption<T> {
  const ThemedSelectOption({
    required this.value,
    required this.label,
    this.description,
    this.icon,
    this.iconColor,
    this.leading,
    this.groupLabel,
    this.groupLeading,
  });

  final T value;
  final String label;
  final String? description;
  final IconData? icon;
  final Color? iconColor;
  final Widget? leading;
  final String? groupLabel;
  final Widget? groupLeading;
}

/// Anchored popover widget that stays glued to its trigger via [CompositedTransformTarget]
/// and [CompositedTransformFollower] — even while the keyboard animates open or closed.
class AnchoredPopoverButton extends StatefulWidget {
  const AnchoredPopoverButton({
    super.key,
    required this.builder,
    required this.popoverBuilder,
    this.popoverWidth,
    this.targetAnchor = Alignment.topLeft,
    this.followerAnchor = Alignment.bottomLeft,
    this.offset = const Offset(0, -8),
  });

  final Widget Function(BuildContext context, VoidCallback toggle, bool isOpen) builder;
  final Widget Function(BuildContext context, VoidCallback close) popoverBuilder;
  final double? popoverWidth;
  final Alignment targetAnchor;
  final Alignment followerAnchor;
  final Offset offset;

  @override
  State<AnchoredPopoverButton> createState() => _AnchoredPopoverButtonState();
}

class _AnchoredPopoverButtonState extends State<AnchoredPopoverButton>
    with SingleTickerProviderStateMixin {
  final LayerLink _link = LayerLink();
  OverlayEntry? _entry;
  late final AnimationController _popoverCtrl;
  bool _closing = false;

  @override
  void initState() {
    super.initState();
    _popoverCtrl = AnimationController.unbounded(vsync: this, value: 0.0);
  }

  @override
  void dispose() {
    _removeOverlayImmediate(notify: false);
    _popoverCtrl.dispose();
    super.dispose();
  }

  void _removeOverlayImmediate({bool notify = true}) {
    _closing = false;
    final e = _entry;
    _entry = null;
    e?.remove();
    if (notify && mounted) setState(() {});
  }

  void _removeOverlay({bool notify = true}) {
    final e = _entry;
    if (e == null || _closing) return;
    _closing = true;
    if (notify && mounted) setState(() {});
    _popoverCtrl
        .animateSpringTo(0.0, spring: EnsembleSprings.sheet)
        .whenCompleteOrCancel(() {
      if (_entry == e) {
        _entry = null;
        e.remove();
      }
      _closing = false;
      if (mounted) setState(() {});
    });
  }

  void _toggle() {
    if (_entry != null && !_closing) {
      _removeOverlay();
    } else {
      _showOverlay();
    }
  }

  void _showOverlay() {
    if (_entry != null) {
      _removeOverlayImmediate(notify: false);
    }
    final overlay = Overlay.of(context, rootOverlay: true);
    late OverlayEntry entry;
    entry = OverlayEntry(
      builder: (overlayCtx) {
        final screen = MediaQuery.sizeOf(overlayCtx);
        final pad = MediaQuery.paddingOf(overlayCtx);
        final targetBox = context.findRenderObject() as RenderBox?;
        final origin = targetBox != null && targetBox.attached
            ? targetBox.localToGlobal(Offset.zero)
            : Offset(screen.width / 2, screen.height - 120);
        final targetSize = targetBox?.size ?? const Size(32, 32);

        final estW = (widget.popoverWidth ?? 280.0).clamp(160.0, screen.width - 24.0);
        var extraDx = 0.0;
        if (widget.followerAnchor.x > 0.2) {
          // Right-aligned follower
          final anchorX = origin.dx +
              targetSize.width * ((widget.targetAnchor.x + 1) / 2) +
              widget.offset.dx;
          final left = anchorX - estW;
          if (left < 12.0) {
            extraDx = 12.0 - left;
          } else if (anchorX > screen.width - 12.0) {
            extraDx = (screen.width - 12.0) - anchorX;
          }
        } else {
          // Left-aligned follower
          final anchorX = origin.dx +
              targetSize.width * ((widget.targetAnchor.x + 1) / 2) +
              widget.offset.dx;
          if (anchorX + estW > screen.width - 12.0) {
            extraDx = (screen.width - 12.0) - (anchorX + estW);
          } else if (anchorX < 12.0) {
            extraDx = 12.0 - anchorX;
          }
        }

        final spaceAbove = (origin.dy - pad.top - 16.0).clamp(140.0, screen.height);
        final spaceBelow =
            (screen.height - (origin.dy + targetSize.height) - pad.bottom - 16.0)
                .clamp(140.0, screen.height);
        final preferAbove = widget.followerAnchor.y > 0;
        final flipDown = preferAbove && spaceAbove < 220 && spaceBelow > spaceAbove + 40;
        final effTargetAnchor = flipDown
            ? Alignment(widget.targetAnchor.x, 1.0)
            : widget.targetAnchor;
        final effFollowerAnchor = flipDown
            ? Alignment(widget.followerAnchor.x, -1.0)
            : widget.followerAnchor;
        final effOffset = Offset(
          widget.offset.dx + extraDx,
          flipDown ? 8.0 : widget.offset.dy,
        );
        final opensBelow = flipDown || effFollowerAnchor.y < 0;
        final maxH = (opensBelow ? spaceBelow : spaceAbove).clamp(160.0, 420.0);
        final dyOffset = effOffset.dy < 0 ? 6.0 : -6.0;

        return Stack(
          children: [
            Positioned.fill(
              child: GestureDetector(
                behavior: HitTestBehavior.translucent,
                onTap: () => _removeOverlay(),
              ),
            ),
            CompositedTransformFollower(
              link: _link,
              showWhenUnlinked: false,
              targetAnchor: effTargetAnchor,
              followerAnchor: effFollowerAnchor,
              offset: effOffset,
              child: Material(
                color: Colors.transparent,
                child: ConstrainedBox(
                  constraints: BoxConstraints(
                    maxWidth: screen.width - 24.0,
                    maxHeight: maxH,
                  ),
                  child: SmoothScrollBuilder(
                    builder: (_, scrollCtrl) => SingleChildScrollView(
                      controller: scrollCtrl,
                      child: AnimatedBuilder(
                        animation: _popoverCtrl,
                        builder: (_, child) {
                          final v = _popoverCtrl.value;
                          final scale = 0.95 + 0.05 * v;
                          return IgnorePointer(
                            ignoring: _closing,
                            child: Opacity(
                              opacity: v.clamp(0.0, 1.0),
                              child: Transform.translate(
                                offset: Offset(0, dyOffset * (1.0 - v)),
                                child: Transform.scale(
                                  scale: scale,
                                  alignment: effFollowerAnchor,
                                  child: child,
                                ),
                              ),
                            ),
                          );
                        },
                        child: widget.popoverBuilder(
                          overlayCtx,
                          () => _removeOverlay(),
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
    );
    _entry = entry;
    _popoverCtrl.value = 0.0;
    overlay.insert(entry);
    _popoverCtrl.animateSpringTo(1.0, spring: EnsembleSprings.sheet);
    setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    return CompositedTransformTarget(
      link: _link,
      child: widget.builder(context, _toggle, _entry != null && !_closing),
    );
  }
}

/// Reusable anchored dropdown button matching Ensemble web's `ThemedSelect.tsx`.
class EnsembleThemedDropdown<T> extends StatelessWidget {
  const EnsembleThemedDropdown({
    super.key,
    required this.options,
    required this.onSelected,
    required this.triggerBuilder,
    this.selectedValue,
    this.minWidth = 220,
    this.maxWidth = 290,
    this.targetAnchor = Alignment.topLeft,
    this.followerAnchor = Alignment.bottomLeft,
    this.offset = const Offset(0, -8),
  });

  final List<ThemedSelectOption<T>> options;
  final ValueChanged<T> onSelected;
  final Widget Function(BuildContext context, VoidCallback toggle, bool isOpen)
      triggerBuilder;
  final T? selectedValue;
  final double minWidth;
  final double maxWidth;
  final Alignment targetAnchor;
  final Alignment followerAnchor;
  final Offset offset;

  @override
  Widget build(BuildContext context) {
    final clampedW = maxWidth.clamp(minWidth, MediaQuery.sizeOf(context).width - 24.0);
    return AnchoredPopoverButton(
      popoverWidth: clampedW,
      targetAnchor: targetAnchor,
      followerAnchor: followerAnchor,
      offset: offset,
      builder: triggerBuilder,
      popoverBuilder: (ctx, close) {
        final t = ctx.tokens;
        final screenW = MediaQuery.sizeOf(ctx).width;
        final clampedW = maxWidth.clamp(minWidth, screenW - 24.0);
        return Container(
          width: clampedW,
          padding: const EdgeInsets.all(6),
          constraints: BoxConstraints(
            maxHeight: (MediaQuery.sizeOf(ctx).height * 0.5).clamp(120.0, 360.0),
          ),
          decoration: BoxDecoration(
            color: t.popover,
            borderRadius: BorderRadius.circular(18),
            border: Border.all(color: t.border),
            boxShadow: const [
              BoxShadow(
                color: Color(0x4D000000),
                blurRadius: 28,
                offset: Offset(0, 12),
              ),
            ],
          ),
          child: SmoothScrollBuilder(
            builder: (_, scrollCtrl) => SingleChildScrollView(
              controller: scrollCtrl,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: _buildGroupedSelectRows<T>(
                  context: ctx,
                  options: options,
                  selectedValue: selectedValue,
                  onTap: (val) {
                    close();
                    onSelected(val);
                  },
                ),
              ),
            ),
          ),
        );
      },
    );
  }
}

/// Legacy dialog helper (used when AnchoredPopoverButton cannot nest in modal overlay).
Future<T?> showEnsembleAnchoredMenu<T>({
  required BuildContext context,
  required List<ThemedSelectOption<T>> options,
  T? selectedValue,
  double minWidth = 220,
  double maxWidth = 290,
  bool preferAbove = true,
}) async {
  final box = context.findRenderObject() as RenderBox?;
  final overlayBox =
      Overlay.of(context).context.findRenderObject() as RenderBox?;
  final screenSize = overlayBox?.size ?? MediaQuery.sizeOf(context);
  final origin = box?.localToGlobal(Offset.zero) ??
      Offset(16, screenSize.height - 200);
  final triggerSize = box?.size ?? const Size(120, 36);

  final estimatedHeight = (options.length * 46.0 + 18.0).clamp(60.0, 340.0);
  final menuWidth = minWidth.clamp(180.0, screenSize.width - 24.0);
  final clampedWidth = maxWidth.clamp(menuWidth, screenSize.width - 24.0);
  final left = origin.dx.clamp(12.0, screenSize.width - clampedWidth - 12.0);
  final spaceAbove = origin.dy - 16.0;
  final spaceBelow =
      screenSize.height - (origin.dy + triggerSize.height) - 16.0;
  final openAbove = preferAbove
      ? (spaceAbove >= estimatedHeight || spaceAbove > spaceBelow)
      : (spaceBelow < estimatedHeight && spaceAbove > spaceBelow);

  final top = openAbove
      ? (origin.dy - estimatedHeight - 8.0)
          .clamp(12.0, screenSize.height - estimatedHeight - 12.0)
      : (origin.dy + triggerSize.height + 6.0)
          .clamp(12.0, screenSize.height - estimatedHeight - 12.0);

  return showGeneralDialog<T>(
    context: context,
    barrierDismissible: true,
    barrierLabel: 'Dismiss menu',
    barrierColor: Colors.black12,
    transitionDuration: const Duration(milliseconds: 190),
    transitionBuilder: ensembleDialogTransitionBuilder(
      alignment: openAbove ? Alignment.bottomLeft : Alignment.topLeft,
      initialScale: 0.96,
      offsetY: openAbove ? 6.0 : -6.0,
    ),
    pageBuilder: (dialogCtx, _, _) {
      final t = dialogCtx.tokens;

      return Stack(
        children: [
          Positioned.fill(
            child: GestureDetector(
              behavior: HitTestBehavior.translucent,
              onTap: () => Navigator.of(dialogCtx).pop(),
            ),
          ),
          Positioned(
            left: left,
            top: top,
            width: clampedWidth,
            child: Material(
              color: Colors.transparent,
              child: Container(
                padding: const EdgeInsets.all(6),
                constraints: BoxConstraints(
                  maxHeight: (screenSize.height * 0.55).clamp(140.0, 380.0),
                ),
                decoration: BoxDecoration(
                  color: t.popover,
                  borderRadius: BorderRadius.circular(18),
                  border: Border.all(color: t.border),
                  boxShadow: const [
                    BoxShadow(
                      color: Color(0x4D000000),
                      blurRadius: 28,
                      offset: Offset(0, 12),
                    ),
                  ],
                ),
                child: SmoothScrollBuilder(
                  builder: (_, scrollCtrl) => SingleChildScrollView(
                    controller: scrollCtrl,
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: _buildGroupedSelectRows<T>(
                        context: dialogCtx,
                        options: options,
                        selectedValue: selectedValue,
                        onTap: (val) => Navigator.of(dialogCtx).pop(val),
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
  );
}

List<Widget> _buildGroupedSelectRows<T>({
  required BuildContext context,
  required List<ThemedSelectOption<T>> options,
  required T? selectedValue,
  required ValueChanged<T> onTap,
}) {
  final t = context.tokens;
  final children = <Widget>[];
  String? lastGroup;
  for (var i = 0; i < options.length; i++) {
    final opt = options[i];
    final group = opt.groupLabel;
    if (group != null && group.isNotEmpty && group != lastGroup) {
      if (i > 0) {
        children.add(
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 4, horizontal: 6),
            child: Divider(height: 1, color: t.border),
          ),
        );
      }
      children.add(
        Padding(
          padding: const EdgeInsets.fromLTRB(10, 6, 10, 4),
          child: Row(
            children: [
              if (opt.groupLeading != null) ...[
                opt.groupLeading!,
                const SizedBox(width: 6),
              ],
              Expanded(
                child: Text(
                  group.toUpperCase(),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 10.5,
                    fontWeight: FontWeight.w600,
                    letterSpacing: 0.5,
                    color: t.textMuted,
                  ),
                ),
              ),
            ],
          ),
        ),
      );
      lastGroup = group;
    } else if (group == null || group.isEmpty) {
      lastGroup = null;
    }
    children.add(
      _ThemedSelectRow<T>(
        option: opt,
        selected: selectedValue != null && opt.value == selectedValue,
        onTap: () => onTap(opt.value),
      ),
    );
  }
  return children;
}

class _ThemedSelectRow<T> extends StatelessWidget {
  const _ThemedSelectRow({
    required this.option,
    required this.selected,
    required this.onTap,
  });

  final ThemedSelectOption<T> option;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final t = context.tokens;
    return Material(
      color: Colors.transparent,
      child: InkWell(
        mouseCursor: SystemMouseCursors.click,
        onTap: onTap,
        borderRadius: BorderRadius.circular(12),
        hoverColor: t.surfaceHover,
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
          decoration: BoxDecoration(
            color: selected ? t.surfaceHover.withValues(alpha: 0.85) : null,
            borderRadius: BorderRadius.circular(12),
          ),
          child: Row(
            children: [
              if (option.leading != null) ...[
                SizedBox(
                  width: 22,
                  height: 22,
                  child: Center(child: option.leading!),
                ),
                const SizedBox(width: 9),
              ] else if (option.icon != null) ...[
                Container(
                  width: 28,
                  height: 28,
                  decoration: BoxDecoration(
                    color: t.surface,
                    borderRadius: BorderRadius.circular(8),
                  ),
                  child: Icon(
                    option.icon,
                    size: 14,
                    color: option.iconColor ?? t.textSecondary,
                  ),
                ),
                const SizedBox(width: 10),
              ],
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      option.label,
                      style: TextStyle(
                        fontSize: 12.5,
                        fontWeight: selected ? FontWeight.w600 : FontWeight.w500,
                        color: t.text,
                      ),
                    ),
                    if (option.description != null &&
                        option.description!.isNotEmpty) ...[
                      const SizedBox(height: 1),
                      Text(
                        option.description!,
                        style: TextStyle(
                          fontSize: 11,
                          height: 1.25,
                          color: t.textMuted,
                        ),
                      ),
                    ],
                  ],
                ),
              ),
              if (selected) ...[
                const SizedBox(width: 8),
                Icon(LucideIcons.check, size: 15, color: t.text),
              ],
            ],
          ),
        ),
      ),
    );
  }
}
