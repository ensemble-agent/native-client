import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ensemble_client/widgets/markdown_prompt_formatter.dart';

void main() {
  const enabledFmt = MarkdownPromptFormatter(enabled: true);
  const disabledFmt = MarkdownPromptFormatter(enabled: false);

  TextEditingValue tv(String text, [int? offset]) => TextEditingValue(
        text: text,
        selection: TextSelection.collapsed(offset: offset ?? text.length),
      );

  test('auto-expands triple backticks and respects disabled toggle', () {
    final res = enabledFmt.formatEditUpdate(tv('``'), tv('```'));
    expect(res.text, '```\n\n```');
    expect(res.selection.baseOffset, 4);

    // Disabled returns raw value untouched.
    final off = disabledFmt.formatEditUpdate(tv('``'), tv('```'));
    expect(off.text, '```');
    expect(off.selection.baseOffset, 3);

    // Multi-char paste does not auto-expand.
    final pasted = enabledFmt.formatEditUpdate(tv(''), tv('```'));
    expect(pasted.text, '```');

    // Closing an open fence does not re-expand.
    const open = '```dart\nfinal x = 1;\n``';
    final close = enabledFmt.formatEditUpdate(tv(open), tv('$open`'));
    expect(close.text, '$open`');

    // Already closed right below does not duplicate.
    final existing = enabledFmt.formatEditUpdate(tv('``\n```', 2), tv('```\n```', 3));
    expect(existing.text, '```\n```');
  });

  test('continues ordered lists, bullets, tasks, and quotes on newline and exits on empty item', () {
    // Ordered list
    final ordered = enabledFmt.formatEditUpdate(
      tv('1. First item'),
      tv('1. First item\n'),
    );
    expect(ordered.text, '1. First item\n2. ');
    expect(ordered.selection.baseOffset, ordered.text.length);

    // Exit empty ordered item
    final orderedExit = enabledFmt.formatEditUpdate(
      tv('1. First\n2. '),
      tv('1. First\n2. \n'),
    );
    expect(orderedExit.text, '1. First\n');
    expect(orderedExit.selection.baseOffset, orderedExit.text.length);

    // Bullet list
    final bullet = enabledFmt.formatEditUpdate(
      tv('  - Item A'),
      tv('  - Item A\n'),
    );
    expect(bullet.text, '  - Item A\n  - ');

    // Task checklist resets to unchecked
    final task = enabledFmt.formatEditUpdate(
      tv('- [x] Done'),
      tv('- [x] Done\n'),
    );
    expect(task.text, '- [x] Done\n- [ ] ');

    // Blockquote
    final quote = enabledFmt.formatEditUpdate(
      tv('> quoted'),
      tv('> quoted\n'),
    );
    expect(quote.text, '> quoted\n> ');

    // Exit empty blockquote
    final quoteExit = enabledFmt.formatEditUpdate(tv('> '), tv('> \n'));
    expect(quoteExit.text, '');
  });

  test('handles code fence with language and suppresses list formatting inside code blocks', () {
    final withLang = enabledFmt.formatEditUpdate(tv('```py'), tv('```py\n'));
    expect(withLang.text, '```py\n\n```');
    expect(withLang.selection.baseOffset, 6);

    const inside = '```py\n1. keep literal\n```';
    expect(isCursorInsideCodeFence(inside, 21), isTrue);
    expect(isCursorInsideCodeFence(inside, inside.length), isFalse);

    final insideNl = enabledFmt.formatEditUpdate(
      tv(inside, 21),
      tv('```py\n1. keep literal\n\n```', 22),
    );
    expect(insideNl.text, '```py\n1. keep literal\n\n```');
    expect(insideNl.selection.baseOffset, 22);
  });
}
