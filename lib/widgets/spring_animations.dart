import 'package:flutter/material.dart';
import 'package:flutter/physics.dart';
import '../theme/ensemble_theme.dart';

/// Drives an [AnimationController.unbounded] with a real physics-based
/// [SpringSimulation], preserving instantaneous velocity across retargets.
extension SpringAnimationControllerX on AnimationController {
  TickerFuture animateSpringTo(
    double target, {
    SpringDescription spring = EnsembleSprings.ui,
    double? velocity,
    Tolerance tolerance = const Tolerance(distance: 0.0008, velocity: 0.008),
  }) {
    final currentVel = velocity ?? this.velocity;
    if ((value - target).abs() < tolerance.distance &&
        currentVel.abs() < tolerance.velocity) {
      value = target;
      return TickerFuture.complete();
    }
    final sim = SpringSimulation(
      spring,
      value,
      target,
      currentVel,
      tolerance: tolerance,
    );
    return animateWith(sim);
  }
}

/// Velocity-continuous spring segmented indicator pill.
class SpringSegmentedIndicator extends StatefulWidget {
  const SpringSegmentedIndicator({
    super.key,
    required this.activeIndex,
    required this.slotWidth,
    required this.child,
    this.spring = EnsembleSprings.pill,
  });

  final int activeIndex;
  final double slotWidth;
  final Widget child;
  final SpringDescription spring;

  @override
  State<SpringSegmentedIndicator> createState() =>
      _SpringSegmentedIndicatorState();
}

class _SpringSegmentedIndicatorState extends State<SpringSegmentedIndicator>
    with SingleTickerProviderStateMixin {
  late final AnimationController _ctrl;

  @override
  void initState() {
    super.initState();
    _ctrl = AnimationController.unbounded(
      vsync: this,
      value: widget.activeIndex.toDouble(),
    );
  }

  @override
  void didUpdateWidget(covariant SpringSegmentedIndicator oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.activeIndex != widget.activeIndex) {
      _ctrl.animateSpringTo(
        widget.activeIndex.toDouble(),
        spring: widget.spring,
      );
    }
  }

  @override
  void dispose() {
    _ctrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: _ctrl,
      builder: (_, child) {
        return Positioned(
          left: widget.slotWidth * _ctrl.value,
          top: 0,
          bottom: 0,
          width: widget.slotWidth,
          child: child!,
        );
      },
      child: widget.child,
    );
  }
}

/// Smooth physics-spring rotation (e.g. accordion chevrons).
class SpringRotation extends StatefulWidget {
  const SpringRotation({
    super.key,
    required this.turns,
    required this.child,
    this.spring = EnsembleSprings.pill,
  });

  final double turns;
  final Widget child;
  final SpringDescription spring;

  @override
  State<SpringRotation> createState() => _SpringRotationState();
}

class _SpringRotationState extends State<SpringRotation>
    with SingleTickerProviderStateMixin {
  late final AnimationController _ctrl;

  @override
  void initState() {
    super.initState();
    _ctrl = AnimationController.unbounded(vsync: this, value: widget.turns);
  }

  @override
  void didUpdateWidget(covariant SpringRotation oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.turns != widget.turns) {
      _ctrl.animateSpringTo(widget.turns, spring: widget.spring);
    }
  }

  @override
  void dispose() {
    _ctrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return RotationTransition(turns: _ctrl, child: widget.child);
  }
}

/// Symmetric open/close transition builder for `showGeneralDialog` popovers
/// and modal sheets (spring-eased scale + fade from [alignment]).
RouteTransitionsBuilder ensembleDialogTransitionBuilder({
  Alignment alignment = Alignment.center,
  double initialScale = 0.96,
  double offsetY = 0.0,
}) {
  return (context, animation, secondaryAnimation, child) {
    final curved = CurvedAnimation(
      parent: animation,
      curve: EnsembleSprings.appleEase,
      reverseCurve: Curves.easeInCubic,
    );
    final v = curved.value;
    final scale = initialScale + (1.0 - initialScale) * v;
    Widget result = Transform.scale(
      scale: scale,
      alignment: alignment,
      child: child,
    );
    if (offsetY != 0.0) {
      result = Transform.translate(
        offset: Offset(0, offsetY * (1.0 - v)),
        child: result,
      );
    }
    return FadeTransition(
      opacity: curved,
      child: result,
    );
  };
}

/// Physics-spring toggle switch usable across settings and share dialogs.
class SpringSwitch extends StatefulWidget {
  const SpringSwitch({
    super.key,
    required this.value,
    required this.onChanged,
    this.width = defaultWidth,
    this.height = defaultHeight,
    this.thumbSize = defaultThumbSize,
    this.activeTrackColor,
    this.inactiveTrackColor,
    this.activeThumbColor,
    this.inactiveThumbColor,
    this.borderColor,
    this.activeBorderColor,
    this.spring = EnsembleSprings.pill,
  });

  static const double defaultWidth = 42;
  static const double defaultHeight = 24;
  static const double defaultThumbSize = 18;

  final bool value;
  final ValueChanged<bool>? onChanged;
  final double width;
  final double height;
  final double thumbSize;
  final Color? activeTrackColor;
  final Color? inactiveTrackColor;
  final Color? activeThumbColor;
  final Color? inactiveThumbColor;
  final Color? borderColor;
  final Color? activeBorderColor;
  final SpringDescription spring;

  @override
  State<SpringSwitch> createState() => _SpringSwitchState();
}

class _SpringSwitchState extends State<SpringSwitch>
    with SingleTickerProviderStateMixin {
  late final AnimationController _ctrl;

  @override
  void initState() {
    super.initState();
    _ctrl = AnimationController.unbounded(
      vsync: this,
      value: widget.value ? 1.0 : 0.0,
    );
  }

  @override
  void didUpdateWidget(covariant SpringSwitch oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.value != widget.value) {
      _ctrl.animateSpringTo(
        widget.value ? 1.0 : 0.0,
        spring: widget.spring,
      );
    }
  }

  @override
  void dispose() {
    _ctrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final t = context.tokens;
    final activeTrack = widget.activeTrackColor ?? t.text;
    final inactiveTrack = widget.inactiveTrackColor ?? t.border;
    final activeThumb = widget.activeThumbColor ?? t.bg;
    final inactiveThumb = widget.inactiveThumbColor ?? t.popover;
    final enabled = widget.onChanged != null;

    return Semantics(
      toggled: widget.value,
      enabled: enabled,
      child: Opacity(
        opacity: enabled ? 1.0 : 0.45,
        child: MouseRegion(
          cursor: enabled ? SystemMouseCursors.click : SystemMouseCursors.basic,
          child: GestureDetector(
            onTap: enabled ? () => widget.onChanged!(!widget.value) : null,
            child: AnimatedBuilder(
              animation: _ctrl,
              builder: (_, _) {
                final v = _ctrl.value;
                final clamped = v.clamp(0.0, 1.0);
                final borderCol = widget.borderColor != null
                    ? Color.lerp(
                        widget.borderColor!,
                        widget.activeBorderColor ?? activeTrack,
                        clamped,
                      )
                    : null;
                final pad = ((widget.height - widget.thumbSize) / 2.0 -
                        (borderCol != null ? 1.0 : 0.0))
                    .clamp(0.0, double.infinity);
                return Container(
                  width: widget.width,
                  height: widget.height,
                  padding: EdgeInsets.all(pad),
                  decoration: BoxDecoration(
                    color: Color.lerp(inactiveTrack, activeTrack, clamped),
                    borderRadius: BorderRadius.circular(999),
                    border:
                        borderCol != null ? Border.all(color: borderCol) : null,
                  ),
                  child: Align(
                    alignment: Alignment(-1.0 + 2.0 * v, 0.0),
                    child: Container(
                      width: widget.thumbSize,
                      height: widget.thumbSize,
                      decoration: BoxDecoration(
                        color: Color.lerp(inactiveThumb, activeThumb, clamped),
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
                );
              },
            ),
          ),
        ),
      ),
    );
  }
}

/// Concurrent height + opacity spring collapse (single pass, no two-stage lag).
class SpringCollapse extends StatefulWidget {
  const SpringCollapse({
    super.key,
    required this.visible,
    required this.child,
    this.spring = EnsembleSprings.ui,
  });

  final bool visible;
  final Widget child;
  final SpringDescription spring;

  @override
  State<SpringCollapse> createState() => _SpringCollapseState();
}

class _SpringCollapseState extends State<SpringCollapse>
    with SingleTickerProviderStateMixin {
  late final AnimationController _ctrl;

  @override
  void initState() {
    super.initState();
    _ctrl = AnimationController.unbounded(
      vsync: this,
      value: widget.visible ? 1.0 : 0.0,
    );
  }

  @override
  void didUpdateWidget(covariant SpringCollapse oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.visible != widget.visible) {
      _ctrl.animateSpringTo(
        widget.visible ? 1.0 : 0.0,
        spring: widget.spring,
      );
    }
  }

  @override
  void dispose() {
    _ctrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: _ctrl,
      builder: (context, child) {
        final factor = _ctrl.value.clamp(0.0, 1.0);
        if (factor <= 0.001 && !widget.visible) {
          return const SizedBox.shrink();
        }
        return ClipRect(
          child: Align(
            alignment: Alignment.topCenter,
            heightFactor: factor,
            child: Opacity(
              opacity: factor,
              child: child,
            ),
          ),
        );
      },
      child: widget.child,
    );
  }
}

/// Spring entrance animation matching Framer Motion initial: { opacity: 0, y, scale }.
class SpringEntrance extends StatefulWidget {
  const SpringEntrance({
    super.key,
    required this.child,
    this.offsetY = 10.0,
    this.initialScale = 0.985,
    this.alignment = Alignment.center,
    this.spring = EnsembleSprings.ui,
    this.duration = const Duration(milliseconds: 340),
  });

  final Widget child;
  final double offsetY;
  final double initialScale;
  final Alignment alignment;
  final SpringDescription spring;
  final Duration duration;

  @override
  State<SpringEntrance> createState() => _SpringEntranceState();
}

class _SpringEntranceState extends State<SpringEntrance>
    with SingleTickerProviderStateMixin {
  late final AnimationController _ctrl;

  @override
  void initState() {
    super.initState();
    _ctrl = AnimationController.unbounded(vsync: this, value: 0.0);
    _ctrl.animateSpringTo(1.0, spring: widget.spring);
  }

  @override
  void dispose() {
    _ctrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: _ctrl,
      builder: (context, child) {
        final v = _ctrl.value;
        final scale = widget.initialScale + (1.0 - widget.initialScale) * v;
        return Opacity(
          opacity: v.clamp(0.0, 1.0),
          child: Transform.translate(
            offset: Offset(0, widget.offsetY * (1.0 - v)),
            child: Transform.scale(
              scale: scale,
              alignment: widget.alignment,
              child: child,
            ),
          ),
        );
      },
      child: widget.child,
    );
  }
}

/// Recreates `.thinking-shimmer` (2.2s linear gradient sweep across text).
class ThinkingShimmerText extends StatefulWidget {
  const ThinkingShimmerText({
    super.key,
    required this.text,
    required this.style,
  });

  final String text;
  final TextStyle style;

  @override
  State<ThinkingShimmerText> createState() => _ThinkingShimmerTextState();
}

class _ThinkingShimmerTextState extends State<ThinkingShimmerText>
    with SingleTickerProviderStateMixin {
  late final AnimationController _ctrl;

  @override
  void initState() {
    super.initState();
    _ctrl = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 2200),
    )..repeat();
  }

  @override
  void dispose() {
    _ctrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final t = context.tokens;
    return RepaintBoundary(
      child: AnimatedBuilder(
        animation: _ctrl,
        builder: (context, child) {
          final slide = 2.0 - _ctrl.value * 4.0;
          return ShaderMask(
            blendMode: BlendMode.srcIn,
            shaderCallback: (bounds) {
              return LinearGradient(
                begin: Alignment(slide - 1.0, 0),
                end: Alignment(slide + 1.0, 0),
                colors: [t.textMuted, t.text, t.textMuted],
                stops: const [0.25, 0.5, 0.75],
              ).createShader(bounds);
            },
            child: child,
          );
        },
        child: Text(widget.text, style: widget.style),
      ),
    );
  }
}

/// Recreates the ChatGPT-style pulsing dot while awaiting first streamed chunk.
class StreamingPulseDot extends StatefulWidget {
  const StreamingPulseDot({super.key});

  @override
  State<StreamingPulseDot> createState() => _StreamingPulseDotState();
}

class _StreamingPulseDotState extends State<StreamingPulseDot>
    with SingleTickerProviderStateMixin {
  late final AnimationController _ctrl;

  @override
  void initState() {
    super.initState();
    _ctrl = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 900),
    )..repeat(reverse: true);
  }

  @override
  void dispose() {
    _ctrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final t = context.tokens;
    return RepaintBoundary(
      child: FadeTransition(
        opacity: Tween<double>(begin: 0.35, end: 1.0).animate(
          CurvedAnimation(parent: _ctrl, curve: Curves.easeInOut),
        ),
        child: ScaleTransition(
          scale: Tween<double>(begin: 0.85, end: 1.1).animate(
            CurvedAnimation(parent: _ctrl, curve: Curves.easeInOut),
          ),
          child: Container(
            width: 10,
            height: 10,
            decoration: BoxDecoration(
              color: t.text,
              shape: BoxShape.circle,
            ),
          ),
        ),
      ),
    );
  }
}

/// Tactile Apple-style tap-scale wrapper (whileTap: scale 0.92..0.96).
class SpringTapScale extends StatefulWidget {
  const SpringTapScale({
    super.key,
    required this.onTap,
    required this.child,
    this.scaleDown = 0.94,
    this.enabled = true,
  });

  final VoidCallback? onTap;
  final Widget child;
  final double scaleDown;
  final bool enabled;

  @override
  State<SpringTapScale> createState() => _SpringTapScaleState();
}

class _SpringTapScaleState extends State<SpringTapScale>
    with SingleTickerProviderStateMixin {
  late final AnimationController _ctrl;
  Offset? _downPos;
  bool _pressed = false;

  @override
  void initState() {
    super.initState();
    _ctrl = AnimationController.unbounded(vsync: this, value: 1.0);
  }

  @override
  void dispose() {
    _ctrl.dispose();
    super.dispose();
  }

  void _setPressed(bool pressed) {
    if (_pressed == pressed) return;
    _pressed = pressed;
    _ctrl.animateSpringTo(
      pressed ? widget.scaleDown : 1.0,
      spring: EnsembleSprings.pill,
    );
  }

  @override
  Widget build(BuildContext context) {
    final active = widget.enabled && widget.onTap != null;
    return MouseRegion(
      cursor: active ? SystemMouseCursors.click : MouseCursor.defer,
      child: Listener(
        behavior: HitTestBehavior.opaque,
        onPointerDown: active
            ? (e) {
                _downPos = e.position;
                _setPressed(true);
              }
            : null,
        onPointerMove: active
            ? (e) {
                final down = _downPos;
                if (_pressed &&
                    down != null &&
                    (e.position - down).distance > 12.0) {
                  _setPressed(false);
                }
              }
            : null,
        onPointerUp: (_) {
          _downPos = null;
          _setPressed(false);
        },
        onPointerCancel: (_) {
          _downPos = null;
          _setPressed(false);
        },
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: active ? widget.onTap : null,
          child: ScaleTransition(
            scale: _ctrl,
            child: widget.child,
          ),
        ),
      ),
    );
  }
}
