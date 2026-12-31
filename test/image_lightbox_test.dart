import 'dart:convert';
import 'dart:typed_data';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ensemble_client/models/ensemble_types.dart';
import 'package:ensemble_client/theme/ensemble_theme.dart';
import 'package:ensemble_client/widgets/composer.dart';
import 'package:ensemble_client/widgets/markdown_renderer.dart';

final Uint8List _tinyPngBytes = base64Decode(
  'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII=',
);

Widget _wrapTheme(Widget child) {
  return MaterialApp(
    theme: buildEnsembleTheme(dark: true),
    home: Scaffold(body: child),
  );
}

void main() {
  testWidgets('markdown embedded image opens the lightbox on tap', (
    tester,
  ) async {
    await tester.pumpWidget(
      _wrapTheme(
        MarkdownRenderer(
          content: '![generated](generated.png)',
          fetchBytes: (_) async => _tinyPngBytes,
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.byType(InteractiveViewer), findsNothing);
    final gesture = tester.widget<GestureDetector>(
      find.ancestor(
        of: find.byType(Image),
        matching: find.byType(GestureDetector),
      ).first,
    );
    expect(gesture.onTap, isNotNull);
    gesture.onTap!();
    await tester.pumpAndSettle();

    expect(find.byType(InteractiveViewer), findsOneWidget);
    expect(find.text('generated.png'), findsOneWidget);
    await tester.tap(find.byTooltip('Close'));
    await tester.pumpAndSettle();
    expect(find.byType(InteractiveViewer), findsNothing);
  });

  testWidgets('composer pending image chip opens the lightbox on tap', (
    tester,
  ) async {
    await tester.pumpWidget(
      _wrapTheme(
        ComposerBox(
          input: '',
          isStreaming: false,
          fileUploadsEnabled: true,
          voiceInputEnabled: false,
          liveVoiceEnabled: false,
          isRecordingVoice: false,
          transcribingVoice: false,
          isLiveCallActive: false,
          pendingAttachments: [
            PendingComposerAttachment(
              localId: 'pending_img_1',
              name: 'upload.png',
              size: _tinyPngBytes.length,
              mimeType: 'image/png',
              status: 'staged',
              bytes: _tinyPngBytes,
            ),
          ],
          permissionPolicy: PermissionPolicy.ask,
          maxPermissionPolicy: PermissionPolicy.ask,
          runtimeState: null,
          contextUsage: null,
          autoCompactEnabled: false,
          hasConversation: true,
          onInputChanged: (_) {},
          onSend: (_, {deliveryMode = 'steer'}) {},
          onCancelTurn: () {},
          onChangePermissionPolicy: (_) {},
          onChangeMode: (_) {},
          onAttachBytes: ({required name, required bytes, mimeType, filePath}) async {},
          onRemoveAttachment: (_) {},
          onCompactContext: () async {},
          onToggleVoiceInput: () {},
          onToggleLiveCall: () {},
        ),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.byType(Image));
    await tester.pumpAndSettle();

    expect(find.byType(InteractiveViewer), findsOneWidget);
    expect(find.text('upload.png'), findsWidgets);
    await tester.tap(find.byTooltip('Close'));
    await tester.pumpAndSettle();
    expect(find.byType(InteractiveViewer), findsNothing);
  });

  testWidgets('image lightbox expands fullscreen and zooms in 25% steps', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(900, 700);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.pumpWidget(
      _wrapTheme(
        MarkdownRenderer(
          content: '![photo](folder/photo.png)',
          fetchBytes: (_) async => _tinyPngBytes,
        ),
      ),
    );
    await tester.pumpAndSettle();

    final gesture = tester.widget<GestureDetector>(
      find.ancestor(
        of: find.byType(Image),
        matching: find.byType(GestureDetector),
      ).first,
    );
    gesture.onTap!();
    await tester.pumpAndSettle();

    // Fullscreen viewer spans the entire viewport.
    final toolbarRect =
        tester.getRect(find.byKey(const ValueKey('image-lightbox-toolbar')));
    expect(toolbarRect.width, closeTo(900, 1.0));
    final viewerRect = tester.getRect(find.byType(InteractiveViewer));
    expect(viewerRect.width, closeTo(900, 1.0));
    expect(viewerRect.bottom, closeTo(700, 1.0));

    // Zoom buttons step cleanly by 25% and clicking readout resets to 100%.
    expect(find.text('100%'), findsOneWidget);
    await tester.tap(find.byTooltip('Zoom in (+)'));
    await tester.pumpAndSettle();
    expect(find.text('125%'), findsOneWidget);

    await tester.tap(find.byTooltip('Zoom out (-)'));
    await tester.pumpAndSettle();
    expect(find.text('100%'), findsOneWidget);

    await tester.tap(find.byTooltip('Zoom out (-)'));
    await tester.pumpAndSettle();
    expect(find.text('75%'), findsOneWidget);

    await tester.tap(find.text('75%'));
    await tester.pumpAndSettle();
    expect(find.text('100%'), findsOneWidget);

    await tester.tap(find.byTooltip('Close'));
    await tester.pumpAndSettle();
    expect(find.byType(InteractiveViewer), findsNothing);
  });
}
