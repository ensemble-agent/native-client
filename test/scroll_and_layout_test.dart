import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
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

List<ChatMessage> _makeMessages(
  String convId,
  int count, {
  String prefix = 'Message',
}) {
  return List<ChatMessage>.generate(count, (i) {
    return ChatMessage(
      id: '${convId}_m$i',
      conversationId: convId,
      userId: 'u1',
      role: i.isEven ? 'user' : 'assistant',
      content: '$prefix $i — detailed test line to ensure realistic height.',
      createdAt: 1700000000000 + i * 1000,
    );
  });
}

void main() {
  setUp(() {
    SmoothWheelScrollTracker.resetForTest();
  });

  group('SmoothScrollController & SmoothWheelScrollScope', () {
    testWidgets('eases mouse wheel ticks, accumulates deltas, and clamps bounds',
        (tester) async {
      final ctrl = SmoothScrollController();
      addTearDown(ctrl.dispose);

      await tester.pumpWidget(
        MaterialApp(
          theme: buildEnsembleTheme(dark: true),
          home: SmoothWheelScrollScope(
            child: Scaffold(
              body: SizedBox(
                width: 400,
                height: 300,
                child: ListView.builder(
                  controller: ctrl,
                  itemCount: 40,
                  itemExtent: 50,
                  itemBuilder: (_, i) => Text('Row $i'),
                ),
              ),
            ),
          ),
        ),
      );

      final center = tester.getCenter(find.byType(ListView));
      await tester.sendEventToBinding(
        PointerScrollEvent(
          position: center,
          kind: PointerDeviceKind.mouse,
          scrollDelta: const Offset(0, 120),
        ),
      );
      await tester.pump();
      // Should start animating smoothly rather than jumping straight to 120px.
      expect(ctrl.offset, lessThan(40.0));
      expect(ctrl.effectivePixels, closeTo(120.0, 0.5));

      await tester.pump(const Duration(milliseconds: 16));
      final afterOneFrame = ctrl.offset;
      expect(afterOneFrame, greaterThan(0.0));
      expect(afterOneFrame, lessThan(120.0));

      // Consecutive tick accumulates onto target offset cleanly.
      await tester.sendEventToBinding(
        PointerScrollEvent(
          position: center,
          kind: PointerDeviceKind.mouse,
          scrollDelta: const Offset(0, 120),
        ),
      );
      expect(ctrl.effectivePixels, closeTo(240.0, 0.5));

      await tester.pumpAndSettle();
      expect(ctrl.offset, closeTo(240.0, 1.0));
      expect(ctrl.activeWheelTarget, isNull);

      // Clamps at upper bound and lower bound.
      await tester.sendEventToBinding(
        PointerScrollEvent(
          position: center,
          kind: PointerDeviceKind.mouse,
          scrollDelta: const Offset(0, -1000),
        ),
      );
      await tester.pumpAndSettle();
      expect(ctrl.offset, closeTo(0.0, 0.5));

      await tester.sendEventToBinding(
        PointerScrollEvent(
          position: center,
          kind: PointerDeviceKind.mouse,
          scrollDelta: const Offset(0, 50000),
        ),
      );
      await tester.pumpAndSettle();
      expect(ctrl.offset, closeTo(ctrl.position.maxScrollExtent, 0.5));
    });

    testWidgets('does not smooth trackpad PointerScrollEvent', (tester) async {
      final ctrl = SmoothScrollController();
      addTearDown(ctrl.dispose);

      await tester.pumpWidget(
        MaterialApp(
          theme: buildEnsembleTheme(dark: true),
          home: SmoothWheelScrollScope(
            child: Scaffold(
              body: SizedBox(
                width: 400,
                height: 300,
                child: ListView.builder(
                  controller: ctrl,
                  itemCount: 40,
                  itemExtent: 50,
                  itemBuilder: (_, i) => Text('Row $i'),
                ),
              ),
            ),
          ),
        ),
      );

      final center = tester.getCenter(find.byType(ListView));
      await tester.sendEventToBinding(
        PointerScrollEvent(
          position: center,
          kind: PointerDeviceKind.trackpad,
          scrollDelta: const Offset(0, 120),
        ),
      );
      await tester.pump();
      expect(ctrl.offset, closeTo(120.0, 0.01));
      expect(ctrl.activeWheelTarget, isNull);
    });

    testWidgets('works cleanly with reverse: true bottom-anchored lists',
        (tester) async {
      final ctrl = SmoothScrollController();
      addTearDown(ctrl.dispose);

      await tester.pumpWidget(
        MaterialApp(
          theme: buildEnsembleTheme(dark: true),
          home: SmoothWheelScrollScope(
            child: Scaffold(
              body: SizedBox(
                width: 400,
                height: 300,
                child: ListView.builder(
                  controller: ctrl,
                  reverse: true,
                  itemCount: 40,
                  itemExtent: 50,
                  itemBuilder: (_, i) => Text('Msg ${39 - i}'),
                ),
              ),
            ),
          ),
        ),
      );

      final center = tester.getCenter(find.byType(ListView));
      // Scrolling UP with mouse wheel (dy < 0) moves away from bottom (0.0).
      await tester.sendEventToBinding(
        PointerScrollEvent(
          position: center,
          kind: PointerDeviceKind.mouse,
          scrollDelta: const Offset(0, -150),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 16));
      expect(ctrl.offset, greaterThan(0.0));
      expect(ctrl.offset, lessThan(150.0));

      await tester.pumpAndSettle();
      expect(ctrl.offset, closeTo(150.0, 1.0));
    });

    testWidgets(
        '30 rapid wheel ticks on lazy variable-height reversed ListView move monotonically without pushback',
        (tester) async {
      final ctrl = SmoothScrollController();
      addTearDown(ctrl.dispose);

      var starts = 0;
      var ends = 0;

      await tester.pumpWidget(
        MaterialApp(
          theme: buildEnsembleTheme(dark: true),
          scrollBehavior: const EnsembleScrollBehavior(),
          home: SmoothWheelScrollScope(
            child: Scaffold(
              body: SizedBox(
                width: 480,
                height: 400,
                child: NotificationListener<ScrollNotification>(
                  onNotification: (n) {
                    if (n is ScrollStartNotification) starts++;
                    if (n is ScrollEndNotification) ends++;
                    return false;
                  },
                  child: ListView.builder(
                    controller: ctrl,
                    reverse: true,
                    itemCount: 100,
                    itemBuilder: (_, i) {
                      final h = i % 5 == 0
                          ? 40.0
                          : (i % 3 == 0 ? 220.0 : 120.0);
                      return SizedBox(height: h, child: Text('Item $i'));
                    },
                  ),
                ),
              ),
            ),
          ),
        ),
      );

      final center = tester.getCenter(find.byType(ListView));
      var prevOffset = ctrl.offset;
      const tickDelta = -80.0; // wheel UP on reverse: true moves +80 per tick
      const tickCount = 30;

      for (var i = 0; i < tickCount; i++) {
        await tester.sendEventToBinding(
          PointerScrollEvent(
            position: center,
            kind: PointerDeviceKind.mouse,
            scrollDelta: const Offset(0, tickDelta),
          ),
        );
        await tester.pump(const Duration(milliseconds: 8));
        expect(
          ctrl.offset,
          greaterThanOrEqualTo(prevOffset - 0.001),
          reason: 'offset regressed backwards at tick $i',
        );
        prevOffset = ctrl.offset;
      }

      // Pump remaining animation frames and verify monotonicity every frame.
      for (var f = 0; f < 40; f++) {
        await tester.pump(const Duration(milliseconds: 16));
        expect(ctrl.offset, greaterThanOrEqualTo(prevOffset - 0.001));
        prevOffset = ctrl.offset;
      }
      await tester.pumpAndSettle();

      expect(ctrl.offset, closeTo(tickCount * 80.0, 2.0));
      expect(starts, 1);
      expect(ends, 1);
    });

    testWidgets(
        'EnsembleHorizontalScroll shows desktop scrollbar, handles vertical wheel, and falls through at edge',
        (tester) async {
      final parentCtrl = SmoothScrollController();
      addTearDown(parentCtrl.dispose);

      await tester.pumpWidget(
        MaterialApp(
          theme: buildEnsembleTheme(dark: true)
              .copyWith(platform: TargetPlatform.linux),
          scrollBehavior: const EnsembleScrollBehavior(),
          home: SmoothWheelScrollScope(
            child: Scaffold(
              body: SizedBox(
                width: 300,
                height: 300,
                child: ListView(
                  controller: parentCtrl,
                  children: [
                    const SizedBox(
                      height: 80,
                      child: EnsembleHorizontalScroll(
                        child: SizedBox(width: 1000, height: 60),
                      ),
                    ),
                    const SizedBox(height: 800),
                  ],
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Horizontal Scrollbar is mounted and interactive for overflowing content.
      final horizontalScrollbar = find.descendant(
        of: find.byType(EnsembleHorizontalScroll),
        matching: find.byType(Scrollbar),
      );
      expect(horizontalScrollbar, findsOneWidget);
      expect(
        tester.widget<Scrollbar>(horizontalScrollbar).interactive,
        isTrue,
      );

      final horizCenter =
          tester.getCenter(find.byType(EnsembleHorizontalScroll));
      // Plain vertical wheel scrolls horizontal container without moving parent.
      await tester.sendEventToBinding(
        PointerScrollEvent(
          position: horizCenter,
          kind: PointerDeviceKind.mouse,
          scrollDelta: const Offset(0, 200),
        ),
      );
      await tester.pumpAndSettle();

      final horizScrollable = tester.state<ScrollableState>(
        find.descendant(
          of: find.byType(EnsembleHorizontalScroll),
          matching: find.byType(Scrollable),
        ),
      );
      expect(horizScrollable.position.pixels, closeTo(200.0, 2.0));
      expect(parentCtrl.offset, closeTo(0.0, 0.5));

      // Scroll all the way to horizontal end, then vertical wheel passes through
      // to parent vertical ListView.
      await tester.sendEventToBinding(
        PointerScrollEvent(
          position: horizCenter,
          kind: PointerDeviceKind.mouse,
          scrollDelta: const Offset(0, 2000),
        ),
      );
      await tester.pumpAndSettle();
      expect(
        horizScrollable.position.pixels,
        closeTo(horizScrollable.position.maxScrollExtent, 1.0),
      );

      await tester.sendEventToBinding(
        PointerScrollEvent(
          position: horizCenter,
          kind: PointerDeviceKind.mouse,
          scrollDelta: const Offset(0, 150),
        ),
      );
      await tester.pumpAndSettle();
      expect(parentCtrl.offset, closeTo(150.0, 2.0));
    });

    testWidgets('MarkdownRenderer wide code block gets desktop horizontal Scrollbar',
        (tester) async {
      final longLine = 'const x = "${'a' * 160}";';
      await tester.pumpWidget(
        MaterialApp(
          theme: buildEnsembleTheme(dark: true)
              .copyWith(platform: TargetPlatform.linux),
          scrollBehavior: const EnsembleScrollBehavior(),
          home: Scaffold(
            body: SizedBox(
              width: 320,
              child: MarkdownRenderer(
                content: '```dart\n$longLine\n```',
                enableSelectionArea: true,
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(
        find.descendant(
          of: find.byType(EnsembleHorizontalScroll),
          matching: find.byType(Scrollbar),
        ),
        findsOneWidget,
      );
    });
  });

  group('WorkspaceScreen empty composer centering & chat switch transitions',
      () {
    Future<AppController> makeController() async {
      SharedPreferences.setMockInitialValues({});
      FlutterSecureStorage.setMockInitialValues({});
      final storage = await StorageService.create();
      final ctrl = AppController(storage: storage);
      ctrl.setSessionForTest(user: _testUser, activeConversationId: '');
      return ctrl;
    }

    for (final sizeCase in const [
      (name: 'desktop', size: Size(1280, 720)),
      (name: 'mobile', size: Size(390, 844)),
      (name: 'short', size: Size(800, 420)),
    ]) {
      testWidgets(
          'centres empty-chat heading, composer, and starter chips on ${sizeCase.name}',
          (tester) async {
        tester.view.physicalSize = sizeCase.size;
        tester.view.devicePixelRatio = 1.0;
        addTearDown(() {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
        });

        final ctrl = await makeController();
        addTearDown(ctrl.dispose);

        await tester.pumpWidget(
          MaterialApp(
            theme: buildEnsembleTheme(dark: true),
            home: WorkspaceScreen(controller: ctrl),
          ),
        );
        await tester.pumpAndSettle();

        final headingRect =
            tester.getRect(find.text('What can I help with?'));
        final composerRect = tester.getRect(find.byType(ComposerBox));
        final chipRect = tester.getRect(find.text('Inspect workspace'));

        // Composer sits below the heading and directly above starter chips
        // (regression had chips detached near bottom and composer at top).
        expect(headingRect.bottom, lessThan(composerRect.top));
        expect(composerRect.top - headingRect.bottom, closeTo(22.0, 4.0));
        expect(chipRect.top - composerRect.bottom, closeTo(16.0, 12.0));

        // Composer center sits near the vertical middle of the viewport.
        final composerCenterY = composerRect.center.dy;
        expect(composerCenterY, greaterThan(sizeCase.size.height * 0.30));
        expect(composerCenterY, lessThan(sizeCase.size.height * 0.68));
      });
    }

    testWidgets(
        'long chat renders bottom-anchored with reveal fade on first frame across new/short/long switches',
        (tester) async {
      tester.view.physicalSize = const Size(1280, 720);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      final ctrl = await makeController();
      addTearDown(ctrl.dispose);

      await tester.pumpWidget(
        MaterialApp(
          theme: buildEnsembleTheme(dark: true),
          home: WorkspaceScreen(controller: ctrl),
        ),
      );
      await tester.pumpAndSettle();

      final longMsgs1 = _makeMessages('long1', 45, prefix: 'LongOne');
      final shortMsgs = _makeMessages('short1', 2, prefix: 'ShortOne');
      final longMsgs2 = _makeMessages('long2', 45, prefix: 'LongTwo');

      // Helper to read the Opacity wrapping the chat message ListView.
      double? messageListOpacity() {
        final listFinder = find.byKey(const ValueKey('chat_message_list'));
        if (listFinder.evaluate().isEmpty) return null;
        final opacityFinder = find.ancestor(
          of: listFinder.first,
          matching: find.byType(Opacity),
        );
        return tester.widget<Opacity>(opacityFinder.first).opacity;
      }

      // 1. New chat -> Long chat 1
      ctrl.setSessionForTest(
        user: _testUser,
        activeConversationId: 'long1',
        messages: longMsgs1,
      );
      // t = 0 immediately after install: opacity must start at 0 (no un-animated flash).
      await tester.pump();
      expect(find.textContaining('LongOne 44'), findsOneWidget);
      expect(find.textContaining('LongOne 0'), findsNothing);
      expect(messageListOpacity(), closeTo(0.0, 0.01));

      // First animated frame (~16ms): bottom message visible, animating in smoothly.
      await tester.pump(const Duration(milliseconds: 16));
      expect(find.textContaining('LongOne 44'), findsOneWidget);
      expect(find.textContaining('LongOne 0'), findsNothing);
      final firstFrameOpacity = messageListOpacity()!;
      expect(firstFrameOpacity, greaterThan(0.0));
      expect(firstFrameOpacity, lessThan(0.5));

      await tester.pumpAndSettle();
      expect(messageListOpacity(), closeTo(1.0, 0.01));
      expect(find.textContaining('LongOne 44'), findsOneWidget);

      // 2. Long chat 1 -> Short chat
      ctrl.setSessionForTest(
        user: _testUser,
        activeConversationId: 'short1',
        messages: shortMsgs,
      );
      await tester.pump();
      expect(messageListOpacity(), closeTo(0.0, 0.01));
      expect(find.textContaining('ShortOne 1'), findsOneWidget);
      await tester.pumpAndSettle();
      expect(messageListOpacity(), closeTo(1.0, 0.01));

      // 3. Short chat -> Long chat 2
      ctrl.setSessionForTest(
        user: _testUser,
        activeConversationId: 'long2',
        messages: longMsgs2,
      );
      await tester.pump();
      expect(messageListOpacity(), closeTo(0.0, 0.01));
      expect(find.textContaining('LongTwo 44'), findsOneWidget);
      expect(find.textContaining('LongTwo 0'), findsNothing);
      await tester.pump(const Duration(milliseconds: 16));
      expect(messageListOpacity()!, lessThan(0.5));

      // 4. Rapid switch mid-transition: Long chat 2 -> New chat -> Short chat -> Long chat 1
      await ctrl.startNewChat();
      await tester.pump(const Duration(milliseconds: 16));
      ctrl.setSessionForTest(
        user: _testUser,
        activeConversationId: 'short1',
        messages: shortMsgs,
      );
      await tester.pump(const Duration(milliseconds: 16));
      ctrl.setSessionForTest(
        user: _testUser,
        activeConversationId: 'long1',
        messages: longMsgs1,
      );
      await tester.pump();
      expect(messageListOpacity(), closeTo(0.0, 0.01));
      expect(find.textContaining('LongOne 44'), findsOneWidget);
      expect(find.textContaining('LongOne 0'), findsNothing);

      await tester.pumpAndSettle();
      expect(messageListOpacity(), closeTo(1.0, 0.01));
      expect(find.textContaining('LongOne 44'), findsOneWidget);

      // 5. Long chat -> New chat returns composer cleanly to center.
      await ctrl.startNewChat();
      await tester.pumpAndSettle();
      final composerRect = tester.getRect(find.byType(ComposerBox));
      expect(composerRect.center.dy, lessThan(500.0));
      expect(find.text('What can I help with?'), findsOneWidget);
    });

    testWidgets(
        'wheel scroll away from bottom yields auto-scroll immediately during streaming',
        (tester) async {
      tester.view.physicalSize = const Size(1280, 720);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      final ctrl = await makeController();
      addTearDown(ctrl.dispose);

      final longMsgs = _makeMessages('stream1', 35, prefix: 'StreamMsg');
      ctrl.setSessionForTest(
        user: _testUser,
        activeConversationId: 'stream1',
        messages: [
          ...longMsgs,
          const ChatMessage(
            id: 'stream1_live',
            conversationId: 'stream1',
            userId: 'u1',
            role: 'assistant',
            content: 'Streaming start...',
            isStreaming: true,
            createdAt: 1700000050000,
          ),
        ],
      );

      await tester.pumpWidget(
        MaterialApp(
          theme: buildEnsembleTheme(dark: true),
          scrollBehavior: const EnsembleScrollBehavior(),
          home: WorkspaceScreen(controller: ctrl),
        ),
      );
      await tester.pumpAndSettle();

      final listFinder = find.byKey(const ValueKey('chat_message_list'));
      final listCenter = tester.getCenter(listFinder);
      final scrollState = tester.state<ScrollableState>(
        find.descendant(of: listFinder, matching: find.byType(Scrollable)),
      );
      expect(
        scrollState.position.maxScrollExtent - scrollState.position.pixels,
        closeTo(0.0, 0.5),
      );

      // Small mouse-wheel UP tick (-45 px): well below the 80 px button threshold,
      // yet auto-scroll must yield immediately AND visible messages must NOT shift
      // as the streaming message grows below the viewport.
      await tester.sendEventToBinding(
        PointerScrollEvent(
          position: listCenter,
          kind: PointerDeviceKind.mouse,
          scrollDelta: const Offset(0, -45),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 16));
      await tester.pumpAndSettle();

      final pixelsAfterUnstick = scrollState.position.pixels;
      final anchorMsgTopBefore =
          tester.getRect(find.textContaining('StreamMsg 34')).top;

      ctrl.handleWsMessageForTest({
        'type': 'turn_delta',
        'conversationId': 'stream1',
        'messageId': 'stream1_live',
        'deltaType': 'text',
        'delta': '\nMore streamed lines\nline 2\nline 3\nline 4\nline 5!',
      });
      await tester.pumpAndSettle();

      expect(scrollState.position.pixels, closeTo(pixelsAfterUnstick, 1.0));
      expect(
        tester.getRect(find.textContaining('StreamMsg 34')).top,
        closeTo(anchorMsgTopBefore, 0.5),
      );
    });
  });
}
