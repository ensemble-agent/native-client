import 'package:flutter/material.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:ensemble_client/models/ensemble_types.dart';
import 'package:ensemble_client/services/ensemble_api_client.dart';
import 'package:ensemble_client/services/storage_service.dart';
import 'package:ensemble_client/state/app_controller.dart';
import 'package:ensemble_client/theme/ensemble_theme.dart';
import 'package:ensemble_client/widgets/settings_modal.dart';

const _testUser = UserPublic(
  id: 'u1',
  username: 'tester',
  email: 'tester@example.com',
  role: 'user',
  createdAt: 1700000000000,
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('defaultPermissionPolicy persists and applies to new chats', () async {
    SharedPreferences.setMockInitialValues({});
    FlutterSecureStorage.setMockInitialValues({});
    final storage = await StorageService.create();
    final api = EnsembleApiClient(baseUrl: 'http://localhost:3001');
    final ctrl = AppController(storage: storage, apiClient: api);
    addTearDown(ctrl.dispose);

    ctrl.setSessionForTest(user: _testUser, activeConversationId: '');
    expect(ctrl.defaultPermissionPolicy, PermissionPolicy.ask);

    await ctrl.setDefaultPermissionPolicy(PermissionPolicy.autoAll);
    expect(ctrl.defaultPermissionPolicy, PermissionPolicy.autoAll);
    expect(ctrl.permissionPolicy, PermissionPolicy.autoAll);

    // Starting a new chat must preserve the user's persisted default instead of reverting to ask.
    await ctrl.startNewChat();
    expect(ctrl.permissionPolicy, PermissionPolicy.autoAll);

    // Persists across a fresh AppController instance (app restart).
    final reloaded = AppController(storage: storage, apiClient: api);
    addTearDown(reloaded.dispose);
    expect(reloaded.defaultPermissionPolicy, PermissionPolicy.autoAll);
    expect(reloaded.permissionPolicy, PermissionPolicy.autoAll);
  });

  testWidgets('SettingsModal displays Keyboard Shortcuts descriptions and keycaps', (tester) async {
    SharedPreferences.setMockInitialValues({});
    FlutterSecureStorage.setMockInitialValues({});
    final storage = await StorageService.create();
    final api = EnsembleApiClient(baseUrl: 'http://localhost:3001');
    final ctrl = AppController(storage: storage, apiClient: api);
    addTearDown(ctrl.dispose);
    ctrl.setSessionForTest(user: _testUser, activeConversationId: '');

    await tester.pumpWidget(
      MaterialApp(
        theme: buildEnsembleTheme(dark: true),
        home: Scaffold(
          body: Center(
            child: SettingsModal(
              controller: ctrl,
              initialScrollToShortcuts: true,
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('KEYBOARD SHORTCUTS'), findsOneWidget);
    expect(find.text('Search chats'), findsOneWidget);
    expect(find.text('Open the sidebar and jump to chat search'), findsOneWidget);
    expect(find.text('Paste attachment'), findsOneWidget);
    expect(find.text('Keyboard shortcuts'), findsOneWidget);
  });
}
