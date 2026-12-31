import 'package:ensemble_client/models/ensemble_types.dart';
import 'package:ensemble_client/screens/workspace_screen.dart';
import 'package:ensemble_client/services/ensemble_api_client.dart';
import 'package:ensemble_client/services/storage_service.dart';
import 'package:ensemble_client/state/app_controller.dart';
import 'package:ensemble_client/theme/ensemble_theme.dart';
import 'package:ensemble_client/widgets/browser_viewer.dart';
import 'package:ensemble_client/widgets/workspace_panel.dart';
import 'package:flutter/material.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _FakeApiClient extends EnsembleApiClient {
  _FakeApiClient() : super(baseUrl: 'http://localhost:3001');

  @override
  Future<({String path, List<WorkspaceFileEntry> entries})> fetchWorkspaceFiles(
    String conversationId, {
    String path = '.',
  }) async {
    return (path: path, entries: <WorkspaceFileEntry>[]);
  }
}

const _testUser = UserPublic(
  id: 'u1',
  username: 'tester',
  email: 'tester@example.com',
  role: 'user',
  createdAt: 1700000000000,
);

void main() {
  testWidgets(
      'Mobile 3-dots menu always shows Workspace item even without browser or container',
      (tester) async {
    SharedPreferences.setMockInitialValues({});
    FlutterSecureStorage.setMockInitialValues({});
    final storage = await StorageService.create();
    final api = _FakeApiClient();
    final ctrl = AppController(storage: storage, apiClient: api);
    addTearDown(ctrl.dispose);

    ctrl.setSessionForTest(
      user: _testUser,
      activeConversationId: '',
    );

    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });

    await tester.pumpWidget(
      MaterialApp(
        theme: buildEnsembleTheme(dark: true),
        home: WorkspaceScreen(controller: ctrl),
      ),
    );
    await tester.pumpAndSettle();

    // 3-dots menu is always visible even with no active chat/browser/container.
    final menuTrigger = find.byIcon(LucideIcons.ellipsis);
    expect(menuTrigger, findsOneWidget);

    await tester.tap(menuTrigger);
    await tester.pumpAndSettle();
    expect(find.text('Workspace'), findsOneWidget);

    // Dismiss menu by selecting Workspace without an active chat -> toast shown, no crash.
    await tester.tap(find.text('Workspace'));
    await tester.pumpAndSettle();
    expect(find.byType(WorkspacePanel), findsNothing);
    expect(find.text('Start a chat to open Workspace'), findsOneWidget);

    // Activate a conversation -> tapping Workspace opens WorkspacePanel.
    ctrl.handleWsMessageForTest({
      'type': 'conversation_updated',
      'conversation': {
        'id': 'c1',
        'userId': 'u1',
        'title': 'Test chat',
        'modelEntryId': 'm1',
        'permissionPolicy': 'ask',
        'containerStatus': 'none',
        'createdAt': 1,
        'updatedAt': 2,
      },
    });
    ctrl.setSessionForTest(user: _testUser, activeConversationId: 'c1');
    await tester.pumpAndSettle();

    await tester.tap(menuTrigger);
    await tester.pumpAndSettle();
    expect(find.text('Workspace'), findsOneWidget);

    await tester.tap(find.text('Workspace'));
    await tester.pumpAndSettle();
    expect(find.byType(WorkspacePanel), findsOneWidget);

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(seconds: 15));
  });

  testWidgets(
      'BrowserViewerPanel URL bar is full-width and roomy on narrow mobile',
      (tester) async {
    tester.view.physicalSize = const Size(360, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });

    await tester.pumpWidget(
      MaterialApp(
        theme: buildEnsembleTheme(dark: true),
        home: Scaffold(
          body: BrowserViewerPanel(
            conversationId: 'c1',
            state: const BrowserSessionState(
              conversationId: 'c1',
              status: 'running',
              url: 'https://example.com/some/very/long/path',
            ),
            apiClient: _FakeApiClient(),
            onStart: () async {},
            onStop: () async {},
            onClose: () {},
          ),
        ),
      ),
    );
    await tester.pump();

    final urlBar = find.byKey(const ValueKey('browser-url-bar'));
    expect(urlBar, findsOneWidget);

    final size = tester.getSize(urlBar);
    expect(size.width, greaterThanOrEqualTo(330));
    expect(size.height, 40);

    final textField = tester.widget<TextField>(
      find.descendant(of: urlBar, matching: find.byType(TextField)),
    );
    expect(textField.style?.fontSize, 13.5);
    expect(tester.takeException(), isNull);

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(seconds: 15));
  });

  testWidgets(
      'BrowserViewerPanel URL bar stays inline and sized properly on wide desktop',
      (tester) async {
    tester.view.physicalSize = const Size(900, 700);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });

    await tester.pumpWidget(
      MaterialApp(
        theme: buildEnsembleTheme(dark: true),
        home: Scaffold(
          body: BrowserViewerPanel(
            conversationId: 'c1',
            state: const BrowserSessionState(
              conversationId: 'c1',
              status: 'running',
              url: 'https://example.com',
            ),
            apiClient: _FakeApiClient(),
            onStart: () async {},
            onStop: () async {},
            onClose: () {},
          ),
        ),
      ),
    );
    await tester.pump();

    final urlBar = find.byKey(const ValueKey('browser-url-bar'));
    expect(urlBar, findsOneWidget);

    final size = tester.getSize(urlBar);
    expect(size.height, 36);
    expect(size.width, greaterThan(500));

    final textField = tester.widget<TextField>(
      find.descendant(of: urlBar, matching: find.byType(TextField)),
    );
    expect(textField.style?.fontSize, 12.5);
    expect(tester.takeException(), isNull);

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(seconds: 15));
  });
}
