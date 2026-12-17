/// Geometry and scale captured from a display screenshot.
class DisplayCaptureTransform {
  const DisplayCaptureTransform({
    required this.display,
    required this.capturedWidth,
    required this.capturedHeight,
    required this.nativeWidth,
    required this.nativeHeight,
    this.originX = 0,
    this.originY = 0,
  });

  final int display;
  final int capturedWidth;
  final int capturedHeight;
  final double nativeWidth;
  final double nativeHeight;
  final double originX;
  final double originY;

  /// Horizontal ratio converting screenshot coordinates back into native
  /// display input coordinates: `nativeX = originX + captureX * scaleX`.
  double get scaleX =>
      capturedWidth > 0 && nativeWidth > 0 ? nativeWidth / capturedWidth : 1.0;

  /// Vertical ratio converting screenshot coordinates back into native
  /// display input coordinates: `nativeY = originY + captureY * scaleY`.
  double get scaleY =>
      capturedHeight > 0 && nativeHeight > 0
          ? nativeHeight / capturedHeight
          : 1.0;

  /// Canonical scalar scale reported in `screen_capture` metadata.
  double get scale => scaleX;

  ({double x, double y}) toNative(double captureX, double captureY) {
    return (
      x: originX + captureX * scaleX,
      y: originY + captureY * scaleY,
    );
  }
}

/// Tracks the most recent `screen_capture` transform per display so subsequent
/// `input_*` coordinates in screenshot space map back accurately.
class CoordinateMapper {
  final Map<int, DisplayCaptureTransform> _transforms = {};
  int? _latestDisplay;

  int? get latestDisplay => _latestDisplay;

  DisplayCaptureTransform? transformFor([int? display]) {
    final target = display ?? _latestDisplay;
    if (target == null) return null;
    return _transforms[target];
  }

  void recordCapture(DisplayCaptureTransform transform) {
    _transforms[transform.display] = transform;
    _latestDisplay = transform.display;
  }

  /// Maps `(x, y)` from the latest `screen_capture` space back into global/native
  /// input space. Falls back to 1:1 coordinates if no capture has occurred yet.
  ({double x, double y}) mapPoint(double x, double y, {int? display}) {
    final transform = transformFor(display);
    if (transform == null) {
      return (x: x, y: y);
    }
    return transform.toNative(x, y);
  }

  /// Scales a relative delta `(dx, dy)` using the latest capture scale.
  ({double dx, double dy}) mapDelta(double dx, double dy, {int? display}) {
    final transform = transformFor(display);
    if (transform == null) {
      return (dx: dx, dy: dy);
    }
    return (
      dx: dx * transform.scaleX,
      dy: dy * transform.scaleY,
    );
  }

  void clear() {
    _transforms.clear();
    _latestDisplay = null;
  }
}
