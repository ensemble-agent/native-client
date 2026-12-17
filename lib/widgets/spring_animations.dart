import 'package:flutter/material.dart';
import '../theme/ensemble_theme.dart';

/// Smooth Apple-inspired spring collapse matching Framer Motion height: 0 -> auto.
class SpringCollapse extends StatelessWidget {
  const SpringCollapse({
    super.key,
    required this.visible,
    required this.child,
    this.duration = const Duration(milliseconds: 280),
  });

  final bool visible;
  final Widget child;
  final Duration duration;

  @override
  Widget build(BuildContext context) {
    return ClipRect(
      child: AnimatedSize(
        duration: duration,
        curve: EnsembleSprings.springCurve,
        alignment: Alignment.topCenter,
        child: AnimatedSwitcher(
          duration: const Duration(milliseconds: 200),
          switchInCurve: Curves.easeOut,
          switchOutCurve: Curves.easeIn,
          child: visible ? child : const SizedBox.shrink(),
        ),
      ),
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
    this.duration = const Duration(milliseconds: 340),
  });

  final Widget child;
  final double offsetY;
  final double initialScale;
  final Duration duration;

  @override
  State<SpringEntrance> createState() => _SpringEntranceState();
}

class _SpringEntranceState extends State<SpringEntrance>
    with SingleTickerProviderStateMixin {
  late final AnimationController _ctrl;
  late final Animation<double> _curved;

  @override
  void initState() {
    super.initState();
    _ctrl = AnimationController(vsync: this, duration: widget.duration);
    _curved = CurvedAnimation(parent: _ctrl, curve: EnsembleSprings.springCurve);
    _ctrl.forward();
  }

  @override
  void dispose() {
    _ctrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: _curved,
      builder: (context, child) {
        final v = _curved.value;
        final scale = widget.initialScale + (1.0 - widget.initialScale) * v;
        return Opacity(
          opacity: v.clamp(0.0, 1.0),
          child: Transform.translate(
            offset: Offset(0, widget.offsetY * (1.0 - v)),
            child: Transform.scale(scale: scale, child: child),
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

class _SpringTapScaleState extends State<SpringTapScale> {
  bool _pressed = false;

  @override
  Widget build(BuildContext context) {
    return MouseRegion(
      cursor: widget.enabled && widget.onTap != null
          ? SystemMouseCursors.click
          : MouseCursor.defer,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTapDown: widget.enabled && widget.onTap != null
            ? (_) => setState(() => _pressed = true)
            : null,
        onTapUp: (_) => setState(() => _pressed = false),
        onTapCancel: () => setState(() => _pressed = false),
        onTap: widget.enabled ? widget.onTap : null,
        child: AnimatedScale(
          scale: _pressed ? widget.scaleDown : 1.0,
          duration: const Duration(milliseconds: 110),
          curve: Curves.easeOut,
          child: widget.child,
        ),
      ),
    );
  }
}
