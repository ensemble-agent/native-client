import 'dart:collection';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_highlight/flutter_highlight.dart';
import 'package:flutter_math_fork/flutter_math.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:markdown/markdown.dart' as md;
import 'package:url_launcher/url_launcher.dart';
import '../services/workspace_links.dart';
import '../models/ensemble_types.dart';
import '../theme/ensemble_theme.dart';
import 'download_actions.dart';
import 'image_lightbox.dart';
import 'smooth_scroll.dart';

/// Bounded LRU cache for parsed Markdown ASTs so repeated builds and chat
/// switches skip `normalizeLatexDelimiters` + `md.Document.parse`.
class MarkdownParseCache {
  MarkdownParseCache({this.maxEntries = 160});

  final int maxEntries;
  final LinkedHashMap<String, List<md.Node>> _entries =
      LinkedHashMap<String, List<md.Node>>();

  int parseCount = 0;

  static final MarkdownParseCache shared = MarkdownParseCache();

  List<md.Node> parse(String content) {
    final hit = _entries.remove(content);
    if (hit != null) {
      _entries[content] = hit;
      return hit;
    }
    parseCount++;
    final normalized = normalizeLatexDelimiters(content);
    final doc = md.Document(
      extensionSet: md.ExtensionSet.gitHubFlavored,
      encodeHtml: false,
    );
    final nodes = doc.parse(normalized);
    if (_entries.length >= maxEntries) {
      _entries.remove(_entries.keys.first);
    }
    _entries[content] = nodes;
    return nodes;
  }

  void clear() {
    _entries.clear();
    parseCount = 0;
  }
}

final RegExp _refLinkDefRe = RegExp(r'^ {0,3}\[[^\]]+\]:\s', multiLine: true);
final RegExp _fenceLineRe = RegExp(r'^ {0,3}(`{3,}|~{3,})(.*)$');
final RegExp _listMarkerRe = RegExp(r'^ {0,3}(?:[-*+]|\d+[.)])\s');
final RegExp _listOrBlockPrefixRe =
    RegExp(r'^(?: {0,3}(?:[-*+]|\d+[.)])\s| {0,3}>|\|| {2,}|\t)');
final RegExp _setextUnderlineRe = RegExp(r'^ {0,3}(?:=+|-{2,})\s*$');
final RegExp _htmlOpenTagRe =
    RegExp(r'<(div|details|section|table|pre|script|style|article|aside|nav|ul|ol|blockquote)\b[^>]*>', caseSensitive: false);
final RegExp _htmlCloseTagRe =
    RegExp(r'</(div|details|section|table|pre|script|style|article|aside|nav|ul|ol|blockquote)\s*>', caseSensitive: false);

/// Splits a streaming markdown buffer into a completed `stablePrefix` and an
/// active `tail` at a safe top-level block boundary outside code fences,
/// display math blocks (`$$`, `\[...\]`), lists (including loose lists and
/// 2+ space continuations), blockquotes, tables, HTML blocks/comments, and
/// reference-link documents.
({String stablePrefix, String tail}) splitStableMarkdownPrefix(String content) {
  if (content.length < 256 ||
      !content.contains('\n\n') ||
      _refLinkDefRe.hasMatch(content)) {
    return (stablePrefix: '', tail: content);
  }

  var inFence = false;
  var fenceChar = '';
  var fenceLen = 0;
  var inDollarMath = false;
  var inBracketMath = false;
  var inHtmlComment = false;
  var htmlBlockDepth = 0;
  var inList = false;
  var offset = 0;
  var lastSafeSplit = -1;
  var prevLineWasSafeBlockEnd = false;
  var prevLineBlank = false;

  final lines = content.split('\n');
  for (var i = 0; i < lines.length; i++) {
    final line = lines[i];
    final nextOffset = offset + line.length + (i < lines.length - 1 ? 1 : 0);

    if (!inFence) {
      final fm = _fenceLineRe.firstMatch(line);
      if (fm != null && !inDollarMath && !inBracketMath && !inHtmlComment) {
        inFence = true;
        fenceChar = fm.group(1)![0];
        fenceLen = fm.group(1)!.length;
        prevLineWasSafeBlockEnd = false;
        prevLineBlank = false;
        offset = nextOffset;
        continue;
      }
    } else {
      final closeRe = RegExp('^ {0,3}${RegExp.escape(fenceChar)}{$fenceLen,}\\s*\$');
      if (closeRe.hasMatch(line)) {
        inFence = false;
        fenceChar = '';
        fenceLen = 0;
        prevLineWasSafeBlockEnd = !inList && !inDollarMath && !inBracketMath && !inHtmlComment && htmlBlockDepth == 0;
        prevLineBlank = false;
        offset = nextOffset;
        continue;
      }
      offset = nextOffset;
      continue;
    }

    // Track HTML comments across lines.
    if (inHtmlComment) {
      if (line.contains('-->')) {
        inHtmlComment = false;
      }
      prevLineWasSafeBlockEnd = false;
      prevLineBlank = false;
      offset = nextOffset;
      continue;
    } else if (line.contains('<!--') && !line.contains('-->')) {
      inHtmlComment = true;
      prevLineWasSafeBlockEnd = false;
      prevLineBlank = false;
      offset = nextOffset;
      continue;
    }

    // Track container HTML tags so we never split inside <div>/<details>/etc.
    final opens = _htmlOpenTagRe.allMatches(line).where((m) => !m.group(0)!.endsWith('/>')).length;
    final closes = _htmlCloseTagRe.allMatches(line).length;
    if (opens != closes) {
      htmlBlockDepth = (htmlBlockDepth + opens - closes).clamp(0, 1 << 20);
    }

    // Track display math blocks (`$$ ... $$` and `\[ ... \]`).
    final trimmed = line.trim();
    if (!inBracketMath) {
      final dollarCount = RegExp(r'(?<!\\)\$\$').allMatches(line).length;
      if (dollarCount.isOdd) {
        inDollarMath = !inDollarMath;
        prevLineWasSafeBlockEnd = false;
        prevLineBlank = false;
        offset = nextOffset;
        continue;
      }
    }
    if (!inDollarMath) {
      if (line.contains(r'\[') && !line.contains(r'\]')) {
        inBracketMath = true;
        prevLineWasSafeBlockEnd = false;
        prevLineBlank = false;
        offset = nextOffset;
        continue;
      }
      if (inBracketMath && line.contains(r'\]')) {
        inBracketMath = false;
        prevLineWasSafeBlockEnd = !inList && htmlBlockDepth == 0;
        prevLineBlank = false;
        offset = nextOffset;
        continue;
      }
    }

    if (inDollarMath || inBracketMath || htmlBlockDepth > 0) {
      prevLineWasSafeBlockEnd = false;
      prevLineBlank = false;
      offset = nextOffset;
      continue;
    }

    if (trimmed.isEmpty) {
      if (!prevLineBlank &&
          prevLineWasSafeBlockEnd &&
          !inList &&
          offset >= 150 &&
          i + 1 < lines.length) {
        final nextLine = lines[i + 1];
        if (nextLine.trim().isNotEmpty &&
            !_listOrBlockPrefixRe.hasMatch(nextLine) &&
            !_setextUnderlineRe.hasMatch(nextLine) &&
            !_htmlCloseTagRe.hasMatch(nextLine)) {
          lastSafeSplit = nextOffset;
        }
      }
      prevLineBlank = true;
    } else {
      final isListMarker = _listMarkerRe.hasMatch(line);
      final isIndented = line.startsWith('  ') || line.startsWith('\t');
      if (isListMarker) {
        inList = true;
      } else if (prevLineBlank && !isIndented) {
        inList = false;
      }
      prevLineBlank = false;
      prevLineWasSafeBlockEnd =
          !inList && !_listOrBlockPrefixRe.hasMatch(line);
    }

    offset = nextOffset;
  }

  if (lastSafeSplit <= 0 || lastSafeSplit >= content.length - 1) {
    return (stablePrefix: '', tail: content);
  }
  return (
    stablePrefix: content.substring(0, lastSafeSplit),
    tail: content.substring(lastSafeSplit),
  );
}

class MarkdownRenderer extends StatelessWidget {
  const MarkdownRenderer({
    super.key,
    required this.content,
    this.isStreaming = false,
    this.enableSelectionArea = false,
    this.conversationId,
    this.resolveDownloadUrl,
    this.fetchBytes,
    this.onOpenWorkspaceFile,
  });

  final String content;
  final bool isStreaming;
  final bool enableSelectionArea;
  final String? conversationId;
  final String Function(String convId, String path)? resolveDownloadUrl;
  final Future<Uint8List> Function(String url)? fetchBytes;
  final void Function(String path, {int? line})? onOpenWorkspaceFile;

  @override
  Widget build(BuildContext context) {
    Widget child;
    if (isStreaming) {
      final split = splitStableMarkdownPrefix(content);
      if (split.stablePrefix.isNotEmpty) {
        child = Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            RepaintBoundary(
              child: _MarkdownAstView(
                key: ValueKey('md_prefix_${split.stablePrefix.length}'),
                content: split.stablePrefix,
                conversationId: conversationId,
                resolveDownloadUrl: resolveDownloadUrl,
                fetchBytes: fetchBytes,
                onOpenWorkspaceFile: onOpenWorkspaceFile,
              ),
            ),
            const SizedBox(height: 12),
            _MarkdownAstView(
              key: const ValueKey('md_tail'),
              content: split.tail,
              conversationId: conversationId,
              resolveDownloadUrl: resolveDownloadUrl,
              fetchBytes: fetchBytes,
              onOpenWorkspaceFile: onOpenWorkspaceFile,
            ),
          ],
        );
      } else {
        child = _MarkdownAstView(
          content: content,
          conversationId: conversationId,
          resolveDownloadUrl: resolveDownloadUrl,
          fetchBytes: fetchBytes,
          onOpenWorkspaceFile: onOpenWorkspaceFile,
        );
      }
    } else {
      child = _MarkdownAstView(
        content: content,
        conversationId: conversationId,
        resolveDownloadUrl: resolveDownloadUrl,
        fetchBytes: fetchBytes,
        onOpenWorkspaceFile: onOpenWorkspaceFile,
      );
    }

    if (enableSelectionArea) {
      return SelectionArea(child: child);
    }
    return child;
  }
}

class _MarkdownAstView extends StatefulWidget {
  const _MarkdownAstView({
    super.key,
    required this.content,
    this.conversationId,
    this.resolveDownloadUrl,
    this.fetchBytes,
    this.onOpenWorkspaceFile,
  });

  final String content;
  final String? conversationId;
  final String Function(String convId, String path)? resolveDownloadUrl;
  final Future<Uint8List> Function(String url)? fetchBytes;
  final void Function(String path, {int? line})? onOpenWorkspaceFile;

  @override
  State<_MarkdownAstView> createState() => _MarkdownAstViewState();
}

class _MarkdownAstViewState extends State<_MarkdownAstView> {
  final List<TapGestureRecognizer> _recognizers = [];
  final Map<String, Future<Uint8List>> _imageFutures = {};
  Widget? _cachedColumn;
  EnsembleTokens? _builtTokens;

  @override
  void didUpdateWidget(covariant _MarkdownAstView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.content != widget.content ||
        oldWidget.conversationId != widget.conversationId) {
      _cachedColumn = null;
      if (oldWidget.conversationId != widget.conversationId) {
        _imageFutures.clear();
      }
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final t = context.tokens;
    if (_builtTokens != t) {
      _builtTokens = t;
      _cachedColumn = null;
    }
  }

  @override
  void dispose() {
    _clearRecognizers();
    super.dispose();
  }

  void _clearRecognizers() {
    for (final r in _recognizers) {
      r.dispose();
    }
    _recognizers.clear();
  }

  static const Set<String> _blockTags = {
    'p',
    'h1',
    'h2',
    'h3',
    'h4',
    'h5',
    'h6',
    'pre',
    'blockquote',
    'ul',
    'ol',
    'hr',
    'table',
    'div',
  };

  bool _isBlockNode(md.Node node) =>
      node is md.Element && _blockTags.contains(node.tag);

  @override
  Widget build(BuildContext context) {
    if (_cachedColumn != null) {
      return _cachedColumn!;
    }
    _clearRecognizers();
    final nodes = MarkdownParseCache.shared.parse(widget.content);
    final built = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: _buildMixedNodes(context, nodes, blockGap: 12),
    );
    _cachedColumn = built;
    return built;
  }

  /// Groups consecutive inline nodes (text, links, bold, code, etc.) into single
  /// flowing paragraphs, while keeping block elements (nested lists, code blocks,
  /// headings, tables) stacked vertically. Fixes tight GFM list rendering.
  List<Widget> _buildMixedNodes(
    BuildContext context,
    List<md.Node> nodes, {
    double blockGap = 8,
  }) {
    final out = <Widget>[];
    final inlineBuf = <md.Node>[];

    void flushInline() {
      if (inlineBuf.isEmpty) return;
      final hasNonWhitespace = inlineBuf.any((n) {
        if (n is md.Text) return n.text.trim().isNotEmpty;
        return true;
      });
      if (hasNonWhitespace) {
        if (out.isNotEmpty) out.add(SizedBox(height: blockGap));
        out.add(_buildRichParagraph(context, List<md.Node>.from(inlineBuf)));
      }
      inlineBuf.clear();
    }

    for (final node in nodes) {
      if (_isBlockNode(node)) {
        flushInline();
        final w = _buildBlockNode(context, node as md.Element);
        if (w != null) {
          if (out.isNotEmpty) out.add(SizedBox(height: blockGap));
          out.add(w);
        }
      } else {
        inlineBuf.add(node);
      }
    }
    flushInline();
    return out;
  }

  Widget? _buildBlockNode(BuildContext context, md.Element node) {
    final t = context.tokens;

    switch (node.tag) {
      case 'p':
        final children = node.children ?? const [];
        if (children.length == 1 &&
            children.first is md.Element &&
            (children.first as md.Element).tag == 'img') {
          return _buildImage(context, children.first as md.Element);
        }
        return _buildRichParagraph(context, children);

      case 'h1':
      case 'h2':
      case 'h3':
      case 'h4':
      case 'h5':
      case 'h6':
        final size = node.tag == 'h1'
            ? 22.0
            : node.tag == 'h2'
                ? 19.0
                : node.tag == 'h3'
                    ? 16.5
                    : 15.5;
        return Padding(
          padding: const EdgeInsets.only(top: 6),
          child: Text.rich(
            TextSpan(
              style: TextStyle(
                fontSize: size,
                fontWeight: FontWeight.w600,
                letterSpacing: -0.3,
                color: t.text,
                height: 1.35,
              ),
              children: _buildInlineSpans(context, node.children ?? const []),
            ),
          ),
        );

      case 'pre':
        final codeElem = node.children?.whereType<md.Element>().firstOrNull;
        final rawCode = (codeElem?.textContent ?? node.textContent).replaceFirst(
          RegExp(r'\n$'),
          '',
        );
        final cls = codeElem?.attributes['class'] ?? '';
        final match = RegExp(r'language-([\w+-]+)').firstMatch(cls);
        final lang = match?.group(1) ?? 'text';
        return _CodeBlockView(code: rawCode, language: lang);

      case 'blockquote':
        return Container(
          padding: const EdgeInsets.only(left: 14, top: 2, bottom: 2),
          decoration: BoxDecoration(
            border: Border(
              left: BorderSide(color: t.textMuted, width: 2),
            ),
          ),
          child: DefaultTextStyle(
            style: TextStyle(
              fontSize: 15,
              height: 1.65,
              color: t.textSecondary,
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: _buildMixedNodes(
                context,
                node.children ?? const [],
                blockGap: 8,
              ),
            ),
          ),
        );

      case 'ul':
      case 'ol':
        final ordered = node.tag == 'ol';
        final startAttr = int.tryParse(node.attributes['start'] ?? '') ?? 1;
        final items =
            (node.children ?? const []).whereType<md.Element>().toList();
        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            for (var idx = 0; idx < items.length; idx++)
              Padding(
                padding: EdgeInsets.only(bottom: idx == items.length - 1 ? 0 : 6),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    SizedBox(
                      width: 22,
                      child: Padding(
                        padding: const EdgeInsets.only(top: 1),
                        child: Text(
                          ordered ? '${startAttr + idx}.' : '•',
                          style: TextStyle(
                            fontSize: 15.5,
                            height: 1.65,
                            color: t.textSecondary,
                            fontWeight: FontWeight.w500,
                          ),
                        ),
                      ),
                    ),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: _buildMixedNodes(
                          context,
                          items[idx].children ?? const [],
                          blockGap: 6,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
          ],
        );

      case 'hr':
        return Divider(color: t.border, height: 20, thickness: 1);

      case 'table':
        return _buildTable(context, node);

      default:
        return _buildRichParagraph(
          context,
          node.children ?? [md.Text(node.textContent)],
        );
    }
  }

  Widget _buildRichParagraph(BuildContext context, List<md.Node> children) {
    final t = context.tokens;
    final fullText = children.map((c) => c.textContent).join();
    final trimmed = fullText.trim();
    if (trimmed.startsWith(r'$$') &&
        trimmed.endsWith(r'$$') &&
        trimmed.length > 4) {
      final math = trimmed.substring(2, trimmed.length - 2).trim();
      return EnsembleHorizontalScroll(
        padding: const EdgeInsets.symmetric(vertical: 6),
        child: Math.tex(
          math,
          mathStyle: MathStyle.display,
          textStyle: TextStyle(fontSize: 16, color: t.text),
          onErrorFallback: (_) => Text(trimmed, style: TextStyle(color: t.text)),
        ),
      );
    }

    final spans = _buildInlineSpans(context, children);
    return Text.rich(
      TextSpan(
        style: TextStyle(fontSize: 15.5, height: 1.68, color: t.text),
        children: spans,
      ),
    );
  }

  List<InlineSpan> _buildInlineSpans(
    BuildContext context,
    List<md.Node> nodes, {
    TextStyle? baseStyle,
  }) {
    final t = context.tokens;
    final spans = <InlineSpan>[];
    for (final node in nodes) {
      if (node is md.Text) {
        spans.addAll(_parseInlineMathSpans(context, node.text, baseStyle));
      } else if (node is md.Element) {
        switch (node.tag) {
          case 'strong':
            spans.addAll(_buildInlineSpans(
              context,
              node.children ?? const [],
              baseStyle: (baseStyle ?? const TextStyle()).copyWith(
                fontWeight: FontWeight.w600,
              ),
            ));
            break;
          case 'em':
            spans.addAll(_buildInlineSpans(
              context,
              node.children ?? const [],
              baseStyle: (baseStyle ?? const TextStyle()).copyWith(
                fontStyle: FontStyle.italic,
              ),
            ));
            break;
          case 'del':
            spans.addAll(_buildInlineSpans(
              context,
              node.children ?? const [],
              baseStyle: (baseStyle ?? const TextStyle()).copyWith(
                decoration: TextDecoration.lineThrough,
              ),
            ));
            break;
          case 'code':
            spans.add(
              WidgetSpan(
                alignment: PlaceholderAlignment.baseline,
                baseline: TextBaseline.alphabetic,
                child: Container(
                  padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1),
                  margin: const EdgeInsets.symmetric(horizontal: 1),
                  decoration: BoxDecoration(
                    color: t.surface,
                    borderRadius: BorderRadius.circular(5),
                  ),
                  child: Text(
                    node.textContent,
                    style: (baseStyle ?? const TextStyle()).copyWith(
                      fontFamily: 'JetBrainsMono',
                      fontSize: 13.0,
                      fontWeight: FontWeight.w500,
                      color: t.text,
                    ),
                  ),
                ),
              ),
            );
            break;
          case 'a':
            final href = node.attributes['href'] ?? '';
            final recognizer = TapGestureRecognizer()
              ..onTap = () {
                if (widget.onOpenWorkspaceFile != null) {
                  final parsed = parseWorkspaceFileHref(href);
                  if (parsed != null) {
                    widget.onOpenWorkspaceFile!(parsed.path, line: parsed.line);
                    return;
                  }
                }
                final uri = Uri.tryParse(href);
                if (uri != null &&
                    (uri.scheme == 'http' || uri.scheme == 'https')) {
                  launchUrl(uri, mode: LaunchMode.externalApplication);
                }
              };
            _recognizers.add(recognizer);
            spans.add(
              TextSpan(
                text: node.textContent,
                recognizer: recognizer,
                style: (baseStyle ?? const TextStyle()).copyWith(
                  fontWeight: FontWeight.w500,
                  color: t.text,
                  decoration: TextDecoration.underline,
                  decorationColor: t.textMuted,
                ),
              ),
            );
            break;
          case 'img':
            spans.add(
              WidgetSpan(
                alignment: PlaceholderAlignment.middle,
                child: _buildImage(context, node),
              ),
            );
            break;
          case 'br':
            spans.add(const TextSpan(text: '\n'));
            break;
          default:
            spans.addAll(_buildInlineSpans(
              context,
              node.children ?? [md.Text(node.textContent)],
              baseStyle: baseStyle,
            ));
        }
      }
    }
    return spans;
  }

  List<InlineSpan> _parseInlineMathSpans(
    BuildContext context,
    String text,
    TextStyle? style,
  ) {
    final t = context.tokens;
    if (!text.contains(r'$')) {
      return [TextSpan(text: text, style: style)];
    }
    final re = RegExp(r'(?<!\\)\$([^\s$](?:[^$\n]*?[^\s$])?)\$(?!\d)');
    final out = <InlineSpan>[];
    var last = 0;
    for (final m in re.allMatches(text)) {
      final inner = m.group(1)!;
      // Avoid treating currency pairs like "$5 and $10" as inline LaTeX.
      if (RegExp(r'^\d[\d.,]*\s+(?:and|or|to|–|-)\s+', caseSensitive: false)
          .hasMatch(inner)) {
        continue;
      }
      if (m.start > last) {
        out.add(TextSpan(text: text.substring(last, m.start), style: style));
      }
      final expr = inner.trim();
      out.add(
        WidgetSpan(
          alignment: PlaceholderAlignment.middle,
          child: Math.tex(
            expr,
            mathStyle: MathStyle.text,
            textStyle: TextStyle(fontSize: 15, color: t.text),
            onErrorFallback: (_) => Text(m.group(0)!, style: style),
          ),
        ),
      );
      last = m.end;
    }
    if (last < text.length) {
      out.add(TextSpan(text: text.substring(last), style: style));
    }
    return out;
  }

  Widget _buildImage(BuildContext context, md.Element img) {
    final t = context.tokens;
    final src = img.attributes['src'] ?? '';
    final convId = widget.conversationId;
    final file = parseWorkspaceFileHref(src);
    final resolved = (convId != null &&
            convId.isNotEmpty &&
            widget.resolveDownloadUrl != null &&
            file != null &&
            file.path.isNotEmpty)
        ? widget.resolveDownloadUrl!(convId, file.path)
        : src;

    if (widget.fetchBytes != null && resolved.isNotEmpty) {
      final future =
          _imageFutures.putIfAbsent(resolved, () => widget.fetchBytes!(resolved));
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: 6),
        child: FutureBuilder<Uint8List>(
          future: future,
          builder: (context, snap) {
            if (snap.hasError) {
              final alt = img.attributes['alt']?.trim();
              return Container(
                padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
                decoration: BoxDecoration(
                  color: t.surface,
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(color: t.border),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(LucideIcons.imageOff, size: 16, color: t.textMuted),
                    const SizedBox(width: 8),
                    Flexible(
                      child: Text(
                        (alt != null && alt.isNotEmpty)
                            ? alt
                            : 'Failed to load image',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(fontSize: 12.5, color: t.textMuted),
                      ),
                    ),
                  ],
                ),
              );
            }
            if (!snap.hasData) {
              return Container(
                height: 140,
                width: 220,
                decoration: BoxDecoration(
                  color: t.surface,
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(color: t.border),
                ),
                child: const Center(
                  child: CircularProgressIndicator(strokeWidth: 2),
                ),
              );
            }
            final bytes = snap.data!;
            final alt = img.attributes['alt']?.trim();
            final filename = file?.path ??
                Uri.tryParse(src)?.pathSegments.lastOrNull ??
                'image';
            final canOpenFile =
                widget.onOpenWorkspaceFile != null && file != null && file.path.isNotEmpty;
            return Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Stack(
                  children: [
                    MouseRegion(
                      cursor: SystemMouseCursors.click,
                      child: GestureDetector(
                        onTap: () => showImageLightboxDialog(
                          context,
                          bytes: bytes,
                          title: filename,
                          onOpenFile: canOpenFile
                              ? () => widget.onOpenWorkspaceFile!(
                                    file.path,
                                    line: file.line,
                                  )
                              : null,
                        ),
                        child: Container(
                          constraints: const BoxConstraints(maxWidth: 420),
                          decoration: BoxDecoration(
                            borderRadius: BorderRadius.circular(12),
                            border: Border.all(color: t.border),
                            boxShadow: const [
                              BoxShadow(
                                color: Color(0x18000000),
                                blurRadius: 8,
                                offset: Offset(0, 2),
                              ),
                            ],
                          ),
                          clipBehavior: Clip.antiAlias,
                          child: Image.memory(
                            bytes,
                            fit: BoxFit.contain,
                            errorBuilder: (_, _, _) => Padding(
                              padding: const EdgeInsets.all(20),
                              child: Icon(
                                LucideIcons.imageOff,
                                size: 24,
                                color: t.textMuted,
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                    Positioned(
                      top: 6,
                      right: 6,
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          if (canOpenFile) ...[
                            IconButton.filled(
                              tooltip: 'Open file',
                              visualDensity: VisualDensity.compact,
                              style: IconButton.styleFrom(
                                backgroundColor: t.popover,
                                foregroundColor: t.text,
                              ),
                              onPressed: () => widget.onOpenWorkspaceFile!(
                                file.path,
                                line: file.line,
                              ),
                              icon: const Icon(LucideIcons.folderOpen, size: 14),
                            ),
                            const SizedBox(width: 4),
                          ],
                          IconButton.filled(
                            tooltip: 'Download image',
                            visualDensity: VisualDensity.compact,
                            style: IconButton.styleFrom(
                              backgroundColor: t.popover,
                              foregroundColor: t.text,
                            ),
                            onPressed: () => downloadWithToast(
                              context,
                              filename: filename,
                              write: bytesWriter(bytes),
                            ),
                            icon: const Icon(LucideIcons.download, size: 14),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
                if (alt != null && alt.isNotEmpty) ...[
                  const SizedBox(height: 4),
                  Text(
                    alt,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(fontSize: 11.5, color: t.textMuted),
                  ),
                ],
              ],
            );
          },
        ),
      );
    }
    return const SizedBox.shrink();
  }

  Widget _buildTable(BuildContext context, md.Element table) {
    final t = context.tokens;
    final rows = <List<md.Element>>[];
    bool hasHeader = false;

    for (final section in (table.children ?? const []).whereType<md.Element>()) {
      if (section.tag == 'thead') hasHeader = true;
      for (final tr in (section.children ?? const []).whereType<md.Element>()) {
        if (tr.tag != 'tr') continue;
        final cells = (tr.children ?? const []).whereType<md.Element>().toList();
        if (cells.isNotEmpty) rows.add(cells);
      }
    }
    if (rows.isEmpty) return const SizedBox.shrink();
    final colCount = rows.map((r) => r.length).reduce((a, b) => a > b ? a : b);

    return Container(
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: t.border),
      ),
      clipBehavior: Clip.antiAlias,
      child: EnsembleHorizontalScroll(
        child: Table(
          defaultColumnWidth: const IntrinsicColumnWidth(),
          border: TableBorder(
            horizontalInside: BorderSide(color: t.border),
          ),
          children: [
            for (var rIdx = 0; rIdx < rows.length; rIdx++)
              TableRow(
                decoration: BoxDecoration(
                  color: hasHeader && rIdx == 0 ? t.surface : null,
                ),
                children: [
                  for (var cIdx = 0; cIdx < colCount; cIdx++)
                    Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 14,
                        vertical: 10,
                      ),
                      child: cIdx < rows[rIdx].length
                          ? Text.rich(
                              TextSpan(
                                style: TextStyle(
                                  fontSize: 13.5,
                                  fontWeight: hasHeader && rIdx == 0
                                      ? FontWeight.w600
                                      : FontWeight.w400,
                                  color: t.text,
                                ),
                                children: _buildInlineSpans(
                                  context,
                                  rows[rIdx][cIdx].children ??
                                      [md.Text(rows[rIdx][cIdx].textContent)],
                                ),
                              ),
                            )
                          : const SizedBox.shrink(),
                    ),
                ],
              ),
          ],
        ),
      ),
    );
  }
}

class _HighlightSpanCache {
  static const int _maxEntries = 96;
  static final LinkedHashMap<String, InlineSpan> _cache =
      LinkedHashMap<String, InlineSpan>();

  static InlineSpan? getOrBuild(
    BuildContext context, {
    required String code,
    required String language,
    required bool isDark,
    required Map<String, TextStyle> themeMap,
    required TextStyle textStyle,
  }) {
    final key = '$language|$isDark|$code';
    final hit = _cache.remove(key);
    if (hit != null) {
      _cache[key] = hit;
      return hit;
    }
    final hv = HighlightView(
      code,
      language: language == 'text' ? 'plaintext' : language,
      theme: themeMap,
      padding: EdgeInsets.zero,
      textStyle: textStyle,
    );
    final built = hv.build(context);
    if (built is Container && built.child is RichText) {
      final span = (built.child! as RichText).text;
      if (_cache.length >= _maxEntries) {
        _cache.remove(_cache.keys.first);
      }
      _cache[key] = span;
      return span;
    }
    return null;
  }
}

class _CodeBlockView extends StatefulWidget {
  const _CodeBlockView({required this.code, required this.language});
  final String code;
  final String language;

  @override
  State<_CodeBlockView> createState() => _CodeBlockViewState();
}

class _CodeBlockViewState extends State<_CodeBlockView> {
  bool _copied = false;
  Widget? _cachedCodeBody;
  bool? _cachedDark;

  @override
  void didUpdateWidget(covariant _CodeBlockView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.code != widget.code || oldWidget.language != widget.language) {
      _cachedCodeBody = null;
    }
  }

  Future<void> _copy() async {
    await Clipboard.setData(ClipboardData(text: widget.code));
    if (!mounted) return;
    setState(() => _copied = true);
    Future.delayed(const Duration(milliseconds: 1600), () {
      if (mounted) setState(() => _copied = false);
    });
  }

  Widget _buildCodeBody(BuildContext context, EnsembleTokens t) {
    if (_cachedCodeBody != null && _cachedDark == t.isDark) {
      return _cachedCodeBody!;
    }
    _cachedDark = t.isDark;
    final themeMap = t.isDark ? _darkCodeTheme : _lightCodeTheme;
    final textStyle = TextStyle(
      fontFamily: 'JetBrainsMono',
      fontSize: 13.5,
      height: 1.6,
      color: t.isDark ? const Color(0xFFE4E4E7) : const Color(0xFF1F2937),
    );
    final span = _HighlightSpanCache.getOrBuild(
      context,
      code: widget.code,
      language: widget.language,
      isDark: t.isDark,
      themeMap: themeMap,
      textStyle: textStyle,
    );
    final body = EnsembleHorizontalScroll(
      padding: const EdgeInsets.all(14),
      child: span != null
          ? Text.rich(span)
          : HighlightView(
              widget.code,
              language: widget.language == 'text' ? 'plaintext' : widget.language,
              theme: themeMap,
              padding: EdgeInsets.zero,
              textStyle: textStyle,
            ),
    );
    _cachedCodeBody = body;
    return body;
  }

  @override
  Widget build(BuildContext context) {
    final t = context.tokens;

    return Container(
      width: double.infinity,
      decoration: BoxDecoration(
        color: t.codeBg,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: t.border),
      ),
      clipBehavior: Clip.antiAlias,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Container(
            color: t.codeHeader,
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Text(
                  widget.language.toLowerCase(),
                  style: TextStyle(
                    fontFamily: 'JetBrainsMono',
                    fontSize: 12,
                    color: t.textSecondary,
                  ),
                ),
                InkWell(
                  mouseCursor: SystemMouseCursors.click,
                  onTap: _copy,
                  borderRadius: BorderRadius.circular(6),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 6,
                      vertical: 2,
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(
                          _copied ? LucideIcons.check : LucideIcons.copy,
                          size: 13.5,
                          color: _copied ? EnsembleTokens.mint : t.textSecondary,
                        ),
                        const SizedBox(width: 5),
                        Text(
                          _copied ? 'Copied!' : 'Copy code',
                          style: TextStyle(
                            fontSize: 12,
                            fontWeight: FontWeight.w500,
                            color: t.textSecondary,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ],
            ),
          ),
          _buildCodeBody(context, t),
        ],
      ),
    );
  }
}

const Map<String, TextStyle> _darkCodeTheme = {
  'root': TextStyle(backgroundColor: Colors.transparent, color: Color(0xFFE4E4E7)),
  'comment': TextStyle(color: Color(0xFF6B7280), fontStyle: FontStyle.italic),
  'quote': TextStyle(color: Color(0xFF6B7280), fontStyle: FontStyle.italic),
  'keyword': TextStyle(color: Color(0xFFDF3079)),
  'selector-tag': TextStyle(color: Color(0xFFDF3079)),
  'subst': TextStyle(color: Color(0xFFDF3079)),
  'string': TextStyle(color: Color(0xFF00A67D)),
  'title': TextStyle(color: Color(0xFF00A67D)),
  'section': TextStyle(color: Color(0xFF00A67D)),
  'attribute': TextStyle(color: Color(0xFF00A67D)),
  'number': TextStyle(color: Color(0xFFE9950C)),
  'literal': TextStyle(color: Color(0xFFE9950C)),
  'variable': TextStyle(color: Color(0xFFE9950C)),
  'type': TextStyle(color: Color(0xFF2E95D3)),
  'built_in': TextStyle(color: Color(0xFF2E95D3)),
};

const Map<String, TextStyle> _lightCodeTheme = {
  'root': TextStyle(backgroundColor: Colors.transparent, color: Color(0xFF1F2937)),
  'comment': TextStyle(color: Color(0xFF6B7280), fontStyle: FontStyle.italic),
  'quote': TextStyle(color: Color(0xFF6B7280), fontStyle: FontStyle.italic),
  'keyword': TextStyle(color: Color(0xFFB91C1C)),
  'selector-tag': TextStyle(color: Color(0xFFB91C1C)),
  'subst': TextStyle(color: Color(0xFFB91C1C)),
  'string': TextStyle(color: Color(0xFF047857)),
  'title': TextStyle(color: Color(0xFF047857)),
  'section': TextStyle(color: Color(0xFF047857)),
  'attribute': TextStyle(color: Color(0xFF047857)),
  'number': TextStyle(color: Color(0xFFB45309)),
  'literal': TextStyle(color: Color(0xFFB45309)),
  'variable': TextStyle(color: Color(0xFFB45309)),
  'type': TextStyle(color: Color(0xFF1D4ED8)),
  'built_in': TextStyle(color: Color(0xFF1D4ED8)),
};
