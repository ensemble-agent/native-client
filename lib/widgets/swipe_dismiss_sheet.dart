import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';

import '../theme/ensemble_theme.dart';
import 'spring_animations.dart';

/// Wraps a modal sheet so users can smoothly dismiss it with a vertical swipe
/// from either the header/handle or from the scrollable body when the list is
/// already at its scroll boundary (offset 0 for swipe-down, maxScrollExtent for
/// swipe-up).
class SwipeDismissSheet extends StatefulWidget {
  const SwipeDismissSheet({
    super.key,
    required this.child,
    this.allowSwipeDown = true,
    this.allowSwipeUp = false,
    this.isAtTop,
    this.isAtBottom,
    this.dismissThreshold = 96.0,
    this.velocityThreshold = 420.0,
    this.onDismiss,
    this.resetKey,
  });

  final Widget child;
  final bool allowSwipeDown;
  final bool allowSwipeUp;
  final bool Function()? isAtTop;
  final bool Function()? isAtBottom;
  final double dismissThreshold;
  final double velocityThreshold;
  final VoidCallback? onDismiss;
  final Object? resetKey;

  @override
  State<SwipeDismissSheet> createState() => SwipeDismissSheetState();
}

class SwipeDismissSheetState extends State<SwipeDismissSheet>
    with SingleTickerProviderStateMixin {
  late final AnimationController _offsetCtrl;
  bool _scrollAtTop = true;
  bool _scrollAtBottom = true;

  int? _activePointer;
  Offset? _downPos;
  Offset? _lastPos;
  bool _dragging = false;
  bool _axisRejected = false;
  bool _dismissing = false;
  bool _pointerInHandle = false;
  int _dragDirection = 0; // 1 = down, -1 = up
  VelocityTracker? _velocityTracker;
  int _externalDirection = 0;

  /// Begins a drag driven from outside the sheet (for example, the dimmed
  /// backdrop underneath a top-anchored mobile sheet).
  void startExternalDrag() {
    if (_dismissing) return;
    _offsetCtrl.stop();
    _externalDirection = 0;
  }

  /// Updates the sheet translation during an external vertical drag.
  void updateExternalDrag(double deltaY, {bool upwardOnly = false}) {
    if (_dismissing || deltaY == 0) return;
    if (_externalDirection == 0) {
      if (deltaY < 0 && widget.allowSwipeUp) {
        _externalDirection = -1;
      } else if (deltaY > 0 && widget.allowSwipeDown && !upwardOnly) {
        _externalDirection = 1;
      } else {
        return;
      }
    }
    var next = _offsetCtrl.value + deltaY;
    if (_externalDirection < 0) {
      next = next.clamp(double.negativeInfinity, 0.0);
    } else if (_externalDirection > 0) {
      next = next.clamp(0.0, double.infinity);
    }
    _offsetCtrl.value = next;
  }

  /// Ends an external vertical drag, dismissing if threshold or velocity is met.
  void endExternalDrag(double velocityY) {
    final dir = _externalDirection;
    final offset = _offsetCtrl.value;
    _externalDirection = 0;
    if (_dismissing || dir == 0) return;

    final shouldDismiss = (dir > 0 &&
            (offset >= widget.dismissThreshold ||
                velocityY >= widget.velocityThreshold)) ||
        (dir < 0 &&
            (offset <= -widget.dismissThreshold ||
                velocityY <= -widget.velocityThreshold));
    if (shouldDismiss) {
      _dismissing = true;
      if (widget.onDismiss != null) {
        widget.onDismiss!();
      } else {
        Navigator.of(context).maybePop();
      }
      return;
    }
    _offsetCtrl.animateSpringTo(
      0.0,
      spring: EnsembleSprings.sheet,
      velocity: velocityY,
    );
  }

  /// Cancels an external drag and springs the sheet back into place.
  void cancelExternalDrag() {
    final hadDrag = _externalDirection != 0;
    _externalDirection = 0;
    if (_dismissing || !hadDrag) return;
    _offsetCtrl.animateSpringTo(0.0, spring: EnsembleSprings.sheet);
  }

  @override
  void initState() {
    super.initState();
    _offsetCtrl = AnimationController.unbounded(vsync: this, value: 0.0);
  }

  @override
  void didUpdateWidget(covariant SwipeDismissSheet oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.resetKey != oldWidget.resetKey) {
      _scrollAtTop = true;
      _scrollAtBottom = true;
    }
  }

  @override
  void dispose() {
    _offsetCtrl.dispose();
    super.dispose();
  }

  bool get _atTop => widget.isAtTop?.call() ?? _scrollAtTop;
  bool get _atBottom => widget.isAtBottom?.call() ?? _scrollAtBottom;

  bool _onScrollNotification(ScrollNotification notification) {
    if (notification.metrics.axis != Axis.vertical) return false;
    final m = notification.metrics;
    _scrollAtTop = m.pixels <= m.minScrollExtent + 0.5;
    _scrollAtBottom = m.pixels >= m.maxScrollExtent - 0.5;
    return false;
  }

  void _markHandlePointer() {
    _pointerInHandle = true;
  }

  void _onPointerDown(PointerDownEvent event) {
    if (_dismissing || _activePointer != null) return;
    _offsetCtrl.stop();
    _activePointer = event.pointer;
    _downPos = event.position;
    _lastPos = event.position;
    _dragging = false;
    _axisRejected = false;
    _dragDirection = 0;
    _velocityTracker = VelocityTracker.withKind(event.kind);
    _velocityTracker?.addPosition(event.timeStamp, event.position);
  }

  void _onPointerMove(PointerMoveEvent event) {
    if (_dismissing || event.pointer != _activePointer) return;
    final down = _downPos;
    final prev = _lastPos;
    if (down == null || prev == null) return;
    _lastPos = event.position;
    _velocityTracker?.addPosition(event.timeStamp, event.position);

    final totalDelta = event.position - down;
    final stepDy = event.position.dy - prev.dy;

    if (!_dragging) {
      if (_axisRejected) return;
      final absX = totalDelta.dx.abs();
      final absY = totalDelta.dy.abs();
      if (absX < 6.0 && absY < 6.0) return;

      // Defer horizontal gestures (tab strips, sliders, horizontal scroll).
      if (absX >= absY) {
        _axisRejected = true;
        return;
      }

      if (totalDelta.dy > 0 &&
          widget.allowSwipeDown &&
          (_pointerInHandle || _atTop)) {
        _dragging = true;
        _dragDirection = 1;
        _offsetCtrl.value = totalDelta.dy;
      } else if (totalDelta.dy < 0 &&
          widget.allowSwipeUp &&
          (_pointerInHandle || _atBottom)) {
        _dragging = true;
        _dragDirection = -1;
        _offsetCtrl.value = totalDelta.dy;
      } else {
        _axisRejected = true;
      }
      return;
    }

    var next = _offsetCtrl.value + stepDy;
    if (_dragDirection > 0) {
      next = next.clamp(0.0, double.infinity);
    } else if (_dragDirection < 0) {
      next = next.clamp(double.negativeInfinity, 0.0);
    }
    _offsetCtrl.value = next;
  }

  void _onPointerUpOrCancel(PointerEvent event) {
    if (event.pointer != _activePointer) return;
    final wasDragging = _dragging;
    final dir = _dragDirection;
    final offset = _offsetCtrl.value;
    final vy = _velocityTracker?.getVelocity().pixelsPerSecond.dy ?? 0.0;

    _activePointer = null;
    _downPos = null;
    _lastPos = null;
    _dragging = false;
    _axisRejected = false;
    _pointerInHandle = false;
    _dragDirection = 0;
    _velocityTracker = null;

    if (!wasDragging || _dismissing) return;

    final shouldDismiss = (dir > 0 &&
            (offset >= widget.dismissThreshold ||
                vy >= widget.velocityThreshold)) ||
        (dir < 0 &&
            (offset <= -widget.dismissThreshold ||
                vy <= -widget.velocityThreshold));

    if (shouldDismiss) {
      _dismissing = true;
      if (widget.onDismiss != null) {
        widget.onDismiss!();
      } else {
        Navigator.of(context).maybePop();
      }
      return;
    }

    _offsetCtrl.animateSpringTo(
      0.0,
      spring: EnsembleSprings.sheet,
      velocity: vy,
    );
  }

  @override
  Widget build(BuildContext context) {
    return _SwipeDismissScope(
      onHandlePointerDown: _markHandlePointer,
      child: NotificationListener<ScrollNotification>(
        onNotification: _onScrollNotification,
        child: Listener(
          behavior: HitTestBehavior.translucent,
          onPointerDown: _onPointerDown,
          onPointerMove: _onPointerMove,
          onPointerUp: _onPointerUpOrCancel,
          onPointerCancel: _onPointerUpOrCancel,
          child: AnimatedBuilder(
            animation: _offsetCtrl,
            builder: (_, child) => Transform.translate(
              offset: Offset(0, _offsetCtrl.value),
              child: child,
            ),
            child: widget.child,
          ),
        ),
      ),
    );
  }
}

class _SwipeDismissScope extends InheritedWidget {
  const _SwipeDismissScope({
    required this.onHandlePointerDown,
    required super.child,
  });

  final VoidCallback onHandlePointerDown;

  static _SwipeDismissScope? maybeOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<_SwipeDismissScope>();

  @override
  bool updateShouldNotify(covariant _SwipeDismissScope oldWidget) =>
      oldWidget.onHandlePointerDown != onHandlePointerDown;
}

/// Marks a non-scrolling region (such as a modal handle or header) so a
/// vertical swipe starting on it always dismisses the enclosing
/// [SwipeDismissSheet], regardless of inner scroll position.
class SwipeDismissHandle extends StatelessWidget {
  const SwipeDismissHandle({super.key, required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) {
    return Listener(
      behavior: HitTestBehavior.translucent,
      onPointerDown: (_) {
        _SwipeDismissScope.maybeOf(context)?.onHandlePointerDown();
      },
      child: child,
    );
  }
}
