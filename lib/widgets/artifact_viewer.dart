import 'dart:convert';
import 'package:file_selector/file_selector.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_highlight/flutter_highlight.dart';
import 'package:flutter_svg/flutter_svg.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import '../models/ensemble_types.dart';
import '../theme/ensemble_theme.dart';
import 'markdown_renderer.dart';
import 'smooth_scroll.dart';

class ArtifactViewerPanel extends StatefulWidget {
  const ArtifactViewerPanel({
    super.key,
    required this.artifact,
    required this.artifacts,
    required this.onSelectArtifact,
    required this.onRefresh,
    required this.onClose,
  });

  final ArtifactItem artifact;
  final List<ArtifactItem> artifacts;
  final ValueChanged<ArtifactItem> onSelectArtifact;
  final Future<void> Function(String artifactId) onRefresh;
  final VoidCallback onClose;

  @override
  State<ArtifactViewerPanel> createState() => _ArtifactViewerPanelState();
}

class _ArtifactViewerPanelState extends State<ArtifactViewerPanel> {
  late bool _previewMode;
  bool _copied = false;
  bool _refreshing = false;

  bool get _canPreview =>
      widget.artifact.type == 'markdown' ||
      widget.artifact.type == 'svg' ||
      widget.artifact.type == 'csv';

  @override
  void initState() {
    super.initState();
    _previewMode = _canPreview;
  }

  @override
  void didUpdateWidget(covariant ArtifactViewerPanel oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.artifact.id != widget.artifact.id) {
      _previewMode = _canPreview;
    }
  }

  Future<void> _copy() async {
    await Clipboard.setData(ClipboardData(text: widget.artifact.content));
    if (!mounted) return;
    setState(() => _copied = true);
    Future.delayed(const Duration(milliseconds: 1500), () {
      if (mounted) setState(() => _copied = false);
    });
  }

  Future<void> _download() async {
    final filename = widget.artifact.filePath.split('/').last;
    final loc = await getSaveLocation(suggestedName: filename);
    if (loc == null) return;
    final file = XFile.fromData(
      Uint8List.fromList(utf8.encode(widget.artifact.content)),
      name: filename,
      mimeType: 'text/plain',
    );
    await file.saveTo(loc.path);
  }

  @override
  Widget build(BuildContext context) {
    final t = context.tokens;
    final art = widget.artifact;

    return Container(
      decoration: BoxDecoration(
        color: t.bg,
        border: Border(left: BorderSide(color: t.border)),
      ),
      child: Column(
        children: [
          Container(
            height: 56,
            padding: const EdgeInsets.symmetric(horizontal: 12),
            decoration: BoxDecoration(
              border: Border(bottom: BorderSide(color: t.border)),
            ),
            child: Row(
              children: [
                Icon(LucideIcons.fileCode2, size: 17, color: t.textSecondary),
                const SizedBox(width: 8),
                Expanded(
                  child: Column(
                    mainAxisAlignment: MainAxisAlignment.center,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        art.title,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 13.5,
                          fontWeight: FontWeight.w600,
                          color: t.text,
                        ),
                      ),
                      Text(
                        '${art.filePath} · v${art.version}',
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontFamily: 'JetBrainsMono',
                          fontSize: 10.5,
                          color: t.textMuted,
                        ),
                      ),
                    ],
                  ),
                ),
                if (_canPreview)
                  SegmentedButton<bool>(
                    segments: const [
                      ButtonSegment(value: true, label: Text('Preview')),
                      ButtonSegment(value: false, label: Text('Code')),
                    ],
                    selected: {_previewMode},
                    onSelectionChanged: (s) =>
                        setState(() => _previewMode = s.first),
                    showSelectedIcon: false,
                    style: ButtonStyle(
                      visualDensity: VisualDensity.compact,
                      textStyle: WidgetStateProperty.all(
                        const TextStyle(fontSize: 11.5),
                      ),
                    ),
                  ),
                const SizedBox(width: 4),
                IconButton(
                  tooltip: _copied ? 'Copied' : 'Copy source',
                  onPressed: _copy,
                  icon: Icon(
                    _copied ? LucideIcons.check : LucideIcons.copy,
                    size: 16,
                    color: _copied ? EnsembleTokens.mint : t.textSecondary,
                  ),
                ),
                IconButton(
                  tooltip: 'Save file',
                  onPressed: _download,
                  icon: Icon(
                    LucideIcons.download,
                    size: 16,
                    color: t.textSecondary,
                  ),
                ),
                IconButton(
                  tooltip: 'Refresh',
                  onPressed: _refreshing
                      ? null
                      : () async {
                          setState(() => _refreshing = true);
                          try {
                            await widget.onRefresh(art.id);
                          } finally {
                            if (mounted) setState(() => _refreshing = false);
                          }
                        },
                  icon: Icon(
                    LucideIcons.refreshCw,
                    size: 16,
                    color: t.textSecondary,
                  ),
                ),
                IconButton(
                  tooltip: 'Close artifact',
                  onPressed: widget.onClose,
                  icon: Icon(LucideIcons.x, size: 17, color: t.textSecondary),
                ),
              ],
            ),
          ),
          Expanded(
            child: _previewMode && _canPreview
                ? _buildNativePreview(context, art)
                : SmoothScrollBuilder(
                    builder: (_, scrollCtrl) => SingleChildScrollView(
                      controller: scrollCtrl,
                      padding: const EdgeInsets.all(16),
                      child: HighlightView(
                        art.content,
                        language: art.language ?? art.type,
                        theme: const {
                          'root': TextStyle(backgroundColor: Colors.transparent),
                        },
                        textStyle: TextStyle(
                          fontFamily: 'JetBrainsMono',
                          fontSize: 13,
                          height: 1.55,
                          color: t.text,
                        ),
                      ),
                    ),
                  ),
          ),
        ],
      ),
    );
  }

  Widget _buildNativePreview(BuildContext context, ArtifactItem art) {
    final t = context.tokens;
    if (art.type == 'markdown') {
      return SmoothScrollBuilder(
        builder: (_, scrollCtrl) => SingleChildScrollView(
          controller: scrollCtrl,
          padding: const EdgeInsets.all(20),
          child: MarkdownRenderer(
            content: art.content,
            enableSelectionArea: true,
          ),
        ),
      );
    }
    if (art.type == 'svg') {
      return Center(
        child: Container(
          padding: const EdgeInsets.all(24),
          color: Colors.white,
          child: SvgPicture.string(art.content),
        ),
      );
    }
    if (art.type == 'csv') {
      final rows = const LineSplitter()
          .convert(art.content)
          .where((l) => l.trim().isNotEmpty)
          .map((l) => l.split(','))
          .toList();
      if (rows.isEmpty) return const SizedBox.shrink();
      return EnsembleHorizontalScroll(
        padding: const EdgeInsets.all(16),
        child: SmoothScrollBuilder(
          builder: (_, scrollCtrl) => SingleChildScrollView(
            controller: scrollCtrl,
            child: DataTable(
              headingRowColor: WidgetStateProperty.all(t.surface),
              columns: [
                for (final h in rows.first)
                  DataColumn(
                    label: Text(
                      h,
                      style: TextStyle(
                        fontWeight: FontWeight.w600,
                        color: t.text,
                      ),
                    ),
                  ),
              ],
              rows: [
                for (final r in rows.skip(1))
                  DataRow(
                    cells: [
                      for (var i = 0; i < rows.first.length; i++)
                        DataCell(
                          Text(
                            i < r.length ? r[i] : '',
                            style: TextStyle(color: t.textSecondary),
                          ),
                        ),
                    ],
                  ),
              ],
            ),
          ),
        ),
      );
    }
    return const SizedBox.shrink();
  }
}
