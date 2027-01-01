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

  testWidgets(
      'Artifact selector stays strictly inside mobile viewport bounds with long titles',
      (tester) async {
    const art1 = ArtifactItem(
      id: 'art-1',
      conversationId: 'conv-1',
      userId: 'user-1',
      title: 'Very long artifact title that would previously overflow the mobile screen edge',
      type: 'markdown',
      filePath: 'docs/very-long-file-name-for-mobile-testing.md',
      content: '# First',
      version: 1,
      createdAt: 1000,
      updatedAt: 2000,
    );
    const art2 = ArtifactItem(
      id: 'art-2',
      conversationId: 'conv-1',
      userId: 'user-1',
      title: 'Another extremely verbose artifact name to verify dropdown clamping on phones',
      type: 'code',
      language: 'dart',
      filePath: 'lib/example.dart',
      content: 'void main() {}',
      version: 3,
      createdAt: 1000,
      updatedAt: 3000,
    );

    ArtifactItem? selected;
    String? openedPath;

    await tester.binding.setSurfaceSize(const Size(360, 740));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    await tester.pumpWidget(
      MaterialApp(
        theme: buildEnsembleTheme(dark: true),
        home: Scaffold(
          body: ArtifactViewerPanel(
            artifact: art1,
            artifacts: const [art1, art2],
            onSelectArtifact: (item) => selected = item,
            onRefresh: (_) async {},
            onClose: () {},
            onOpenWorkspaceFile: (path, {line}) => openedPath = path,
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    final trigger = find.byKey(const ValueKey('artifact-switcher-trigger'));
    expect(trigger, findsOneWidget);
    final triggerRect = tester.getRect(trigger);
    expect(triggerRect.left, greaterThanOrEqualTo(0));
    expect(triggerRect.right, lessThanOrEqualTo(360));

    await tester.tap(trigger);
    await tester.pumpAndSettle();

    final optionText = find.text(
      '${art2.title} (v${art2.version})',
    );
    expect(optionText, findsOneWidget);
    final optionRect = tester.getRect(optionText);
    expect(optionRect.left, greaterThanOrEqualTo(0));
    expect(optionRect.right, lessThanOrEqualTo(360));

    await tester.tap(optionText);
    await tester.pumpAndSettle();
    expect(selected?.id, 'art-2');

    // Pressing the file path invokes onOpenWorkspaceFile cleanly.
    await tester.tap(find.text(art1.filePath));
    await tester.pumpAndSettle();
    expect(openedPath, art1.filePath);
    expect(tester.takeException(), isNull);
  });
}
