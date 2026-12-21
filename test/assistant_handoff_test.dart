import 'dart:io';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:ensemble_client/models/ensemble_types.dart';
import 'package:ensemble_client/services/ensemble_api_client.dart';
import 'package:ensemble_client/services/storage_service.dart';
import 'package:ensemble_client/state/app_controller.dart';

class _FakeAssistantApiClient extends EnsembleApiClient {
  _FakeAssistantApiClient() : super(baseUrl: 'http://localhost:3001');

  int createCalls = 0;

  @override
  Future<Conversation> createConversation({
    String? modelEntryId,
    PermissionPolicy? permissionPolicy,
    ThinkingLevel? thinkingLevel,
    String? projectId,
    List<String>? mcpServerIds,
    bool reuseEmpty = false,
  }) async {
    createCalls++;
    return const Conversation(
      id: 'c_assist_1',
      userId: 'u1',
      title: 'New chat',
      modelEntryId: 'm1',
      permissionPolicy: PermissionPolicy.ask,
      containerStatus: 'none',
      createdAt: 1,
      updatedAt: 1,
    );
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
  TestWidgetsFlutterBinding.ensureInitialized();

  test('handleAssistantSubmission keeps prompt and screenshot in composer when offline', () async {
    SharedPreferences.setMockInitialValues({});
    FlutterSecureStorage.setMockInitialValues({});
    final storage = await StorageService.create();
    final api = _FakeAssistantApiClient();
    final ctrl = AppController(storage: storage, apiClient: api);
    addTearDown(ctrl.dispose);

    ctrl.setSessionForTest(user: _testUser, activeConversationId: 'c_old');

    final tempDir = await Directory.systemTemp.createTemp('ensemble_assist_test_');
    addTearDown(() async {
      if (await tempDir.exists()) {
        await tempDir.delete(recursive: true);
      }
    });
    final shot = File('${tempDir.path}/screen.png');
    await shot.writeAsBytes(const [137, 80, 78, 71, 13, 10, 26, 10]);

    await ctrl.handleAssistantSubmission(
      requestId: 'req-1',
      prompt: 'What is on this screen?',
      screenshotPath: shot.path,
    );

    // Must switch to a fresh draft, preserve the prompt & screenshot, and avoid
    // creating an empty orphaned conversation when WS isn't connected yet.
    expect(ctrl.activeConversationId, '');
    expect(ctrl.composerInput, 'What is on this screen?');
    expect(ctrl.pendingAttachments, hasLength(1));
    expect(ctrl.pendingAttachments.first.status, 'staged');
    expect(api.createCalls, 0);
  });

  test('handleAssistantSubmission ignores duplicate requestId', () async {
    SharedPreferences.setMockInitialValues({});
    FlutterSecureStorage.setMockInitialValues({});
    final storage = await StorageService.create();
    final api = _FakeAssistantApiClient();
    final ctrl = AppController(storage: storage, apiClient: api);
    addTearDown(ctrl.dispose);

    ctrl.setSessionForTest(user: _testUser, activeConversationId: 'c_old');

    await ctrl.handleAssistantSubmission(
      requestId: 'dup-req',
      prompt: 'First prompt',
    );
    expect(ctrl.composerInput, 'First prompt');

    ctrl.setComposerInput('Edited draft', external: true);
    await ctrl.handleAssistantSubmission(
      requestId: 'dup-req',
      prompt: 'First prompt',
    );
    expect(ctrl.composerInput, 'Edited draft');
  });
}
