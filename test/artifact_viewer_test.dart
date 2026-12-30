import 'package:ensemble_client/models/ensemble_types.dart';
import 'package:ensemble_client/theme/ensemble_theme.dart';
import 'package:ensemble_client/widgets/artifact_viewer.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets(
      'ArtifactViewerPanel renders rounded-square Preview/Code switcher and toggles modes',
      (tester) async {
    const artifact = ArtifactItem(
      id: 'art-1',
      conversationId: 'conv-1',
      userId: 'user-1',
      title: 'Readme Notes',
      type: 'markdown',
      filePath: 'docs/README.md',
      content: '# Hello\n\nSome **bold** text.',
      version: 2,
      createdAt: 1000,
      updatedAt: 2000,
    );

    await tester.pumpWidget(
      MaterialApp(
        theme: buildEnsembleTheme(dark: true),
        home: Scaffold(
          body: ArtifactViewerPanel(
            artifact: artifact,
            artifacts: const [artifact],
            onSelectArtifact: (_) {},
            onRefresh: (_) async {},
            onClose: () {},
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('Preview'), findsOneWidget);
    expect(find.text('Code'), findsOneWidget);
    expect(find.text('v2'), findsOneWidget);

    // Switcher uses Material-free custom rounded-square segmented control, not SegmentedButton.
    expect(find.byType(SegmentedButton<bool>), findsNothing);

    await tester.tap(find.text('Code'));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);

    await tester.tap(find.text('Preview'));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  });
}
