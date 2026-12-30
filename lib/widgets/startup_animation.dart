import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/physics.dart';
import 'package:flutter/services.dart';

import '../theme/ensemble_theme.dart';

/// Fast (<2s), pure vector startup intro shown only on unauthenticated launch.
///
/// Mirrors the web `StartupAnimation` choreography: canonical three-chevron
/// Ensemble mark (`assets/icon.svg` colors) assembling directly on the plain,
/// theme-aware background, gliding left into the lockup, and revealing the
/// **Ensemble** wordmark with a hairline underline.
///
/// Supports tap / `Escape` / `Enter` / `Space` to skip immediately and honors
/// platform reduced-motion / disabled-animations settings.
class StartupAnimation extends StatefulWidget {
  const StartupAnimation({
    super.key,
    required this.onComplete,
  });

  final VoidCallback onComplete;

  /// Main timeline duration before the dissolve exit begins.
  static const Duration holdDuration = Duration(milliseconds: 1500);

  /// Exit dissolve duration (total runtime: 1.74s, strictly under 2.0s).
  static const Duration exitDuration = Duration(milliseconds: 240);

  @override
  State<StartupAnimation> createState() => _StartupAnimationState();
}

class _ChevronConfig {
  const _ChevronConfig({
    required this.dx,
    required this.dy,
    required this.rotateDeg,
    required this.scale,
    required this.delaySec,
    required this.fanY,
    required this.fanRotateDeg,
    required this.pivotY,
  });

  final double dx;
  final double dy;
  final double rotateDeg;
  final double scale;
  final double delaySec;
  final double fanY;
  final double fanRotateDeg;
  final double pivotY;
}

class _StartupAnimationState extends State<StartupAnimation>
    with TickerProviderStateMixin {
  static const String _word = 'Ensemble';

  static const Curve _easeMain = Cubic(0.22, 1.0, 0.36, 1.0);
  static const Curve _easeShockwave = Cubic(0.16, 1.0, 0.3, 1.0);
  static const Curve _easeSkew = Curves.easeOut;

  static final SpringSimulation _chevronXSpring = SpringSimulation(
    const SpringDescription(mass: 1.0, stiffness: 460.0, damping: 28.0),
    0.0,
    1.0,
    0.0,
  );

  static final SpringSimulation _letterSpring = SpringSimulation(
    const SpringDescription(mass: 1.0, stiffness: 430.0, damping: 30.0),
    0.0,
    1.0,
    0.0,
  );

  static const List<_ChevronConfig> _chevrons = [
    // 0: Top blade plunges from above
    _ChevronConfig(
      dx: 0.0,
      dy: -34.0,
      rotateDeg: -9.0,
      scale: 1.32,
      delaySec: 0.22,
      fanY: -3.4,
      fanRotateDeg: -4.0,
      pivotY: 18.1,
    ),
    // 1: Middle blade slices in from the right
    _ChevronConfig(
      dx: 46.0,
      dy: -4.0,
      rotateDeg: 14.0,
      scale: 0.72,
      delaySec: 0.11,
      fanY: 0.0,
      fanRotateDeg: 4.0,
      pivotY: 30.9,
    ),
    // 2: Bottom blade whips in from below-left
    _ChevronConfig(
      dx: -42.0,
      dy: 26.0,
      rotateDeg: -18.0,
      scale: 0.64,
      delaySec: 0.0,
      fanY: 3.4,
      fanRotateDeg: -4.0,
      pivotY: 43.8,
    ),
  ];

  late final AnimationController _timeline;
  late final AnimationController _exit;
  late final FocusNode _focusNode;
  bool _exiting = false;
  bool _completed = false;
  bool _reducedMotionChecked = false;

  @override
  void initState() {
    super.initState();
    _focusNode = FocusNode(debugLabel: 'StartupAnimation');
    _timeline = AnimationController(
      vsync: this,
      duration: StartupAnimation.holdDuration,
    )..addStatusListener((status) {
        if (status == AnimationStatus.completed) {
          _startExit();
        }
      });

    _exit = AnimationController(
      vsync: this,
      duration: StartupAnimation.exitDuration,
    )..addStatusListener((status) {
        if (status == AnimationStatus.completed) {
          _notifyComplete();
        }
      });
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_reducedMotionChecked) return;
    _reducedMotionChecked = true;
    final disableAnimations =
        MediaQuery.maybeDisableAnimationsOf(context) ?? false;
    if (disableAnimations) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        _notifyComplete();
      });
    } else {
      _timeline.forward();
    }
  }

  void _startExit() {
    if (_exiting || _completed || !mounted) return;
    _exiting = true;
    _exit.forward();
  }

  void _notifyComplete() {
    if (_completed || !mounted) return;
    _completed = true;
    widget.onComplete();
  }

  @override
  void dispose() {
    _timeline.dispose();
    _exit.dispose();
    _focusNode.dispose();
    super.dispose();
  }

  static double _evalKeyframes(
    double p,
    List<double> times,
    List<double> values,
    Curve curve,
  ) {
    if (p <= times.first) return values.first;
    if (p >= times.last) return values.last;
    for (var i = 0; i < times.length - 1; i++) {
      final t0 = times[i];
      final t1 = times[i + 1];
      if (p <= t1) {
        final seg = (t1 - t0) <= 0 ? 1.0 : ((p - t0) / (t1 - t0)).clamp(0.0, 1.0);
        return ui.lerpDouble(values[i], values[i + 1], curve.transform(seg))!;
      }
    }
    return values.last;
  }

  static double _springValue(SpringSimulation sim, double localSec) {
    if (localSec <= 0) return 0.0;
    return sim.x(localSec);
  }

  double _measureWordmarkBoxWidth({
    required TextStyle style,
    required TextDirection direction,
    required TextScaler scaler,
    required double paddingHorizontal,
  }) {
    final painter = TextPainter(
      text: TextSpan(text: _word, style: style),
      textDirection: direction,
      textScaler: scaler,
      maxLines: 1,
    )..layout();
    final width = painter.width + paddingHorizontal;
    painter.dispose();
    return width;
  }

  KeyEventResult _handleKeyEvent(FocusNode _, KeyEvent event) {
    if (event is KeyDownEvent) {
      final key = event.logicalKey;
      if (key == LogicalKeyboardKey.escape ||
          key == LogicalKeyboardKey.enter ||
          key == LogicalKeyboardKey.numpadEnter ||
          key == LogicalKeyboardKey.space) {
        _startExit();
        return KeyEventResult.handled;
      }
    }
    return KeyEventResult.ignored;
  }

  @override
  Widget build(BuildContext context) {
    final t = context.tokens;
    final direction = Directionality.of(context);
    final scaler = MediaQuery.textScalerOf(context);
    final mediaWidth = MediaQuery.sizeOf(context).width;
    final isWide = mediaWidth >= 640.0;

    final iconSize = isWide ? 80.0 : 64.0;
    final gap = isWide ? 20.0 : 14.0;
    final fontSize = isWide ? 56.0 : 42.4;
    const wordPadLeft = 2.0;
    const wordPadRight = 12.0;

    final wordStyle = TextStyle(
      fontFamily: 'Inter',
      fontSize: fontSize,
      fontWeight: FontWeight.w600,
      height: 1.0,
      letterSpacing: -0.044 * fontSize,
      color: t.text,
      decoration: TextDecoration.none,
    );

    final wordBoxWidth = _measureWordmarkBoxWidth(
      style: wordStyle,
      direction: direction,
      scaler: scaler,
      paddingHorizontal: wordPadLeft + wordPadRight,
    );
    final centerOffsetX = (wordBoxWidth + gap) / 2.0;

    return Focus(
      focusNode: _focusNode,
      autofocus: true,
      onKeyEvent: _handleKeyEvent,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: _startExit,
        child: Semantics(
          label: 'Ensemble',
          excludeSemantics: true,
          child: AnimatedBuilder(
            animation: Listenable.merge([_timeline, _exit]),
            builder: (context, _) {
              final sec = _timeline.value *
                  (StartupAnimation.holdDuration.inMilliseconds / 1000.0);
              final exitP = _easeMain.transform(_exit.value);
              final overlayOpacity = (1.0 - exitP).clamp(0.0, 1.0);
              final overlayScale = ui.lerpDouble(1.0, 1.018, exitP)!;

              // Emblem container glides from viewport center to lockup left
              final emblemP = (sec / 1.06).clamp(0.0, 1.0);
              final emblemSkewP = (sec / 1.08).clamp(0.0, 1.0);
              final emblemX = _evalKeyframes(
                emblemP,
                const [0.0, 0.66, 1.0],
                [centerOffsetX, centerOffsetX, 0.0],
                _easeMain,
              );
              final emblemScale = _evalKeyframes(
                emblemP,
                const [0.0, 0.66, 1.0],
                const [1.18, 1.18, 1.0],
                _easeMain,
              );
              final emblemSkewRad = _evalKeyframes(
                    emblemSkewP,
                    const [0.0, 0.66, 0.84, 1.0],
                    const [0.0, 0.0, -6.0, 0.0],
                    _easeSkew,
                  ) *
                  (math.pi / 180.0);

              // Shockwave ring on top chevron slam
              final ringP = ((sec - 0.28) / 0.44).clamp(0.0, 1.0);
              final ringScale =
                  ui.lerpDouble(0.65, 1.75, _easeShockwave.transform(ringP))!;
              final ringOpacity = sec < 0.28
                  ? 0.0
                  : _evalKeyframes(
                      ringP,
                      const [0.0, 0.18, 1.0],
                      const [0.0, 0.32, 0.0],
                      _easeShockwave,
                    );

              // Hairline underline beneath wordmark
              final lineP = ((sec - 0.84) / 0.42).clamp(0.0, 1.0);
              final lineScaleX = _easeMain.transform(lineP);
              final lineOpacity = 0.52 * lineScaleX;

              return Material(
                type: MaterialType.transparency,
                child: ColoredBox(
                  color: t.bg,
                  child: Opacity(
                    opacity: overlayOpacity,
                    child: Transform.scale(
                      scale: overlayScale,
                      child: Center(
                        child: Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 24.0),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            crossAxisAlignment: CrossAxisAlignment.center,
                            children: [
                              // Emblem with shockwave ring
                              Transform(
                                alignment: Alignment.center,
                                transform: Matrix4.identity()
                                  ..translateByDouble(emblemX, 0.0, 0.0, 1.0)
                                  ..scaleByDouble(
                                    emblemScale,
                                    emblemScale,
                                    1.0,
                                    1.0,
                                  )
                                  ..multiply(Matrix4.skewX(emblemSkewRad)),
                                child: SizedBox(
                                  width: iconSize,
                                  height: iconSize,
                                  child: Stack(
                                    clipBehavior: Clip.none,
                                    children: [
                                      if (ringOpacity > 0.001)
                                        Positioned.fill(
                                          child: Transform.scale(
                                            scale: ringScale,
                                            child: DecoratedBox(
                                              decoration: BoxDecoration(
                                                shape: BoxShape.circle,
                                                border: Border.all(
                                                  color: t.text.withValues(
                                                    alpha: ringOpacity,
                                                  ),
                                                  width: 1.0,
                                                ),
                                              ),
                                            ),
                                          ),
                                        ),
                                      Positioned.fill(
                                        child: CustomPaint(
                                          painter: _EnsembleMarkPainter(
                                            elapsedSec: sec,
                                            chevrons: _chevrons,
                                            xSpring: _chevronXSpring,
                                            ease: _easeMain,
                                          ),
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                              ),
                              SizedBox(width: gap),
                              // Wordmark "Ensemble" + hairline underline
                              ClipRect(
                                child: Padding(
                                  padding: const EdgeInsets.fromLTRB(
                                    wordPadLeft,
                                    8.0,
                                    wordPadRight,
                                    8.0,
                                  ),
                                  child: IntrinsicWidth(
                                    child: Column(
                                      mainAxisSize: MainAxisSize.min,
                                      crossAxisAlignment:
                                          CrossAxisAlignment.stretch,
                                      children: [
                                        Row(
                                          mainAxisSize: MainAxisSize.min,
                                          crossAxisAlignment:
                                              CrossAxisAlignment.baseline,
                                          textBaseline: TextBaseline.alphabetic,
                                          children: List.generate(
                                            _word.length,
                                            (i) {
                                              final delay = 0.72 + i * 0.026;
                                              final sp = _springValue(
                                                _letterSpring,
                                                sec - delay,
                                              );
                                              final ty = (1.0 - sp) * 28.0;
                                              final tx =
                                                  (1.0 - sp) * (16.0 + i * 2.5);
                                              final startSkewDeg =
                                                  i.isEven ? -12.0 : -8.0;
                                              final skewRad = (1.0 - sp) *
                                                  startSkewDeg *
                                                  (math.pi / 180.0);
                                              final op = sp.clamp(0.0, 1.0);

                                              return Opacity(
                                                opacity: op,
                                                child: Transform(
                                                  alignment:
                                                      Alignment.bottomCenter,
                                                  transform: Matrix4.identity()
                                                    ..translateByDouble(
                                                      tx,
                                                      ty,
                                                      0.0,
                                                      1.0,
                                                    )
                                                    ..multiply(
                                                      Matrix4.skewX(skewRad),
                                                    ),
                                                  child: Text(
                                                    _word[i],
                                                    style: wordStyle,
                                                  ),
                                                ),
                                              );
                                            },
                                          ),
                                        ),
                                        const SizedBox(height: 8.0),
                                        Opacity(
                                          opacity: lineOpacity,
                                          child: Transform(
                                            alignment: Alignment.centerLeft,
                                            transform: Matrix4.diagonal3Values(
                                              lineScaleX,
                                              1.0,
                                              1.0,
                                            ),
                                            child: Container(
                                              height: 1.5,
                                              decoration: BoxDecoration(
                                                gradient: LinearGradient(
                                                  begin: Alignment.centerLeft,
                                                  end: Alignment.centerRight,
                                                  colors: [
                                                    t.text,
                                                    t.textMuted,
                                                    Colors.transparent,
                                                  ],
                                                  stops: const [0.0, 0.65, 1.0],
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
                            ],
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              );
            },
          ),
        ),
      ),
    );
  }
}

/// Paints the three canonical Ensemble chevrons from `assets/icon.svg`
/// (`viewBox 0 0 64 64`) with their exact `#10B981 → #06B6D4 → #6366F1`
/// diagonal gradient directly on the plain background.
class _EnsembleMarkPainter extends CustomPainter {
  _EnsembleMarkPainter({
    required this.elapsedSec,
    required this.chevrons,
    required this.xSpring,
    required this.ease,
  });

  final double elapsedSec;
  final List<_ChevronConfig> chevrons;
  final SpringSimulation xSpring;
  final Curve ease;

  static final List<Path> _paths = [
    // Top: M32 9 53 20.9v6.3L32 15.3 11 27.2v-6.3L32 9Z
    Path()
      ..moveTo(32, 9)
      ..lineTo(53, 20.9)
      ..lineTo(53, 27.2)
      ..lineTo(32, 15.3)
      ..lineTo(11, 27.2)
      ..lineTo(11, 20.9)
      ..close(),
    // Middle: M32 21.8 53 33.7v6.3L32 28.1 11 40v-6.3l21-11.9Z
    Path()
      ..moveTo(32, 21.8)
      ..lineTo(53, 33.7)
      ..lineTo(53, 40.0)
      ..lineTo(32, 28.1)
      ..lineTo(11, 40.0)
      ..lineTo(11, 33.7)
      ..close(),
    // Bottom: M32 34.7 53 46.6v6.3L32 41 11 52.9v-6.3l21-11.9Z
    Path()
      ..moveTo(32, 34.7)
      ..lineTo(53, 46.6)
      ..lineTo(53, 52.9)
      ..lineTo(32, 41.0)
      ..lineTo(11, 52.9)
      ..lineTo(11, 46.6)
      ..close(),
  ];

  static const List<Color> _brandColors = [
    EnsembleTokens.mint, // #10B981
    EnsembleTokens.cyan, // #06B6D4
    EnsembleTokens.indigo, // #6366F1
  ];
  static const List<double> _brandStops = [0.0, 0.5, 1.0];

  static const List<double> _keyTimes = [0.0, 0.36, 0.68, 1.0];

  double _keyframes(double p, List<double> values) {
    if (p <= _keyTimes.first) return values.first;
    if (p >= _keyTimes.last) return values.last;
    for (var i = 0; i < _keyTimes.length - 1; i++) {
      final t0 = _keyTimes[i];
      final t1 = _keyTimes[i + 1];
      if (p <= t1) {
        final seg = ((p - t0) / (t1 - t0)).clamp(0.0, 1.0);
        return ui.lerpDouble(values[i], values[i + 1], ease.transform(seg))!;
      }
    }
    return values.last;
  }

  @override
  void paint(Canvas canvas, Size size) {
    final sx = size.width / 64.0;
    final sy = size.height / 64.0;

    canvas.save();
    canvas.scale(sx, sy);

    // Draw back-to-front: bottom (2) → middle (1) → top (0)
    for (final idx in const [2, 1, 0]) {
      final cfg = chevrons[idx];
      final local = elapsedSec - cfg.delaySec;
      if (local <= 0.0) continue;

      final op = (local / 0.14).clamp(0.0, 1.0);
      final p = (local / 0.56).clamp(0.0, 1.0);
      final xFrac = xSpring.x(local);
      final tx = cfg.dx * (1.0 - xFrac);
      final ty = _keyframes(p, [cfg.dy, 0.0, cfg.fanY, 0.0]);
      final rotRad =
          _keyframes(p, [cfg.rotateDeg, 0.0, cfg.fanRotateDeg, 0.0]) *
              (math.pi / 180.0);
      final sc = _keyframes(p, [cfg.scale, 1.0, 1.0, 1.0]);

      final paint = Paint()
        ..isAntiAlias = true
        ..shader = ui.Gradient.linear(
          const Offset(11, 9),
          const Offset(53, 53),
          op >= 0.999
              ? _brandColors
              : [
                  EnsembleTokens.mint.withValues(alpha: op),
                  EnsembleTokens.cyan.withValues(alpha: op),
                  EnsembleTokens.indigo.withValues(alpha: op),
                ],
          _brandStops,
        );

      canvas.save();
      canvas.translate(32.0 + tx, cfg.pivotY + ty);
      canvas.rotate(rotRad);
      canvas.scale(sc, sc);
      canvas.translate(-32.0, -cfg.pivotY);
      canvas.drawPath(_paths[idx], paint);
      canvas.restore();
    }

    canvas.restore();
  }

  @override
  bool shouldRepaint(covariant _EnsembleMarkPainter oldDelegate) =>
      oldDelegate.elapsedSec != elapsedSec;
}
