import 'dart:typed_data';
import 'package:ensemble_client/models/ensemble_types.dart';
import 'package:ensemble_client/theme/ensemble_theme.dart';
import 'package:ensemble_client/widgets/message_item.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets(
      'Collapsed Work section fits exactly the last 3 tool calls with no 4th row peeking',
      (tester) async {
    final tools = [
      for (var i = 1; i <= 5; i++)
        ToolCallItem(
          toolCallId: 'tc-$i',
          title: 'Tool call $i',
          kind: 'execute',
          status: 'completed',
        ),
    ];
    final message = ChatMessage(
      id: 'm1',
      conversationId: 'c1',
      userId: 'u1',
      role: 'assistant',
      content: 'Done.',
      createdAt: 1000,
      toolCalls: tools,
      blocks: [
        for (var i = 1; i <= 5; i++)
          MessageBlock(id: 'b-$i', type: 'tool_call', toolCallId: 'tc-$i'),
        const MessageBlock(id: 'b-text', type: 'text', text: 'Done.'),
      ],
    );

    await tester.pumpWidget(
      MaterialApp(
        theme: buildEnsembleTheme(dark: true),
        home: Scaffold(
          body: SingleChildScrollView(
            padding: const EdgeInsets.all(16),
            child: MessageItemView(
              message: message,
              modelIcon: ModelIconKey.spark,
              artifacts: const [],
              activeArtifactId: null,
              tasksEnabled: false,
              resolveDownloadUrl: (_, path) => path,
              fetchBytes: (_) async => Uint8List(0),
              onOpenArtifact: (_) {},
              onResolvePermission: (_, {optionId, cancelled = false}) {},
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    final scrollView = find.descendant(
      of: find.byType(MessageItemView),
      matching: find.byType(SingleChildScrollView),
    );
    final viewportRect = tester.getRect(scrollView);

    // Measure the last 3 visible tool call cards.
    final tc3Rect = tester.getRect(find.text('Tool call 3'));
    final tc2Rect = tester.getRect(find.text('Tool call 2'));
    final tc5Rect = tester.getRect(find.text('Tool call 5'));

    // The 3rd, 4th, and 5th tool calls sit inside the viewport.
    expect(tc3Rect.top, greaterThanOrEqualTo(viewportRect.top));
    expect(tc5Rect.bottom, lessThanOrEqualTo(viewportRect.bottom));
    // The 2nd tool call (above the last 3) must NOT peek into the collapsed viewport.
    expect(tc2Rect.bottom, lessThan(viewportRect.top));
    expect(tester.takeException(), isNull);
  });
}
