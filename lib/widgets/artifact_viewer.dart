import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_highlight/flutter_highlight.dart';
import 'package:flutter_highlight/themes/atom-one-dark.dart';
import 'package:flutter_highlight/themes/atom-one-light.dart';
import 'package:flutter_svg/flutter_svg.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import '../models/ensemble_types.dart';
import '../theme/ensemble_theme.dart';
import 'download_actions.dart';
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
    this.conversationId,
    this.resolveDownloadUrl,
    this.fetchBytes,
    this.onOpenWorkspaceFile,
  });

  final ArtifactItem artifact;
  final List<ArtifactItem> artifacts;
  final ValueChanged<ArtifactItem> onSelectArtifact;
  final Future<void> Function(String artifactId) onRefresh;
  final VoidCallback onClose;
  final String? conversationId;
  final String Function(String conversationId, String path)? resolveDownloadUrl;
  final Future<Uint8List> Function(String url)? fetchBytes;
  final void Function(String path, {int? line})? onOpenWorkspaceFile;

  @override
  State<ArtifactViewerPanel> createState() => _ArtifactViewerPanelState();
}

IconData _artifactIconForType(String type) {
  switch (type.toLowerCase()) {
    case 'html':
      return LucideIcons.globe;
    case 'svg':
    case 'image':
      return LucideIcons.image;
    case 'mermaid':
      return LucideIcons.gitBranch;
    case 'markdown':
      return LucideIcons.fileText;
    case 'csv':
      return LucideIcons.table;
    case 'react':
    case 'code':
    default:
      return LucideIcons.code2;
  }
}

class _ArtifactViewerPanelState extends State<ArtifactViewerPanel> {
  late bool _previewMode;
  bool _copied = false;
  bool _refreshing = false;
  String? _error;

  bool get _canPreview =>
      widget.artifact.type == 'markdown' ||
      widget.artifact.type == 'svg' ||
      widget.artifact.type == 'csv' ||
      widget.artifact.type == 'html' ||
      widget.artifact.type == 'mermaid' ||
      widget.artifact.type == 'react' ||
      (widget.artifact.language?.toLowerCase() == 'json');

  String _resolveHighlightLanguage(ArtifactItem art) {
    final raw = (art.language ?? art.type).toLowerCase().trim();
    switch (raw) {
      case 'react':
      case 'jsx':
        return 'javascript';
      case 'tsx':
      case 'ts':
        return 'typescript';
      case 'mermaid':
      case 'markdown':
      case 'md':
        return 'markdown';
      case 'html':
      case 'svg':
      case 'xml':
        return 'xml';
      case 'csv':
      case 'text':
      case 'txt':
        return 'plaintext';
      case 'sh':
      case 'zsh':
        return 'bash';
      case 'yml':
        return 'yaml';
      case 'py':
        return 'python';
      default:
        return raw.isEmpty ? 'plaintext' : raw;
    }
  }

  Map<String, TextStyle> _highlightTheme(bool isDark) {
    final base = isDark ? atomOneDarkTheme : atomOneLightTheme;
    return {
      ...base,
      'root': (base['root'] ?? const TextStyle()).copyWith(
        backgroundColor: Colors.transparent,
      ),
    };
  }

  List<List<String>> _parseCsvRows(String raw) {
    final rows = <List<String>>[];
    var row = <String>[];
    var cell = StringBuffer();
    var inQuotes = false;
    final normalized = raw.replaceAll('\r\n', '\n').replaceAll('\r', '\n');

    for (var i = 0; i < normalized.length; i++) {
      final ch = normalized[i];
      if (inQuotes) {
        if (ch == '"' && i + 1 < normalized.length && normalized[i + 1] == '"') {
          cell.write('"');
          i++;
        } else if (ch == '"') {
          inQuotes = false;
        } else {
          cell.write(ch);
        }
      } else if (ch == '"') {
        inQuotes = true;
      } else if (ch == ',' || ch == '\t') {
        row.add(cell.toString());
        cell = StringBuffer();
      } else if (ch == '\n') {
        row.add(cell.toString());
        rows.add(row);
        row = <String>[];
        cell = StringBuffer();
      } else {
        cell.write(ch);
      }
    }
    if (cell.isNotEmpty || row.isNotEmpty) {
      row.add(cell.toString());
      rows.add(row);
    }
    return rows.where((r) => r.any((v) => v.trim().isNotEmpty)).toList();
  }

  @override
  void initState() {
    super.initState();
    _previewMode = _canPreview &&
        widget.artifact.type != 'html' &&
        widget.artifact.type != 'react' &&
        widget.artifact.type != 'mermaid';
  }

  @override
  void didUpdateWidget(covariant ArtifactViewerPanel oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.artifact.id != widget.artifact.id) {
      _error = null;
      _previewMode = _canPreview &&
          widget.artifact.type != 'html' &&
          widget.artifact.type != 'react' &&
          widget.artifact.type != 'mermaid';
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
    final name = widget.artifact.filePath.split('/').last;
    await downloadWithToast(
      context,
      filename: name.isNotEmpty ? name : '${widget.artifact.title}.txt',
      write: bytesWriter(utf8.encode(widget.artifact.content)),
    );
  }

  @override
  Widget build(BuildContext context) {
    final t = context.tokens;
    final art = widget.artifact;
    final isDark = Theme.of(context).brightness == Brightness.dark;

    return Container(
      decoration: BoxDecoration(
        color: t.bg,
        border: Border(left: BorderSide(color: t.border)),
      ),
      child: SafeArea(
        child: Column(
          children: [
            Container(
              height: 56,
              padding: const EdgeInsets.symmetric(horizontal: 10),
              decoration: BoxDecoration(
                border: Border(bottom: BorderSide(color: t.border)),
              ),
              child: Row(
                children: [
                  Icon(
                    _artifactIconForType(art.type),
                    size: 17,
                    color: t.textSecondary,
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: widget.artifacts.length > 1
                        ? PopupMenuButton<ArtifactItem>(
                            tooltip: 'Switch artifact',
                            color: t.popover,
                            onSelected: widget.onSelectArtifact,
                            itemBuilder: (_) => [
                              for (final item in widget.artifacts)
                                PopupMenuItem<ArtifactItem>(
                                  value: item,
                                  child: Row(
                                    children: [
                                      if (item.id == art.id)
                                        const Icon(
                                          LucideIcons.check,
                                          size: 14,
                                          color: EnsembleTokens.mint,
                                        )
                                      else
                                        const SizedBox(width: 14),
                                      const SizedBox(width: 8),
                                      Flexible(
                                        child: Text(
                                          item.title,
                                          overflow: TextOverflow.ellipsis,
                                          style: TextStyle(
                                            fontSize: 12.5,
                                            color: t.text,
                                          ),
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                            ],
                            child: Column(
                              mainAxisAlignment: MainAxisAlignment.center,
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Row(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    Flexible(
                                      child: Text(
                                        art.title,
                                        overflow: TextOverflow.ellipsis,
                                        style: TextStyle(
                                          fontSize: 13.5,
                                          fontWeight: FontWeight.w600,
                                          color: t.text,
                                        ),
                                      ),
                                    ),
                                    const SizedBox(width: 4),
                                    Icon(
                                      LucideIcons.chevronDown,
                                      size: 14,
                                      color: t.textMuted,
                                    ),
                                  ],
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
                          )
                        : Column(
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
                        mouseCursor: WidgetStateMouseCursor.clickable,
                        textStyle: WidgetStateProperty.all(
                          const TextStyle(fontSize: 11),
                        ),
                      ),
                    ),
                  if (widget.onOpenWorkspaceFile != null &&
                      art.filePath.trim().isNotEmpty)
                    IconButton(
                      tooltip: 'Open in Workspace',
                      onPressed: () =>
                          widget.onOpenWorkspaceFile!(art.filePath),
                      icon: Icon(
                        LucideIcons.folderOpen,
                        size: 16,
                        color: t.textSecondary,
                      ),
                    ),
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
                            setState(() {
                              _refreshing = true;
                              _error = null;
                            });
                            try {
                              await widget.onRefresh(art.id);
                            } catch (e) {
                              if (mounted) {
                                setState(() => _error = 'Refresh failed: $e');
                              }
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
            if (_error != null)
              Container(
                width: double.infinity,
                padding:
                    const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
                color: const Color(0x22EF4444),
                child: Text(
                  _error!,
                  style: const TextStyle(
                    fontSize: 12,
                    color: Color(0xFFFB7185),
                  ),
                ),
              ),
            Expanded(
              child: _previewMode && _canPreview
                  ? _buildNativePreview(context, art, isDark)
                  : _buildCodeView(context, art, isDark),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildCodeView(
    BuildContext context,
    ArtifactItem art,
    bool isDark,
  ) {
    final t = context.tokens;
    if (art.content.isEmpty) {
      return Center(
        child: Text(
          'Artifact content is empty.',
          style: TextStyle(fontSize: 12.5, color: t.textMuted),
        ),
      );
    }
    return SmoothScrollBuilder(
      builder: (_, scrollCtrl) => SingleChildScrollView(
        controller: scrollCtrl,
        padding: const EdgeInsets.all(16),
        child: SelectionArea(
          child: HighlightView(
            art.content,
            language: _resolveHighlightLanguage(art),
            theme: _highlightTheme(isDark),
            textStyle: TextStyle(
              fontFamily: 'JetBrainsMono',
              fontSize: 12.5,
              height: 1.55,
              color: t.text,
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildNativePreview(
    BuildContext context,
    ArtifactItem art,
    bool isDark,
  ) {
    final t = context.tokens;
    if (art.type == 'markdown') {
      return SmoothScrollBuilder(
        builder: (_, scrollCtrl) => SingleChildScrollView(
          controller: scrollCtrl,
          padding: const EdgeInsets.all(20),
          child: MarkdownRenderer(
            content: art.content,
            enableSelectionArea: true,
            conversationId: widget.conversationId,
            resolveDownloadUrl: widget.resolveDownloadUrl,
            fetchBytes: widget.fetchBytes,
            onOpenWorkspaceFile: widget.onOpenWorkspaceFile,
          ),
        ),
      );
    }
    if (art.type == 'svg') {
      return Center(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(20),
          child: Container(
            padding: const EdgeInsets.all(20),
            decoration: BoxDecoration(
              color: Colors.white,
              borderRadius: BorderRadius.circular(14),
              border: Border.all(color: t.border),
            ),
            child: Builder(
              builder: (_) {
                try {
                  return SvgPicture.string(
                    art.content,
                    placeholderBuilder: (_) => const SizedBox(
                      width: 28,
                      height: 28,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    ),
                  );
                } catch (e) {
                  return Text(
                    'Unable to render SVG preview ($e). Switch to Code view to inspect source.',
                    style: const TextStyle(
                      fontSize: 12.5,
                      color: Color(0xFFB91C1C),
                    ),
                  );
                }
              },
            ),
          ),
        ),
      );
    }
    if (art.type == 'csv') {
      final rows = _parseCsvRows(art.content);
      if (rows.isEmpty) {
        return Center(
          child: Text(
            'CSV artifact is empty.',
            style: TextStyle(fontSize: 12.5, color: t.textMuted),
          ),
        );
      }
      final colCount = rows.first.length;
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
                      for (var i = 0; i < colCount; i++)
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
    if (art.language?.toLowerCase() == 'json') {
      var formatted = art.content;
      try {
        final decoded = jsonDecode(art.content);
        formatted = const JsonEncoder.withIndent('  ').convert(decoded);
      } catch (_) {}
      return SmoothScrollBuilder(
        builder: (_, scrollCtrl) => SingleChildScrollView(
          controller: scrollCtrl,
          padding: const EdgeInsets.all(16),
          child: SelectionArea(
            child: HighlightView(
              formatted,
              language: 'json',
              theme: _highlightTheme(isDark),
              textStyle: TextStyle(
                fontFamily: 'JetBrainsMono',
                fontSize: 12.5,
                height: 1.55,
                color: t.text,
              ),
            ),
          ),
        ),
      );
    }
    // html / react / mermaid: native client does not bundle an embedded WebView;
    // offer clear notice + source inspection + one-tap save.
    return Column(
      children: [
        Container(
          width: double.infinity,
          margin: const EdgeInsets.fromLTRB(16, 14, 16, 0),
          padding: const EdgeInsets.all(12),
          decoration: BoxDecoration(
            color: t.surface,
            borderRadius: BorderRadius.circular(12),
            border: Border.all(color: t.border),
          ),
          child: Row(
            children: [
              Icon(LucideIcons.info, size: 15, color: t.textSecondary),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  'Interactive preview is web-only. Showing source here.',
                  style: TextStyle(fontSize: 12, color: t.textSecondary),
                ),
              ),
            ],
          ),
        ),
        Expanded(child: _buildCodeView(context, art, isDark)),
      ],
    );
  }
}
