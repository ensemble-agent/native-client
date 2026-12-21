import 'package:flutter/services.dart';

final RegExp _fenceLineRe = RegExp(r'^\s*```');
final RegExp _emptyFenceLineRe = RegExp(r'^([ \t]*)```$');
final RegExp _openFenceWithLangRe = RegExp(r'^([ \t]*)```[a-zA-Z0-9_+#.-]*$');
final RegExp _taskListRe = RegExp(r'^([ \t]*)([-*+])\s+\[[ xX]\]\s*(.*)$');
final RegExp _taskPrefixRe = RegExp(r'^([ \t]*[-*+]\s+\[[ xX]\]\s*)');
final RegExp _orderedListRe = RegExp(r'^([ \t]*)(\d+)([.)])([ \t]+)(.*)$');
final RegExp _bulletListRe = RegExp(r'^([ \t]*)([-*+])([ \t]+)(.*)$');
final RegExp _blockquoteRe = RegExp(r'^([ \t]*(?:>[ \t]?)+)(.*)$');
final RegExp _leadingIndentRe = RegExp(r'^([ \t]*)');

class _LineBounds {
  const _LineBounds(this.start, this.end);
  final int start;
  final int end;
}

_LineBounds _lineBounds(String value, int cursor) {
  final safeCursor = cursor.clamp(0, value.length);
  final start = safeCursor == 0 ? 0 : value.lastIndexOf('\n', safeCursor - 1) + 1;
  final nextNl = value.indexOf('\n', safeCursor);
  final end = nextNl == -1 ? value.length : nextNl;
  return _LineBounds(start, end);
}

int _countFencesBeforeLine(String value, int lineStart) {
  if (lineStart <= 0) return 0;
  var count = 0;
  for (final line in value.substring(0, lineStart).split('\n')) {
    if (_fenceLineRe.hasMatch(line)) count++;
  }
  return count;
}

bool _hasClosingFenceAhead(String value, int fromIndex) {
  if (fromIndex >= value.length) return false;
  for (final line in value.substring(fromIndex).split('\n')) {
    if (_fenceLineRe.hasMatch(line)) return true;
  }
  return false;
}

/// Returns true when the cursor sits inside an open fenced code block
/// (odd number of ``` fence lines strictly above the current line).
bool isCursorInsideCodeFence(String value, int cursor) {
  final bounds = _lineBounds(value, cursor);
  final fencesBefore = _countFencesBeforeLine(value, bounds.start);
  if (fencesBefore.isEven) return false;
  // If the cursor is sitting on the closing ``` fence line itself, treat it as outside the block.
  final currentLine = value.substring(bounds.start, bounds.end);
  if (_fenceLineRe.hasMatch(currentLine)) return false;
  return true;
}

/// Computes a balanced fenced code block expansion when the user types the
/// third backtick at the start of a line.
TextEditingValue? applyMarkdownAutoFence(
  TextEditingValue oldValue,
  TextEditingValue newValue,
) {
  if (!newValue.selection.isCollapsed) return null;
  if (newValue.text.length != oldValue.text.length + 1) return null;
  final cursor = newValue.selection.baseOffset;
  if (cursor < 3 || cursor > newValue.text.length) return null;
  if (newValue.text[cursor - 1] != '`') return null;

  final bounds = _lineBounds(newValue.text, cursor);
  final beforeOnLine = newValue.text.substring(bounds.start, cursor);
  final afterOnLine = newValue.text.substring(cursor, bounds.end);
  if (afterOnLine.trim().isNotEmpty) return null;

  final match = _emptyFenceLineRe.firstMatch(beforeOnLine);
  if (match == null) return null;

  // Don't auto-close if this ``` closes an already-open code block.
  if (_countFencesBeforeLine(newValue.text, bounds.start).isOdd) return null;

  // Avoid duplicating a closing fence already on the next non-empty line.
  final afterCurrentLineStart =
      bounds.end < newValue.text.length ? bounds.end + 1 : newValue.text.length;
  for (final line in newValue.text.substring(afterCurrentLineStart).split('\n')) {
    if (line.trim().isEmpty) continue;
    if (_fenceLineRe.hasMatch(line)) return null;
    break;
  }

  final indent = match.group(1) ?? '';
  final inserted = '\n$indent\n$indent```';
  final updated = newValue.text.substring(0, cursor) +
      inserted +
      newValue.text.substring(cursor);
  return TextEditingValue(
    text: updated,
    selection: TextSelection.collapsed(offset: cursor + 1 + indent.length),
  );
}

/// Handles newline continuation for fenced code blocks, ordered lists,
/// bullet lists, task checklists, and blockquotes.
///
/// Returns `null` when no markdown continuation applies.
TextEditingValue? applyMarkdownEnterContinuation(
  String value,
  int selectionStart,
  int selectionEnd,
) {
  if (selectionStart != selectionEnd) return null;
  final cursor = selectionStart.clamp(0, value.length);
  final bounds = _lineBounds(value, cursor);
  final line = value.substring(bounds.start, bounds.end);
  final before = value.substring(bounds.start, cursor);
  final after = value.substring(cursor, bounds.end);

  final insideFence = _countFencesBeforeLine(value, bounds.start).isOdd;

  // Code block opening header (e.g. ``` or ```dart) outside an open fence.
  if (!insideFence) {
    final fenceMatch = _openFenceWithLangRe.firstMatch(before);
    if (fenceMatch != null && after.trim().isEmpty) {
      final indent = fenceMatch.group(1) ?? '';
      final afterLineIdx =
          bounds.end < value.length ? bounds.end + 1 : value.length;
      if (_hasClosingFenceAhead(value, afterLineIdx)) {
        final insert = '\n$indent';
        return TextEditingValue(
          text: value.substring(0, cursor) + insert + value.substring(cursor),
          selection: TextSelection.collapsed(offset: cursor + insert.length),
        );
      }
      final insert = '\n$indent\n$indent```';
      return TextEditingValue(
        text: value.substring(0, cursor) + insert + value.substring(cursor),
        selection: TextSelection.collapsed(offset: cursor + 1 + indent.length),
      );
    }
  }

  // Inside an open code fence: keep plain indentation, never continue lists.
  if (insideFence) {
    final indent = _leadingIndentRe.firstMatch(before)?.group(1) ?? '';
    final insert = '\n$indent';
    return TextEditingValue(
      text: value.substring(0, cursor) + insert + value.substring(cursor),
      selection: TextSelection.collapsed(offset: cursor + insert.length),
    );
  }

  // Task checklist: - [ ] item / * [x] item
  final taskMatch = _taskListRe.firstMatch(line);
  if (taskMatch != null) {
    final indent = taskMatch.group(1) ?? '';
    final bullet = taskMatch.group(2) ?? '-';
    final content = taskMatch.group(3) ?? '';
    final prefixLen = _taskPrefixRe.firstMatch(line)?.group(1)?.length ?? 0;
    final bulletEnd = bounds.start + line.indexOf(bullet) + 1;
    if (cursor >= bounds.start + prefixLen &&
        content.trim().isEmpty &&
        after.trim().isEmpty) {
      return TextEditingValue(
        text: value.substring(0, bounds.start) + value.substring(bounds.end),
        selection: TextSelection.collapsed(offset: bounds.start),
      );
    }
    if (cursor >= bulletEnd) {
      final insert = '\n$indent$bullet [ ] ';
      return TextEditingValue(
        text: value.substring(0, cursor) + insert + value.substring(cursor),
        selection: TextSelection.collapsed(offset: cursor + insert.length),
      );
    }
  }

  // Ordered list: 1. item / 2) item
  final orderedMatch = _orderedListRe.firstMatch(line);
  if (orderedMatch != null) {
    final indent = orderedMatch.group(1) ?? '';
    final numStr = orderedMatch.group(2) ?? '';
    final delim = orderedMatch.group(3) ?? '.';
    final spacing = orderedMatch.group(4) ?? ' ';
    final content = orderedMatch.group(5) ?? '';
    final numVal = int.tryParse(numStr);
    if (numVal != null) {
      final prefixLen =
          indent.length + numStr.length + delim.length + spacing.length;
      if (cursor >= bounds.start + prefixLen &&
          content.trim().isEmpty &&
          after.trim().isEmpty) {
        return TextEditingValue(
          text: value.substring(0, bounds.start) + value.substring(bounds.end),
          selection: TextSelection.collapsed(offset: bounds.start),
        );
      }
      if (cursor >= bounds.start + indent.length + numStr.length + delim.length) {
        final insert = '\n$indent${numVal + 1}$delim ';
        return TextEditingValue(
          text: value.substring(0, cursor) + insert + value.substring(cursor),
          selection: TextSelection.collapsed(offset: cursor + insert.length),
        );
      }
    }
  }

  // Bullet list: - item / * item / + item
  final bulletMatch = _bulletListRe.firstMatch(line);
  if (bulletMatch != null) {
    final indent = bulletMatch.group(1) ?? '';
    final bullet = bulletMatch.group(2) ?? '-';
    final spacing = bulletMatch.group(3) ?? ' ';
    final content = bulletMatch.group(4) ?? '';
    final prefixLen = indent.length + bullet.length + spacing.length;
    if (cursor >= bounds.start + prefixLen &&
        content.trim().isEmpty &&
        after.trim().isEmpty) {
      return TextEditingValue(
        text: value.substring(0, bounds.start) + value.substring(bounds.end),
        selection: TextSelection.collapsed(offset: bounds.start),
      );
    }
    if (cursor >= bounds.start + indent.length + bullet.length) {
      final insert = '\n$indent$bullet ';
      return TextEditingValue(
        text: value.substring(0, cursor) + insert + value.substring(cursor),
        selection: TextSelection.collapsed(offset: cursor + insert.length),
      );
    }
  }

  // Blockquote: > quote / >> nested
  final quoteMatch = _blockquoteRe.firstMatch(line);
  if (quoteMatch != null) {
    final rawPrefix = quoteMatch.group(1) ?? '>';
    final content = quoteMatch.group(2) ?? '';
    final normalizedPrefix =
        rawPrefix.endsWith(' ') || rawPrefix.endsWith('\t')
            ? rawPrefix
            : '$rawPrefix ';
    if (cursor >= bounds.start + rawPrefix.length &&
        content.trim().isEmpty &&
        after.trim().isEmpty) {
      return TextEditingValue(
        text: value.substring(0, bounds.start) + value.substring(bounds.end),
        selection: TextSelection.collapsed(offset: bounds.start),
      );
    }
    if (cursor >= bounds.start + rawPrefix.trimRight().length) {
      final insert = '\n$normalizedPrefix';
      return TextEditingValue(
        text: value.substring(0, cursor) + insert + value.substring(cursor),
        selection: TextSelection.collapsed(offset: cursor + insert.length),
      );
    }
  }

  return null;
}

/// [TextInputFormatter] that automatically expands ``` into balanced code
/// blocks and continues markdown lists, checklists, and quotes on newline.
class MarkdownPromptFormatter extends TextInputFormatter {
  const MarkdownPromptFormatter({required this.enabled});

  final bool enabled;

  @override
  TextEditingValue formatEditUpdate(
    TextEditingValue oldValue,
    TextEditingValue newValue,
  ) {
    if (!enabled) return newValue;
    if (!newValue.selection.isCollapsed) return newValue;

    final autoFence = applyMarkdownAutoFence(oldValue, newValue);
    if (autoFence != null) return autoFence;

    // Handle single newline insertion (covers Android/iOS soft keyboards and
    // desktop Shift+Enter).
    if (newValue.text.length == oldValue.text.length + 1) {
      final cursor = newValue.selection.baseOffset;
      if (cursor >= 1 &&
          cursor <= newValue.text.length &&
          newValue.text[cursor - 1] == '\n') {
        final beforeNl = newValue.text.substring(0, cursor - 1) +
            newValue.text.substring(cursor);
        final cont = applyMarkdownEnterContinuation(
          beforeNl,
          cursor - 1,
          cursor - 1,
        );
        if (cont != null) return cont;
      }
    }

    return newValue;
  }
}
