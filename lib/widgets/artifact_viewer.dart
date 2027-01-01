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
import 'spring_animations.dart';
import 'themed_select.dart';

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
    final topInset = MediaQuery.paddingOf(context).top;
    final bottomInset = MediaQuery.paddingOf(context).bottom;
    final canOpenWorkspace = widget.onOpenWorkspaceFile != null &&
        art.filePath.trim().isNotEmpty;

    return Container(
      decoration: BoxDecoration(
        color: t.bg,
        border: Border(left: BorderSide(color: t.border)),
      ),
      child: Column(
        children: [
          Material(
            color: t.sidebar,
            child: Container(
              padding: EdgeInsets.fromLTRB(12, topInset + 10, 12, 10),
              decoration: BoxDecoration(
                border: Border(bottom: BorderSide(color: t.border)),
              ),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Row(
                    children: [
                      Container(
                        width: 32,
                        height: 32,
                        decoration: BoxDecoration(
                          color: t.surface,
                          borderRadius: BorderRadius.circular(8),
                          border: Border.all(color: t.border),
                        ),
                        child: Center(
                          child: Icon(
                            _artifactIconForType(art.type),
                            size: 16,
                            color: t.text,
                          ),
                        ),
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Column(
                          mainAxisAlignment: MainAxisAlignment.center,
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Row(
                              children: [
                                Flexible(
                                  child: Text(
                                    art.title,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: TextStyle(
                                      fontSize: 13.5,
                                      fontWeight: FontWeight.w600,
                                      color: t.text,
                                      height: 1.2,
                                    ),
                                  ),
                                ),
                                const SizedBox(width: 6),
                                Container(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 6,
                                    vertical: 2,
                                  ),
                                  decoration: BoxDecoration(
                                    color: t.surface,
                                    borderRadius: BorderRadius.circular(6),
                                    border: Border.all(color: t.border),
                                  ),
                                  child: Text(
                                    'v${art.version}',
                                    style: TextStyle(
                                      fontFamily: 'JetBrainsMono',
                                      fontSize: 10.5,
                                      color: t.textSecondary,
                                      height: 1.0,
                                    ),
                                  ),
                                ),
                              ],
                            ),
                            const SizedBox(height: 2),
                            if (canOpenWorkspace)
                              InkWell(
                                mouseCursor: SystemMouseCursors.click,
                                borderRadius: BorderRadius.circular(6),
                                onTap: () =>
                                    widget.onOpenWorkspaceFile!(art.filePath),
                                child: Padding(
                                  padding: const EdgeInsets.symmetric(
                                    vertical: 1,
                                  ),
                                  child: Row(
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                      Icon(
                                        LucideIcons.folderOpen,
                                        size: 11.5,
                                        color: t.textMuted,
                                      ),
                                      const SizedBox(width: 4),
                                      Flexible(
                                        child: Text(
                                          art.filePath,
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                          style: TextStyle(
                                            fontFamily: 'JetBrainsMono',
                                            fontSize: 10.5,
                                            color: t.textMuted,
                                          ),
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                              )
                            else
                              Text(
                                art.filePath,
                                maxLines: 1,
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
                      const SizedBox(width: 8),
                      _ArtifactToolbarIconButton(
                        tooltip: 'Refresh',
                        onTap: _refreshing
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
                                    setState(
                                      () => _error = 'Refresh failed: $e',
                                    );
                                  }
                                } finally {
                                  if (mounted) {
                                    setState(() => _refreshing = false);
                                  }
                                }
                              },
                        child: _refreshing
                            ? SizedBox(
                                width: 14,
                                height: 14,
                                child: CircularProgressIndicator(
                                  strokeWidth: 1.8,
                                  color: t.textSecondary,
                                ),
                              )
                            : Icon(
                                LucideIcons.refreshCw,
                                size: 15,
                                color: t.textSecondary,
                              ),
                      ),
                      const SizedBox(width: 6),
                      _ArtifactToolbarIconButton(
                        tooltip: _copied ? 'Copied' : 'Copy source',
                        onTap: _copy,
                        child: Icon(
                          _copied ? LucideIcons.check : LucideIcons.copy,
                          size: 15,
                          color: _copied
                              ? EnsembleTokens.mint
                              : t.textSecondary,
                        ),
                      ),
                      const SizedBox(width: 6),
                      _ArtifactToolbarIconButton(
                        tooltip: 'Save file',
                        onTap: _download,
                        child: Icon(
                          LucideIcons.download,
                          size: 15,
                          color: t.textSecondary,
                        ),
                      ),
                      const SizedBox(width: 6),
                      _ArtifactToolbarIconButton(
                        tooltip: 'Close artifact',
                        onTap: widget.onClose,
                        child: Icon(
                          LucideIcons.x,
                          size: 16,
                          color: t.textSecondary,
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 8),
                  Row(
                    children: [
                      if (_canPreview)
                        _ArtifactViewModeSwitch(
                          previewMode: _previewMode,
                          onChanged: (next) =>
                              setState(() => _previewMode = next),
                        )
                      else
                        Container(
                          height: 32,
                          padding: const EdgeInsets.symmetric(horizontal: 10),
                          alignment: Alignment.center,
                          decoration: BoxDecoration(
                            color: t.bg,
                            borderRadius: BorderRadius.circular(8),
                            border: Border.all(color: t.border),
                          ),
                          child: Text(
                            (art.language?.trim().isNotEmpty == true
                                    ? art.language!.trim()
                                    : art.type)
                                .toLowerCase(),
                            style: TextStyle(
                              fontFamily: 'JetBrainsMono',
                              fontSize: 11,
                              fontWeight: FontWeight.w500,
                              color: t.textSecondary,
                              height: 1.0,
                            ),
                          ),
                        ),
                      const SizedBox(width: 8),
                      if (widget.artifacts.length > 1)
                        Expanded(
                          child: Align(
                            alignment: Alignment.centerRight,
                            child: EnsembleThemedDropdown<String>(
                              selectedValue: art.id,
                              minWidth: 160,
                              maxWidth: 280,
                              targetAnchor: Alignment.bottomRight,
                              followerAnchor: Alignment.topRight,
                              offset: const Offset(0, 6),
                              options: [
                                for (final item in widget.artifacts)
                                  ThemedSelectOption<String>(
                                    value: item.id,
                                    label: '${item.title} (v${item.version})',
                                    leading: Icon(
                                      _artifactIconForType(item.type),
                                      size: 14,
                                      color: t.textSecondary,
                                    ),
                                  ),
                              ],
                              onSelected: (pickedId) {
                                final match = widget.artifacts
                                    .where((item) => item.id == pickedId)
                                    .firstOrNull;
                                if (match != null) {
                                  widget.onSelectArtifact(match);
                                }
                              },
                              triggerBuilder: (_, toggle, isOpen) => InkWell(
                                key: const ValueKey('artifact-switcher-trigger'),
                                mouseCursor: SystemMouseCursors.click,
                                borderRadius: BorderRadius.circular(8),
                                onTap: toggle,
                                child: Container(
                                  height: 32,
                                  constraints: const BoxConstraints(
                                    maxWidth: 190,
                                  ),
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 10,
                                  ),
                                  decoration: BoxDecoration(
                                    color: isOpen ? t.surfaceHover : t.bg,
                                    borderRadius: BorderRadius.circular(8),
                                    border: Border.all(color: t.border),
                                  ),
                                  child: Row(
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                      Flexible(
                                        child: Text(
                                          '${art.title} (v${art.version})',
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                          style: TextStyle(
                                            fontSize: 11.5,
                                            fontWeight: FontWeight.w500,
                                            color: t.textSecondary,
                                            height: 1.0,
                                          ),
                                        ),
                                      ),
                                      const SizedBox(width: 4),
                                      Icon(
                                        LucideIcons.chevronDown,
                                        size: 13.5,
                                        color: t.textMuted,
                                      ),
                                    ],
                                  ),
                                ),
                              ),
                            ),
                          ),
                        )
                      else
                        const Spacer(),
                      if (widget.artifacts.length > 1 && canOpenWorkspace)
                        const SizedBox(width: 6),
                      if (canOpenWorkspace)
                        _ArtifactToolbarIconButton(
                          tooltip: 'Open in Workspace',
                          onTap: () =>
                              widget.onOpenWorkspaceFile!(art.filePath),
                          child: Icon(
                            LucideIcons.folderOpen,
                            size: 15,
                            color: t.textSecondary,
                          ),
                        ),
                    ],
                  ),
                ],
              ),
            ),
          ),
          if (_error != null)
            Container(
              width: double.infinity,
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
              decoration: const BoxDecoration(
                color: Color(0x1AF43F5E),
                border: Border(
                  bottom: BorderSide(color: Color(0x4DF43F5E)),
                ),
              ),
              child: Text(
                _error!,
                style: const TextStyle(
                  fontSize: 12,
                  color: Color(0xFFFB7185),
                ),
              ),
            ),
          Expanded(
            child: Padding(
              padding: EdgeInsets.only(bottom: bottomInset),
              child: _previewMode && _canPreview
                  ? _buildNativePreview(context, art, isDark)
                  : _buildCodeView(context, art, isDark),
            ),
          ),
        ],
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
              borderRadius: BorderRadius.circular(12),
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
            child: Container(
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(8),
                border: Border.all(color: t.border),
              ),
              clipBehavior: Clip.antiAlias,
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
            borderRadius: BorderRadius.circular(8),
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

class _ArtifactViewModeSwitch extends StatelessWidget {
  const _ArtifactViewModeSwitch({
    required this.previewMode,
    required this.onChanged,
  });

  final bool previewMode;
  final ValueChanged<bool> onChanged;

  @override
  Widget build(BuildContext context) {
    final t = context.tokens;
    final idx = previewMode ? 0 : 1;

    return Container(
      width: 216,
      height: 32,
      padding: const EdgeInsets.all(2),
      decoration: BoxDecoration(
        color: t.bg,
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: t.border),
      ),
      child: LayoutBuilder(
        builder: (_, constraints) {
          final slotW = constraints.maxWidth / 2;
          return Stack(
            children: [
              SpringSegmentedIndicator(
                activeIndex: idx,
                slotWidth: slotW,
                child: Container(
                  decoration: BoxDecoration(
                    color: t.surface,
                    borderRadius: BorderRadius.circular(6),
                    border: Border.all(color: t.border),
                    boxShadow: const [
                      BoxShadow(
                        color: Color(0x18000000),
                        blurRadius: 4,
                        offset: Offset(0, 1),
                      ),
                    ],
                  ),
                ),
              ),
              SizedBox.expand(
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    _segment(
                      t: t,
                      active: idx == 0,
                      icon: LucideIcons.eye,
                      label: 'Preview',
                      onTap: () => onChanged(true),
                    ),
                    _segment(
                      t: t,
                      active: idx == 1,
                      icon: LucideIcons.code2,
                      label: 'Code',
                      onTap: () => onChanged(false),
                    ),
                  ],
                ),
              ),
            ],
          );
        },
      ),
    );
  }

  Widget _segment({
    required EnsembleTokens t,
    required bool active,
    required IconData icon,
    required String label,
    required VoidCallback onTap,
  }) {
    final color = active ? t.text : t.textSecondary;
    return Expanded(
      child: MouseRegion(
        cursor: SystemMouseCursors.click,
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: onTap,
          child: Center(
            child: Row(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.center,
              children: [
                Icon(icon, size: 13, color: color),
                const SizedBox(width: 5),
                Flexible(
                  child: Text(
                    label,
                    maxLines: 1,
                    softWrap: false,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w500,
                      color: color,
                      height: 1.0,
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

class _ArtifactToolbarIconButton extends StatefulWidget {
  const _ArtifactToolbarIconButton({
    required this.tooltip,
    required this.onTap,
    required this.child,
  });

  final String tooltip;
  final VoidCallback? onTap;
  final Widget child;

  @override
  State<_ArtifactToolbarIconButton> createState() =>
      _ArtifactToolbarIconButtonState();
}

class _ArtifactToolbarIconButtonState
    extends State<_ArtifactToolbarIconButton> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final t = context.tokens;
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
                color: _hovered && enabled ? t.surfaceHover : t.bg,
                borderRadius: BorderRadius.circular(8),
                border: Border.all(color: t.border),
              ),
              child: Center(child: widget.child),
            ),
          ),
        ),
      ),
    );
  }
}
