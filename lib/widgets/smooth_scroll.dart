import 'dart:math' as math;
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/physics.dart';
import 'package:flutter/rendering.dart';

/// Tracks the device kind of the active [PointerScrollEvent] during pointer
/// signal dispatch so [SmoothScrollController] smooths discrete mouse wheels
/// without interfering with continuous trackpad or touch scrolling.
class SmoothWheelScrollTracker {
  SmoothWheelScrollTracker._();

  static PointerDeviceKind? _pendingScrollKind;

  static void recordPointerSignal(PointerSignalEvent event) {
    if (event is PointerScrollEvent) {
      _pendingScrollKind = event.kind;
    }
  }

  /// Returns `true` when the active scroll signal is known to come from a
  /// continuous input device (trackpad, touch, stylus) rather than a stepped
  /// mouse wheel.
  static bool consumeIsContinuousDevice() {
    final kind = _pendingScrollKind;
    _pendingScrollKind = null;
    if (kind == null) return false;
    return kind != PointerDeviceKind.mouse;
  }

  @visibleForTesting
  static void resetForTest() {
    _pendingScrollKind = null;
  }
}

/// Root [Listener] that observes [PointerScrollEvent.kind] before
/// [PointerSignalResolver] invokes the winning [Scrollable]'s handler.
class SmoothWheelScrollScope extends StatelessWidget {
  const SmoothWheelScrollScope({super.key, required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) {
    return Listener(
      behavior: HitTestBehavior.translucent,
      onPointerSignal: SmoothWheelScrollTracker.recordPointerSignal,
      child: child,
    );
  }
}

/// A [ScrollController] whose [ScrollPosition] eases stepped mouse-wheel
/// [PointerScrollEvent]s with a short critically damped spring (~160 ms),
/// accumulating consecutive ticks smoothly and leaving trackpad / touch
/// scrolling untouched.
class SmoothScrollController extends ScrollController {
  SmoothScrollController({
    super.initialScrollOffset = 0.0,
    super.keepScrollOffset = true,
    super.debugLabel,
  });

  /// Target offset of an in-flight mouse-wheel glide, or `null` when idle.
  double? get activeWheelTarget {
    for (final pos in positions) {
      if (pos is _SmoothScrollPosition && pos.wheelTarget != null) {
        return pos.wheelTarget;
      }
    }
    return null;
  }

  /// Current target offset when wheel-animating, otherwise current `pixels`.
  double get effectivePixels {
    final target = activeWheelTarget;
    if (target != null) return target;
    return hasClients ? position.pixels : 0.0;
  }

  @override
  ScrollPosition createScrollPosition(
    ScrollPhysics physics,
    ScrollContext context,
    ScrollPosition? oldPosition,
  ) {
    return _SmoothScrollPosition(
      physics: physics,
      context: context,
      initialPixels: initialScrollOffset,
      keepScrollOffset: keepScrollOffset,
      oldPosition: oldPosition,
      debugLabel: debugLabel,
    );
  }
}

class _SmoothScrollPosition extends ScrollPositionWithSingleContext {
  _SmoothScrollPosition({
    required super.physics,
    required super.context,
    super.initialPixels,
    super.keepScrollOffset,
    super.oldPosition,
    super.debugLabel,
  });

  static final SpringDescription _wheelSpring =
      SpringDescription.withDampingRatio(
    mass: 1.0,
    stiffness: 460.0,
    ratio: 1.0,
  );

  static const Tolerance _wheelTolerance = Tolerance(
    distance: 0.35,
    velocity: 4.0,
  );

  double? wheelTarget;

  @override
  void beginActivity(ScrollActivity? newActivity) {
    if (newActivity is! _SmoothWheelScrollActivity) {
      wheelTarget = null;
    }
    super.beginActivity(newActivity);
  }

  @override
  void pointerScroll(double delta) {
    if (delta == 0.0) {
      wheelTarget = null;
      super.pointerScroll(0.0);
      return;
    }

    if (SmoothWheelScrollTracker.consumeIsContinuousDevice()) {
      wheelTarget = null;
      super.pointerScroll(delta);
      return;
    }

    final isWheelActive =
        activity is _SmoothWheelScrollActivity && wheelTarget != null;
    final basePixels = isWheelActive ? wheelTarget! : pixels;
    final targetPixels = math.min(
      math.max(basePixels + delta, minScrollExtent),
      maxScrollExtent,
    );

    if ((targetPixels - pixels).abs() < 0.25 && !isWheelActive) {
      return;
    }

    wheelTarget = targetPixels;
    updateUserScrollDirection(
      -delta > 0.0 ? ScrollDirection.forward : ScrollDirection.reverse,
    );
    isScrollingNotifier.value = true;
    final currentVelocity = activity?.velocity ?? 0.0;
    final sim = SpringSimulation(
      _wheelSpring,
      pixels,
      targetPixels,
      currentVelocity,
      tolerance: _wheelTolerance,
    );
    beginActivity(_SmoothWheelScrollActivity(this, sim, context.vsync));
  }

  void retargetWheelForNewDimensions() {
    final target = wheelTarget;
    if (target == null) {
      goBallistic(0.0);
      return;
    }
    final clamped = math.min(math.max(target, minScrollExtent), maxScrollExtent);
    wheelTarget = clamped;
    if ((clamped - pixels).abs() < 0.35) {
      goIdle();
      return;
    }
    final sim = SpringSimulation(
      _wheelSpring,
      pixels,
      clamped,
      activity?.velocity ?? 0.0,
      tolerance: _wheelTolerance,
    );
    beginActivity(_SmoothWheelScrollActivity(this, sim, context.vsync));
  }
}

class _SmoothWheelScrollActivity extends BallisticScrollActivity {
  _SmoothWheelScrollActivity(
    _SmoothScrollPosition delegate,
    Simulation simulation,
    TickerProvider vsync,
  ) : super(delegate, simulation, vsync, false);

  @override
  bool get shouldIgnorePointer => false;

  @override
  void applyNewDimensions() {
    final pos = delegate;
    if (pos is _SmoothScrollPosition) {
      pos.retargetWheelForNewDimensions();
    } else {
      super.applyNewDimensions();
    }
  }
}

/// Convenience wrapper that owns and disposes a [SmoothScrollController]
/// for stateless scrollable views.
class SmoothScrollBuilder extends StatefulWidget {
  const SmoothScrollBuilder({
    super.key,
    required this.builder,
  });

  final Widget Function(BuildContext context, SmoothScrollController controller)
      builder;

  @override
  State<SmoothScrollBuilder> createState() => _SmoothScrollBuilderState();
}

class _SmoothScrollBuilderState extends State<SmoothScrollBuilder> {
  final SmoothScrollController _controller = SmoothScrollController();

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.builder(context, _controller);
}
