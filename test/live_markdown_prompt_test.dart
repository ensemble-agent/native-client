import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:ensemble_client/theme/ensemble_theme.dart';
import 'package:ensemble_client/widgets/live_markdown_prompt.dart';
import 'package:ensemble_client/widgets/markdown_renderer.dart';

void main() {
  group('LiveMarkdownPrompt helpers', () {
    test('splitIntoMarkdownBlocks groups fenced code blocks and keeps exact offsets', () {
      const text = '# Title\n\n```dart\nfinal x = 1;\n```\n- item';
      final blocks = splitIntoMarkdownBlocks(text);

      expect(blocks.length, 4);
      expect(blocks[0].text, '# Title');
      expect(blocks[0].isFence, isFalse);
      expect(blocks[1].text, '');
      expect(blocks[2].text, '```dart\nfinal x = 1;\n```');
      expect(blocks[2].isFence, isTrue);
      expect(blocks[3].text, '- item');

      for (final b in blocks) {
        expect(text.substring(b.startOffset, b.endOffset), b.text);
      }
      expect(blockIndexForOffset(blocks, 0), 0);
      expect(blockIndexForOffset(blocks, blocks[2].startOffset + 4), 2);
      expect(blockIndexForOffset(blocks, text.length), 3);
    });

    test('hasMarkdownSyntax detects headings, lists, fences, quotes, and inline formatting', () {
      expect(hasMarkdownSyntax('plain sentence without syntax'), isFalse);
      expect(hasMarkdownSyntax('# Heading'), isTrue);
      expect(hasMarkdownSyntax('- bullet'), isTrue);
      expect(hasMarkdownSyntax('1. ordered'), isTrue);
      expect(hasMarkdownSyntax('> quote'), isTrue);
      expect(hasMarkdownSyntax('```code```'), isTrue);
      expect(hasMarkdownSyntax('some **bold** word'), isTrue);
      expect(hasMarkdownSyntax('some `inline` code'), isTrue);
      expect(hasMarkdownSyntax('[link](https://example.com)'), isTrue);
      expect(hasMarkdownSyntax('some *italic* word'), isTrue);
    });
  });

  group('LiveMarkdownPrompt widget', () {
    testWidgets('uses plain unified TextField for text without markdown syntax', (tester) async {
      final ctrl = TextEditingController(text: 'hello world');
      final focus = FocusNode();
      addTearDown(ctrl.dispose);
      addTearDown(focus.dispose);

      await tester.pumpWidget(
        MaterialApp(
          theme: buildEnsembleTheme(dark: true),
          home: Scaffold(
            body: LiveMarkdownPrompt(
              controller: ctrl,
              focusNode: focus,
              markdownAutoFormatEnabled: true,
              placeholder: 'Ask anything',
              onChanged: (_) {},
              onSubmit: () {},
            ),
          ),
        ),
      );

      expect(find.byType(TextField), findsOneWidget);
      expect(find.byType(MarkdownRenderer), findsNothing);
    });

    testWidgets('renders markdown preview when blurred and splits active block on tap', (tester) async {
      final ctrl = TextEditingController(text: '# Heading\n**bold** line');
      final focus = FocusNode();
      addTearDown(ctrl.dispose);
      addTearDown(focus.dispose);

      await tester.pumpWidget(
        MaterialApp(
          theme: buildEnsembleTheme(dark: true),
          home: Scaffold(
            body: LiveMarkdownPrompt(
              controller: ctrl,
              focusNode: focus,
              markdownAutoFormatEnabled: true,
              placeholder: 'Ask anything',
              onChanged: (_) {},
              onSubmit: () {},
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Blurred: both blocks render as live Markdown previews.
      expect(find.byType(MarkdownRenderer), findsNWidgets(2));
      expect(find.byType(TextField), findsNothing);

      // Tap the second line: active block becomes editable TextField while first stays preview.
      await tester.tap(find.byType(MarkdownRenderer).last);
      await tester.pumpAndSettle();

      expect(find.byType(MarkdownRenderer), findsOneWidget);
      expect(find.byType(TextField), findsOneWidget);
      expect(
        tester.widget<TextField>(find.byType(TextField)).controller?.text,
        '**bold** line',
      );
    });

    testWidgets('supports editing active block and Ctrl/Cmd+A expand to full prompt', (tester) async {
      final ctrl = TextEditingController(text: '# Heading\n**bold**');
      final focus = FocusNode();
      addTearDown(ctrl.dispose);
      addTearDown(focus.dispose);

      String latest = ctrl.text;
      await tester.pumpWidget(
        MaterialApp(
          theme: buildEnsembleTheme(dark: true),
          home: Scaffold(
            body: LiveMarkdownPrompt(
              controller: ctrl,
              focusNode: focus,
              markdownAutoFormatEnabled: true,
              placeholder: 'Ask anything',
              onChanged: (v) => latest = v,
              onSubmit: () {},
            ),
          ),
        ),
      );

      await tester.tap(find.byType(MarkdownRenderer).last);
      await tester.pumpAndSettle();

      await tester.enterText(find.byType(TextField), '**bold** updated');
      await tester.pump();
      expect(latest, '# Heading\n**bold** updated');
      expect(ctrl.text, '# Heading\n**bold** updated');

      // Ctrl+A (Linux/Windows) expands back to unified editor selecting entire prompt.
      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyA);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await tester.pumpAndSettle();

      expect(find.byType(MarkdownRenderer), findsNothing);
      expect(find.byType(TextField), findsOneWidget);
      expect(ctrl.selection.start, 0);
      expect(ctrl.selection.end, ctrl.text.length);
    });
  });
}
