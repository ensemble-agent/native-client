import 'dart:async';
import 'dart:math' as math;
import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/physics.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/scheduler.dart';

/// Clamping scroll physics tuned with `UIScrollView.decelerationRate.normal`
/// (`drag = 0.135`) momentum so touch flings feel effortless and fluid on
/// Android and desktop without fighting edge-clamped swipe-to-dismiss sheets.
class FluidClampingScrollPhysics extends ClampingScrollPhysics {
  const FluidClampingScrollPhysics({
    super.parent,
    this.drag = 0.135,
  });

  /// Velocity retention factor per second (`0.998^1000 ≈ 0.135`).
  /// Higher values carry momentum further with less drag.
  final double drag;

  @override
  FluidClampingScrollPhysics applyTo(ScrollPhysics? ancestor) {
    return FluidClampingScrollPhysics(
      parent: buildParent(ancestor),
      drag: drag,
    );
  }

  @override
  Simulation? createBallisticSimulation(
    ScrollMetrics position,
    double velocity,
  ) {
    if (position.outOfRange) {
      return super.createBallisticSimulation(position, velocity);
    }
    final tolerance = toleranceFor(position);
    if (velocity.abs() < tolerance.velocity) return null;
    if (velocity > 0.0 && position.pixels >= position.maxScrollExtent) {
      return null;
    }
    if (velocity < 0.0 && position.pixels <= position.minScrollExtent) {
      return null;
    }
    return _ClampedFrictionSimulation(
      drag: drag,
      position: position.pixels,
      velocity: velocity,
      minExtent: position.minScrollExtent,
      maxExtent: position.maxScrollExtent,
      tolerance: tolerance,
    );
  }
}

class _ClampedFrictionSimulation extends Simulation {
  _ClampedFrictionSimulation({
    required double drag,
    required double position,
    required double velocity,
    required this.minExtent,
    required this.maxExtent,
    super.tolerance,
  }) : _inner = FrictionSimulation(
          drag,
          position,
          velocity,
          tolerance: tolerance,
        );

  final FrictionSimulation _inner;
  final double minExtent;
  final double maxExtent;

  @override
  double x(double time) => _inner.x(time).clamp(minExtent, maxExtent);

  @override
  double dx(double time) {
    final raw = _inner.x(time);
    if (raw <= minExtent || raw >= maxExtent) return 0.0;
    return _inner.dx(time);
  }

  @override
  bool isDone(double time) {
    final raw = _inner.x(time);
    if (raw <= minExtent || raw >= maxExtent) return true;
    return _inner.isDone(time);
  }
}

/// App-wide [ScrollBehavior] enabling fluid momentum scrolling across all
/// platforms and interactive, thin overlay scrollbars on desktop for both
/// vertical and horizontal scrollables.
class EnsembleScrollBehavior extends MaterialScrollBehavior {
  const EnsembleScrollBehavior();

  @override
  ScrollPhysics getScrollPhysics(BuildContext context) {
    switch (getPlatform(context)) {
      case TargetPlatform.iOS:
      case TargetPlatform.macOS:
        return const BouncingScrollPhysics(
          decelerationRate: ScrollDecelerationRate.normal,
          parent: RangeMaintainingScrollPhysics(),
        );
      case TargetPlatform.android:
      case TargetPlatform.fuchsia:
      case TargetPlatform.linux:
      case TargetPlatform.windows:
        return const FluidClampingScrollPhysics(
          parent: RangeMaintainingScrollPhysics(),
        );
    }
  }

  @override
  Widget buildScrollbar(
    BuildContext context,
    Widget child,
    ScrollableDetails details,
  ) {
    switch (getPlatform(context)) {
      case TargetPlatform.linux:
      case TargetPlatform.macOS:
      case TargetPlatform.windows:
        final isHorizontal =
            axisDirectionToAxis(details.direction) == Axis.horizontal;
        return Scrollbar(
          controller: details.controller,
          thumbVisibility: isHorizontal ? true : null,
          interactive: true,
          child: child,
        );
      case TargetPlatform.android:
      case TargetPlatform.fuchsia:
      case TargetPlatform.iOS:
        return child;
    }
  }
}

/// Tracks the device kind of the currently dispatching [PointerScrollEvent]
/// and clears it automatically after the current microtask so stale trackpad
/// events cannot misclassify later mouse-wheel events.
class SmoothWheelScrollTracker {
  SmoothWheelScrollTracker._();

  static PointerScrollEvent? _pendingEvent;

  static void recordPointerSignal(PointerSignalEvent event) {
    if (event is PointerScrollEvent) {
      _pendingEvent = event;
      scheduleMicrotask(() {
        if (identical(_pendingEvent, event)) {
          _pendingEvent = null;
        }
      });
    }
  }

  /// Returns `true` when the active scroll signal came from a continuous input
  /// device (trackpad, touch, stylus) rather than a stepped mouse wheel.
  static bool consumeIsContinuousDevice() {
    final event = _pendingEvent;
    _pendingEvent = null;
    if (event == null) return false;
    return event.kind != PointerDeviceKind.mouse;
  }

  @visibleForTesting
  static void resetForTest() {
    _pendingEvent = null;
  }
}

/// Root [Listener] that records [PointerScrollEvent.kind] before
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
/// [PointerScrollEvent]s with a critically damped mass-spring-damper (MSD)
/// glide modeled after Zen Browser / Firefox Gecko smooth scrolling, leaving
/// trackpad / touch scrolling untouched.
class SmoothScrollController extends ScrollController {
  SmoothScrollController({
    super.initialScrollOffset = 0.0,
    super.keepScrollOffset = true,
    super.debugLabel,
    this.beforeSliverKey,
    this.afterSliverKey,
  });

  /// Optional sliver keys for an `anchor: 1.0` bidirectional chat scroll view.
  /// When provided, `minScrollExtent` is clamped to the exact top of the
  /// first message (or locked to `maxScrollExtent` when content fits in the
  /// viewport) so users cannot scroll upward into empty space above the chat.
  final GlobalKey? beforeSliverKey;
  final GlobalKey? afterSliverKey;

  /// Target offset of an in-flight mouse-wheel glide, or `null` when idle.
  double? get activeWheelTarget {
    for (final pos in positions) {
      if (pos is _SmoothScrollPosition) {
        final target = pos.activeWheelTarget;
        if (target != null) return target;
      }
    }
    return null;
  }

  /// `true` while a mouse-wheel glide activity is actively stepping.
  bool get isWheelScrolling {
    for (final pos in positions) {
      if (pos is _SmoothScrollPosition && pos.isWheelScrolling) {
        return true;
      }
    }
    return false;
  }

  /// Current target offset when wheel-animating, otherwise current `pixels`.
  double get effectivePixels {
    final target = activeWheelTarget;
    if (target != null) return target;
    return hasClients ? position.pixels : 0.0;
  }

  /// Cancels any in-flight programmatic scroll animation (`DrivenScrollActivity`)
  /// without interrupting an active mouse-wheel glide.
  void cancelProgrammaticScroll() {
    for (final pos in positions) {
      if (pos is _SmoothScrollPosition) {
        pos.cancelProgrammaticScroll();
      }
    }
  }

  /// Drives a mouse-wheel scroll directly with an explicit [PointerDeviceKind]
  /// (used by [EnsembleHorizontalScroll] where the [PointerScrollEvent] is read
  /// directly).
  void wheelScrollBy(double delta, {required PointerDeviceKind kind}) {
    for (final pos in positions) {
      if (pos is _SmoothScrollPosition) {
        pos.applyWheelDelta(delta, kind: kind);
      } else {
        pos.pointerScroll(delta);
      }
    }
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
      beforeSliverKey: beforeSliverKey,
      afterSliverKey: afterSliverKey,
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
    this.beforeSliverKey,
    this.afterSliverKey,
  });

  final GlobalKey? beforeSliverKey;
  final GlobalKey? afterSliverKey;

  @override
  bool applyContentDimensions(double minScrollExtent, double maxScrollExtent) {
    if ((beforeSliverKey != null || afterSliverKey != null) &&
        hasViewportDimension) {
      final beforeSliver = beforeSliverKey?.currentContext?.findRenderObject();
      final afterSliver = afterSliverKey?.currentContext?.findRenderObject();
      final beforeExtent =
          beforeSliver is RenderSliver ? (beforeSliver.geometry?.scrollExtent ?? 0.0) : 0.0;
      final afterExtent =
          afterSliver is RenderSliver ? (afterSliver.geometry?.scrollExtent ?? 0.0) : 0.0;
      final totalExtent = beforeExtent + afterExtent;
      final vp = viewportDimension;
      final double clampedMin;
      if (totalExtent <= vp) {
        clampedMin = maxScrollExtent;
      } else {
        final exactMin = vp - beforeExtent;
        clampedMin = math.max(minScrollExtent, math.min(exactMin, maxScrollExtent));
      }
      return super.applyContentDimensions(clampedMin, maxScrollExtent);
    }
    return super.applyContentDimensions(minScrollExtent, maxScrollExtent);
  }

  bool get isWheelScrolling => activity is _SmoothWheelScrollActivity;

  void cancelProgrammaticScroll() {
    if (activity is DrivenScrollActivity) {
      goIdle();
    }
  }

  double? get activeWheelTarget {
    final current = activity;
    return current is _SmoothWheelScrollActivity ? current.targetPixels : null;
  }

  @override
  void pointerScroll(double delta) {
    final isContinuous = SmoothWheelScrollTracker.consumeIsContinuousDevice();
    applyWheelDelta(
      delta,
      kind: isContinuous ? PointerDeviceKind.trackpad : PointerDeviceKind.mouse,
    );
  }

  void applyWheelDelta(double delta, {required PointerDeviceKind kind}) {
    if (delta == 0.0) {
      super.pointerScroll(0.0);
      return;
    }

    if (kind != PointerDeviceKind.mouse) {
      super.pointerScroll(delta);
      return;
    }

    final current = activity;
    if (current is _SmoothWheelScrollActivity) {
      updateUserScrollDirection(
        -delta > 0.0 ? ScrollDirection.forward : ScrollDirection.reverse,
      );
      current.addDelta(delta);
      return;
    }

    // Do not pre-clamp to an estimated maxScrollExtent; lazy lists only
    // discover real extent as items enter cacheExtent. Only guard scrolling
    // past exact minScrollExtent.
    if (delta < 0.0 && pixels <= minScrollExtent) {
      return;
    }

    updateUserScrollDirection(
      -delta > 0.0 ? ScrollDirection.forward : ScrollDirection.reverse,
    );
    isScrollingNotifier.value = true;
    final wheelActivity = _SmoothWheelScrollActivity(
      delegate: this,
      vsync: context.vsync,
      initialDelta: delta,
    );
    beginActivity(wheelActivity);
  }
}

class _SmoothWheelScrollActivity extends ScrollActivity {
  _SmoothWheelScrollActivity({
    required _SmoothScrollPosition delegate,
    required TickerProvider vsync,
    required double initialDelta,
  }) : super(delegate) {
    _targetPixels = _clampTarget(delegate.pixels + initialDelta);
    _ticker = vsync.createTicker(_onTick)..start();
  }

  /// Critically damped mass-spring-damper (MSD) physics modeled after
  /// Zen Browser / Firefox Gecko (`general.smoothScroll.msdPhysics`):
  /// zero overshoot, responsive first frame, continuous velocity blending across
  /// rapid wheel spins, and a silky ~260 ms settle independent of refresh rate.
  static const double _omega = 18.0; // natural angular frequency (rad/s)
  static const double _maxSubStepSeconds = 0.004;
  static const double _settlePositionTolPx = 0.35;
  static const double _settleVelocityTolPxPerSec = 4.0;

  late final Ticker _ticker;
  late double _targetPixels;
  double _velocity = 0.0;
  Duration? _lastElapsed;
  double? _stalledAtMaxExtent;

  _SmoothScrollPosition get _pos => delegate as _SmoothScrollPosition;

  double get targetPixels => _targetPixels;

  @override
  bool get isScrolling => true;

  @override
  bool get shouldIgnorePointer => false;

  @override
  double get velocity => _velocity;

  double _clampTarget(double raw) {
    final vp = _pos.hasViewportDimension ? _pos.viewportDimension : 600.0;
    final maxLookahead = math.max(vp * 4.0, 4000.0);
    final lower = _pos.minScrollExtent;
    final upper = _pos.pixels + maxLookahead;
    return math.min(math.max(raw, lower), upper);
  }

  void addDelta(double delta) {
    _stalledAtMaxExtent = null;
    _targetPixels = _clampTarget(_targetPixels + delta);
  }

  @override
  void applyNewDimensions() {
    // Keep the persistent activity stepping uninterrupted while lazy slivers
    // lay out variable-height children and refine maxScrollExtent.
    if (_targetPixels < _pos.minScrollExtent) {
      _targetPixels = _pos.minScrollExtent;
    }
  }

  void _onTick(Duration elapsed) {
    final prevElapsed = _lastElapsed;
    _lastElapsed = elapsed;
    if (prevElapsed == null) {
      return;
    }
    final dt = ((elapsed - prevElapsed).inMicroseconds / 1e6).clamp(0.0, 0.05);
    if (dt <= 0.0) return;

    var pos = _pos.pixels;
    var vel = _velocity;
    final target = _targetPixels;
    var remaining = dt;
    while (remaining > 0.0) {
      final h = remaining > _maxSubStepSeconds ? _maxSubStepSeconds : remaining;
      remaining -= h;
      // Critically damped spring: a = ω² * (target - x) - 2ω * v
      final accel = (_omega * _omega) * (target - pos) - (2.0 * _omega) * vel;
      vel += accel * h;
      pos += vel * h;
    }
    _velocity = vel;

    if ((target - pos).abs() <= _settlePositionTolPx &&
        vel.abs() <= _settleVelocityTolPxPerSec) {
      _pos.setPixels(target);
      _velocity = 0.0;
      _finish();
      return;
    }

    final overscroll = _pos.setPixels(pos);
    if (overscroll.abs() > precisionErrorTolerance) {
      // minScrollExtent (0.0) is always exact.
      if (overscroll < 0.0 && _pos.pixels <= _pos.minScrollExtent) {
        _targetPixels = _pos.pixels;
        _velocity = 0.0;
        _finish();
        return;
      }
      // At maxScrollExtent, allow one frame in case lazy slivers expand
      // maxScrollExtent as newly visible items are measured; if unchanged, stop.
      final curMax = _pos.maxScrollExtent;
      if (_stalledAtMaxExtent != null &&
          (curMax - _stalledAtMaxExtent!).abs() < precisionErrorTolerance) {
        _targetPixels = _pos.pixels;
        _velocity = 0.0;
        _finish();
        return;
      }
      _stalledAtMaxExtent = curMax;
    } else {
      _stalledAtMaxExtent = null;
    }
  }

  void _finish() {
    _ticker.stop();
    delegate.goIdle();
  }

  @override
  void dispose() {
    _ticker.dispose();
    super.dispose();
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

/// Horizontal scrollable wrapper for desktop & touch that:
/// - Owns a [SmoothScrollController] and gets a draggable interactive overlay
///   horizontal [Scrollbar] via [EnsembleScrollBehavior].
/// - Intercepts mouse-wheel [PointerScrollEvent]s (`Shift+wheel` or plain
///   vertical wheel) directly from [PointerScrollEvent.kind], scrolling
///   horizontally when not already at the edge and passing through to parent
///   vertical scrollables once an edge is reached or when content doesn't overflow.
/// - Leaves trackpad horizontal pans / continuous events untouched.
class EnsembleHorizontalScroll extends StatefulWidget {
  const EnsembleHorizontalScroll({
    super.key,
    required this.child,
    this.padding,
    this.clipBehavior = Clip.hardEdge,
    this.allowMouseDrag = false,
  });

  final Widget child;
  final EdgeInsetsGeometry? padding;
  final Clip clipBehavior;
  final bool allowMouseDrag;

  @override
  State<EnsembleHorizontalScroll> createState() =>
      _EnsembleHorizontalScrollState();
}

class _EnsembleHorizontalScrollState extends State<EnsembleHorizontalScroll> {
  final SmoothScrollController _controller = SmoothScrollController();

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  double _wheelDeltaForHorizontal(PointerScrollEvent event) {
    if (event.scrollDelta.dx != 0.0) return event.scrollDelta.dx;
    return event.scrollDelta.dy;
  }

  void _onPointerSignal(PointerSignalEvent event) {
    if (event is! PointerScrollEvent) return;
    if (event.kind != PointerDeviceKind.mouse) return;
    if (!_controller.hasClients) return;

    final pos = _controller.position;
    if (pos.maxScrollExtent <= pos.minScrollExtent) return;

    final delta = _wheelDeltaForHorizontal(event);
    if (delta == 0.0) return;

    final target = _controller.effectivePixels;
    if (delta < 0.0 && target <= pos.minScrollExtent) return;
    if (delta > 0.0 && target >= pos.maxScrollExtent) return;

    GestureBinding.instance.pointerSignalResolver.register(event, (e) {
      final scrollEvent = e as PointerScrollEvent;
      final d = _wheelDeltaForHorizontal(scrollEvent);
      _controller.wheelScrollBy(d, kind: scrollEvent.kind);
      scrollEvent.respond(allowPlatformDefault: false);
    });
  }

  @override
  Widget build(BuildContext context) {
    Widget content = widget.child;
    if (widget.padding != null) {
      content = Padding(padding: widget.padding!, child: content);
    }

    Widget scroller = SingleChildScrollView(
      controller: _controller,
      scrollDirection: Axis.horizontal,
      clipBehavior: widget.clipBehavior,
      child: Listener(
        behavior: HitTestBehavior.translucent,
        onPointerSignal: _onPointerSignal,
        child: content,
      ),
    );

    if (widget.allowMouseDrag) {
      final parentBehavior = ScrollConfiguration.of(context);
      scroller = ScrollConfiguration(
        behavior: parentBehavior.copyWith(
          dragDevices: const {
            PointerDeviceKind.touch,
            PointerDeviceKind.mouse,
            PointerDeviceKind.trackpad,
            PointerDeviceKind.stylus,
            PointerDeviceKind.invertedStylus,
          },
        ),
        child: scroller,
      );
    }

    return scroller;
  }
}
