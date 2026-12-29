import 'dart:typed_data';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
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
    barrierColor: Colors.black.withValues(alpha: 0.85),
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
  final TransformationController _transform = TransformationController();
  final FocusNode _focus = FocusNode();
  double _scale = 1.0;

  @override
  void initState() {
    super.initState();
    _transform.addListener(_syncScale);
  }

  @override
  void dispose() {
    _transform.removeListener(_syncScale);
    _transform.dispose();
    _focus.dispose();
    super.dispose();
  }

  void _syncScale() {
    final s = _transform.value.getMaxScaleOnAxis();
    if ((s - _scale).abs() > 0.01 && mounted) {
      setState(() => _scale = s);
    }
  }

  void _setScale(double next) {
    final clamped = next.clamp(0.5, 5.0);
    _transform.value = Matrix4.diagonal3Values(clamped, clamped, 1.0);
    setState(() => _scale = clamped);
  }

  void _toggleZoom() => _setScale(_scale > 1.05 ? 1.0 : 2.0);

  @override
  Widget build(BuildContext context) {
    final t = context.tokens;
    final hasPath = widget.title.contains('/');
    final displayName =
        hasPath ? widget.title.split('/').last : widget.title;

    return Focus(
      focusNode: _focus,
      autofocus: true,
      onKeyEvent: (_, event) {
        if (event is! KeyDownEvent) return KeyEventResult.ignored;
        final key = event.logicalKey;
        if (key == LogicalKeyboardKey.escape) {
          Navigator.of(context).pop();
          return KeyEventResult.handled;
        }
        if (key == LogicalKeyboardKey.equal ||
            key == LogicalKeyboardKey.add ||
            key == LogicalKeyboardKey.numpadAdd) {
          _setScale(_scale + 0.5);
          return KeyEventResult.handled;
        }
        if (key == LogicalKeyboardKey.minus ||
            key == LogicalKeyboardKey.numpadSubtract) {
          _setScale(_scale - 0.5);
          return KeyEventResult.handled;
        }
        if (key == LogicalKeyboardKey.digit0 ||
            key == LogicalKeyboardKey.numpad0) {
          _setScale(1.0);
          return KeyEventResult.handled;
        }
        return KeyEventResult.ignored;
      },
      child: Dialog(
        backgroundColor: Colors.transparent,
        insetPadding: const EdgeInsets.all(20),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Row(
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        displayName,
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
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            color: Colors.white60,
                            fontSize: 11,
                          ),
                        ),
                    ],
                  ),
                ),
                const SizedBox(width: 8),
                IconButton(
                  tooltip: 'Zoom out (-)',
                  visualDensity: VisualDensity.compact,
                  onPressed: _scale <= 0.5 ? null : () => _setScale(_scale - 0.5),
                  icon: const Icon(LucideIcons.minus, color: Colors.white, size: 17),
                ),
                TextButton(
                  onPressed: () => _setScale(1.0),
                  style: TextButton.styleFrom(
                    minimumSize: const Size(48, 32),
                    padding: const EdgeInsets.symmetric(horizontal: 6),
                  ),
                  child: Text(
                    '${(_scale * 100).round()}%',
                    style: const TextStyle(
                      color: Colors.white,
                      fontFamily: 'JetBrainsMono',
                      fontSize: 12,
                    ),
                  ),
                ),
                IconButton(
                  tooltip: 'Zoom in (+)',
                  visualDensity: VisualDensity.compact,
                  onPressed: _scale >= 5.0 ? null : () => _setScale(_scale + 0.5),
                  icon: const Icon(LucideIcons.plus, color: Colors.white, size: 17),
                ),
                if (widget.onOpenFile != null)
                  IconButton(
                    tooltip: 'Open file',
                    visualDensity: VisualDensity.compact,
                    onPressed: () {
                      Navigator.of(context).pop();
                      widget.onOpenFile!();
                    },
                    icon: const Icon(
                      LucideIcons.folderOpen,
                      color: Colors.white,
                      size: 18,
                    ),
                  ),
                IconButton(
                  tooltip: 'Download',
                  visualDensity: VisualDensity.compact,
                  onPressed: () => downloadWithToast(
                    context,
                    filename: displayName,
                    write: bytesWriter(widget.bytes),
                  ),
                  icon: const Icon(
                    LucideIcons.download,
                    color: Colors.white,
                    size: 18,
                  ),
                ),
                IconButton(
                  tooltip: 'Close',
                  visualDensity: VisualDensity.compact,
                  onPressed: () => Navigator.of(context).pop(),
                  icon: const Icon(LucideIcons.x, color: Colors.white, size: 19),
                ),
              ],
            ),
            const SizedBox(height: 8),
            Flexible(
              child: Container(
                constraints: BoxConstraints(
                  maxWidth: MediaQuery.sizeOf(context).width * 0.9,
                  maxHeight: MediaQuery.sizeOf(context).height * 0.8,
                ),
                decoration: BoxDecoration(
                  color: t.codeBg,
                  borderRadius: BorderRadius.circular(12),
                ),
                clipBehavior: Clip.antiAlias,
                child: GestureDetector(
                  onDoubleTap: _toggleZoom,
                  child: InteractiveViewer(
                    transformationController: _transform,
                    minScale: 0.5,
                    maxScale: 5.0,
                    child: Image.memory(
                      widget.bytes,
                      fit: BoxFit.contain,
                      errorBuilder: (_, _, _) => const Padding(
                        padding: EdgeInsets.all(32),
                        child: Icon(
                          LucideIcons.imageOff,
                          size: 36,
                          color: Colors.white54,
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
    );
  }
}
