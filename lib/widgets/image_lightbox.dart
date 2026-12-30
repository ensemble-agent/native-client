import 'dart:async';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:pasteboard/pasteboard.dart';
import '../services/app_logger.dart';
import '../theme/ensemble_theme.dart';
import 'download_actions.dart';

Future<void> showImageLightboxDialog(
  BuildContext context, {
  required Uint8List bytes,
  required String title,
  VoidCallback? onOpenFile,
}) {
  return showDialog<void>(
    context: context,
    useSafeArea: false,
    barrierDismissible: true,
    barrierColor: Colors.black.withValues(alpha: 0.90),
    builder: (ctx) => _ImageLightboxDialog(
      bytes: bytes,
      title: title,
      onOpenFile: onOpenFile,
    ),
  );
}

class _ImageLightboxDialog extends StatefulWidget {
  const _ImageLightboxDialog({
    required this.bytes,
    required this.title,
    this.onOpenFile,
  });

  final Uint8List bytes;
  final String title;
  final VoidCallback? onOpenFile;

  @override
  State<_ImageLightboxDialog> createState() => _ImageLightboxDialogState();
}

class _ImageLightboxDialogState extends State<_ImageLightboxDialog> {
  static const double _minScale = 0.25;
  static const double _maxScale = 4.0;
  static const double _zoomStep = 0.25;

  final TransformationController _transform = TransformationController();
  final FocusNode _focus = FocusNode();
  final GlobalKey _viewportKey = GlobalKey();
  double _scale = 1.0;
  bool _copied = false;
  Timer? _copyTimer;

  @override
  void initState() {
    super.initState();
    _transform.addListener(_syncScale);
  }

  @override
  void dispose() {
    _copyTimer?.cancel();
    _transform.removeListener(_syncScale);
    _transform.dispose();
    _focus.dispose();
    super.dispose();
  }

  void _syncScale() {
    final s = _transform.value.getMaxScaleOnAxis();
    if ((s - _scale).abs() > 0.005 && mounted) {
      setState(() => _scale = s);
    }
  }

  void _resetTransform() {
    _transform.value = Matrix4.identity();
    if (_scale != 1.0) {
      setState(() => _scale = 1.0);
    }
  }

  void _setScale(double next, {Offset? focalPointInViewport}) {
    final clamped = ((next.clamp(_minScale, _maxScale)) * 100).round() / 100;
    if ((clamped - 1.0).abs() < 0.005 && focalPointInViewport == null) {
      _resetTransform();
      return;
    }

    final box = _viewportKey.currentContext?.findRenderObject() as RenderBox?;
    if (box != null && box.size.width > 0 && box.size.height > 0) {
      final focal = focalPointInViewport ??
          Offset(box.size.width / 2, box.size.height / 2);
      final current = _transform.value;
      final currentScale = current.getMaxScaleOnAxis();
      final safeScale = currentScale > 0 ? currentScale : 1.0;
      final tx = current.storage[12];
      final ty = current.storage[13];
      // Keep the focal point anchored in viewport coordinates while zooming.
      final sceneX = (focal.dx - tx) / safeScale;
      final sceneY = (focal.dy - ty) / safeScale;
      final nextTx = focal.dx - sceneX * clamped;
      final nextTy = focal.dy - sceneY * clamped;
      final matrix = Matrix4.identity()
        ..storage[0] = clamped
        ..storage[5] = clamped
        ..storage[12] = nextTx
        ..storage[13] = nextTy;
      _transform.value = matrix;
    } else {
      _transform.value = Matrix4.diagonal3Values(clamped, clamped, 1.0);
    }

    if (mounted) {
      setState(() => _scale = clamped);
    }
  }

  void _toggleZoom() {
    if (_scale > 1.05) {
      _resetTransform();
    } else {
      _setScale(2.0);
    }
  }

  void _handlePointerSignal(PointerSignalEvent signal) {
    if (signal is! PointerScrollEvent) return;
    final box = _viewportKey.currentContext?.findRenderObject() as RenderBox?;
    final focal = box?.globalToLocal(signal.position);
    final delta = signal.scrollDelta.dy;
    if (delta == 0) return;
    final step = delta < 0 ? _zoomStep : -_zoomStep;
    _setScale(_scale + step, focalPointInViewport: focal);
  }

  Future<void> _copyImage() async {
    try {
      await Pasteboard.writeImage(widget.bytes);
      if (!mounted) return;
      setState(() => _copied = true);
      _copyTimer?.cancel();
      _copyTimer = Timer(const Duration(milliseconds: 1500), () {
        if (mounted) setState(() => _copied = false);
      });
      showOverlayToast(context, 'Copied image');
    } catch (e) {
      AppLogger.instance
          .warn('Copy image failed: ${AppLogger.describeError(e)}');
      if (!mounted) return;
      showOverlayToast(context, 'Could not copy image');
    }
  }

  @override
  Widget build(BuildContext context) {
    final hasPath = widget.title.contains('/');
    final displayName =
        hasPath ? widget.title.split('/').last : widget.title;
    final topInset = MediaQuery.paddingOf(context).top;
    final bottomInset = MediaQuery.paddingOf(context).bottom;

    return Focus(
      focusNode: _focus,
      autofocus: true,
      onKeyEvent: (_, event) {
        if (event is! KeyDownEvent && event is! KeyRepeatEvent) {
          return KeyEventResult.ignored;
        }
        final key = event.logicalKey;
        if (key == LogicalKeyboardKey.escape) {
          Navigator.of(context).pop();
          return KeyEventResult.handled;
        }
        if (key == LogicalKeyboardKey.equal ||
            key == LogicalKeyboardKey.add ||
            key == LogicalKeyboardKey.numpadAdd) {
          _setScale(_scale + _zoomStep);
          return KeyEventResult.handled;
        }
        if (key == LogicalKeyboardKey.minus ||
            key == LogicalKeyboardKey.numpadSubtract) {
          _setScale(_scale - _zoomStep);
          return KeyEventResult.handled;
        }
        if (key == LogicalKeyboardKey.digit0 ||
            key == LogicalKeyboardKey.numpad0) {
          _resetTransform();
          return KeyEventResult.handled;
        }
        return KeyEventResult.ignored;
      },
      child: Material(
        type: MaterialType.transparency,
        child: SizedBox.expand(
          child: ColoredBox(
            color: const Color(0xE6000000),
            child: Column(
              children: [
                // Top toolbar with SafeArea only on chrome so media fills viewport.
                Container(
                  key: const ValueKey('image-lightbox-toolbar'),
                  padding: EdgeInsets.fromLTRB(12, topInset + 8, 12, 8),
                  decoration: BoxDecoration(
                    color: Colors.black.withValues(alpha: 0.55),
                    border: Border(
                      bottom: BorderSide(
                        color: Colors.white.withValues(alpha: 0.12),
                      ),
                    ),
                  ),
                  child: LayoutBuilder(
                    builder: (_, constraints) {
                      final titleWidget = Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Text(
                            displayName,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                              color: Colors.white,
                              fontSize: 13.5,
                              fontWeight: FontWeight.w500,
                            ),
                          ),
                          if (hasPath)
                            Text(
                              widget.title,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(
                                fontFamily: 'JetBrainsMono',
                                color: Colors.white60,
                                fontSize: 10.5,
                              ),
                            ),
                        ],
                      );

                      final zoomAndActions = Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          _LightboxIconButton(
                            tooltip: 'Zoom out (-)',
                            onTap: _scale <= _minScale + 0.005
                                ? null
                                : () => _setScale(_scale - _zoomStep),
                            icon: LucideIcons.zoomOut,
                          ),
                          const SizedBox(width: 4),
                          _LightboxPercentButton(
                            percent: (_scale * 100).round(),
                            onTap: _resetTransform,
                          ),
                          const SizedBox(width: 4),
                          _LightboxIconButton(
                            tooltip: 'Zoom in (+)',
                            onTap: _scale >= _maxScale - 0.005
                                ? null
                                : () => _setScale(_scale + _zoomStep),
                            icon: LucideIcons.zoomIn,
                          ),
                          Container(
                            width: 1,
                            height: 18,
                            margin: const EdgeInsets.symmetric(horizontal: 8),
                            color: Colors.white.withValues(alpha: 0.18),
                          ),
                          if (widget.onOpenFile != null) ...[
                            _LightboxIconButton(
                              tooltip: 'Open file',
                              onTap: () {
                                Navigator.of(context).pop();
                                widget.onOpenFile!();
                              },
                              icon: LucideIcons.folderOpen,
                            ),
                            const SizedBox(width: 4),
                          ],
                          _LightboxIconButton(
                            tooltip: _copied ? 'Copied' : 'Copy image',
                            onTap: _copyImage,
                            icon: _copied ? LucideIcons.check : LucideIcons.copy,
                            iconColor:
                                _copied ? EnsembleTokens.mint : Colors.white,
                          ),
                          const SizedBox(width: 4),
                          _LightboxIconButton(
                            tooltip: 'Download',
                            onTap: () => downloadWithToast(
                              context,
                              filename: displayName,
                              write: bytesWriter(widget.bytes),
                            ),
                            icon: LucideIcons.download,
                          ),
                        ],
                      );

                      final closeBtn = _LightboxIconButton(
                        tooltip: 'Close',
                        onTap: () => Navigator.of(context).pop(),
                        icon: LucideIcons.x,
                        iconSize: 16,
                      );

                      if (constraints.maxWidth < 460) {
                        return Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Row(
                              children: [
                                Expanded(child: titleWidget),
                                const SizedBox(width: 8),
                                closeBtn,
                              ],
                            ),
                            const SizedBox(height: 8),
                            SingleChildScrollView(
                              scrollDirection: Axis.horizontal,
                              child: zoomAndActions,
                            ),
                          ],
                        );
                      }

                      return Row(
                        children: [
                          Expanded(child: titleWidget),
                          const SizedBox(width: 8),
                          zoomAndActions,
                          const SizedBox(width: 4),
                          closeBtn,
                        ],
                      );
                    },
                  ),
                ),

                // Edge-to-edge fullscreen image canvas
                Expanded(
                  key: _viewportKey,
                  child: Listener(
                    onPointerSignal: _handlePointerSignal,
                    child: GestureDetector(
                      behavior: HitTestBehavior.translucent,
                      onTap: () {
                        if (_scale <= 1.05) {
                          Navigator.of(context).pop();
                        }
                      },
                      onDoubleTap: _toggleZoom,
                      child: InteractiveViewer(
                        transformationController: _transform,
                        minScale: _minScale,
                        maxScale: _maxScale,
                        panEnabled: true,
                        scaleEnabled: true,
                        boundaryMargin: const EdgeInsets.all(160),
                        child: Padding(
                          padding: EdgeInsets.fromLTRB(
                            16,
                            16,
                            16,
                            bottomInset + 16,
                          ),
                          child: SizedBox.expand(
                            child: Center(
                              child: GestureDetector(
                                onTap: () {},
                                onDoubleTap: _toggleZoom,
                                child: Image.memory(
                                  widget.bytes,
                                  fit: BoxFit.contain,
                                  gaplessPlayback: true,
                                  errorBuilder: (_, _, _) => const Icon(
                                    LucideIcons.imageOff,
                                    size: 40,
                                    color: Colors.white54,
                                  ),
                                ),
                              ),
                            ),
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
  }
}

class _LightboxIconButton extends StatefulWidget {
  const _LightboxIconButton({
    required this.tooltip,
    required this.onTap,
    required this.icon,
    this.iconSize = 15,
    this.iconColor = Colors.white,
  });

  final String tooltip;
  final VoidCallback? onTap;
  final IconData icon;
  final double iconSize;
  final Color iconColor;

  @override
  State<_LightboxIconButton> createState() => _LightboxIconButtonState();
}

class _LightboxIconButtonState extends State<_LightboxIconButton> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final enabled = widget.onTap != null;
    return Tooltip(
      message: widget.tooltip,
      child: Opacity(
        opacity: enabled ? 1.0 : 0.4,
        child: MouseRegion(
          onEnter: (_) => setState(() => _hovered = true),
          onExit: (_) => setState(() => _hovered = false),
          child: InkWell(
            mouseCursor:
                enabled ? SystemMouseCursors.click : SystemMouseCursors.basic,
            onTap: widget.onTap,
            borderRadius: BorderRadius.circular(8),
            child: AnimatedContainer(
              duration: const Duration(milliseconds: 120),
              width: 32,
              height: 32,
              decoration: BoxDecoration(
                color: Colors.white
                    .withValues(alpha: _hovered && enabled ? 0.2 : 0.1),
                borderRadius: BorderRadius.circular(8),
                border: Border.all(
                  color: Colors.white.withValues(alpha: 0.16),
                ),
              ),
              child: Center(
                child: Icon(
                  widget.icon,
                  size: widget.iconSize,
                  color: widget.iconColor,
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _LightboxPercentButton extends StatefulWidget {
  const _LightboxPercentButton({
    required this.percent,
    required this.onTap,
  });

  final int percent;
  final VoidCallback onTap;

  @override
  State<_LightboxPercentButton> createState() => _LightboxPercentButtonState();
}

class _LightboxPercentButtonState extends State<_LightboxPercentButton> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    return Tooltip(
      message: 'Reset zoom (0)',
      child: MouseRegion(
        onEnter: (_) => setState(() => _hovered = true),
        onExit: (_) => setState(() => _hovered = false),
        child: InkWell(
          mouseCursor: SystemMouseCursors.click,
          onTap: widget.onTap,
          borderRadius: BorderRadius.circular(8),
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 120),
            height: 32,
            constraints: const BoxConstraints(minWidth: 52),
            padding: const EdgeInsets.symmetric(horizontal: 8),
            alignment: Alignment.center,
            decoration: BoxDecoration(
              color: Colors.white.withValues(alpha: _hovered ? 0.2 : 0.1),
              borderRadius: BorderRadius.circular(8),
              border: Border.all(
                color: Colors.white.withValues(alpha: 0.16),
              ),
            ),
            child: Text(
              '${widget.percent}%',
              style: const TextStyle(
                fontFamily: 'JetBrainsMono',
                fontSize: 11.5,
                fontWeight: FontWeight.w500,
                color: Colors.white,
                height: 1.0,
              ),
            ),
          ),
        ),
      ),
    );
  }
}
