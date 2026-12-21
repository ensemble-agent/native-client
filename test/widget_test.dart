import 'dart:async';
import 'dart:math';
import 'dart:typed_data';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:ensemble_client/main.dart';
import 'package:ensemble_client/models/ensemble_types.dart';
import 'package:ensemble_client/screens/workspace_screen.dart';
import 'package:ensemble_client/services/ensemble_api_client.dart';
import 'package:ensemble_client/services/storage_service.dart';
import 'package:ensemble_client/state/app_controller.dart';
import 'package:ensemble_client/state/streaming_update_batcher.dart';
import 'package:ensemble_client/theme/ensemble_theme.dart';
import 'package:ensemble_client/widgets/composer.dart';
import 'package:ensemble_client/widgets/markdown_renderer.dart';
import 'package:ensemble_client/widgets/message_item.dart';
import 'package:ensemble_client/widgets/model_picker.dart';
import 'package:ensemble_client/widgets/share_dialog.dart';
import 'package:ensemble_client/widgets/sidebar.dart';
import 'package:ensemble_client/widgets/spring_animations.dart';
import 'package:ensemble_client/widgets/workspace_panel.dart';

void main() {
  test('normalizeLatexDelimiters converts block and inline math outside code', () {
    const input = r'''
Here is inline \(a^2 + b^2 = c^2\) and block:
\[\int_0^1 x^2\,dx = \frac{1}{3}\]
```tex
\[keep this untouched\]
```
''';
    final out = normalizeLatexDelimiters(input);
    expect(out, contains(r'$a^2 + b^2 = c^2$'));
    expect(out, contains(r'$$' '\n' r'\int_0^1 x^2\,dx = \frac{1}{3}' '\n' r'$$'));
    expect(out, contains(r'\[keep this untouched\]'));
  });

  test('groupModelsByProvider groups and orders models cleanly', () {
    const models = [
      UserModelOption(
        id: 'm1',
        displayName: 'Claude 4 Sonnet',
        iconKey: ModelIconKey.claude,
      ),
      UserModelOption(
        id: 'm2',
        displayName: 'Gemini 2.5 Pro',
        iconKey: ModelIconKey.gemini,
      ),
      UserModelOption(
        id: 'm3',
        displayName: 'GPT-5',
        iconKey: ModelIconKey.openai,
      ),
    ];
    final groups = groupModelsByProvider(models);
    expect(groups.length, 3);
    expect(groups.first.key, 'gemini');
    expect(groups[1].key, 'openai');
    expect(groups[2].key, 'claude');
  });

  test('EnsembleApiClient normalizes server URLs', () {
    expect(
      EnsembleApiClient.normalizeBaseUrl('ensemble.local:3001/'),
      'https://ensemble.local:3001',
    );
    expect(
      EnsembleApiClient.normalizeBaseUrl('http://10.0.0.5:3001///'),
      'http://10.0.0.5:3001',
    );
  });

  test('permission clamping, mode visibility, and policy derivation match web contract', () {
    expect(
      clampPermissionPolicy(PermissionPolicy.autoAll, PermissionPolicy.autoRead),
      PermissionPolicy.autoRead,
    );
    expect(
      clampPermissionPolicy(PermissionPolicy.ask, PermissionPolicy.autoAll),
      PermissionPolicy.ask,
    );
    expect(
      derivePermissionPolicyForMode('bypassPermissions', PermissionPolicy.ask),
      PermissionPolicy.autoAll,
    );
    expect(
      derivePermissionPolicyForMode('auto', PermissionPolicy.autoAll),
      PermissionPolicy.ask,
    );
    expect(
      derivePermissionPolicyForMode('auto-approve', PermissionPolicy.autoAll),
      PermissionPolicy.ask,
    );
    expect(
      derivePermissionPolicyForMode('default', PermissionPolicy.autoRead),
      PermissionPolicy.autoRead,
    );
    expect(
      derivePermissionPolicyForMode('plan', PermissionPolicy.ask),
      PermissionPolicy.autoRead,
    );

    const antigravityModes = [
      AcpModeOption(id: 'default', name: 'Default'),
      AcpModeOption(id: 'accept-edits', name: 'Accept edits'),
      AcpModeOption(id: 'auto', name: 'Auto'),
      AcpModeOption(id: 'plan', name: 'Plan'),
    ];
    const claudeModes = [
      AcpModeOption(id: 'default', name: 'Default'),
      AcpModeOption(id: 'acceptEdits', name: 'Accept Edits'),
      AcpModeOption(id: 'bypassPermissions', name: 'Bypass Permissions'),
    ];
    const codexModes = [
      AcpModeOption(id: 'read-only', name: 'Read Only'),
      AcpModeOption(id: 'auto', name: 'Auto'),
      AcpModeOption(id: 'agent-full-access', name: 'Full Access'),
    ];

    expect(hasFullAutoPermissionMode(null), isFalse);
    expect(hasFullAutoPermissionMode(const []), isFalse);
    expect(hasFullAutoPermissionMode(antigravityModes), isFalse);
    expect(hasFullAutoPermissionMode(claudeModes), isTrue);
    expect(hasFullAutoPermissionMode(codexModes), isTrue);

    expect(
      shouldShowPermissionPolicyControl(null, null, PermissionPolicy.ask),
      isTrue,
    );
    expect(
      shouldShowPermissionPolicyControl(
        antigravityModes,
        'auto',
        PermissionPolicy.ask,
      ),
      isTrue,
    );
    expect(
      shouldShowPermissionPolicyControl(
        antigravityModes,
        'auto',
        PermissionPolicy.autoAll,
      ),
      isTrue,
    );
    expect(
      shouldShowPermissionPolicyControl(
        claudeModes,
        'default',
        PermissionPolicy.ask,
      ),
      isFalse,
    );
    expect(
      shouldShowPermissionPolicyControl(
        claudeModes,
        'bypassPermissions',
        PermissionPolicy.autoAll,
      ),
      isFalse,
    );
    expect(
      shouldShowPermissionPolicyControl(
        claudeModes,
        '',
        PermissionPolicy.ask,
      ),
      isTrue,
    );
    expect(
      shouldShowPermissionPolicyControl(
        codexModes,
        'agent-full-access',
        PermissionPolicy.ask,
      ),
      isTrue,
    );
    expect(
      shouldShowPermissionPolicyControl(
        claudeModes,
        'default',
        PermissionPolicy.autoAll,
      ),
      isTrue,
    );
  });

  test('AppController reconciles and rolls back permissionPolicy on patchConversation', () async {
    SharedPreferences.setMockInitialValues({});
    FlutterSecureStorage.setMockInitialValues({});
    final storage = await StorageService.create();
    final fakeApi = _FakePatchApiClient();
    final ctrl = AppController(storage: storage, apiClient: fakeApi);
    addTearDown(ctrl.dispose);

    ctrl.setSessionForTest(
      user: const UserPublic(
        id: 'u1',
        username: 'tester',
        email: 'tester@example.com',
        role: 'user',
        createdAt: 1700000000000,
      ),
      activeConversationId: 'c1',
    );
    ctrl.handleWsMessageForTest({
      'type': 'conversation_updated',
      'conversation': {
        'id': 'c1',
        'userId': 'u1',
        'title': 'Antigravity chat',
        'modelEntryId': 'm1',
        'permissionPolicy': 'ask',
        'containerStatus': 'none',
        'createdAt': 1,
        'updatedAt': 1,
      },
    });
    expect(ctrl.permissionPolicy, PermissionPolicy.ask);

    // Server returns a different stored policy (e.g. clamped to ask): UI must match server.
    fakeApi.nextResult = const Conversation(
      id: 'c1',
      userId: 'u1',
      title: 'Antigravity chat',
      modelEntryId: 'm1',
      permissionPolicy: PermissionPolicy.ask,
      containerStatus: 'none',
      createdAt: 1,
      updatedAt: 2,
    );
    await ctrl.setPermissionPolicy(PermissionPolicy.autoAll);
    expect(fakeApi.lastPatchedPolicy, PermissionPolicy.autoAll);
    expect(ctrl.permissionPolicy, PermissionPolicy.ask);

    // Server accepts auto-all: local policy matches auto-all.
    fakeApi.nextResult = const Conversation(
      id: 'c1',
      userId: 'u1',
      title: 'Antigravity chat',
      modelEntryId: 'm1',
      permissionPolicy: PermissionPolicy.autoAll,
      containerStatus: 'none',
      createdAt: 1,
      updatedAt: 3,
    );
    await ctrl.setPermissionPolicy(PermissionPolicy.autoAll);
    expect(ctrl.permissionPolicy, PermissionPolicy.autoAll);

    // Patch fails: local policy rolls back to previous stored conversation policy.
    fakeApi.shouldThrow = true;
    await ctrl.setPermissionPolicy(PermissionPolicy.autoRead);
    expect(ctrl.permissionPolicy, PermissionPolicy.autoAll);

    // Model switch patch fails: local policy rolls back to previous stored policy.
    await ctrl.selectModel(
      const UserModelOption(
        id: 'm2',
        displayName: 'Safe Model',
        iconKey: ModelIconKey.claude,
        defaultPermissionPolicy: PermissionPolicy.ask,
      ),
    );
    expect(ctrl.permissionPolicy, PermissionPolicy.autoAll);

    // Model switch succeeds with server-clamped policy: reconciles to server response.
    fakeApi.shouldThrow = false;
    fakeApi.nextResult = const Conversation(
      id: 'c1',
      userId: 'u1',
      title: 'Antigravity chat',
      modelEntryId: 'm2',
      permissionPolicy: PermissionPolicy.autoRead,
      containerStatus: 'none',
      createdAt: 1,
      updatedAt: 4,
    );
    await ctrl.selectModel(
      const UserModelOption(
        id: 'm2',
        displayName: 'Safe Model',
        iconKey: ModelIconKey.claude,
        defaultPermissionPolicy: PermissionPolicy.ask,
      ),
    );
    expect(ctrl.permissionPolicy, PermissionPolicy.autoRead);

    // session_state WS message syncs permissionPolicy.
    ctrl.handleWsMessageForTest({
      'type': 'session_state',
      'state': {
        'conversationId': 'c1',
        'status': 'idle',
        'containerStatus': 'none',
        'permissionPolicy': 'auto-all',
      },
    });
    expect(ctrl.permissionPolicy, PermissionPolicy.autoAll);

    // startNewChat resets permissionPolicy for draft chat without patching server.
    await ctrl.startNewChat();
    expect(ctrl.activeConversationId, isEmpty);
    expect(ctrl.permissionPolicy, PermissionPolicy.ask);

    fakeApi.patchCount = 0;
    await ctrl.setPermissionPolicy(PermissionPolicy.autoAll);
    expect(fakeApi.patchCount, 0);
    expect(ctrl.permissionPolicy, PermissionPolicy.autoAll);
  });

  test('AppController ignores out-of-order patchConversation responses and preserves confirmed rollback', () async {
    SharedPreferences.setMockInitialValues({});
    FlutterSecureStorage.setMockInitialValues({});
    final storage = await StorageService.create();
    final fakeApi = _FakePatchApiClient();
    final ctrl = AppController(storage: storage, apiClient: fakeApi);
    addTearDown(ctrl.dispose);

    ctrl.setSessionForTest(
      user: const UserPublic(
        id: 'u1',
        username: 'tester',
        email: 'tester@example.com',
        role: 'user',
        createdAt: 1700000000000,
      ),
      activeConversationId: 'c1',
    );
    ctrl.handleWsMessageForTest({
      'type': 'conversation_updated',
      'conversation': {
        'id': 'c1',
        'userId': 'u1',
        'title': 'Antigravity chat',
        'modelEntryId': 'm1',
        'permissionPolicy': 'ask',
        'containerStatus': 'none',
        'createdAt': 1,
        'updatedAt': 1,
      },
    });

    final req1 = Completer<Conversation>();
    final req2 = Completer<Conversation>();
    final req3 = Completer<Conversation>();
    final queue = <Completer<Conversation>>[req1, req2, req3];
    fakeApi.onPatch = ({
      required id,
      modelEntryId,
      permissionPolicy,
      thinkingLevel,
    }) =>
        queue.removeAt(0).future;

    // 1. User quickly toggles auto-all (req1) then auto-read (req2).
    final f1 = ctrl.setPermissionPolicy(PermissionPolicy.autoAll);
    final f2 = ctrl.setPermissionPolicy(PermissionPolicy.autoRead);

    // 2. Newer req2 completes first with stored auto-read.
    req2.complete(
      const Conversation(
        id: 'c1',
        userId: 'u1',
        title: 'Antigravity chat',
        modelEntryId: 'm1',
        permissionPolicy: PermissionPolicy.autoRead,
        containerStatus: 'none',
        createdAt: 1,
        updatedAt: 3,
      ),
    );
    await f2;
    expect(ctrl.permissionPolicy, PermissionPolicy.autoRead);
    expect(ctrl.activeConversation?.permissionPolicy, PermissionPolicy.autoRead);

    // 3. Stale req1 completes later with auto-all: must NOT overwrite local or conversation.
    req1.complete(
      const Conversation(
        id: 'c1',
        userId: 'u1',
        title: 'Antigravity chat',
        modelEntryId: 'm1',
        permissionPolicy: PermissionPolicy.autoAll,
        containerStatus: 'none',
        createdAt: 1,
        updatedAt: 2,
      ),
    );
    await f1;
    expect(ctrl.permissionPolicy, PermissionPolicy.autoRead);
    expect(ctrl.activeConversation?.permissionPolicy, PermissionPolicy.autoRead);

    // 4. Subsequent failing selectModel must roll back to auto-read, not stale auto-all.
    final f3 = ctrl.selectModel(
      const UserModelOption(
        id: 'm2',
        displayName: 'Model 2',
        iconKey: ModelIconKey.gemini,
        defaultPermissionPolicy: PermissionPolicy.autoAll,
      ),
    );
    req3.completeError(EnsembleApiException('Network error', 500));
    await f3;
    expect(ctrl.permissionPolicy, PermissionPolicy.autoRead);
    expect(ctrl.activeConversation?.permissionPolicy, PermissionPolicy.autoRead);

    // 5. Stale reqA error arriving after newer reqB started must NOT roll back reqB.
    final reqA = Completer<Conversation>();
    final reqB = Completer<Conversation>();
    queue.addAll([reqA, reqB]);
    final fA = ctrl.setPermissionPolicy(PermissionPolicy.autoAll);
    final fB = ctrl.setPermissionPolicy(PermissionPolicy.ask);
    reqA.completeError(EnsembleApiException('Stale failure', 500));
    await fA;
    expect(ctrl.permissionPolicy, PermissionPolicy.ask);
    reqB.complete(
      const Conversation(
        id: 'c1',
        userId: 'u1',
        title: 'Antigravity chat',
        modelEntryId: 'm1',
        permissionPolicy: PermissionPolicy.ask,
        containerStatus: 'none',
        createdAt: 1,
        updatedAt: 4,
      ),
    );
    await fB;
    expect(ctrl.permissionPolicy, PermissionPolicy.ask);
    expect(ctrl.activeConversation?.permissionPolicy, PermissionPolicy.ask);

    // 6. Even without activeConversation cached yet, rapid overlapping failures roll back to confirmed ask.
    ctrl.setSessionForTest(
      user: const UserPublic(
        id: 'u1',
        username: 'tester',
        email: 'tester@example.com',
        role: 'user',
        createdAt: 1700000000000,
      ),
      activeConversationId: 'c_uncached',
    );
    final reqU1 = Completer<Conversation>();
    final reqU2 = Completer<Conversation>();
    queue.addAll([reqU1, reqU2]);
    final fU1 = ctrl.setPermissionPolicy(PermissionPolicy.autoAll);
    final fU2 = ctrl.setPermissionPolicy(PermissionPolicy.autoRead);
    reqU2.completeError(EnsembleApiException('Failed', 500));
    await fU2;
    reqU1.completeError(EnsembleApiException('Failed', 500));
    await fU1;
    expect(ctrl.permissionPolicy, PermissionPolicy.ask);
  });

  test('AppController reconciles newer failure + older success (#62) and openConversation with in-flight patch (#63)', () async {
    SharedPreferences.setMockInitialValues({});
    FlutterSecureStorage.setMockInitialValues({});
    final storage = await StorageService.create();
    final fakeApi = _FakePatchApiClient();
    final ctrl = AppController(storage: storage, apiClient: fakeApi);
    addTearDown(ctrl.dispose);

    Conversation conv(String id, PermissionPolicy p) => Conversation(
          id: id,
          userId: 'u1',
          title: 'Chat $id',
          modelEntryId: 'm1',
          permissionPolicy: p,
          containerStatus: 'none',
          createdAt: 1,
          updatedAt: 2,
        );

    ConversationDetailResponse detail(String id, PermissionPolicy p) =>
        ConversationDetailResponse(
          conversation: conv(id, p),
          messages: const [],
          runtimeState: null,
          artifacts: const [],
        );

    void wsConv(String id, PermissionPolicy p) {
      ctrl.handleWsMessageForTest({
        'type': 'conversation_updated',
        'conversation': {
          'id': id,
          'userId': 'u1',
          'title': 'Chat $id',
          'modelEntryId': 'm1',
          'permissionPolicy': p.wire,
          'containerStatus': 'none',
          'createdAt': 1,
          'updatedAt': 1,
        },
      });
    }

    ctrl.setSessionForTest(
      user: const UserPublic(
        id: 'u1',
        username: 'tester',
        email: 'tester@example.com',
        role: 'user',
        createdAt: 1700000000000,
      ),
      activeConversationId: 'c1',
    );
    wsConv('c1', PermissionPolicy.ask);
    wsConv('c2', PermissionPolicy.autoAll);

    final patches = <Completer<Conversation>>[];
    fakeApi.onPatch = ({
      required id,
      modelEntryId,
      permissionPolicy,
      thinkingLevel,
    }) {
      final c = Completer<Conversation>();
      patches.add(c);
      return c.future;
    };

    // #62 Case A: newer req2 fails first, older req1 succeeds later with auto-all.
    final a1 = ctrl.setPermissionPolicy(PermissionPolicy.autoAll);
    final a2 = ctrl.setPermissionPolicy(PermissionPolicy.autoRead);
    patches[1].completeError(EnsembleApiException('Network error', 500));
    await a2;
    patches[0].complete(conv('c1', PermissionPolicy.autoAll));
    await a1;
    expect(ctrl.permissionPolicy, PermissionPolicy.autoAll);
    expect(ctrl.activeConversation?.permissionPolicy, PermissionPolicy.autoAll);

    // #62 Case B: older req1 succeeds first with auto-all, newer req2 fails later.
    wsConv('c1', PermissionPolicy.ask);
    final b1 = ctrl.setPermissionPolicy(PermissionPolicy.autoAll);
    final b2 = ctrl.setPermissionPolicy(PermissionPolicy.autoRead);
    patches[2].complete(conv('c1', PermissionPolicy.autoAll));
    await b1;
    patches[3].completeError(EnsembleApiException('Network error', 500));
    await b2;
    expect(ctrl.permissionPolicy, PermissionPolicy.autoAll);
    expect(ctrl.activeConversation?.permissionPolicy, PermissionPolicy.autoAll);

    // Switching conversations mid-request isolates stale responses and rollback.
    wsConv('c1', PermissionPolicy.ask);
    wsConv('c2', PermissionPolicy.autoAll);
    final sw1 = ctrl.setPermissionPolicy(PermissionPolicy.autoRead);
    final d2 = Completer<ConversationDetailResponse>();
    fakeApi.detailCompleters['c2'] = d2;
    final op2 = ctrl.openConversation('c2');
    await Future<void>.delayed(Duration.zero);
    d2.complete(detail('c2', PermissionPolicy.autoAll));
    await op2;
    expect(ctrl.activeConversationId, 'c2');
    expect(ctrl.permissionPolicy, PermissionPolicy.autoAll);
    patches[4].complete(conv('c1', PermissionPolicy.autoRead));
    await sw1;
    expect(ctrl.permissionPolicy, PermissionPolicy.autoAll);
    expect(ctrl.activeConversation?.permissionPolicy, PermissionPolicy.autoAll);
    expect(
      ctrl.conversations.firstWhere((c) => c.id == 'c1').permissionPolicy,
      PermissionPolicy.autoRead,
    );

    final sw2 = ctrl.setPermissionPolicy(PermissionPolicy.ask);
    final d1Reset = Completer<ConversationDetailResponse>();
    fakeApi.detailCompleters['c1'] = d1Reset;
    final op1Reset = ctrl.openConversation('c1');
    await Future<void>.delayed(Duration.zero);
    d1Reset.complete(detail('c1', PermissionPolicy.autoRead));
    await op1Reset;
    patches[5].completeError(EnsembleApiException('Network error', 500));
    await sw2;
    expect(ctrl.permissionPolicy, PermissionPolicy.autoRead);
    expect(ctrl.activeConversation?.permissionPolicy, PermissionPolicy.autoRead);
    expect(
      ctrl.conversations.firstWhere((c) => c.id == 'c2').permissionPolicy,
      PermissionPolicy.autoAll,
    );

    // #63: switch away and back while patch in flight; stale detail returns ask,
    // then in-flight patch settles with auto-all and must update active UI + conv.
    wsConv('c1', PermissionPolicy.ask);
    wsConv('c2', PermissionPolicy.autoAll);
    final p63 = ctrl.setPermissionPolicy(PermissionPolicy.autoAll);
    final d2b = Completer<ConversationDetailResponse>();
    fakeApi.detailCompleters['c2'] = d2b;
    final op2b = ctrl.openConversation('c2');
    await Future<void>.delayed(Duration.zero);
    d2b.complete(detail('c2', PermissionPolicy.autoAll));
    await op2b;

    final d1b = Completer<ConversationDetailResponse>();
    fakeApi.detailCompleters['c1'] = d1b;
    final op1b = ctrl.openConversation('c1');
    await Future<void>.delayed(Duration.zero);
    d1b.complete(detail('c1', PermissionPolicy.ask));
    await op1b;
    expect(ctrl.permissionPolicy, PermissionPolicy.ask);

    patches[6].complete(conv('c1', PermissionPolicy.autoAll));
    await p63;
    expect(ctrl.permissionPolicy, PermissionPolicy.autoAll);
    expect(ctrl.activeConversation?.permissionPolicy, PermissionPolicy.autoAll);

    // Server refetch when last overlapping patch settles overrides client-side guess
    // with authoritative server state if detail endpoint returns stored state.
    wsConv('c1', PermissionPolicy.ask);
    final r1 = ctrl.setPermissionPolicy(PermissionPolicy.autoAll);
    final r2 = ctrl.setPermissionPolicy(PermissionPolicy.autoRead);
    final refetchC1 = Completer<ConversationDetailResponse>();
    fakeApi.detailCompleters['c1'] = refetchC1;
    patches[8].complete(conv('c1', PermissionPolicy.autoRead));
    await r2;
    patches[7].complete(conv('c1', PermissionPolicy.autoAll));
    await Future<void>.delayed(Duration.zero);
    refetchC1.complete(detail('c1', PermissionPolicy.autoAll));
    await r1;
    expect(ctrl.permissionPolicy, PermissionPolicy.autoAll);
    expect(ctrl.activeConversation?.permissionPolicy, PermissionPolicy.autoAll);
  });

  test('AppController guards stale refetch (#66), quiet sync (#67), dispose (#68), and multi-patch bursts', () async {
    Future<void> pumpMicrotasks() async {
      for (var i = 0; i < 8; i++) {
        await Future<void>.delayed(Duration.zero);
      }
    }

    Conversation conv(String id, PermissionPolicy p) => Conversation(
          id: id,
          userId: 'u1',
          title: 'Chat $id',
          modelEntryId: 'm1',
          permissionPolicy: p,
          containerStatus: 'none',
          createdAt: 1,
          updatedAt: 2,
        );

    ConversationDetailResponse detail(String id, PermissionPolicy p) =>
        ConversationDetailResponse(
          conversation: conv(id, p),
          messages: const [],
          runtimeState: null,
          artifacts: const [],
        );

    Future<AppController> makeCtrl(_FakePatchApiClient api) async {
      SharedPreferences.setMockInitialValues({});
      FlutterSecureStorage.setMockInitialValues({});
      final storage = await StorageService.create();
      final ctrl = AppController(storage: storage, apiClient: api);
      ctrl.setSessionForTest(
        user: const UserPublic(
          id: 'u1',
          username: 'tester',
          email: 'tester@example.com',
          role: 'user',
          createdAt: 1,
        ),
        activeConversationId: 'c1',
      );
      ctrl.handleWsMessageForTest({
        'type': 'conversation_updated',
        'conversation': {
          'id': 'c1',
          'userId': 'u1',
          'title': 'Chat c1',
          'modelEntryId': 'm1',
          'permissionPolicy': 'ask',
          'containerStatus': 'none',
          'createdAt': 1,
          'updatedAt': 1,
        },
      });
      return ctrl;
    }

    // 1. #66: old burst refetch returning after newer patch completes must not overwrite newer state.
    {
      final api = _FakePatchApiClient();
      final ctrl = await makeCtrl(api);
      addTearDown(ctrl.dispose);

      final patches = <Completer<Conversation>>[];
      api.onPatch = ({
        required id,
        modelEntryId,
        permissionPolicy,
        thinkingLevel,
      }) {
        final c = Completer<Conversation>();
        patches.add(c);
        return c.future;
      };
      final dOld = Completer<ConversationDetailResponse>();
      api.detailQueues['c1'] = [dOld];

      final f1 = ctrl.setPermissionPolicy(PermissionPolicy.autoAll);
      final f2 = ctrl.setPermissionPolicy(PermissionPolicy.autoRead);
      patches[0].complete(conv('c1', PermissionPolicy.autoAll));
      await pumpMicrotasks();
      patches[1].completeError(EnsembleApiException('Network error', 500));
      await pumpMicrotasks();
      expect(api.detailCalls, 1);

      final f3 = ctrl.setPermissionPolicy(PermissionPolicy.autoRead);
      patches[2].complete(conv('c1', PermissionPolicy.autoRead));
      await f3;
      expect(ctrl.permissionPolicy, PermissionPolicy.autoRead);

      dOld.complete(detail('c1', PermissionPolicy.autoAll));
      await Future.wait([f1, f2]);
      expect(ctrl.permissionPolicy, PermissionPolicy.autoRead);
      expect(ctrl.activeConversation?.permissionPolicy, PermissionPolicy.autoRead);
    }

    // 2. #67: quiet sync detail response captured before a patch must not overwrite completed patch.
    {
      final api = _FakePatchApiClient();
      final ctrl = await makeCtrl(api);
      addTearDown(ctrl.dispose);

      final patches = <Completer<Conversation>>[];
      api.onPatch = ({
        required id,
        modelEntryId,
        permissionPolicy,
        thinkingLevel,
      }) {
        final c = Completer<Conversation>();
        patches.add(c);
        return c.future;
      };
      api.conversationsResult = [conv('c1', PermissionPolicy.ask)];
      final dSync = Completer<ConversationDetailResponse>();
      api.detailQueues['c1'] = [dSync];

      final sync = ctrl.syncFromBackground(quiet: true);
      await pumpMicrotasks();
      expect(api.detailCalls, 1);

      final p = ctrl.setPermissionPolicy(PermissionPolicy.autoAll);
      patches[0].complete(conv('c1', PermissionPolicy.autoAll));
      await p;
      expect(ctrl.permissionPolicy, PermissionPolicy.autoAll);

      dSync.complete(detail('c1', PermissionPolicy.ask));
      await sync;
      expect(ctrl.permissionPolicy, PermissionPolicy.autoAll);
      expect(ctrl.activeConversation?.permissionPolicy, PermissionPolicy.autoAll);
    }

    // 3. #68: patch success and failure+refetch settling after dispose throw no errors.
    {
      final api = _FakePatchApiClient();
      final ctrl = await makeCtrl(api);
      final patches = <Completer<Conversation>>[];
      api.onPatch = ({
        required id,
        modelEntryId,
        permissionPolicy,
        thinkingLevel,
      }) {
        final c = Completer<Conversation>();
        patches.add(c);
        return c.future;
      };
      final f = ctrl.setPermissionPolicy(PermissionPolicy.autoAll);
      ctrl.dispose();
      patches[0].complete(conv('c1', PermissionPolicy.autoAll));
      await f;
    }
    {
      final api = _FakePatchApiClient();
      final ctrl = await makeCtrl(api);
      final patches = <Completer<Conversation>>[];
      api.onPatch = ({
        required id,
        modelEntryId,
        permissionPolicy,
        thinkingLevel,
      }) {
        final c = Completer<Conversation>();
        patches.add(c);
        return c.future;
      };
      final d = Completer<ConversationDetailResponse>();
      api.detailQueues['c1'] = [d];
      final f = ctrl.setPermissionPolicy(PermissionPolicy.autoAll);
      ctrl.dispose();
      patches[0].completeError(EnsembleApiException('Network error', 500));
      await pumpMicrotasks();
      d.complete(detail('c1', PermissionPolicy.ask));
      await f;
    }

    // 4. Three overlapping patches (mixed outcomes -> refetch wins; refetch fails -> best success wins) + switch-refetch.
    {
      final api = _FakePatchApiClient();
      final ctrl = await makeCtrl(api);
      addTearDown(ctrl.dispose);

      final patches = <Completer<Conversation>>[];
      api.onPatch = ({
        required id,
        modelEntryId,
        permissionPolicy,
        thinkingLevel,
      }) {
        final c = Completer<Conversation>();
        patches.add(c);
        return c.future;
      };
      final d1 = Completer<ConversationDetailResponse>();
      api.detailQueues['c1'] = [d1];

      final f1 = ctrl.setPermissionPolicy(PermissionPolicy.autoAll);
      final f2 = ctrl.setPermissionPolicy(PermissionPolicy.autoRead);
      final f3 = ctrl.setPermissionPolicy(PermissionPolicy.ask);
      patches[0].complete(conv('c1', PermissionPolicy.autoAll));
      await pumpMicrotasks();
      patches[2].complete(conv('c1', PermissionPolicy.ask));
      await pumpMicrotasks();
      patches[1].completeError(EnsembleApiException('Network error', 500));
      await pumpMicrotasks();
      d1.complete(detail('c1', PermissionPolicy.autoAll));
      await Future.wait([f1, f2, f3]);
      expect(ctrl.permissionPolicy, PermissionPolicy.autoAll);
      expect(ctrl.activeConversation?.permissionPolicy, PermissionPolicy.autoAll);

      // Refetch failing falls back to oldest succeeded patch when newer two fail.
      final g1 = ctrl.setPermissionPolicy(PermissionPolicy.autoAll);
      final g2 = ctrl.setPermissionPolicy(PermissionPolicy.autoRead);
      final g3 = ctrl.setPermissionPolicy(PermissionPolicy.ask);
      patches[3].complete(conv('c1', PermissionPolicy.autoAll));
      await pumpMicrotasks();
      patches[4].completeError(EnsembleApiException('Network error', 500));
      await pumpMicrotasks();
      patches[5].completeError(EnsembleApiException('Network error', 500));
      await Future.wait([g1, g2, g3]);
      expect(ctrl.permissionPolicy, PermissionPolicy.autoAll);
      expect(ctrl.activeConversation?.permissionPolicy, PermissionPolicy.autoAll);

      // Refetch returning after user switched to c2 does not clobber c2's active UI.
      ctrl.handleWsMessageForTest({
        'type': 'conversation_updated',
        'conversation': {
          'id': 'c2',
          'userId': 'u1',
          'title': 'Chat c2',
          'modelEntryId': 'm1',
          'permissionPolicy': 'auto-read',
          'containerStatus': 'none',
          'createdAt': 1,
          'updatedAt': 1,
        },
      });
      final dRefetchC1 = Completer<ConversationDetailResponse>();
      final dOpenC2 = Completer<ConversationDetailResponse>();
      api.detailQueues['c1'] = [dRefetchC1];
      api.detailQueues['c2'] = [dOpenC2];
      final s1 = ctrl.setPermissionPolicy(PermissionPolicy.autoAll);
      final s2 = ctrl.setPermissionPolicy(PermissionPolicy.autoRead);
      patches[6].complete(conv('c1', PermissionPolicy.autoAll));
      await pumpMicrotasks();
      patches[7].completeError(EnsembleApiException('Network error', 500));
      await pumpMicrotasks();

      final op2 = ctrl.openConversation('c2');
      await pumpMicrotasks();
      dOpenC2.complete(detail('c2', PermissionPolicy.autoRead));
      await op2;
      dRefetchC1.complete(detail('c1', PermissionPolicy.autoAll));
      await Future.wait([s1, s2]);
      expect(ctrl.activeConversationId, 'c2');
      expect(ctrl.permissionPolicy, PermissionPolicy.autoRead);
      expect(
        ctrl.conversations.firstWhere((c) => c.id == 'c1').permissionPolicy,
        PermissionPolicy.autoAll,
      );
    }
  });

  test('AppController randomized interleaving keeps UI policy equal to server stored policy (200 iterations)', () async {
    SharedPreferences.setMockInitialValues({});
    FlutterSecureStorage.setMockInitialValues({});
    final storage = await StorageService.create();
    final rng = Random(20261218);

    final serverPolicy = <String, PermissionPolicy>{
      'c1': PermissionPolicy.ask,
      'c2': PermissionPolicy.autoRead,
    };
    final serverModel = <String, String>{'c1': 'm1', 'c2': 'm1'};
    final serverTitle = <String, String>{'c1': 'Chat c1', 'c2': 'Chat c2'};
    final serverPinned = <String, bool>{'c1': false, 'c2': false};
    final serverThinking = <String, ThinkingLevel>{
      'c1': ThinkingLevel.low,
      'c2': ThinkingLevel.low,
    };
    final inFlightOps = <Future<void>>[];

    Future<void> delayTicks(int ticks) async {
      for (var i = 0; i < ticks; i++) {
        await Future<void>.delayed(Duration.zero);
      }
    }

    final api = _FakePatchApiClient();
    api.onPatch = ({
      required id,
      modelEntryId,
      permissionPolicy,
      thinkingLevel,
    }) async {
      final reqDelay = rng.nextInt(4);
      final resDelay = rng.nextInt(4);
      final shouldFail = rng.nextInt(10) < 3;
      await delayTicks(reqDelay);
      if (shouldFail) {
        await delayTicks(resDelay);
        throw EnsembleApiException('Transient failure', 500);
      }
      if (modelEntryId != null) {
        serverModel[id] = modelEntryId;
      }
      if (thinkingLevel != null) {
        serverThinking[id] = thinkingLevel;
      }
      if (permissionPolicy != null) {
        // Occasionally clamp server-side to simulate maxPermissionPolicy restrictions.
        serverPolicy[id] = (permissionPolicy == PermissionPolicy.autoAll &&
                rng.nextInt(5) == 0)
            ? PermissionPolicy.autoRead
            : permissionPolicy;
      }
      final snapshot = Conversation(
        id: id,
        userId: 'u1',
        title: serverTitle[id]!,
        modelEntryId: serverModel[id]!,
        permissionPolicy: serverPolicy[id]!,
        thinkingLevel: serverThinking[id],
        containerStatus: 'none',
        pinned: serverPinned[id]!,
        createdAt: 1,
        updatedAt: 2,
      );
      await delayTicks(resDelay);
      return snapshot;
    };
    api.onFetchDetail = (id) async {
      await delayTicks(rng.nextInt(4));
      final snapshot = Conversation(
        id: id,
        userId: 'u1',
        title: serverTitle[id]!,
        modelEntryId: serverModel[id]!,
        permissionPolicy: serverPolicy[id]!,
        thinkingLevel: serverThinking[id],
        containerStatus: 'none',
        pinned: serverPinned[id]!,
        createdAt: 1,
        updatedAt: 2,
      );
      await delayTicks(rng.nextInt(4));
      return ConversationDetailResponse(
        conversation: snapshot,
        messages: const [],
        runtimeState: null,
        artifacts: const [],
      );
    };
    api.onFetchConversations = () async {
      await delayTicks(rng.nextInt(3));
      final list = [
        for (final id in ['c1', 'c2'])
          Conversation(
            id: id,
            userId: 'u1',
            title: serverTitle[id]!,
            modelEntryId: serverModel[id]!,
            permissionPolicy: serverPolicy[id]!,
            thinkingLevel: serverThinking[id],
            containerStatus: 'none',
            pinned: serverPinned[id]!,
            createdAt: 1,
            updatedAt: 2,
          ),
      ];
      await delayTicks(rng.nextInt(3));
      return list;
    };

    final ctrl = AppController(storage: storage, apiClient: api);
    addTearDown(ctrl.dispose);
    ctrl.setSessionForTest(
      user: const UserPublic(
        id: 'u1',
        username: 'tester',
        email: 'tester@example.com',
        role: 'user',
        createdAt: 1,
      ),
      activeConversationId: 'c1',
    );
    for (final id in ['c1', 'c2']) {
      ctrl.handleWsMessageForTest({
        'type': 'conversation_updated',
        'conversation': {
          'id': id,
          'userId': 'u1',
          'title': serverTitle[id],
          'modelEntryId': serverModel[id],
          'permissionPolicy': serverPolicy[id]!.wire,
          'thinkingLevel': serverThinking[id]!.wire,
          'pinned': serverPinned[id],
          'containerStatus': 'none',
          'createdAt': 1,
          'updatedAt': 1,
        },
      });
    }

    const policies = PermissionPolicy.values;
    const models = [
      UserModelOption(
        id: 'm1',
        displayName: 'Model 1',
        iconKey: ModelIconKey.gemini,
        defaultPermissionPolicy: PermissionPolicy.ask,
      ),
      UserModelOption(
        id: 'm2',
        displayName: 'Model 2',
        iconKey: ModelIconKey.claude,
        defaultPermissionPolicy: PermissionPolicy.autoRead,
      ),
    ];

    for (var i = 0; i < 200; i++) {
      final op = rng.nextInt(12);
      if (op < 5) {
        inFlightOps.add(
          ctrl.setPermissionPolicy(policies[rng.nextInt(policies.length)]),
        );
      } else if (op < 7) {
        inFlightOps.add(ctrl.selectModel(models[rng.nextInt(models.length)]));
      } else if (op < 9) {
        // Occasionally mutate server non-policy fields before/during sync.
        final target = rng.nextBool() ? 'c1' : 'c2';
        if (rng.nextBool()) {
          serverTitle[target] = 'Title $i';
          serverPinned[target] = rng.nextBool();
        }
        inFlightOps.add(ctrl.syncFromBackground(quiet: true));
      } else if (op < 11) {
        final target = rng.nextBool() ? 'c1' : 'c2';
        inFlightOps.add(ctrl.openConversation(target));
      } else {
        // Inject WS conversation_updated with updated non-policy fields (and possibly stale policy).
        final target = rng.nextBool() ? 'c1' : 'c2';
        serverTitle[target] = 'WS Title $i';
        serverPinned[target] = !serverPinned[target]!;
        serverThinking[target] =
            rng.nextBool() ? ThinkingLevel.high : ThinkingLevel.low;
        ctrl.handleWsMessageForTest({
          'type': 'conversation_updated',
          'conversation': {
            'id': target,
            'userId': 'u1',
            'title': serverTitle[target],
            'modelEntryId': serverModel[target],
            'permissionPolicy': serverPolicy[target]!.wire,
            'thinkingLevel': serverThinking[target]!.wire,
            'pinned': serverPinned[target],
            'containerStatus': 'none',
            'createdAt': 1,
            'updatedAt': 2,
          },
        });
      }

      if (rng.nextInt(3) == 0) {
        await delayTicks(1 + rng.nextInt(2));
      }
      if (inFlightOps.length >= 12) {
        await Future.wait(inFlightOps.toList());
        inFlightOps.clear();
        expect(
          ctrl.permissionPolicy,
          serverPolicy[ctrl.activeConversationId],
          reason: 'mismatch after wave at iter $i',
        );
        expect(
          ctrl.activeConversation?.permissionPolicy,
          serverPolicy[ctrl.activeConversationId],
          reason: 'active conv mismatch after wave at iter $i',
        );
      }
    }

    await Future.wait(inFlightOps);
    // Final sync reconciles any non-policy fields that arrived out of order during concurrent open/patch.
    await ctrl.syncFromBackground(quiet: true);
    expect(ctrl.permissionPolicy, serverPolicy[ctrl.activeConversationId]);
    expect(
      ctrl.activeConversation?.permissionPolicy,
      serverPolicy[ctrl.activeConversationId],
    );
    for (final c in ctrl.conversations) {
      expect(c.permissionPolicy, serverPolicy[c.id]);
      expect(c.title, serverTitle[c.id]);
      expect(c.pinned, serverPinned[c.id]);
      expect(c.thinkingLevel, serverThinking[c.id]);
    }
  });

  test('AppController #69 liveness (sync/list started during in-flight patch) and #70 collateral non-policy fields', () async {
    Future<void> pumpMicrotasks() async {
      for (var i = 0; i < 8; i++) {
        await Future<void>.delayed(Duration.zero);
      }
    }

    Conversation conv(
      String id,
      PermissionPolicy p, {
      String title = 'Old title',
      String model = 'm1',
      ThinkingLevel thinking = ThinkingLevel.low,
      bool pinned = false,
    }) =>
        Conversation(
          id: id,
          userId: 'u1',
          title: title,
          modelEntryId: model,
          permissionPolicy: p,
          thinkingLevel: thinking,
          containerStatus: 'none',
          pinned: pinned,
          createdAt: 1,
          updatedAt: 2,
        );

    ConversationDetailResponse detail(
      String id,
      PermissionPolicy p, {
      String title = 'Old title',
      String model = 'm1',
      ThinkingLevel thinking = ThinkingLevel.low,
      bool pinned = false,
      List<ChatMessage> messages = const [],
    }) =>
        ConversationDetailResponse(
          conversation: conv(
            id,
            p,
            title: title,
            model: model,
            thinking: thinking,
            pinned: pinned,
          ),
          messages: messages,
          runtimeState: null,
          artifacts: const [],
        );

    Future<AppController> makeCtrl(_FakePatchApiClient api) async {
      SharedPreferences.setMockInitialValues({});
      FlutterSecureStorage.setMockInitialValues({});
      final storage = await StorageService.create();
      final ctrl = AppController(storage: storage, apiClient: api);
      ctrl.setSessionForTest(
        user: const UserPublic(
          id: 'u1',
          username: 't',
          email: 't@example.com',
          role: 'user',
          createdAt: 1,
        ),
        activeConversationId: 'c1',
      );
      ctrl.handleWsMessageForTest({
        'type': 'conversation_updated',
        'conversation': {
          'id': 'c1',
          'userId': 'u1',
          'title': 'Old title',
          'modelEntryId': 'm1',
          'permissionPolicy': 'ask',
          'thinkingLevel': 'low',
          'pinned': false,
          'containerStatus': 'none',
          'createdAt': 1,
          'updatedAt': 1,
        },
      });
      return ctrl;
    }

    // 1. #69 quiet sync started during in-flight patch: stale detail must not overwrite settled patch.
    {
      final api = _FakePatchApiClient();
      final ctrl = await makeCtrl(api);
      addTearDown(ctrl.dispose);

      final patches = <Completer<Conversation>>[];
      final lists = <Completer<List<Conversation>>>[];
      final details = <Completer<ConversationDetailResponse>>[];
      api.onPatch = ({
        required id,
        modelEntryId,
        permissionPolicy,
        thinkingLevel,
      }) {
        final c = Completer<Conversation>();
        patches.add(c);
        return c.future;
      };
      api.onFetchConversations = () {
        final c = Completer<List<Conversation>>();
        lists.add(c);
        return c.future;
      };
      api.onFetchDetail = (_) {
        final c = Completer<ConversationDetailResponse>();
        details.add(c);
        return c.future;
      };

      final patch = ctrl.setPermissionPolicy(PermissionPolicy.autoAll);
      final sync = ctrl.syncFromBackground(quiet: true);
      await pumpMicrotasks();
      lists.single.complete([conv('c1', PermissionPolicy.ask)]);
      await pumpMicrotasks();
      expect(details.length, 1);

      patches.single.complete(conv('c1', PermissionPolicy.autoAll));
      await patch;

      details.single.complete(detail('c1', PermissionPolicy.ask));
      await sync;
      expect(ctrl.permissionPolicy, PermissionPolicy.autoAll);
      expect(ctrl.activeConversation?.permissionPolicy, PermissionPolicy.autoAll);
      expect(
        ctrl.conversations.firstWhere((c) => c.id == 'c1').permissionPolicy,
        PermissionPolicy.autoAll,
      );
    }

    // 2. #69 syncFromBackground list started during in-flight patch: stale list must not overwrite settled patch.
    {
      final api = _FakePatchApiClient();
      final ctrl = await makeCtrl(api);
      addTearDown(ctrl.dispose);

      final patches = <Completer<Conversation>>[];
      final lists = <Completer<List<Conversation>>>[];
      api.onPatch = ({
        required id,
        modelEntryId,
        permissionPolicy,
        thinkingLevel,
      }) {
        final c = Completer<Conversation>();
        patches.add(c);
        return c.future;
      };
      api.onFetchConversations = () {
        final c = Completer<List<Conversation>>();
        lists.add(c);
        return c.future;
      };

      final patch = ctrl.setPermissionPolicy(PermissionPolicy.autoAll);
      final sync = ctrl.syncFromBackground(quiet: true);
      await pumpMicrotasks();
      patches.single.complete(conv('c1', PermissionPolicy.autoAll));
      await patch;

      lists.single.complete([conv('c1', PermissionPolicy.ask)]);
      await sync;
      expect(ctrl.permissionPolicy, PermissionPolicy.autoAll);
      expect(ctrl.activeConversation?.permissionPolicy, PermissionPolicy.autoAll);
      expect(
        ctrl.conversations.firstWhere((c) => c.id == 'c1').permissionPolicy,
        PermissionPolicy.autoAll,
      );
    }

    // 3. #70 quiet sync keeps non-policy fields and messages when policy version changed.
    {
      final api = _FakePatchApiClient();
      final ctrl = await makeCtrl(api);
      addTearDown(ctrl.dispose);

      final patches = <Completer<Conversation>>[];
      final lists = <Completer<List<Conversation>>>[];
      final details = <Completer<ConversationDetailResponse>>[];
      api.onPatch = ({
        required id,
        modelEntryId,
        permissionPolicy,
        thinkingLevel,
      }) {
        final c = Completer<Conversation>();
        patches.add(c);
        return c.future;
      };
      api.onFetchConversations = () {
        final c = Completer<List<Conversation>>();
        lists.add(c);
        return c.future;
      };
      api.onFetchDetail = (_) {
        final c = Completer<ConversationDetailResponse>();
        details.add(c);
        return c.future;
      };

      final sync = ctrl.syncFromBackground(quiet: true);
      await pumpMicrotasks();
      lists.single.complete([conv('c1', PermissionPolicy.ask)]);
      await pumpMicrotasks();

      final patch = ctrl.setPermissionPolicy(PermissionPolicy.autoAll);
      patches.single.complete(conv('c1', PermissionPolicy.autoAll));
      await patch;

      const msg = ChatMessage(
        id: 'm-new',
        conversationId: 'c1',
        userId: 'u1',
        role: 'assistant',
        content: 'hello',
        createdAt: 3,
      );
      details.single.complete(
        detail(
          'c1',
          PermissionPolicy.ask,
          title: 'Detail title',
          pinned: true,
          model: 'm2',
          thinking: ThinkingLevel.high,
          messages: const [msg],
        ),
      );
      await sync;
      expect(ctrl.permissionPolicy, PermissionPolicy.autoAll);
      expect(ctrl.activeConversation?.permissionPolicy, PermissionPolicy.autoAll);
      expect(ctrl.messages.any((m) => m.id == 'm-new'), isTrue);
      expect(ctrl.activeConversation?.title, 'Detail title');
      expect(ctrl.activeConversation?.pinned, isTrue);
      expect(ctrl.activeConversation?.modelEntryId, 'm2');
      expect(ctrl.activeConversation?.thinkingLevel, ThinkingLevel.high);
    }

    // 4. #70 WS conversation_updated during in-flight policy write keeps non-policy fields.
    {
      final api = _FakePatchApiClient();
      final ctrl = await makeCtrl(api);
      addTearDown(ctrl.dispose);

      final patches = <Completer<Conversation>>[];
      api.onPatch = ({
        required id,
        modelEntryId,
        permissionPolicy,
        thinkingLevel,
      }) {
        final c = Completer<Conversation>();
        patches.add(c);
        return c.future;
      };

      final patch = ctrl.setPermissionPolicy(PermissionPolicy.autoAll);
      ctrl.handleWsMessageForTest({
        'type': 'conversation_updated',
        'conversation': {
          'id': 'c1',
          'userId': 'u1',
          'title': 'WS title',
          'modelEntryId': 'm2',
          'permissionPolicy': 'ask',
          'thinkingLevel': 'high',
          'pinned': true,
          'containerStatus': 'none',
          'createdAt': 1,
          'updatedAt': 2,
        },
      });
      expect(ctrl.activeConversation?.title, 'WS title');
      expect(ctrl.activeConversation?.pinned, isTrue);
      expect(ctrl.activeConversation?.modelEntryId, 'm2');
      expect(ctrl.activeConversation?.thinkingLevel, ThinkingLevel.high);

      patches.single.complete(conv('c1', PermissionPolicy.autoAll));
      await patch;
      expect(ctrl.permissionPolicy, PermissionPolicy.autoAll);
      expect(ctrl.activeConversation?.permissionPolicy, PermissionPolicy.autoAll);
      expect(ctrl.activeConversation?.title, 'WS title');
      expect(ctrl.activeConversation?.pinned, isTrue);
      expect(ctrl.activeConversation?.modelEntryId, 'm2');
      expect(ctrl.activeConversation?.thinkingLevel, ThinkingLevel.high);
    }
  });

  testWidgets('App shows AuthView when unauthenticated', (tester) async {
    SharedPreferences.setMockInitialValues({});
    FlutterSecureStorage.setMockInitialValues({});
    final storage = await StorageService.create();
    final ctrl = AppController(storage: storage);
    await ctrl.init();

    await tester.pumpWidget(EnsembleApp(controller: ctrl));
    await tester.pumpAndSettle();

    expect(find.text('ENSEMBLE'), findsOneWidget);
    expect(find.text('Server URL'), findsOneWidget);
    expect(find.text('Sign In'), findsOneWidget);
  });

  testWidgets('ModelPickerTrigger displays selected model and thinking badge',
      (tester) async {
    const models = [
      UserModelOption(
        id: 'm-gem',
        displayName: 'Gemini Pro',
        iconKey: ModelIconKey.gemini,
        thinkingLevels: [ThinkingLevel.low, ThinkingLevel.high],
        defaultThinkingLevel: ThinkingLevel.high,
      ),
    ];

    await tester.pumpWidget(
      MaterialApp(
        theme: buildEnsembleTheme(dark: true),
        home: Scaffold(
          body: ModelPickerTrigger(
            models: models,
            selectedModelId: 'm-gem',
            thinkingLevel: ThinkingLevel.high,
            splitByProvider: true,
            onSelectModel: (_) {},
            onSelectThinkingLevel: (_) {},
          ),
        ),
      ),
    );

    expect(find.text('Gemini Pro'), findsOneWidget);
    expect(find.text('High'), findsOneWidget);
  });

  testWidgets('EnsembleMarkdown renders tight list inline links in one flowing line',
      (tester) async {
    const md = '''
- Where to buy:
  - [flystore.pl](https://flystore.pl) via [Ceneo.pl](https://ceneo.pl): **179,99 zł** (+ shipping) — ships in 1 day.
''';
    await tester.pumpWidget(
      MaterialApp(
        theme: buildEnsembleTheme(dark: true),
        home: Scaffold(
          body: SizedBox(
            width: 390,
            child: MarkdownRenderer(content: md),
          ),
        ),
      ),
    );

    final richTexts = tester.widgetList<RichText>(find.byType(RichText)).toList();
    final combinedLine = richTexts.any(
      (rt) {
        final plain = rt.text.toPlainText();
        return plain.contains('flystore.pl') &&
            plain.contains('via') &&
            plain.contains('Ceneo.pl') &&
            plain.contains('179,99');
      },
    );
    expect(combinedLine, isTrue);
  });

  test('Conversation parses and clears sharing metadata cleanly', () {
    final conv = Conversation.fromJson({
      'id': 'c1',
      'userId': 'u1',
      'title': 'Shared Sprint',
      'modelEntryId': 'm1',
      'permissionPolicy': 'ask',
      'containerStatus': 'none',
      'shareMode': 'public',
      'shareToken': 'tok_123',
      'sharedAt': 1700000000000,
      'shareExpiresAt': 1800000000000,
      'shareOneTime': true,
      'createdAt': 1700000000000,
      'updatedAt': 1700000000000,
    });
    expect(conv.shareMode, ChatShareMode.public);
    expect(conv.shareToken, 'tok_123');
    expect(conv.shareExpiresAt, 1800000000000);
    expect(conv.shareOneTime, isTrue);

    final stopped = conv.copyWith(
      clearShareMode: true,
      clearShareToken: true,
      clearShareExpiresAt: true,
      shareOneTime: false,
    );
    expect(stopped.shareMode, isNull);
    expect(stopped.shareToken, isNull);
    expect(stopped.shareExpiresAt, isNull);
    expect(stopped.shareOneTime, isFalse);
  });

  testWidgets('ShareDialog renders access modes, one-time toggle, and link box',
      (tester) async {
    SharedPreferences.setMockInitialValues({});
    FlutterSecureStorage.setMockInitialValues({});
    final storage = await StorageService.create();
    final ctrl = AppController(storage: storage);

    const conv = Conversation(
      id: 'c1',
      userId: 'u1',
      title: 'Test Share Chat',
      modelEntryId: 'm1',
      permissionPolicy: PermissionPolicy.ask,
      containerStatus: 'none',
      shareMode: ChatShareMode.public,
      shareToken: 'abc123token',
      shareOneTime: true,
      createdAt: 1700000000000,
      updatedAt: 1700000000000,
    );

    await tester.pumpWidget(
      MaterialApp(
        theme: buildEnsembleTheme(dark: true),
        home: ShareDialog(controller: ctrl, conversation: conv),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('Share chat'), findsOneWidget);
    expect(find.text('Anyone with link'), findsNWidgets(2));
    expect(find.text('Registered users'), findsOneWidget);
    expect(find.text('One-time link'), findsOneWidget);
    expect(find.text('Stop sharing'), findsOneWidget);
  });

  test('buildChatTimeline groups consecutive work blocks and falls back cleanly', () {
    const splitMsg = ChatMessage(
      id: 'm1',
      conversationId: 'c1',
      userId: 'u1',
      role: 'assistant',
      content: 'Mid Done',
      isStreaming: true,
      blocks: [
        MessageBlock(id: 'b1', type: 'thought', text: 'Plan A'),
        MessageBlock(id: 'b2', type: 'tool_call', toolCallId: 'tc1'),
        MessageBlock(id: 'b3', type: 'text', text: 'Mid'),
        MessageBlock(id: 'b4', type: 'thought', text: 'Plan B'),
        MessageBlock(id: 'b5', type: 'tool_call', toolCallId: 'tc2'),
      ],
      createdAt: 1700000000000,
    );

    final segments = buildChatTimeline(splitMsg);
    expect(segments.length, 3);
    expect(segments[0], isA<WorkTimelineSegment>());
    expect(segments[1], isA<TextTimelineSegment>());
    expect(segments[2], isA<WorkTimelineSegment>());

    final work1 = segments[0] as WorkTimelineSegment;
    final work2 = segments[2] as WorkTimelineSegment;
    expect(work1.items.length, 2);
    expect(work1.items[0], isA<ThoughtTimelineWorkItem>());
    expect(work1.items[1], isA<ToolCallTimelineWorkItem>());
    expect(work1.isLive, isFalse);
    expect(work2.items.length, 2);
    expect(work2.isLive, isTrue);

    const legacyMsg = ChatMessage(
      id: 'm2',
      conversationId: 'c1',
      userId: 'u1',
      role: 'assistant',
      content: 'Shared reply',
      thought: 'Reasoning step',
      toolCalls: [
        ToolCallItem(
          toolCallId: 't1',
          title: 'Read file',
          status: 'completed',
        ),
        ToolCallItem(
          toolCallId: 't2',
          title: 'Run tests',
          status: 'completed',
        ),
      ],
      createdAt: 1700000000000,
    );

    final legacySegments = buildChatTimeline(legacyMsg);
    expect(legacySegments.length, 2);
    expect(legacySegments[0], isA<WorkTimelineSegment>());
    expect((legacySegments[0] as WorkTimelineSegment).items.length, 3);
    expect((legacySegments[1] as TextTimelineSegment).text, 'Shared reply');
  });

  testWidgets(
      'MessageItemView groups work into collapsible Work sections showing latest 3 steps',
      (tester) async {
    final msg = ChatMessage(
      id: 'm_work',
      conversationId: 'c1',
      userId: 'u1',
      role: 'assistant',
      content: 'Final answer',
      toolCalls: [
        for (var i = 1; i <= 4; i++)
          ToolCallItem(
            toolCallId: 'tc$i',
            title: 'Tool step $i',
            status: 'completed',
          ),
      ],
      blocks: const [
        MessageBlock(id: 'b_t', type: 'thought', text: 'Thinking first'),
        MessageBlock(id: 'b_1', type: 'tool_call', toolCallId: 'tc1'),
        MessageBlock(id: 'b_2', type: 'tool_call', toolCallId: 'tc2'),
        MessageBlock(id: 'b_3', type: 'tool_call', toolCallId: 'tc3'),
        MessageBlock(id: 'b_4', type: 'tool_call', toolCallId: 'tc4'),
        MessageBlock(id: 'b_txt', type: 'text', text: 'Final answer'),
      ],
      createdAt: 1700000000000,
    );

    await tester.pumpWidget(
      MaterialApp(
        theme: buildEnsembleTheme(dark: true),
        home: Scaffold(
          body: SingleChildScrollView(
            child: MessageItemView(
              message: msg,
              modelIcon: ModelIconKey.claude,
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

    expect(find.text('Work'), findsOneWidget);
    expect(find.text('5'), findsOneWidget);
    expect(find.text('Latest 3 of 5'), findsOneWidget);
    expect(find.text('Expand'), findsOneWidget);
    expect(find.text('Final answer'), findsOneWidget);

    await tester.tap(find.text('Work'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 120));
    await tester.pumpAndSettle();

    expect(find.text('All 5 steps'), findsOneWidget);
    expect(find.text('Collapse'), findsOneWidget);
    expect(find.text('Reasoning'), findsOneWidget);
    expect(find.text('Tool step 1'), findsOneWidget);
    expect(find.text('Tool step 4'), findsOneWidget);

    await tester.tap(find.text('Work'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 120));
    await tester.pumpAndSettle();
    expect(find.text('Latest 3 of 5'), findsOneWidget);
  });

  testWidgets('WorkspacePanel anchors close button to the right edge',
      (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: buildEnsembleTheme(dark: true),
        home: Scaffold(
          body: SizedBox(
            width: 520,
            height: 700,
            child: WorkspacePanel(
              conversationId: 'c1',
              apiClient: EnsembleApiClient(),
              onClose: () {},
            ),
          ),
        ),
      ),
    );
    await tester.pump();

    final closeIcon = find.byIcon(LucideIcons.x);
    expect(closeIcon, findsOneWidget);
    final rect = tester.getRect(closeIcon);
    expect(rect.center.dx, greaterThan(520 * 0.85));
  });

  testWidgets('Sidebar conversation row height stays constant on hover',
      (tester) async {
    const user = UserPublic(
      id: 'u1',
      username: 'tester',
      email: 't@example.com',
      role: 'user',
      createdAt: 1700000000000,
    );
    const conv = Conversation(
      id: 'c1',
      userId: 'u1',
      title: 'Hover Test Chat',
      modelEntryId: 'm1',
      permissionPolicy: PermissionPolicy.ask,
      containerStatus: 'none',
      createdAt: 1700000000000,
      updatedAt: 1700000000000,
    );

    await tester.pumpWidget(
      MaterialApp(
        theme: buildEnsembleTheme(dark: true),
        home: Scaffold(
          body: EnsembleSidebar(
            user: user,
            models: const [],
            conversations: const [conv],
            activeConversationId: '',
            darkMode: true,
            draftsByConversation: const {},
            newChatDraft: '',
            workspaceExplorerEnabled: false,
            sidebarWidth: 260,
            isMobileDrawer: false,
            onResizeWidth: (_) {},
            onSelectConversation: (_) {},
            onNewChat: () {},
            onOpenWorkspace: () {},
            onDeleteConversation: (_) {},
            onTogglePin: (_) {},
            onToggleTheme: () {},
            onOpenSettings: () {},
            onLogout: () {},
            onClose: () {},
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    final titleFinder = find.text('Hover Test Chat');
    final rowBefore = tester.getRect(
      find.ancestor(of: titleFinder, matching: find.byType(InkWell)).first,
    );

    final gesture = await tester.createGesture(kind: PointerDeviceKind.mouse);
    await gesture.addPointer(location: Offset.zero);
    addTearDown(gesture.removePointer);
    await tester.pump();
    await gesture.moveTo(tester.getCenter(titleFinder));
    await tester.pumpAndSettle();

    final rowAfter = tester.getRect(
      find.ancestor(of: titleFinder, matching: find.byType(InkWell)).first,
    );
    expect(rowAfter.height, equals(rowBefore.height));
  });

  test('EnsembleTokens and cached ThemeData compare equal and reuse instances', () {
    expect(EnsembleTokens.dark, equals(EnsembleTokens.dark.copyWith()));
    expect(EnsembleTokens.dark.hashCode, equals(EnsembleTokens.dark.copyWith().hashCode));
    expect(EnsembleTokens.light, isNot(equals(EnsembleTokens.dark)));

    final darkA = buildEnsembleTheme(dark: true);
    final darkB = buildEnsembleTheme(dark: true);
    final lightA = buildEnsembleTheme(dark: false);
    final lightB = buildEnsembleTheme(dark: false);

    expect(identical(darkA, darkB), isTrue);
    expect(identical(lightA, lightB), isTrue);
    expect(darkA, equals(darkB));
    expect(lightA, equals(lightB));
  });

  test('StreamingUpdateBatcher coalesces deltas per frame and updates only target message', () {
    void Function()? pendingFrame;
    final batcher = StreamingUpdateBatcher(
      scheduleFrame: (cb) {
        pendingFrame = cb;
      },
    );

    const untouched = ChatMessage(
      id: 'm_prev',
      conversationId: 'c1',
      userId: 'u1',
      role: 'user',
      content: 'Hello',
      createdAt: 1000,
    );
    const streaming = ChatMessage(
      id: 'm_cur',
      conversationId: 'c1',
      userId: 'u1',
      role: 'assistant',
      content: '',
      isStreaming: true,
      createdAt: 1001,
    );

    var messages = <ChatMessage>[untouched, streaming];
    var flushes = 0;
    void onFlush() {
      flushes++;
      final next = batcher.applyTo(messages);
      if (next != null) messages = next;
    }

    batcher.enqueueTextDelta(
      messageId: 'm_cur',
      deltaType: 'thought',
      delta: 'Plan ',
      onFlush: onFlush,
    );
    batcher.enqueueTextDelta(
      messageId: 'm_cur',
      deltaType: 'thought',
      delta: 'step.',
      onFlush: onFlush,
    );
    batcher.enqueueToolCallUpdate(
      messageId: 'm_cur',
      toolCall: const ToolCallItem(
        toolCallId: 'tc1',
        title: 'Reading',
        status: 'in_progress',
      ),
      onFlush: onFlush,
    );
    batcher.enqueueToolCallUpdate(
      messageId: 'm_cur',
      toolCall: const ToolCallItem(
        toolCallId: 'tc1',
        title: 'Read done',
        status: 'completed',
      ),
      onFlush: onFlush,
    );
    batcher.enqueueTextDelta(
      messageId: 'm_cur',
      deltaType: 'text',
      delta: 'Hi ',
      onFlush: onFlush,
    );
    batcher.enqueueTextDelta(
      messageId: 'm_cur',
      deltaType: 'text',
      delta: 'there!',
      onFlush: onFlush,
    );
    batcher.enqueueTraceEntry(
      messageId: 'm_cur',
      entry: const AcpTraceEntry(
        timestamp: 1,
        direction: 'in',
        method: 'delta',
        summary: 'ok',
      ),
      onFlush: onFlush,
    );

    expect(pendingFrame, isNotNull);
    expect(flushes, 0);

    pendingFrame!.call();
    expect(flushes, 1);
    expect(identical(messages[0], untouched), isTrue);
    expect(messages[1].thought, 'Plan step.');
    expect(messages[1].content, 'Hi there!');
    expect(messages[1].toolCalls.length, 1);
    expect(messages[1].toolCalls.first.status, 'completed');
    expect(messages[1].trace.length, 1);
    expect(messages[1].blocks.map((b) => b.type).toList(), [
      'thought',
      'tool_call',
      'text',
    ]);
  });

  test('AppController scopes typing and sidebar resize without global notify', () async {
    SharedPreferences.setMockInitialValues({});
    FlutterSecureStorage.setMockInitialValues({});
    final storage = await StorageService.create();
    final ctrl = AppController(storage: storage);
    addTearDown(ctrl.dispose);

    var msgNotifies = 0;
    var convNotifies = 0;
    var composerNotifies = 0;
    var runtimeNotifies = 0;
    var widthNotifies = 0;

    ctrl.messagesListenable.addListener(() => msgNotifies++);
    ctrl.conversationsListenable.addListener(() => convNotifies++);
    ctrl.composerListenable.addListener(() => composerNotifies++);
    ctrl.runtimeListenable.addListener(() => runtimeNotifies++);
    ctrl.sidebarWidthNotifier.addListener(() => widthNotifies++);

    ctrl.setComposerInput('a');
    ctrl.setComposerInput('ab');
    ctrl.setComposerInput('abc');
    expect(ctrl.composerInput, 'abc');
    expect(msgNotifies, 0);
    expect(convNotifies, 0);
    expect(composerNotifies, 0);
    expect(runtimeNotifies, 0);

    ctrl.setSidebarWidth(310);
    expect(ctrl.sidebarWidth, 310);
    expect(widthNotifies, 1);
    expect(msgNotifies, 0);
    expect(convNotifies, 0);
    expect(storage.getSidebarWidth(), 260.0);

    ctrl.persistSidebarWidth();
    expect(storage.getSidebarWidth(), 310.0);
  });

  test('MarkdownParseCache caches ASTs and splitStableMarkdownPrefix isolates streaming tail', () {
    final cache = MarkdownParseCache(maxEntries: 4);
    final a1 = cache.parse('# Heading\n\nHello **world**');
    final a2 = cache.parse('# Heading\n\nHello **world**');
    expect(identical(a1, a2), isTrue);
    expect(cache.parseCount, 1);

    final prefixBlock = List.filled(6, 'This is a completed paragraph with enough text to pass the prefix threshold.').join('\n\n');
    final streaming = '$prefixBlock\n\n```dart\nvoid main() {\n  print("ok");\n}\n```\n\nActive streaming tail';
    final split = splitStableMarkdownPrefix(streaming);
    expect(split.stablePrefix, isNotEmpty);
    expect(split.tail, 'Active streaming tail');
    expect(split.stablePrefix + split.tail, streaming);

    // Must not split inside an unclosed code fence.
    final unclosedFence = '$prefixBlock\n\n```dart\nfirst line\n\nsecond line still in fence';
    final splitFence = splitStableMarkdownPrefix(unclosedFence);
    expect(splitFence.tail, contains('second line still in fence'));
  });

  testWidgets('MessageItemView skips rebuilds when message is unchanged', (tester) async {
    MarkdownParseCache.shared.clear();
    const msg = ChatMessage(
      id: 'm_cached',
      conversationId: 'c1',
      userId: 'u1',
      role: 'assistant',
      content: 'Cached **markdown** reply with `code`',
      createdAt: 1700000000000,
    );

    Widget buildHost(List<ArtifactItem> artifacts) {
      return MaterialApp(
        theme: buildEnsembleTheme(dark: true),
        home: Scaffold(
          body: MessageItemView(
            key: const ValueKey('m_cached'),
            message: msg,
            modelIcon: ModelIconKey.gemini,
            artifacts: artifacts,
            activeArtifactId: null,
            tasksEnabled: false,
            resolveDownloadUrl: (_, p) => p,
            fetchBytes: (_) async => Uint8List(0),
            onOpenArtifact: (_) {},
            onResolvePermission: (_, {optionId, cancelled = false}) {},
          ),
        ),
      );
    }

    await tester.pumpWidget(buildHost(const []));
    await tester.pumpAndSettle();
    final parsesAfterFirst = MarkdownParseCache.shared.parseCount;
    expect(parsesAfterFirst, 1);

    // Pump again with an unrelated artifact list instance and equal message.
    await tester.pumpWidget(buildHost(const [
      ArtifactItem(
        id: 'art_unrelated',
        conversationId: 'c1',
        userId: 'u1',
        title: 'Other',
        filePath: 'other.txt',
        type: 'code',
        content: 'x',
        version: 1,
        createdAt: 1,
        updatedAt: 1,
      ),
    ]));
    await tester.pump();
    expect(MarkdownParseCache.shared.parseCount, parsesAfterFirst);
  });

  test('mergeMessagesWithLive preserves existing ChatMessage identity when equal', () {
    final existing = ChatMessage(
      id: 'm1',
      conversationId: 'c1',
      userId: 'u1',
      role: 'assistant',
      content: 'Same text',
      blocks: const [MessageBlock(id: 'b1', type: 'text', text: 'Same text')],
      createdAt: 1700000000000,
    );
    final incomingCopy = ChatMessage(
      id: 'm1',
      conversationId: 'c1',
      userId: 'u1',
      role: 'assistant',
      content: 'Same text',
      blocks: const [MessageBlock(id: 'b1', type: 'text', text: 'Same text')],
      createdAt: 1700000000000,
    );

    final merged = AppController.mergeMessagesWithLive(
      [existing],
      [incomingCopy],
      'c1',
    );
    expect(merged.length, 1);
    expect(identical(merged.first, existing), isTrue);
  });

  testWidgets('ComposerBox preserves state and focus across empty-to-docked transition', (tester) async {
    SharedPreferences.setMockInitialValues({});
    FlutterSecureStorage.setMockInitialValues({});
    final storage = await StorageService.create();
    final ctrl = AppController(storage: storage);
    addTearDown(ctrl.dispose);

    ctrl.setSessionForTest(
      user: const UserPublic(
        id: 'u1',
        username: 'tester',
        email: 't@example.com',
        role: 'user',
        createdAt: 1700000000000,
      ),
      activeConversationId: 'c1',
    );

    await tester.pumpWidget(
      MaterialApp(
        theme: buildEnsembleTheme(dark: true),
        home: WorkspaceScreen(controller: ctrl),
      ),
    );
    await tester.pumpAndSettle();

    final composerFinder = find.byType(ComposerBox);
    expect(composerFinder, findsOneWidget);
    final stateBefore = tester.state(composerFinder);

    final textFieldFinder = find.descendant(
      of: composerFinder,
      matching: find.byType(TextField),
    );
    await tester.tap(textFieldFinder);
    await tester.pump();
    await tester.enterText(textFieldFinder, 'First prompt');
    await tester.pump();

    final editableBefore = tester.widget<EditableText>(
      find.descendant(of: textFieldFinder, matching: find.byType(EditableText)),
    );
    expect(editableBefore.focusNode.hasFocus, isTrue);

    ctrl.handleWsMessageForTest({
      'type': 'message_created',
      'conversationId': 'c1',
      'message': {
        'id': 'm1',
        'conversationId': 'c1',
        'userId': 'u1',
        'role': 'user',
        'content': 'First prompt',
        'createdAt': 1700000000001,
      },
    });
    await tester.pumpAndSettle();

    expect(find.text('First prompt'), findsWidgets);
    expect(identical(tester.state(composerFinder), stateBefore), isTrue);
    final editableAfter = tester.widget<EditableText>(
      find.descendant(of: textFieldFinder, matching: find.byType(EditableText)),
    );
    expect(editableAfter.focusNode.hasFocus, isTrue);
  });

  test('AppController only flags post-load messages for entrance animation', () async {
    SharedPreferences.setMockInitialValues({});
    FlutterSecureStorage.setMockInitialValues({});
    final storage = await StorageService.create();
    final ctrl = AppController(storage: storage);
    addTearDown(ctrl.dispose);

    ctrl.setSessionForTest(
      user: const UserPublic(
        id: 'u1',
        username: 'tester',
        email: 't@example.com',
        role: 'user',
        createdAt: 1700000000000,
      ),
      activeConversationId: 'c1',
      messages: const [
        ChatMessage(
          id: 'm_hist',
          conversationId: 'c1',
          userId: 'u1',
          role: 'user',
          content: 'Historical message',
          createdAt: 1000,
        ),
      ],
    );

    expect(ctrl.shouldAnimateMessageEntrance('m_hist'), isFalse);

    ctrl.handleWsMessageForTest({
      'type': 'message_created',
      'conversationId': 'c1',
      'message': {
        'id': 'm_new',
        'conversationId': 'c1',
        'userId': 'u1',
        'role': 'assistant',
        'content': 'New reply',
        'createdAt': 2000,
      },
    });

    expect(ctrl.shouldAnimateMessageEntrance('m_new'), isTrue);
    ctrl.markMessageEntrancePlayed('m_new');
    expect(ctrl.shouldAnimateMessageEntrance('m_new'), isFalse);
  });

  testWidgets('SpringTapScale responds immediately on pointer down and Theme uses NoSplash', (tester) async {
    final theme = buildEnsembleTheme(dark: true);
    expect(theme.splashFactory, equals(NoSplash.splashFactory));

    var tapped = 0;
    await tester.pumpWidget(
      MaterialApp(
        theme: theme,
        home: Scaffold(
          body: Center(
            child: SpringTapScale(
              scaleDown: 0.9,
              onTap: () => tapped++,
              child: const SizedBox(width: 80, height: 40, child: Text('Tap')),
            ),
          ),
        ),
      ),
    );

    final scaleFinder = find.descendant(
      of: find.byType(SpringTapScale),
      matching: find.byType(ScaleTransition),
    );
    final gesture = await tester.startGesture(tester.getCenter(find.text('Tap')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 20));
    final transDown = tester.widget<ScaleTransition>(scaleFinder);
    expect(transDown.scale.value, lessThan(1.0));

    await gesture.up();
    await tester.pumpAndSettle();
    final transUp = tester.widget<ScaleTransition>(scaleFinder);
    expect(transUp.scale.value, closeTo(1.0, 0.01));
    expect(tapped, 1);
  });
}

class _FakePatchApiClient extends EnsembleApiClient {
  _FakePatchApiClient() : super(baseUrl: 'http://localhost:3001');

  Conversation? nextResult;
  bool shouldThrow = false;
  PermissionPolicy? lastPatchedPolicy;
  int patchCount = 0;
  Future<Conversation> Function({
    required String id,
    String? modelEntryId,
    PermissionPolicy? permissionPolicy,
    ThinkingLevel? thinkingLevel,
  })? onPatch;
  Future<ConversationDetailResponse> Function(String id)? onFetchDetail;
  Future<List<Conversation>> Function()? onFetchConversations;
  final Map<String, Completer<ConversationDetailResponse>> detailCompleters =
      <String, Completer<ConversationDetailResponse>>{};
  final Map<String, List<Completer<ConversationDetailResponse>>> detailQueues =
      <String, List<Completer<ConversationDetailResponse>>>{};
  int detailCalls = 0;
  List<Conversation>? conversationsResult;

  @override
  Future<List<Conversation>> fetchConversations() async {
    if (onFetchConversations != null) {
      return onFetchConversations!();
    }
    return conversationsResult ?? const [];
  }

  @override
  Future<ConversationDetailResponse> fetchConversationDetail(String id) {
    detailCalls++;
    if (onFetchDetail != null) {
      return onFetchDetail!(id);
    }
    final queue = detailQueues[id];
    if (queue != null && queue.isNotEmpty) {
      return queue.removeAt(0).future;
    }
    final c = detailCompleters[id];
    if (c == null) {
      return Future.error(StateError('no detail completer for $id'));
    }
    return c.future;
  }

  @override
  Future<Conversation> patchConversation(
    String id, {
    String? title,
    String? modelEntryId,
    PermissionPolicy? permissionPolicy,
    ThinkingLevel? thinkingLevel,
    List<String>? mcpServerIds,
    bool setMcpServerIds = false,
    bool? pinned,
  }) async {
    patchCount++;
    lastPatchedPolicy = permissionPolicy;
    if (onPatch != null) {
      return onPatch!(
        id: id,
        modelEntryId: modelEntryId,
        permissionPolicy: permissionPolicy,
        thinkingLevel: thinkingLevel,
      );
    }
    if (shouldThrow) {
      throw EnsembleApiException('Network error', 500);
    }
    return nextResult ??
        Conversation(
          id: id,
          userId: 'u1',
          title: title ?? 'Chat',
          modelEntryId: modelEntryId ?? 'm1',
          permissionPolicy: permissionPolicy ?? PermissionPolicy.ask,
          containerStatus: 'none',
          createdAt: 1,
          updatedAt: 2,
        );
  }
}
