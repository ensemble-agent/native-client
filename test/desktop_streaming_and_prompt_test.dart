import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:ensemble_client/models/ensemble_types.dart';
import 'package:ensemble_client/screens/workspace_screen.dart';
import 'package:ensemble_client/services/storage_service.dart';
import 'package:ensemble_client/state/app_controller.dart';
import 'package:ensemble_client/theme/ensemble_theme.dart';
import 'package:ensemble_client/widgets/composer.dart';
import 'package:ensemble_client/widgets/markdown_renderer.dart';
import 'package:ensemble_client/widgets/smooth_scroll.dart';

const _testUser = UserPublic(
  id: 'u1',
  username: 'tester',
  email: 'tester@example.com',
  role: 'user',
  createdAt: 1700000000000,
);

Future<AppController> _makeController() async {
  SharedPreferences.setMockInitialValues({});
  FlutterSecureStorage.setMockInitialValues({});
  final storage = await StorageService.create();
  final ctrl = AppController(storage: storage);
  ctrl.setSessionForTest(user: _testUser, activeConversationId: '');
  return ctrl;
}

List<ChatMessage> _makeMessages(String convId, int count) {
  return List<ChatMessage>.generate(count, (i) {
    return ChatMessage(
      id: '${convId}_m$i',
      conversationId: convId,
      userId: 'u1',
      role: i.isEven ? 'user' : 'assistant',
      content: 'History message $i — line to give realistic vertical height.',
      createdAt: 1700000000000 + i * 1000,
    );
  });
}

void main() {
  setUp(() {
    SmoothWheelScrollTracker.resetForTest();
  });

  group('splitStableMarkdownPrefix streaming safety', () {
    final prefix = List.filled(
      6,
      'Completed paragraph with plenty of characters to cross the prefix threshold safely.',
    ).join('\n\n');

    test('does not split inside \$\$ display math block with blank lines', () {
      final md = '$prefix\n\n\$\$\na = b\n\nc = d\n\$\$';
      final split = splitStableMarkdownPrefix(md);
      expect(split.tail, contains(r'a = b'));
      expect(split.tail, contains(r'c = d'));
      expect(split.stablePrefix + split.tail, md);
    });

    test('does not split inside \\[ ... \\] display math block with blank lines', () {
      final md = '$prefix\n\n\\[\nx + y = 1\n\nz = 2\n\\]';
      final split = splitStableMarkdownPrefix(md);
      expect(split.tail, contains('x + y = 1'));
      expect(split.tail, contains('z = 2'));
      expect(split.stablePrefix + split.tail, md);
    });

    test('does not split inside loose or 2-space indented list', () {
      final md = '$prefix\n\n1. First item\n\n  nested continuation paragraph\n\n2. Second item';
      final split = splitStableMarkdownPrefix(md);
      expect(split.tail, contains('1. First item'));
      expect(split.tail, contains('2. Second item'));
      expect(split.stablePrefix + split.tail, md);
    });

    test('does not split inside HTML container block or comment', () {
      final detailsMd = '$prefix\n\n<details>\n<summary>Info</summary>\n\nHidden body text\n</details>';
      final detailsSplit = splitStableMarkdownPrefix(detailsMd);
      expect(detailsSplit.tail, contains('<details>'));
      expect(detailsSplit.tail, contains('Hidden body text'));
      expect(detailsSplit.stablePrefix + detailsSplit.tail, detailsMd);

      final commentMd = '$prefix\n\n<!-- start\n\nstill inside comment -->';
      final commentSplit = splitStableMarkdownPrefix(commentMd);
      expect(commentSplit.tail, contains('<!-- start'));
      expect(commentSplit.stablePrefix + commentSplit.tail, commentMd);
    });
  });

  group('Desktop streaming follow-bottom and unstick', () {
    testWidgets('sticks to bottom even when streaming jumps by > 250px in one batch',
        (tester) async {
      tester.view.physicalSize = const Size(1280, 720);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      final ctrl = await _makeController();
      addTearDown(ctrl.dispose);

      ctrl.setSessionForTest(
        user: _testUser,
        activeConversationId: 'stick1',
        messages: [
          ..._makeMessages('stick1', 30),
          const ChatMessage(
            id: 'stick1_live',
            conversationId: 'stick1',
            userId: 'u1',
            role: 'assistant',
            content: 'Starting...',
            isStreaming: true,
            createdAt: 1700000050000,
          ),
        ],
      );

      await tester.pumpWidget(
        MaterialApp(
          theme: buildEnsembleTheme(dark: true),
          scrollBehavior: const EnsembleScrollBehavior(),
          home: SmoothWheelScrollScope(
            child: WorkspaceScreen(controller: ctrl),
          ),
        ),
      );
      await tester.pumpAndSettle();

      final listFinder = find.byKey(const ValueKey('chat_message_list'));
      final scrollState = tester.state<ScrollableState>(
        find.descendant(of: listFinder, matching: find.byType(Scrollable)),
      );
      expect(
        scrollState.position.maxScrollExtent - scrollState.position.pixels,
        closeTo(0.0, 0.5),
      );

      final bigChunk = List.generate(22, (i) => '\nStreamed line number $i').join();
      ctrl.handleWsMessageForTest({
        'type': 'turn_delta',
        'conversationId': 'stick1',
        'messageId': 'stick1_live',
        'deltaType': 'text',
        'delta': bigChunk,
      });
      await tester.pumpAndSettle();

      expect(
        scrollState.position.maxScrollExtent - scrollState.position.pixels,
        closeTo(0.0, 1.0),
      );

      // Now scroll up via trackpad event and verify unstick holds across another big chunk.
      final listCenter = tester.getCenter(listFinder);
      await tester.sendEventToBinding(
        PointerScrollEvent(
          position: listCenter,
          kind: PointerDeviceKind.trackpad,
          scrollDelta: const Offset(0, -120),
        ),
      );
      await tester.pumpAndSettle();
      final stuckPixels = scrollState.position.pixels;

      ctrl.handleWsMessageForTest({
        'type': 'turn_delta',
        'conversationId': 'stick1',
        'messageId': 'stick1_live',
        'deltaType': 'text',
        'delta': bigChunk,
      });
      await tester.pumpAndSettle();

      expect(scrollState.position.pixels, closeTo(stuckPixels, 1.0));
    });
  });

  group('Prompt height, auto-scroll, and maximize button', () {
    testWidgets('expands taller than 192px on desktop and auto-scrolls on Shift+Enter',
        (tester) async {
      tester.view.physicalSize = const Size(1280, 900);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      final ctrl = await _makeController();
      addTearDown(ctrl.dispose);

      await tester.pumpWidget(
        MaterialApp(
          theme: buildEnsembleTheme(dark: true),
          scrollBehavior: const EnsembleScrollBehavior(),
          home: SmoothWheelScrollScope(
            child: WorkspaceScreen(controller: ctrl),
          ),
        ),
      );
      await tester.pumpAndSettle();

      final fieldFinder = find.byType(TextField).first;
      await tester.tap(fieldFinder);
      await tester.pump();

      // Enter 25 lines so content exceeds both old 192px cap and new 378px cap.
      final longText = List.generate(25, (i) => 'Line ${i + 1}').join('\n');
      await tester.enterText(fieldFinder, longText);
      await tester.pumpAndSettle();

      final fieldRect = tester.getRect(fieldFinder);
      expect(fieldRect.height, greaterThan(220.0));

      // Verify scrolling follows Enter/Shift+Enter at bottom.
      final scrollableState = tester.state<ScrollableState>(
        find.descendant(of: fieldFinder, matching: find.byType(Scrollable)),
      );
      await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
      await tester.pumpAndSettle();

      expect(
        scrollableState.position.maxScrollExtent - scrollableState.position.pixels,
        closeTo(0.0, 2.0),
      );
    });

    testWidgets('maximize button expands prompt full screen, Escape restores, preserves text',
        (tester) async {
      tester.view.physicalSize = const Size(1280, 800);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      final ctrl = await _makeController();
      addTearDown(ctrl.dispose);

      await tester.pumpWidget(
        MaterialApp(
          theme: buildEnsembleTheme(dark: true),
          scrollBehavior: const EnsembleScrollBehavior(),
          home: SmoothWheelScrollScope(
            child: WorkspaceScreen(controller: ctrl),
          ),
        ),
      );
      await tester.pumpAndSettle();

      final fieldFinder = find.byType(TextField).first;
      await tester.tap(fieldFinder);
      await tester.enterText(fieldFinder, 'My long draft prompt');
      await tester.pumpAndSettle();

      final normalHeight = tester.getRect(find.byType(ComposerBox)).height;
      final normalWidth = tester.getRect(find.byType(ComposerBox)).width;
      final maxBtn = find.byKey(const ValueKey('composer-maximize-button'));
      expect(maxBtn, findsOneWidget);

      await tester.tap(maxBtn);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 32));

      final midRect = tester.getRect(find.byType(ComposerBox));
      expect(midRect.height, greaterThan(normalHeight));
      expect(midRect.width, greaterThan(normalWidth));

      await tester.pumpAndSettle();

      final expandedHeight = tester.getRect(find.byType(ComposerBox)).height;
      final expandedWidth = tester.getRect(find.byType(ComposerBox)).width;
      expect(expandedHeight, greaterThan(normalHeight + 350.0));
      expect(expandedHeight, greaterThan(midRect.height));
      expect(expandedWidth, greaterThan(midRect.width));
      expect(
        tester.widget<TextField>(fieldFinder).controller?.text,
        'My long draft prompt',
      );

      // Escape collapses back to normal size while preserving text.
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();

      final restoredHeight = tester.getRect(find.byType(ComposerBox)).height;
      expect(restoredHeight, closeTo(normalHeight, 4.0));
      expect(
        tester.widget<TextField>(fieldFinder).controller?.text,
        'My long draft prompt',
      );
    });

    testWidgets(
        'editing a visible user message never jumps under the prompt bar or scrolls when already in view',
        (tester) async {
      tester.view.physicalSize = const Size(1280, 720);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      final ctrl = await _makeController();
      addTearDown(ctrl.dispose);

      final msgs = List.generate(
        20,
        (i) => ChatMessage(
          id: 'edit_m$i',
          conversationId: 'edit_c1',
          userId: 'u1',
          role: i.isEven ? 'user' : 'assistant',
          content: i == 18
              ? 'Line 1\nLine 2\nLine 3\nLine 4\nLine 5\nLine 6'
              : 'Msg $i body text',
          createdAt: 1700000000000 + i * 1000,
        ),
      );
      ctrl.setSessionForTest(
        user: _testUser,
        activeConversationId: 'edit_c1',
        messages: msgs,
      );

      await tester.pumpWidget(
        MaterialApp(
          theme: buildEnsembleTheme(dark: true),
          scrollBehavior: const EnsembleScrollBehavior(),
          home: SmoothWheelScrollScope(
            child: WorkspaceScreen(controller: ctrl),
          ),
        ),
      );
      await tester.pumpAndSettle();

      final listFinder = find.byKey(const ValueKey('chat_message_list'));
      final scrollState = tester.state<ScrollableState>(
        find.descendant(of: listFinder, matching: find.byType(Scrollable)),
      );
      final composerTop = tester.getRect(find.byType(ComposerBox)).top;

      final m18 = find.byKey(const ValueKey('edit_m18'));
      await tester.tap(
        find.descendant(of: m18, matching: find.byTooltip('Edit message')),
      );
      await tester.pumpAndSettle();

      final field = find.byKey(const ValueKey('message-edit-field'));
      final box = find.byKey(const ValueKey('message-edit-box'));
      // Edit box must stay strictly above the prompt bar.
      expect(tester.getRect(field).bottom, lessThanOrEqualTo(composerTop));
      expect(tester.getRect(box).bottom, lessThanOrEqualTo(composerTop));

      // Scroll slightly so the edit box is fully in view, then type: must NOT scroll.
      final inViewPixels = scrollState.position.pixels;
      await tester.enterText(
        field,
        'Line 1\nLine 2\nLine 3\nLine 4\nLine 5\nLine 6!',
      );
      await tester.pumpAndSettle();
      expect(scrollState.position.pixels, closeTo(inViewPixels, 0.5));
      expect(tester.getRect(field).bottom, lessThanOrEqualTo(composerTop));

      // Now edit the bottom-most user message (n20): must also stay above composer.
      final msgs2 = List.generate(
        21,
        (i) => ChatMessage(
          id: 'edit_n$i',
          conversationId: 'edit_c2',
          userId: 'u1',
          role: i.isEven ? 'user' : 'assistant',
          content: i == 20 ? 'Bottom user message to edit' : 'Msg $i body text',
          createdAt: 1700000000000 + i * 1000,
        ),
      );
      ctrl.setSessionForTest(
        user: _testUser,
        activeConversationId: 'edit_c2',
        messages: msgs2,
      );
      await tester.pumpAndSettle();

      final n20 = find.byKey(const ValueKey('edit_n20'));
      await tester.tap(
        find.descendant(of: n20, matching: find.byTooltip('Edit message')),
      );
      await tester.pumpAndSettle();
      final field2 = find.byKey(const ValueKey('message-edit-field'));
      await tester.enterText(
        field2,
        'Bottom user message\nline 2\nline 3\nline 4',
      );
      await tester.pumpAndSettle();
      expect(tester.getRect(field2).bottom, lessThanOrEqualTo(composerTop));
    });
  });
}
