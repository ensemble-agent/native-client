import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../theme/ensemble_theme.dart';
import 'markdown_prompt_formatter.dart';
import 'markdown_renderer.dart';
import 'smooth_scroll.dart';

/// Represents a single line (or grouped fenced code block) inside
/// [LiveMarkdownPrompt].
class LiveMarkdownBlock {
  const LiveMarkdownBlock({
    required this.startLine,
    required this.endLine,
    required this.startOffset,
    required this.endOffset,
    required this.text,
    required this.isFence,
  });

  final int startLine;
  final int endLine; // inclusive
  final int startOffset;
  final int endOffset; // exclusive
  final String text;
  final bool isFence;
}

final RegExp _fenceRe = RegExp(r'^\s*```');
final RegExp _markdownSyntaxRe = RegExp(
  r'(^|\n)\s*(#{1,6}\s|[-*+]\s|\d+[.)]\s|>\s|```|---+$|\*\*\*+$)'
  r'|(\*\*|__|~~|`[^`]+`|\[[^\]]+\]\([^)]+\)'
  r'|(^|[\s(])\*[^*\n]+\*($|[\s).,!?])'
  r'|(^|[\s(])_[^_\n]+_($|[\s).,!?]))',
);

/// Splits [value] into single-line blocks while keeping fenced code blocks
/// grouped together as one editable block.
List<LiveMarkdownBlock> splitIntoMarkdownBlocks(String value) {
  final lines = value.split('\n');
  final blocks = <LiveMarkdownBlock>[];
  var offset = 0;
  var i = 0;

  while (i < lines.length) {
    final startLine = i;
    final startOffset = offset;
    if (_fenceRe.hasMatch(lines[i])) {
      var j = i;
      offset += lines[j].length + (j < lines.length - 1 ? 1 : 0);
      j++;
      while (j < lines.length) {
        final line = lines[j];
        offset += line.length + (j < lines.length - 1 ? 1 : 0);
        if (_fenceRe.hasMatch(line)) {
          j++;
          break;
        }
        j++;
      }
      final endLine = j - 1;
      final text = lines.sublist(startLine, endLine + 1).join('\n');
      blocks.add(
        LiveMarkdownBlock(
          startLine: startLine,
          endLine: endLine,
          startOffset: startOffset,
          endOffset: startOffset + text.length,
          text: text,
          isFence: true,
        ),
      );
      i = j;
    } else {
      final line = lines[i];
      blocks.add(
        LiveMarkdownBlock(
          startLine: i,
          endLine: i,
          startOffset: startOffset,
          endOffset: startOffset + line.length,
          text: line,
          isFence: false,
        ),
      );
      offset += line.length + (i < lines.length - 1 ? 1 : 0);
      i++;
    }
  }

  if (blocks.isEmpty) {
    return const [
      LiveMarkdownBlock(
        startLine: 0,
        endLine: 0,
        startOffset: 0,
        endOffset: 0,
        text: '',
        isFence: false,
      ),
    ];
  }
  return blocks;
}

/// Returns the block index containing character [offset].
int blockIndexForOffset(List<LiveMarkdownBlock> blocks, int offset) {
  final clamped = offset < 0 ? 0 : offset;
  for (var i = 0; i < blocks.length; i++) {
    if (clamped >= blocks[i].startOffset && clamped <= blocks[i].endOffset) {
      return i;
    }
  }
  return blocks.isEmpty ? 0 : blocks.length - 1;
}

/// Returns `true` when [text] contains markdown formatting syntax worth
/// previewing live in the prompt composer.
bool hasMarkdownSyntax(String text) => _markdownSyntaxRe.hasMatch(text);

/// Inserts a newline at the current selection in [controller] on desktop
/// `Shift+Enter`, preserving Markdown list/quote/fence continuations when
/// [markdownAutoFormatEnabled] is enabled.
void insertPromptNewlineInController(
  TextEditingController controller, {
  required bool markdownAutoFormatEnabled,
  ValueChanged<String>? onChanged,
}) {
  final value = controller.value;
  final text = value.text;
  final sel = value.selection.isValid
      ? value.selection
      : TextSelection.collapsed(offset: text.length);

  TextEditingValue next;
  if (markdownAutoFormatEnabled && sel.isCollapsed) {
    next = applyMarkdownEnterContinuation(text, sel.baseOffset, sel.extentOffset) ??
        TextEditingValue(
          text: text.replaceRange(sel.start, sel.end, '\n'),
          selection: TextSelection.collapsed(offset: sel.start + 1),
        );
  } else {
    next = TextEditingValue(
      text: text.replaceRange(sel.start, sel.end, '\n'),
      selection: TextSelection.collapsed(offset: sel.start + 1),
    );
  }

  controller.value = next;
  onChanged?.call(next.text);
}

/// Obsidian-style live Markdown prompt editor matching Ensemble web's
/// `LiveMarkdownPrompt`.
///
/// - Plain text (or single-block text while focused) renders a single standard
///   [TextField] wired directly to [controller] and [focusNode].
/// - Multi-block Markdown renders inactive blocks as live formatted previews
///   (tap any line to edit it) while keeping only the active block editable.
/// - Supports `ArrowUp` / `ArrowDown` navigation across blocks, `Backspace`
///   merging at offset 0, and `Ctrl`/`Cmd+A` select-all expansion across the
///   full prompt.
class LiveMarkdownPrompt extends StatefulWidget {
  const LiveMarkdownPrompt({
    super.key,
    required this.controller,
    required this.focusNode,
    required this.markdownAutoFormatEnabled,
    required this.placeholder,
    required this.onChanged,
    required this.onSubmit,
    this.hintColor,
    this.contentInsertionConfiguration,
    this.maxHeight = 192.0,
    this.expanded = false,
  });

  final TextEditingController controller;
  final FocusNode focusNode;
  final bool markdownAutoFormatEnabled;
  final String placeholder;
  final ValueChanged<String> onChanged;
  final VoidCallback onSubmit;
  final Color? hintColor;
  final ContentInsertionConfiguration? contentInsertionConfiguration;
  final double maxHeight;
  final bool expanded;

  @override
  State<LiveMarkdownPrompt> createState() => _LiveMarkdownPromptState();
}

class _LiveMarkdownPromptState extends State<LiveMarkdownPrompt> {
  final TextEditingController _blockCtrl = TextEditingController();
  final SmoothScrollController _scrollCtrl = SmoothScrollController();
  final SmoothScrollController _unifiedScrollCtrl = SmoothScrollController();
  final GlobalKey _activeBlockKey = GlobalKey();
  bool _scrollToCaretScheduled = false;
  bool _scrollToCaretUseUnified = true;

  bool _focused = false;
  int _activeBlockIdx = 0;
  bool _isCurrentlySplit = false;
  String _lastText = '';
  bool _selectAllExpanded = false;
  bool _syncing = false;
  int _ignoreBlurUntilMs = 0;
  TextSelection? _pendingSelection;
  bool _focusScheduled = false;
  int? _hoveredBlockIdx;

  @override
  void initState() {
    super.initState();
    _focused = widget.focusNode.hasFocus;
    _lastText = widget.controller.text;
    widget.controller.addListener(_onParentControllerChanged);
    widget.focusNode.addListener(_onFocusChanged);
    _syncActiveBlockFromParent();
  }

  @override
  void didUpdateWidget(covariant LiveMarkdownPrompt oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.controller, widget.controller)) {
      oldWidget.controller.removeListener(_onParentControllerChanged);
      widget.controller.addListener(_onParentControllerChanged);
      _syncActiveBlockFromParent();
    }
    if (!identical(oldWidget.focusNode, widget.focusNode)) {
      oldWidget.focusNode.removeListener(_onFocusChanged);
      widget.focusNode.addListener(_onFocusChanged);
      _focused = widget.focusNode.hasFocus;
    }
  }

  @override
  void dispose() {
    widget.controller.removeListener(_onParentControllerChanged);
    widget.focusNode.removeListener(_onFocusChanged);
    _blockCtrl.dispose();
    _scrollCtrl.dispose();
    _unifiedScrollCtrl.dispose();
    super.dispose();
  }

  void _scheduleScrollCaretIntoView({required bool useUnified}) {
    _scrollToCaretUseUnified = useUnified;
    if (_scrollToCaretScheduled) return;
    _scrollToCaretScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _scrollToCaretScheduled = false;
      if (!mounted) return;
      final useUni = _scrollToCaretUseUnified && !_isCurrentlySplit;
      if (useUni) {
        final ctrl = widget.controller;
        final sel = ctrl.selection;
        final len = ctrl.text.length;
        if (_unifiedScrollCtrl.hasClients && (!sel.isValid || sel.extentOffset >= len - 1)) {
          final pos = _unifiedScrollCtrl.position;
          if (pos.maxScrollExtent > pos.pixels) {
            _unifiedScrollCtrl.jumpTo(pos.maxScrollExtent);
          }
          return;
        }
        final ctx = widget.focusNode.context;
        if (ctx != null && sel.isValid) {
          final editable = ctx is StatefulElement && ctx.state is EditableTextState
              ? ctx.state as EditableTextState
              : ctx.findAncestorStateOfType<EditableTextState>();
          editable?.bringIntoView(sel.extent);
        }
      } else {
        final activeCtx = _activeBlockKey.currentContext;
        if (activeCtx != null) {
          final sel = _blockCtrl.selection;
          final len = _blockCtrl.text.length;
          if (_scrollCtrl.hasClients &&
              _activeBlockIdx >= splitIntoMarkdownBlocks(widget.controller.text).length - 1 &&
              (!sel.isValid || sel.extentOffset >= len - 1)) {
            final pos = _scrollCtrl.position;
            if (pos.maxScrollExtent > pos.pixels) {
              _scrollCtrl.jumpTo(pos.maxScrollExtent);
              return;
            }
          }
          Scrollable.ensureVisible(
            activeCtx,
            alignmentPolicy: ScrollPositionAlignmentPolicy.keepVisibleAtEnd,
            duration: const Duration(milliseconds: 80),
            curve: Curves.easeOut,
          );
        }
        final ctx = widget.focusNode.context;
        if (ctx != null && _blockCtrl.selection.isValid) {
          final editable = ctx is StatefulElement && ctx.state is EditableTextState
              ? ctx.state as EditableTextState
              : ctx.findAncestorStateOfType<EditableTextState>();
          editable?.bringIntoView(_blockCtrl.selection.extent);
        }
      }
    });
  }

  void _guardRemountBlur() {
    _ignoreBlurUntilMs = DateTime.now().millisecondsSinceEpoch + 180;
  }

  void _onFocusChanged() {
    if (!mounted) return;
    final hasFocus = widget.focusNode.hasFocus;
    if (!hasFocus) {
      final now = DateTime.now().millisecondsSinceEpoch;
      if (now < _ignoreBlurUntilMs) return;
      if (_focused || _selectAllExpanded) {
        setState(() {
          _focused = false;
          _selectAllExpanded = false;
        });
      }
      return;
    }
    if (!_focused) {
      final blocks = splitIntoMarkdownBlocks(widget.controller.text);
      final sel = widget.controller.selection;
      final offset = sel.isValid ? sel.baseOffset : widget.controller.text.length;
      final nextIdx = blockIndexForOffset(blocks, offset);
      final willSplit = _shouldUseLiveBlocks(widget.controller.text, blocks, nextIdx);
      _guardRemountBlur();
      setState(() {
        _focused = true;
        _activeBlockIdx = nextIdx;
        _syncBlockTextLocked(blocks);
      });
      if (willSplit) {
        final target = blocks[nextIdx];
        final localPos = (offset - target.startOffset).clamp(0, target.text.length);
        _scheduleFocusAndSelection(
          TextSelection.collapsed(offset: localPos),
          useUnified: false,
        );
      }
    }
  }

  void _onParentControllerChanged() {
    if (_syncing || !mounted) return;
    final value = widget.controller.text;
    final textChanged = value != _lastText;
    _lastText = value;
    final sel = widget.controller.selection;

    // Pure selection changes (e.g., Ctrl+A, Shift+Arrow, drag selection) must
    // never split blocks or collapse the user's active selection.
    if (!textChanged && sel.isValid && !sel.isCollapsed) {
      return;
    }

    final blocks = splitIntoMarkdownBlocks(value);
    final prevIdx = _activeBlockIdx;
    final nextIdx = sel.isValid
        ? blockIndexForOffset(blocks, sel.baseOffset)
        : _activeBlockIdx.clamp(0, blocks.length - 1);

    if (value.isEmpty && _selectAllExpanded) {
      _selectAllExpanded = false;
    }

    final nextSplit = _shouldUseLiveBlocks(value, blocks, nextIdx);
    final willRemount = _focused &&
        (nextSplit != _isCurrentlySplit || (nextSplit && nextIdx != prevIdx));
    if (willRemount) {
      _guardRemountBlur();
    }

    setState(() {
      _activeBlockIdx = nextIdx;
      _syncBlockTextLocked(blocks);
    });

    if (willRemount) {
      final target = blocks[nextIdx];
      final fullOffset = sel.isValid ? sel.baseOffset : value.length;
      final targetSel = nextSplit
          ? TextSelection.collapsed(
              offset: (fullOffset - target.startOffset)
                  .clamp(0, target.text.length),
            )
          : (sel.isValid
              ? sel
              : TextSelection.collapsed(offset: value.length));
      _scheduleFocusAndSelection(targetSel, useUnified: !nextSplit);
    }
    if (textChanged && _focused) {
      _scheduleScrollCaretIntoView(useUnified: !nextSplit);
    }
  }

  void _syncActiveBlockFromParent() {
    final blocks = splitIntoMarkdownBlocks(widget.controller.text);
    final sel = widget.controller.selection;
    final offset = sel.isValid ? sel.baseOffset : widget.controller.text.length;
    _activeBlockIdx = blockIndexForOffset(blocks, offset);
    _syncBlockTextLocked(blocks);
  }

  void _syncBlockTextLocked(List<LiveMarkdownBlock> blocks) {
    final safeIdx = _activeBlockIdx.clamp(0, blocks.length - 1);
    final block = blocks[safeIdx];
    final parentSel = widget.controller.selection;
    final localStart = parentSel.isValid
        ? (parentSel.start - block.startOffset).clamp(0, block.text.length)
        : block.text.length;
    final localEnd = parentSel.isValid
        ? (parentSel.end - block.startOffset).clamp(localStart, block.text.length)
        : localStart;

    if (_blockCtrl.text != block.text) {
      _blockCtrl.value = TextEditingValue(
        text: block.text,
        selection: TextSelection(baseOffset: localStart, extentOffset: localEnd),
      );
    }
  }

  bool _shouldUseLiveBlocks(String value, List<LiveMarkdownBlock> blocks, int activeIdx) {
    if (value.isEmpty) return false;
    if (_selectAllExpanded) return false;
    if (!hasMarkdownSyntax(value)) return false;
    if (!_focused) return true;
    if (blocks.length <= 1) return false;
    for (var i = 0; i < blocks.length; i++) {
      if (i != activeIdx && hasMarkdownSyntax(blocks[i].text)) {
        return true;
      }
    }
    return false;
  }

  void _scheduleFocusAndSelection(TextSelection? selection, {required bool useUnified}) {
    _pendingSelection = selection;
    if (_focusScheduled) return;
    _focusScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _focusScheduled = false;
      if (!mounted) return;
      if (!widget.focusNode.hasFocus) {
        widget.focusNode.requestFocus();
      }
      final targetSel = _pendingSelection;
      _pendingSelection = null;
      if (targetSel == null) return;
      final ctrl = useUnified ? widget.controller : _blockCtrl;
      final len = ctrl.text.length;
      final s = targetSel.start.clamp(0, len);
      final e = targetSel.end.clamp(s, len);
      ctrl.selection = TextSelection(baseOffset: s, extentOffset: e);
      final ctx = widget.focusNode.context;
      EditableTextState? editable;
      if (ctx != null) {
        if (ctx is StatefulElement && ctx.state is EditableTextState) {
          editable = ctx.state as EditableTextState;
        } else {
          editable = ctx.findAncestorStateOfType<EditableTextState>();
        }
      }
      editable?.requestKeyboard();
      _scheduleScrollCaretIntoView(useUnified: useUnified);
    });
  }

  void _focusBlockAt(int blockIdx, {int? localOffset}) {
    final blocks = splitIntoMarkdownBlocks(widget.controller.text);
    final safeIdx = blockIdx.clamp(0, blocks.length - 1);
    final target = blocks[safeIdx];
    final pos = (localOffset ?? target.text.length).clamp(0, target.text.length);
    final fullOffset = target.startOffset + pos;

    _guardRemountBlur();
    _syncing = true;
    try {
      widget.controller.selection = TextSelection.collapsed(offset: fullOffset);
      _blockCtrl.value = TextEditingValue(
        text: target.text,
        selection: TextSelection.collapsed(offset: pos),
      );
    } finally {
      _syncing = false;
    }

    final nextSplit = _shouldUseLiveBlocks(widget.controller.text, blocks, safeIdx);
    setState(() {
      _focused = true;
      _activeBlockIdx = safeIdx;
    });
    _scheduleFocusAndSelection(
      TextSelection.collapsed(offset: nextSplit ? pos : fullOffset),
      useUnified: !nextSplit,
    );
  }

  void _handleUnifiedChanged(String nextValue) {
    _lastText = nextValue;
    if (_selectAllExpanded) {
      _selectAllExpanded = false;
    }
    final blocks = splitIntoMarkdownBlocks(nextValue);
    final sel = widget.controller.selection;
    final cursor = sel.isValid ? sel.baseOffset : nextValue.length;
    final nextIdx = blockIndexForOffset(blocks, cursor);
    final willSplit = _shouldUseLiveBlocks(nextValue, blocks, nextIdx);

    if (willSplit) {
      _guardRemountBlur();
      final nextBlock = blocks[nextIdx];
      final localCursor = (cursor - nextBlock.startOffset).clamp(0, nextBlock.text.length);
      _syncing = true;
      try {
        _blockCtrl.value = TextEditingValue(
          text: nextBlock.text,
          selection: TextSelection.collapsed(offset: localCursor),
        );
      } finally {
        _syncing = false;
      }
      setState(() => _activeBlockIdx = nextIdx);
      _scheduleFocusAndSelection(
        TextSelection.collapsed(offset: localCursor),
        useUnified: false,
      );
    } else if (nextIdx != _activeBlockIdx) {
      _activeBlockIdx = nextIdx;
    }
    _scheduleScrollCaretIntoView(useUnified: !willSplit);
    widget.onChanged(nextValue);
  }

  void _handleActiveBlockChanged(String blockText) {
    final full = widget.controller.text;
    final blocks = splitIntoMarkdownBlocks(full);
    final safeIdx = _activeBlockIdx.clamp(0, blocks.length - 1);
    final block = blocks[safeIdx];

    final nextFull =
        full.substring(0, block.startOffset) + blockText + full.substring(block.endOffset);
    final localSel = _blockCtrl.selection;
    final localStart = localSel.isValid
        ? localSel.baseOffset.clamp(0, blockText.length)
        : blockText.length;
    final fullCursor = block.startOffset + localStart;

    final nextBlocks = splitIntoMarkdownBlocks(nextFull);
    final nextIdx = blockIndexForOffset(nextBlocks, fullCursor);
    final nextBlock = nextBlocks[nextIdx];
    final willSplit = _shouldUseLiveBlocks(nextFull, nextBlocks, nextIdx);

    _syncing = true;
    try {
      _lastText = nextFull;
      widget.controller.value = TextEditingValue(
        text: nextFull,
        selection: TextSelection.collapsed(offset: fullCursor),
      );
      if (willSplit && (nextIdx != safeIdx || _blockCtrl.text != nextBlock.text)) {
        final nextLocal =
            (fullCursor - nextBlock.startOffset).clamp(0, nextBlock.text.length);
        _blockCtrl.value = TextEditingValue(
          text: nextBlock.text,
          selection: TextSelection.collapsed(offset: nextLocal),
        );
        _guardRemountBlur();
        _scheduleFocusAndSelection(
          TextSelection.collapsed(offset: nextLocal),
          useUnified: false,
        );
      } else if (!willSplit) {
        _guardRemountBlur();
        _scheduleFocusAndSelection(
          TextSelection.collapsed(offset: fullCursor),
          useUnified: true,
        );
      }
    } finally {
      _syncing = false;
    }

    if (nextIdx != _activeBlockIdx || !willSplit) {
      setState(() => _activeBlockIdx = nextIdx);
    }
    _scheduleScrollCaretIntoView(useUnified: !willSplit);
    widget.onChanged(nextFull);
  }

  void _expandSelectAll() {
    final len = widget.controller.text.length;
    _guardRemountBlur();
    _syncing = true;
    try {
      widget.controller.selection = TextSelection(baseOffset: 0, extentOffset: len);
    } finally {
      _syncing = false;
    }
    setState(() {
      _selectAllExpanded = true;
      _focused = true;
    });
    _scheduleFocusAndSelection(
      TextSelection(baseOffset: 0, extentOffset: len),
      useUnified: true,
    );
  }

  void _mergeWithPreviousBlock(int idx) {
    final full = widget.controller.text;
    final blocks = splitIntoMarkdownBlocks(full);
    if (idx <= 0 || idx >= blocks.length) return;
    final prev = blocks[idx - 1];
    final cur = blocks[idx];
    final mergeOffset = prev.endOffset;
    final nextFull = full.substring(0, prev.endOffset) + full.substring(cur.startOffset);
    final nextBlocks = splitIntoMarkdownBlocks(nextFull);
    final nextIdx = blockIndexForOffset(nextBlocks, mergeOffset);
    final nextBlock = nextBlocks[nextIdx];
    final nextLocal = (mergeOffset - nextBlock.startOffset).clamp(0, nextBlock.text.length);
    final willSplit = _shouldUseLiveBlocks(nextFull, nextBlocks, nextIdx);

    _guardRemountBlur();
    _syncing = true;
    try {
      _lastText = nextFull;
      widget.controller.value = TextEditingValue(
        text: nextFull,
        selection: TextSelection.collapsed(offset: mergeOffset),
      );
      _blockCtrl.value = TextEditingValue(
        text: nextBlock.text,
        selection: TextSelection.collapsed(offset: nextLocal),
      );
    } finally {
      _syncing = false;
    }

    setState(() => _activeBlockIdx = nextIdx);
    _scheduleFocusAndSelection(
      TextSelection.collapsed(offset: willSplit ? nextLocal : mergeOffset),
      useUnified: !willSplit,
    );
    widget.onChanged(nextFull);
  }

  void _handleFenceEnterInActiveBlock() {
    final sel = _blockCtrl.selection;
    final base = sel.isValid ? sel.baseOffset : _blockCtrl.text.length;
    final ext = sel.isValid ? sel.extentOffset : base;
    final cont = applyMarkdownEnterContinuation(_blockCtrl.text, base, ext);
    final next = cont ??
        TextEditingValue(
          text: _blockCtrl.text.replaceRange(
            sel.start.clamp(0, _blockCtrl.text.length),
            sel.end.clamp(0, _blockCtrl.text.length),
            '\n',
          ),
          selection: TextSelection.collapsed(offset: base + 1),
        );
    _blockCtrl.value = next;
    _handleActiveBlockChanged(next.text);
  }

  TextStyle _editorTextStyle(EnsembleTokens t) => TextStyle(
        fontSize: 15.5,
        height: 1.5,
        color: t.text,
      );

  InputDecoration _editorDecoration(EnsembleTokens t) => InputDecoration(
        hintText: widget.placeholder,
        hintStyle: TextStyle(color: widget.hintColor ?? t.textMuted),
        border: InputBorder.none,
        enabledBorder: InputBorder.none,
        focusedBorder: InputBorder.none,
        filled: false,
        contentPadding: const EdgeInsets.symmetric(horizontal: 8, vertical: 8),
        isDense: true,
      );

  Widget _buildPreviewBlock(
    EnsembleTokens t,
    LiveMarkdownBlock block,
    int idx,
  ) {
    final hovered = _hoveredBlockIdx == idx;
    if (block.text.trim().isEmpty) {
      return MouseRegion(
        cursor: SystemMouseCursors.text,
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: () => _focusBlockAt(idx, localOffset: 0),
          child: const SizedBox(
            width: double.infinity,
            height: 20,
          ),
        ),
      );
    }

    return MouseRegion(
      cursor: SystemMouseCursors.text,
      onEnter: (_) => setState(() => _hoveredBlockIdx = idx),
      onExit: (_) {
        if (_hoveredBlockIdx == idx) {
          setState(() => _hoveredBlockIdx = null);
        }
      },
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: () => _focusBlockAt(idx, localOffset: block.text.length),
        child: Container(
          width: double.infinity,
          padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
          decoration: BoxDecoration(
            color: hovered
                ? t.surfaceHover.withValues(alpha: 0.45)
                : Colors.transparent,
            borderRadius: BorderRadius.circular(8),
          ),
          child: IgnorePointer(
            child: MarkdownRenderer(content: block.text),
          ),
        ),
      ),
    );
  }

  KeyEventResult _handleActiveBlockKeyEvent(
    FocusNode _,
    KeyEvent event,
    List<LiveMarkdownBlock> blocks,
    int idx,
  ) {
    if (event is! KeyDownEvent) return KeyEventResult.ignored;
    final key = event.logicalKey;
    final kb = HardwareKeyboard.instance;
    final isPrimaryMod = Platform.isMacOS ? kb.isMetaPressed : kb.isControlPressed;
    final activeBlock = blocks[idx];

    // Ctrl/Cmd+A inside a split block expands to unified editor & selects all.
    if (key == LogicalKeyboardKey.keyA &&
        isPrimaryMod &&
        !kb.isShiftPressed &&
        !kb.isAltPressed) {
      _expandSelectAll();
      return KeyEventResult.handled;
    }

    // ArrowUp / ArrowDown jump across blocks only at block boundary lines.
    if (key == LogicalKeyboardKey.arrowUp &&
        !kb.isShiftPressed &&
        !kb.isAltPressed &&
        !kb.isControlPressed &&
        !kb.isMetaPressed &&
        idx > 0) {
      final sel = _blockCtrl.selection;
      final pos = sel.isValid ? sel.baseOffset : 0;
      final firstNl = activeBlock.text.indexOf('\n');
      if (firstNl == -1 || pos <= firstNl) {
        _focusBlockAt(idx - 1, localOffset: blocks[idx - 1].text.length);
        return KeyEventResult.handled;
      }
    }

    if (key == LogicalKeyboardKey.arrowDown &&
        !kb.isShiftPressed &&
        !kb.isAltPressed &&
        !kb.isControlPressed &&
        !kb.isMetaPressed &&
        idx < blocks.length - 1) {
      final sel = _blockCtrl.selection;
      final pos = sel.isValid ? sel.extentOffset : _blockCtrl.text.length;
      final lastNl = activeBlock.text.lastIndexOf('\n');
      if (lastNl == -1 || pos > lastNl) {
        _focusBlockAt(idx + 1, localOffset: 0);
        return KeyEventResult.handled;
      }
    }

    // Backspace at collapsed offset 0 merges with previous block.
    if (key == LogicalKeyboardKey.backspace && idx > 0) {
      final sel = _blockCtrl.selection;
      if (sel.isValid && sel.isCollapsed && sel.baseOffset == 0) {
        _mergeWithPreviousBlock(idx);
        return KeyEventResult.handled;
      }
    }

    // Shift+Enter on desktop always inserts a newline at the cursor (with
    // optional markdown continuation).
    if (!Platform.isAndroid &&
        (key == LogicalKeyboardKey.enter ||
            key == LogicalKeyboardKey.numpadEnter) &&
        kb.isShiftPressed &&
        !kb.isControlPressed &&
        !kb.isMetaPressed &&
        !kb.isAltPressed) {
      insertPromptNewlineInController(
        _blockCtrl,
        markdownAutoFormatEnabled: widget.markdownAutoFormatEnabled,
        onChanged: _handleActiveBlockChanged,
      );
      return KeyEventResult.handled;
    }

    // Enter inside a fenced block keeps inserting newlines; outside submits.
    if ((key == LogicalKeyboardKey.enter ||
            key == LogicalKeyboardKey.numpadEnter) &&
        !Platform.isAndroid &&
        !kb.isShiftPressed &&
        !kb.isControlPressed &&
        !kb.isMetaPressed) {
      if (widget.markdownAutoFormatEnabled && activeBlock.isFence) {
        _handleFenceEnterInActiveBlock();
        return KeyEventResult.handled;
      }
      final composing = _blockCtrl.value.composing;
      if (composing.isValid && !composing.isCollapsed) {
        return KeyEventResult.ignored;
      }
      widget.onSubmit();
      return KeyEventResult.handled;
    }

    return KeyEventResult.ignored;
  }

  @override
  Widget build(BuildContext context) {
    final t = context.tokens;
    final value = widget.controller.text;
    final blocks = splitIntoMarkdownBlocks(value);
    final safeActiveIdx = _activeBlockIdx.clamp(0, blocks.length - 1);
    final useLiveBlocks = _shouldUseLiveBlocks(value, blocks, safeActiveIdx);
    _isCurrentlySplit = useLiveBlocks;

    if (!useLiveBlocks) {
      final field = TextField(
        controller: widget.controller,
        focusNode: widget.focusNode,
        scrollController: _unifiedScrollCtrl,
        minLines: widget.expanded ? null : 1,
        maxLines: null,
        expands: widget.expanded,
        textAlignVertical:
            widget.expanded ? TextAlignVertical.top : TextAlignVertical.center,
        keyboardType: TextInputType.multiline,
        textCapitalization: TextCapitalization.sentences,
        textInputAction: TextInputAction.newline,
        inputFormatters: [
          MarkdownPromptFormatter(enabled: widget.markdownAutoFormatEnabled),
        ],
        onChanged: _handleUnifiedChanged,
        onTap: () {
          if (_selectAllExpanded) {
            final sel = widget.controller.selection;
            if (sel.isCollapsed) {
              _guardRemountBlur();
              setState(() => _selectAllExpanded = false);
            }
          }
        },
        contentInsertionConfiguration: widget.contentInsertionConfiguration,
        style: _editorTextStyle(t),
        decoration: _editorDecoration(t),
      );
      if (widget.expanded) {
        return field;
      }
      return ConstrainedBox(
        constraints: BoxConstraints(maxHeight: widget.maxHeight),
        child: field,
      );
    }

    final activeBlock = blocks[safeActiveIdx];

    final splitView = SingleChildScrollView(
      controller: _scrollCtrl,
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          for (var idx = 0; idx < blocks.length; idx++)
            if (_focused && idx == safeActiveIdx)
              Focus(
                key: ValueKey('live-md-active-$idx-${activeBlock.startLine}'),
                skipTraversal: true,
                onKeyEvent: (node, event) =>
                    _handleActiveBlockKeyEvent(node, event, blocks, idx),
                child: KeyedSubtree(
                  key: _activeBlockKey,
                  child: TextField(
                    controller: _blockCtrl,
                    focusNode: widget.focusNode,
                    minLines: 1,
                    maxLines: null,
                    keyboardType: TextInputType.multiline,
                    textCapitalization: TextCapitalization.sentences,
                    textInputAction: TextInputAction.newline,
                    inputFormatters: [
                      MarkdownPromptFormatter(
                        enabled: widget.markdownAutoFormatEnabled,
                      ),
                    ],
                    onChanged: _handleActiveBlockChanged,
                    contentInsertionConfiguration:
                        widget.contentInsertionConfiguration,
                    style: _editorTextStyle(t),
                    decoration: _editorDecoration(t).copyWith(
                      contentPadding: const EdgeInsets.symmetric(
                        horizontal: 6,
                        vertical: 2,
                      ),
                    ),
                  ),
                ),
              )
            else
              _buildPreviewBlock(t, blocks[idx], idx),
          if (!_focused)
            // Keep focusNode attached while blurred so external requestFocus()
            // immediately activates editing on the final block.
            Focus(
              focusNode: widget.focusNode,
              child: const SizedBox.shrink(),
            ),
        ],
      ),
    );
    if (widget.expanded) {
      return splitView;
    }
    return ConstrainedBox(
      constraints: BoxConstraints(maxHeight: widget.maxHeight),
      child: splitView,
    );
  }
}
