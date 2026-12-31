import 'dart:convert';
import 'package:ensemble_client/models/ensemble_types.dart';
import 'package:ensemble_client/services/storage_service.dart';
import 'package:ensemble_client/state/app_controller.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('cacheModels persists canonical provider group metadata for Android assistant',
      () async {
    SharedPreferences.setMockInitialValues({});
    FlutterSecureStorage.setMockInitialValues({});
    final storage = await StorageService.create();

    await storage.cacheModels(const [
      UserModelOption(
        id: 'llama-4',
        displayName: 'Llama 4',
        iconKey: ModelIconKey.llama,
      ),
      UserModelOption(
        id: 'muse-1',
        displayName: 'Muse Spark',
        iconKey: ModelIconKey.muse,
      ),
      UserModelOption(
        id: 'claude-4',
        displayName: 'Claude Sonnet',
        iconKey: ModelIconKey.claude,
      ),
    ]);

    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString('ensemble.modelsCache');
    expect(raw, isNotNull);
    final decoded = (jsonDecode(raw!) as List).cast<Map<String, dynamic>>();
    expect(decoded, hasLength(3));

    // Llama and Muse share the canonical Meta group (order 70).
    expect(decoded[0]['groupKey'], 'meta');
    expect(decoded[0]['groupLabel'], 'Meta');
    expect(decoded[0]['groupOrder'], 70);
    expect(decoded[1]['groupKey'], 'meta');
    expect(decoded[1]['groupLabel'], 'Meta');
    expect(decoded[1]['groupOrder'], 70);

    // Claude keeps its own group and order.
    expect(decoded[2]['groupKey'], 'claude');
    expect(decoded[2]['groupLabel'], 'Claude');
    expect(decoded[2]['groupOrder'], 30);

    // getCachedModels still round-trips cleanly.
    final cached = storage.getCachedModels();
    expect(cached.map((m) => m.id), ['llama-4', 'muse-1', 'claude-4']);
  });

  test('setDefaultModelId mirrors default model to assistantDefaultModelId',
      () async {
    SharedPreferences.setMockInitialValues({});
    FlutterSecureStorage.setMockInitialValues({});
    final storage = await StorageService.create();
    final ctrl = AppController(storage: storage);
    addTearDown(ctrl.dispose);

    ctrl.setSessionForTest(
      user: const UserPublic(
        id: 'u1',
        username: 'tester',
        email: 'tester@example.com',
        role: 'user',
        createdAt: 1,
      ),
      activeConversationId: '',
    );

    await ctrl.setDefaultModelId('claude-4');
    expect(ctrl.defaultModelId, 'claude-4');
    expect(storage.getAssistantDefaultModelId(), 'claude-4');

    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getString('ensemble.assistantDefaultModelId'), 'claude-4');

    await ctrl.setDefaultModelId(null);
    expect(ctrl.defaultModelId, isNull);
    expect(storage.getAssistantDefaultModelId(), isNull);
    expect(prefs.getString('ensemble.assistantDefaultModelId'), isNull);
  });
}
