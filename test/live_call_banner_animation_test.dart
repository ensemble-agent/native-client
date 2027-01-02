import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ensemble_client/models/ensemble_types.dart';
import 'package:ensemble_client/theme/ensemble_theme.dart';
import 'package:ensemble_client/widgets/live_call_banner.dart';

void main() {
  testWidgets('AnimatedLiveCallBanner animates smoothly in and out on start/end',
      (tester) async {
    final notifier = ValueNotifier<LiveVoiceState?>(null);
    addTearDown(notifier.dispose);

    await tester.pumpWidget(
      MaterialApp(
        theme: buildEnsembleTheme(dark: true),
        home: Scaffold(
          body: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              ValueListenableBuilder<LiveVoiceState?>(
                valueListenable: notifier,
                builder: (_, st, _) => AnimatedLiveCallBanner(
                  state: st,
                  onToggleMute: () {},
                  onInterrupt: () {},
                  onEndCall: () => notifier.value = null,
                ),
              ),
              const SizedBox(height: 48, child: Text('PromptBar')),
            ],
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.byType(LiveCallBanner), findsNothing);
    final closedPromptTop = tester.getRect(find.text('PromptBar')).top;

    // Start call: banner enters smoothly without instantly jumping full height.
    notifier.value = const LiveVoiceState(
      conversationId: 'c1',
      status: 'listening',
      liveModel: 'gemini-live',
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 32));
    expect(find.byType(LiveCallBanner), findsOneWidget);
    final midEnterPromptTop = tester.getRect(find.text('PromptBar')).top;

    await tester.pumpAndSettle();
    final openPromptTop = tester.getRect(find.text('PromptBar')).top;
    expect(openPromptTop, greaterThan(closedPromptTop));
    expect(midEnterPromptTop, greaterThan(closedPromptTop));
    expect(midEnterPromptTop, lessThan(openPromptTop));

    // End call: banner stays mounted while collapsing smoothly instead of vanishing.
    notifier.value = null;
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 32));
    expect(find.byType(LiveCallBanner), findsOneWidget);
    final midExitPromptTop = tester.getRect(find.text('PromptBar')).top;
    expect(midExitPromptTop, greaterThan(closedPromptTop));
    expect(midExitPromptTop, lessThan(openPromptTop));

    await tester.pumpAndSettle();
    expect(find.byType(LiveCallBanner), findsNothing);
    expect(tester.getRect(find.text('PromptBar')).top, closeTo(closedPromptTop, 0.5));
  });
}
