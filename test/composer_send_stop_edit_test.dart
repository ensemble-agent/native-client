import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:ensemble_client/models/ensemble_types.dart';
import 'package:ensemble_client/screens/workspace_screen.dart';
import 'package:ensemble_client/services/ensemble_api_client.dart';
import 'package:ensemble_client/services/storage_service.dart';
import 'package:ensemble_client/state/app_controller.dart';
import 'package:ensemble_client/theme/ensemble_theme.dart';
import 'package:ensemble_client/widgets/composer.dart';
import 'package:ensemble_client/widgets/container_progress_banner.dart';
import 'package:ensemble_client/widgets/message_item.dart';

class _FakeConversationApiClient extends EnsembleApiClient {
  _FakeConversationApiClient() : super(baseUrl: 'http://localhost:3001');

  int createCalls = 0;
  Completer<Conversation>? createCompleter;
  Object? createError;
  ConversationDetailResponse? nextDetail;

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
    if (createError != null) {
      throw createError!;
    }
    final completer = createCompleter;
    if (completer != null) {
      return completer.future;
    }
    return Conversation(
      id: 'c_new_$createCalls',
      userId: 'u1',
      title: 'New chat',
      modelEntryId: modelEntryId ?? 'm1',
      permissionPolicy: permissionPolicy ?? PermissionPolicy.ask,
      containerStatus: 'none',
      createdAt: 1,
      updatedAt: 1,
    );
  }

  @override
  Future<ConversationDetailResponse> fetchConversationDetail(String id) async {
    if (nextDetail != null) return nextDetail!;
    throw StateError('No fake detail for $id');
  }

  @override
  Future<ChatAttachment> uploadAttachment({
    required String conversationId,
    required String filename,
    required String mimeType,
    required Uint8List bytes,
  }) {
    return Completer<ChatAttachment>().future;
  }
}

const _testUser = UserPublic(
  id: 'u1',
  username: 'tester',
  email: 'tester@example.com',
  role: 'user',
  createdAt: 1700000000000,
);

Widget _wrapTheme(Widget child, {Size? size}) {
  return MaterialApp(
    theme: buildEnsembleTheme(dark: true),
    home: Scaffold(
      body: size == null
          ? child
          : Center(
              child: SizedBox(width: size.width, height: size.height, child: child),
            ),
    ),
  );
}

void main() {
  group('#71 first send deduplication and draft clearing', () {
    test('concurrent sendPrompt in new chat creates one conversation, sends once, and clears new-chat and conv drafts', () async {
      SharedPreferences.setMockInitialValues({});
      FlutterSecureStorage.setMockInitialValues({});
      final storage = await StorageService.create();
      await storage.saveDrafts(
        _testUser.id,
        byConversation: {'c_new_1': 'stale conv draft', 'c_other': 'keep me'},
        newChat: 'First prompt',
      );

      final api = _FakeConversationApiClient()
        ..createCompleter = Completer<Conversation>();
      final ctrl = AppController(storage: storage, apiClient: api);
      addTearDown(ctrl.dispose);

      final sent = <Map<String, dynamic>>[];
      ctrl.wsSendObserverForTest = sent.add;
      ctrl.setSessionForTest(user: _testUser, activeConversationId: '');
      ctrl.setComposerInput('First prompt', external: true);

      final f1 = ctrl.sendPrompt('First prompt');
      final f2 = ctrl.sendPrompt('First prompt');
      expect(ctrl.isSendingPrompt, isTrue);

      api.createCompleter!.complete(
        const Conversation(
          id: 'c_new_1',
          userId: 'u1',
          title: 'New chat',
          modelEntryId: 'm1',
          permissionPolicy: PermissionPolicy.ask,
          containerStatus: 'none',
          createdAt: 1,
          updatedAt: 1,
        ),
      );
      await Future.wait([f1, f2]);

      // Wait longer than the 500ms draft debounce timer to ensure no racing save restores the draft.
      await Future<void>.delayed(const Duration(milliseconds: 600));

      expect(api.createCalls, 1);
      expect(
        sent.where((m) => m['type'] == 'send_prompt').length,
        1,
      );
      expect(ctrl.isSendingPrompt, isFalse);
      expect(ctrl.activeConversationId, 'c_new_1');
      expect(ctrl.composerInput, isEmpty);
      expect(ctrl.newChatDraft, isEmpty);
      expect(ctrl.draftsByConversation.containsKey('c_new_1'), isFalse);
      expect(storage.getNewChatDraft(_testUser.id), isEmpty);
      expect(
        storage.getConversationDrafts(_testUser.id).containsKey('c_new_1'),
        isFalse,
      );
    });

    test('createConversation failure unlocks sendPrompt and bumps revision while keeping draft', () async {
      SharedPreferences.setMockInitialValues({});
      FlutterSecureStorage.setMockInitialValues({});
      final storage = await StorageService.create();
      final api = _FakeConversationApiClient()
        ..createError = EnsembleApiException('Server down', 500);
      final ctrl = AppController(storage: storage, apiClient: api);
      addTearDown(ctrl.dispose);

      ctrl.setSessionForTest(user: _testUser, activeConversationId: '');
      ctrl.setComposerInput('Retry me', external: true);
      final revBefore = ctrl.composerTextRevision;

      await expectLater(
        ctrl.sendPrompt('Retry me'),
        throwsA(isA<EnsembleApiException>()),
      );

      expect(ctrl.isSendingPrompt, isFalse);
      expect(ctrl.composerInput, 'Retry me');
      expect(ctrl.newChatDraft, 'Retry me');
      expect(ctrl.composerTextRevision, greaterThan(revBefore));

      // Retry succeeds once server recovers.
      api.createError = null;
      final sent = <Map<String, dynamic>>[];
      ctrl.wsSendObserverForTest = sent.add;
      await ctrl.sendPrompt('Retry me');
      expect(sent.where((m) => m['type'] == 'send_prompt').length, 1);
      expect(ctrl.composerInput, isEmpty);
      expect(ctrl.newChatDraft, isEmpty);
      expect(storage.getNewChatDraft(_testUser.id), isEmpty);
    });

    testWidgets('ComposerBox guards double tap and Enter + Send until inputRevision updates', (tester) async {
      final sends = <String>[];
      var revision = 0;

      Widget buildBox({required String input, required int rev, bool isSending = false}) {
        return _wrapTheme(
          ComposerBox(
            input: input,
            inputRevision: rev,
            isStreaming: false,
            isSending: isSending,
            fileUploadsEnabled: false,
            voiceInputEnabled: false,
            liveVoiceEnabled: false,
            isRecordingVoice: false,
            transcribingVoice: false,
            isLiveCallActive: false,
            pendingAttachments: const [],
            permissionPolicy: PermissionPolicy.ask,
            maxPermissionPolicy: PermissionPolicy.autoAll,
            runtimeState: null,
            contextUsage: null,
            autoCompactEnabled: false,
            hasConversation: false,
            onInputChanged: (_) {},
            onSend: (text, {deliveryMode = 'steer'}) => sends.add(text),
            onCancelTurn: () {},
            onChangePermissionPolicy: (_) {},
            onChangeMode: (_) {},
            onAttachBytes: ({
              required name,
              required bytes,
              mimeType,
              filePath,
            }) async {},
            onRemoveAttachment: (_) {},
            onCompactContext: () async {},
            onToggleVoiceInput: () {},
            onToggleLiveCall: () {},
          ),
        );
      }

      await tester.pumpWidget(buildBox(input: 'Hello world', rev: revision));
      final sendBtn = find.byKey(const ValueKey('composer-send-button'));

      await tester.tap(sendBtn);
      await tester.tap(sendBtn);
      await tester.pump();
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pump();

      expect(sends, ['Hello world']);

      // Controller bumps revision (e.g. error retry or clear) -> unlocks again.
      revision++;
      await tester.pumpWidget(buildBox(input: 'Second prompt', rev: revision));
      await tester.pump();
      await tester.tap(sendBtn);
      await tester.pump();

      expect(sends, ['Hello world', 'Second prompt']);
    });

    testWidgets('WorkspaceScreen wires isSending to ComposerBox and unlocks after cross-chat early return', (tester) async {
      SharedPreferences.setMockInitialValues({});
      FlutterSecureStorage.setMockInitialValues({});
      final storage = await StorageService.create();
      final api = _FakeConversationApiClient()
        ..createCompleter = Completer<Conversation>()
        ..nextDetail = const ConversationDetailResponse(
          conversation: Conversation(
            id: 'c2',
            userId: 'u1',
            title: 'Existing chat',
            modelEntryId: 'm1',
            permissionPolicy: PermissionPolicy.ask,
            containerStatus: 'none',
            createdAt: 1,
            updatedAt: 2,
          ),
          messages: [],
          artifacts: [],
          runtimeState: null,
        );
      final ctrl = AppController(storage: storage, apiClient: api);
      addTearDown(ctrl.dispose);

      final sent = <Map<String, dynamic>>[];
      ctrl.wsSendObserverForTest = sent.add;
      ctrl.setSessionForTest(
        user: _testUser,
        activeConversationId: '',
      );
      ctrl.handleWsMessageForTest({
        'type': 'conversation_updated',
        'conversation': {
          'id': 'c2',
          'userId': 'u1',
          'title': 'Existing chat',
          'modelEntryId': 'm1',
          'permissionPolicy': 'ask',
          'containerStatus': 'none',
          'createdAt': 1,
          'updatedAt': 2,
        },
      });

      await tester.pumpWidget(
        MaterialApp(
          theme: buildEnsembleTheme(dark: true),
          home: WorkspaceScreen(controller: ctrl),
        ),
      );
      await tester.pumpAndSettle();

      final composerFinder = find.byType(ComposerBox);
      expect(tester.widget<ComposerBox>(composerFinder).isSending, isFalse);

      final textFieldFinder = find.descendant(
        of: composerFinder,
        matching: find.byType(TextField),
      );
      await tester.enterText(textFieldFinder, 'New chat prompt');
      await tester.pump();
      await tester.tap(find.byKey(const ValueKey('composer-send-button')));
      await tester.pump();

      expect(ctrl.isSendingPrompt, isTrue);
      expect(tester.widget<ComposerBox>(composerFinder).isSending, isTrue);

      // Switch to c2 while createConversation is still in flight.
      await ctrl.openConversation('c2');
      await tester.pump();
      expect(tester.widget<ComposerBox>(composerFinder).isSending, isTrue);

      // Completing createConversation hits the early return (_openSeq != startOpenSeq)
      // and must flip isSending back to false on WorkspaceScreen's ComposerBox.
      api.createCompleter!.complete(
        const Conversation(
          id: 'c_aborted',
          userId: 'u1',
          title: 'Aborted chat',
          modelEntryId: 'm1',
          permissionPolicy: PermissionPolicy.ask,
          containerStatus: 'none',
          createdAt: 1,
          updatedAt: 1,
        ),
      );
      await tester.pumpAndSettle();

      expect(ctrl.isSendingPrompt, isFalse);
      expect(tester.widget<ComposerBox>(composerFinder).isSending, isFalse);
      expect(ctrl.activeConversationId, 'c2');
      expect(sent.where((m) => m['type'] == 'send_prompt'), isEmpty);

      // Sending in c2 works cleanly afterwards.
      await tester.enterText(textFieldFinder, 'Prompt in c2');
      await tester.pump();
      await tester.tap(find.byKey(const ValueKey('composer-send-button')));
      await tester.pumpAndSettle();

      expect(
        sent.where((m) => m['type'] == 'send_prompt' && m['conversationId'] == 'c2').length,
        1,
      );
    });

    test('sendPrompt early returns for empty text or uploading attachment bump revision to unlock composer', () async {
      SharedPreferences.setMockInitialValues({});
      FlutterSecureStorage.setMockInitialValues({});
      final storage = await StorageService.create();
      final ctrl = AppController(
        storage: storage,
        apiClient: _FakeConversationApiClient(),
      );
      addTearDown(ctrl.dispose);

      ctrl.setSessionForTest(user: _testUser, activeConversationId: 'c1');

      final revBeforeEmpty = ctrl.composerTextRevision;
      await ctrl.sendPrompt('   ');
      expect(ctrl.isSendingPrompt, isFalse);
      expect(ctrl.composerTextRevision, greaterThan(revBeforeEmpty));

      // Trigger an in-flight upload (stays 'uploading') and verify sendPrompt unlocks.
      unawaited(
        ctrl.stageAttachmentBytes(
          name: 'doc.txt',
          bytes: Uint8List.fromList([1, 2, 3]),
          mimeType: 'text/plain',
        ),
      );
      expect(ctrl.pendingAttachments.single.status, 'uploading');
      final revBeforeUpload = ctrl.composerTextRevision;
      await ctrl.sendPrompt('Hello with uploading file');
      expect(ctrl.isSendingPrompt, isFalse);
      expect(ctrl.composerTextRevision, greaterThan(revBeforeUpload));
    });
  });

  group('#72 stop during workspace setup', () {
    test('cancelTurn clears setup indicator immediately and treats subsequent close/error events as clean stop', () async {
      SharedPreferences.setMockInitialValues({});
      FlutterSecureStorage.setMockInitialValues({});
      final storage = await StorageService.create();
      final api = _FakeConversationApiClient();
      final ctrl = AppController(storage: storage, apiClient: api);
      addTearDown(ctrl.dispose);

      final sent = <Map<String, dynamic>>[];
      ctrl.wsSendObserverForTest = sent.add;
      ctrl.setSessionForTest(
        user: _testUser,
        activeConversationId: 'c1',
        messages: const [
          ChatMessage(
            id: 'm1',
            conversationId: 'c1',
            userId: 'u1',
            role: 'assistant',
            content: '',
            isStreaming: true,
            createdAt: 100,
          ),
        ],
      );

      ctrl.handleWsMessageForTest({
        'type': 'conversation_updated',
        'conversation': {
          'id': 'c1',
          'userId': 'u1',
          'title': 'Setup chat',
          'modelEntryId': 'm1',
          'permissionPolicy': 'ask',
          'containerStatus': 'starting',
          'isRunning': true,
          'createdAt': 1,
          'updatedAt': 1,
        },
      });
      ctrl.handleWsMessageForTest({
        'type': 'container_progress',
        'conversationId': 'c1',
        'progress': {
          'step': 'container',
          'progress': 35,
          'label': 'Setting up workspace...',
        },
      });
      ctrl.handleWsMessageForTest({
        'type': 'session_state',
        'state': {
          'conversationId': 'c1',
          'status': 'streaming',
          'containerStatus': 'starting',
          'progress': {
            'step': 'container',
            'progress': 35,
            'label': 'Setting up workspace...',
          },
          'notice': 'Setting up workspace...',
        },
      });

      expect(ctrl.containerProgress, isNotNull);
      expect(ctrl.runtimeState?.notice, 'Setting up workspace...');
      expect(ctrl.isStreaming, isTrue);

      ctrl.cancelTurn();

      expect(
        sent.any((m) => m['type'] == 'cancel_turn' && m['conversationId'] == 'c1'),
        isTrue,
      );
      expect(ctrl.containerProgress, isNull);
      expect(ctrl.runtimeState?.progress, isNull);
      expect(ctrl.runtimeState?.notice, isNull);
      expect(ctrl.runtimeState?.error, isNull);
      expect(ctrl.runtimeState?.status, 'idle');
      expect(ctrl.isStreaming, isFalse);
      expect(ctrl.messages.single.stopReason, 'cancelled');
      expect(ctrl.messages.single.error, isNull);
      expect(ctrl.activeConversation?.isRunning, isFalse);

      // Late stale setup/error/close events must all remain clean.
      ctrl.handleWsMessageForTest({
        'type': 'container_progress',
        'conversationId': 'c1',
        'progress': {
          'step': 'container',
          'progress': 60,
          'label': 'Setting up workspace...',
        },
      });
      ctrl.handleWsMessageForTest({
        'type': 'conversation_running',
        'conversationId': 'c1',
        'running': true,
      });
      ctrl.handleWsMessageForTest({
        'type': 'session_state',
        'state': {
          'conversationId': 'c1',
          'status': 'error',
          'containerStatus': 'stopped',
          'notice': 'Setting up workspace...',
          'error': 'ACP connection closed',
          'progress': {
            'step': 'container',
            'progress': 60,
            'label': 'Setting up workspace...',
          },
        },
      });
      ctrl.handleWsMessageForTest({
        'type': 'turn_complete',
        'conversationId': 'c1',
        'messageId': 'm1',
        'stopReason': 'cancelled',
        'error': 'ACP connection closed',
      });
      ctrl.handleWsMessageForTest({
        'type': 'message_snapshot',
        'message': {
          'id': 'm1',
          'conversationId': 'c1',
          'userId': 'u1',
          'role': 'assistant',
          'content': '',
          'isStreaming': false,
          'stopReason': 'cancelled',
          'error': 'ACP connection closed',
          'createdAt': 100,
        },
      });
      ctrl.handleWsMessageForTest({
        'type': 'error',
        'conversationId': 'c1',
        'error': 'ACP connection closed',
      });

      expect(ctrl.containerProgress, isNull);
      expect(ctrl.runtimeState?.notice, isNull);
      expect(ctrl.runtimeState?.error, isNull);
      expect(ctrl.runtimeState?.status, 'idle');
      expect(ctrl.isStreaming, isFalse);
      expect(ctrl.messages.single.error, isNull);
      expect(ctrl.activeConversation?.isRunning, isFalse);

      // Next message in the same chat re-enables setup progress and streaming normally.
      sent.clear();
      await ctrl.sendPrompt('Next prompt');
      expect(
        sent.any((m) => m['type'] == 'send_prompt' && m['conversationId'] == 'c1'),
        isTrue,
      );
      ctrl.handleWsMessageForTest({
        'type': 'container_progress',
        'conversationId': 'c1',
        'progress': {
          'step': 'container',
          'progress': 20,
          'label': 'Setting up workspace...',
        },
      });
      expect(ctrl.containerProgress?.label, 'Setting up workspace...');
      ctrl.handleWsMessageForTest({
        'type': 'turn_complete',
        'conversationId': 'c1',
        'messageId': 'm1',
        'stopReason': 'end_turn',
      });
      expect(ctrl.containerProgress, isNull);
    });

    test('server-initiated cancelled turn_complete suppresses ACP connection closed error and clears setup state', () async {
      SharedPreferences.setMockInitialValues({});
      FlutterSecureStorage.setMockInitialValues({});
      final storage = await StorageService.create();
      final ctrl = AppController(
        storage: storage,
        apiClient: _FakeConversationApiClient(),
      );
      addTearDown(ctrl.dispose);

      ctrl.setSessionForTest(
        user: _testUser,
        activeConversationId: 'c1',
        messages: const [
          ChatMessage(
            id: 'm1',
            conversationId: 'c1',
            userId: 'u1',
            role: 'assistant',
            content: '',
            isStreaming: true,
            createdAt: 100,
          ),
        ],
      );
      ctrl.handleWsMessageForTest({
        'type': 'container_progress',
        'conversationId': 'c1',
        'progress': {
          'step': 'container',
          'progress': 40,
          'label': 'Setting up workspace...',
        },
      });
      ctrl.handleWsMessageForTest({
        'type': 'turn_complete',
        'conversationId': 'c1',
        'messageId': 'm1',
        'stopReason': 'cancelled',
        'error': 'ACP connection closed',
      });

      expect(ctrl.containerProgress, isNull);
      expect(ctrl.messages.single.isStreaming, isFalse);
      expect(ctrl.messages.single.stopReason, 'cancelled');
      expect(ctrl.messages.single.error, isNull);
    });

    test('stale conversation_updated with isRunning:true after Stop keeps conversation stopped (#82)', () async {
      SharedPreferences.setMockInitialValues({});
      FlutterSecureStorage.setMockInitialValues({});
      final storage = await StorageService.create();
      final ctrl = AppController(
        storage: storage,
        apiClient: _FakeConversationApiClient(),
      );
      addTearDown(ctrl.dispose);

      ctrl.setSessionForTest(
        user: _testUser,
        activeConversationId: 'c1',
      );
      ctrl.handleWsMessageForTest({
        'type': 'conversation_updated',
        'conversation': {
          'id': 'c1',
          'userId': 'u1',
          'title': 'Original title',
          'modelEntryId': 'm1',
          'permissionPolicy': 'ask',
          'containerStatus': 'starting',
          'isRunning': true,
          'createdAt': 1,
          'updatedAt': 1,
        },
      });

      ctrl.cancelTurn();
      expect(ctrl.activeConversation?.isRunning, isFalse);

      // Stale conversation_updated before server ack.
      ctrl.handleWsMessageForTest({
        'type': 'conversation_updated',
        'conversation': {
          'id': 'c1',
          'userId': 'u1',
          'title': 'Updated title',
          'modelEntryId': 'm1',
          'permissionPolicy': 'ask',
          'containerStatus': 'starting',
          'isRunning': true,
          'createdAt': 1,
          'updatedAt': 2,
        },
      });
      expect(ctrl.activeConversation?.isRunning, isFalse);
      expect(ctrl.activeConversation?.title, 'Updated title');

      // Even after conversation_running: false ack, stale conversation_updated stays stopped.
      ctrl.handleWsMessageForTest({
        'type': 'conversation_running',
        'conversationId': 'c1',
        'running': false,
      });
      ctrl.handleWsMessageForTest({
        'type': 'conversation_updated',
        'conversation': {
          'id': 'c1',
          'userId': 'u1',
          'title': 'Updated title 2',
          'modelEntryId': 'm1',
          'permissionPolicy': 'ask',
          'containerStatus': 'stopped',
          'isRunning': true,
          'createdAt': 1,
          'updatedAt': 3,
        },
      });
      expect(ctrl.activeConversation?.isRunning, isFalse);
      expect(ctrl.activeConversation?.title, 'Updated title 2');
    });

    test('new turn from another client clears _userStoppedConversations (#83)', () async {
      SharedPreferences.setMockInitialValues({});
      FlutterSecureStorage.setMockInitialValues({});
      final storage = await StorageService.create();
      final ctrl = AppController(
        storage: storage,
        apiClient: _FakeConversationApiClient(),
      );
      addTearDown(ctrl.dispose);

      ctrl.setSessionForTest(
        user: _testUser,
        activeConversationId: 'c1',
        messages: const [
          ChatMessage(
            id: 'u_old',
            conversationId: 'c1',
            userId: 'u1',
            role: 'user',
            content: 'Old prompt',
            createdAt: 90,
          ),
          ChatMessage(
            id: 'a_old',
            conversationId: 'c1',
            userId: 'u1',
            role: 'assistant',
            content: '',
            isStreaming: true,
            createdAt: 100,
          ),
        ],
      );
      ctrl.handleWsMessageForTest({
        'type': 'conversation_updated',
        'conversation': {
          'id': 'c1',
          'userId': 'u1',
          'title': 'Shared chat',
          'modelEntryId': 'm1',
          'permissionPolicy': 'ask',
          'containerStatus': 'starting',
          'isRunning': true,
          'createdAt': 1,
          'updatedAt': 1,
        },
      });

      ctrl.cancelTurn();
      expect(ctrl.activeConversation?.isRunning, isFalse);

      // Re-emitted existing user message must NOT clear the stop guard.
      ctrl.handleWsMessageForTest({
        'type': 'message_created',
        'message': {
          'id': 'u_old',
          'conversationId': 'c1',
          'userId': 'u1',
          'role': 'user',
          'content': 'Old prompt',
          'createdAt': 90,
        },
      });
      ctrl.handleWsMessageForTest({
        'type': 'container_progress',
        'conversationId': 'c1',
        'progress': {
          'step': 'container',
          'progress': 50,
          'label': 'Stale setup',
        },
      });
      expect(ctrl.containerProgress, isNull);

      // Brand-new user message from web client clears the stop guard immediately.
      ctrl.handleWsMessageForTest({
        'type': 'message_created',
        'message': {
          'id': 'u_web_2',
          'conversationId': 'c1',
          'userId': 'u1',
          'role': 'user',
          'content': 'Prompt from web',
          'createdAt': 200,
        },
      });
      ctrl.handleWsMessageForTest({
        'type': 'conversation_running',
        'conversationId': 'c1',
        'running': true,
      });
      ctrl.handleWsMessageForTest({
        'type': 'container_progress',
        'conversationId': 'c1',
        'progress': {
          'step': 'container',
          'progress': 25,
          'label': 'Setting up workspace...',
        },
      });
      ctrl.handleWsMessageForTest({
        'type': 'message_created',
        'message': {
          'id': 'a_web_2',
          'conversationId': 'c1',
          'userId': 'u1',
          'role': 'assistant',
          'content': '',
          'isStreaming': true,
          'createdAt': 210,
        },
      });
      ctrl.handleWsMessageForTest({
        'type': 'turn_delta',
        'conversationId': 'c1',
        'messageId': 'a_web_2',
        'deltaType': 'text',
        'delta': 'Hello from web turn',
      });
      ctrl.handleWsMessageForTest({
        'type': 'turn_complete',
        'conversationId': 'c1',
        'messageId': 'a_web_2',
        'stopReason': 'end_turn',
      });

      expect(ctrl.activeConversation?.isRunning, isTrue);
      expect(ctrl.containerProgress, isNull);
      expect(
        ctrl.messages.firstWhere((m) => m.id == 'a_web_2').content,
        'Hello from web turn',
      );

      // Stop again, verify PR #55 stop sequence ack allows post-ack regenerate
      // (conversation_running: true with no new user message) to clear stop guard.
      ctrl.cancelTurn();
      ctrl.handleWsMessageForTest({
        'type': 'conversation_running',
        'conversationId': 'c1',
        'running': true,
      });
      // Stale pre-ack running:true is ignored.
      expect(ctrl.activeConversation?.isRunning, isFalse);

      // PR #55 stop sequence.
      ctrl.handleWsMessageForTest({
        'type': 'container_progress',
        'conversationId': 'c1',
        'progress': {'step': 'stopped', 'progress': 0, 'label': 'Stopped'},
      });
      ctrl.handleWsMessageForTest({
        'type': 'session_state',
        'state': {
          'conversationId': 'c1',
          'status': 'idle',
          'containerStatus': 'stopped',
          'containerName': 'ens-c1',
          'progress': null,
          'notice': null,
          'error': null,
        },
      });
      ctrl.handleWsMessageForTest({
        'type': 'turn_complete',
        'conversationId': 'c1',
        'messageId': 'a_web_2',
        'stopReason': 'cancelled',
      });
      ctrl.handleWsMessageForTest({
        'type': 'conversation_running',
        'conversationId': 'c1',
        'running': false,
      });

      // Regenerate from another client emits conversation_running: true post-ack.
      ctrl.handleWsMessageForTest({
        'type': 'conversation_running',
        'conversationId': 'c1',
        'running': true,
      });
      ctrl.handleWsMessageForTest({
        'type': 'container_progress',
        'conversationId': 'c1',
        'progress': {
          'step': 'container',
          'progress': 30,
          'label': 'Starting again...',
        },
      });
      expect(ctrl.activeConversation?.isRunning, isTrue);
      expect(ctrl.containerProgress?.label, 'Starting again...');
    });

    test('new user message via message_snapshot clears stop guard (#83)', () async {
      SharedPreferences.setMockInitialValues({});
      FlutterSecureStorage.setMockInitialValues({});
      final storage = await StorageService.create();
      final ctrl = AppController(
        storage: storage,
        apiClient: _FakeConversationApiClient(),
      );
      addTearDown(ctrl.dispose);

      ctrl.setSessionForTest(user: _testUser, activeConversationId: 'c1');
      ctrl.cancelTurn();

      ctrl.handleWsMessageForTest({
        'type': 'message_snapshot',
        'message': {
          'id': 'u_snap_new',
          'conversationId': 'c1',
          'userId': 'u1',
          'role': 'user',
          'content': 'New snapshot prompt',
          'createdAt': 300,
        },
      });
      ctrl.handleWsMessageForTest({
        'type': 'container_progress',
        'conversationId': 'c1',
        'progress': {
          'step': 'container',
          'progress': 15,
          'label': 'Preparing...',
        },
      });
      expect(ctrl.containerProgress?.label, 'Preparing...');
    });

    test('openConversation and session_state filter stopped/cancelled/canceled progress steps', () async {
      SharedPreferences.setMockInitialValues({});
      FlutterSecureStorage.setMockInitialValues({});
      final storage = await StorageService.create();
      final api = _FakeConversationApiClient();
      final ctrl = AppController(storage: storage, apiClient: api);
      addTearDown(ctrl.dispose);

      ctrl.setSessionForTest(user: _testUser, activeConversationId: 'c1');

      for (final step in ['stopped', 'cancelled', 'canceled']) {
        api.nextDetail = ConversationDetailResponse(
          conversation: const Conversation(
            id: 'c1',
            userId: 'u1',
            title: 'Chat',
            modelEntryId: 'm1',
            permissionPolicy: PermissionPolicy.ask,
            containerStatus: 'stopped',
            createdAt: 1,
            updatedAt: 2,
          ),
          messages: const [],
          artifacts: const [],
          runtimeState: SessionRuntimeState(
            conversationId: 'c1',
            status: 'starting',
            containerStatus: 'stopped',
            progress: ContainerProgress(step: step, progress: 0, label: 'Stopped'),
          ),
        );
        await ctrl.openConversation('c1');
        expect(ctrl.containerProgress, isNull, reason: 'openConversation step=$step');

        // Seed an active setup banner, then confirm session_state with terminal step clears it.
        ctrl.handleWsMessageForTest({
          'type': 'container_progress',
          'conversationId': 'c1',
          'progress': {
            'step': 'container',
            'progress': 40,
            'label': 'Setting up workspace...',
          },
        });
        expect(ctrl.containerProgress, isNotNull);

        ctrl.handleWsMessageForTest({
          'type': 'session_state',
          'state': {
            'conversationId': 'c1',
            'status': 'starting',
            'containerStatus': 'stopped',
            'progress': {'step': step, 'progress': 0, 'label': 'Stopped'},
          },
        });
        expect(ctrl.containerProgress, isNull, reason: 'session_state step=$step');
      }
    });

    testWidgets('ContainerProgressBanner collapses when progress and notice clear', (tester) async {
      await tester.pumpWidget(
        _wrapTheme(
          const ContainerProgressBanner(
            progress: ContainerProgress(
              step: 'container',
              progress: 40,
              label: 'Setting up workspace...',
            ),
            notice: 'Setting up workspace...',
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('Setting up workspace...'), findsOneWidget);

      await tester.pumpWidget(
        _wrapTheme(const ContainerProgressBanner(progress: null, notice: null)),
      );
      await tester.pumpAndSettle();
      expect(
        tester.getSize(find.byType(ContainerProgressBanner)).height,
        0,
      );
    });
  });

  group('#73 inline edit-message box sizing', () {
    testWidgets('edit box uses full chat column width, auto-grows up to 12 lines, and keeps controls visible', (tester) async {
      tester.view.physicalSize = const Size(1200, 900);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      String? editedText;
      final msg = ChatMessage(
        id: 'u_msg_1',
        conversationId: 'c1',
        userId: 'u1',
        role: 'user',
        content: 'Short message',
        createdAt: 1,
      );

      await tester.pumpWidget(
        _wrapTheme(
          Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 768),
              child: MessageItemView(
                message: msg,
                modelIcon: ModelIconKey.spark,
                artifacts: const [],
                activeArtifactId: null,
                tasksEnabled: false,
                resolveDownloadUrl: (_, p) => p,
                fetchBytes: (_) async => Uint8List(0),
                onOpenArtifact: (_) {},
                onResolvePermission: (_, {optionId, cancelled = false}) {},
                onEditUserMessage: (txt) => editedText = txt,
              ),
            ),
          ),
        ),
      );

      // Enter edit mode.
      await tester.tap(find.byIcon(LucideIcons.pencil));
      await tester.pumpAndSettle();

      final boxFinder = find.byKey(const ValueKey('message-edit-box'));
      final fieldFinder = find.byKey(const ValueKey('message-edit-field'));
      final cancelFinder = find.byKey(const ValueKey('message-edit-cancel'));
      final saveFinder = find.byKey(const ValueKey('message-edit-save'));

      expect(boxFinder, findsOneWidget);
      expect(tester.getSize(boxFinder).width, 768.0);
      expect(find.byType(AnimatedSize), findsWidgets);

      final textField = tester.widget<TextField>(fieldFinder);
      expect(textField.minLines, 1);
      expect(textField.maxLines, 12);
      expect(textField.keyboardType, TextInputType.multiline);

      final initialHeight = tester.getSize(fieldFinder).height;

      // Enter 20 lines of text: field grows (capped at 12 lines) and Cancel/Send remain visible.
      final longText = List.generate(20, (i) => 'Line ${i + 1}').join('\n');
      await tester.enterText(fieldFinder, longText);
      await tester.pumpAndSettle();

      final grownHeight = tester.getSize(fieldFinder).height;
      expect(grownHeight, greaterThan(initialHeight));
      expect(cancelFinder, findsOneWidget);
      expect(saveFinder, findsOneWidget);

      // Empty text disables Send while keeping it visible.
      await tester.enterText(fieldFinder, '   ');
      await tester.pump();
      expect(tester.widget<FilledButton>(saveFinder).onPressed, isNull);

      // Save updated message.
      await tester.enterText(fieldFinder, 'Updated message\nwith newline');
      await tester.pump();
      await tester.tap(saveFinder);
      await tester.pumpAndSettle();

      expect(editedText, 'Updated message\nwith newline');
      expect(boxFinder, findsNothing);
    });

    testWidgets('cancelling edit restores original message without calling callback', (tester) async {
      String? editedText;
      const msg = ChatMessage(
        id: 'u_msg_2',
        conversationId: 'c1',
        userId: 'u1',
        role: 'user',
        content: 'Original text',
        createdAt: 1,
      );

      await tester.pumpWidget(
        _wrapTheme(
          MessageItemView(
            message: msg,
            modelIcon: ModelIconKey.spark,
            artifacts: const [],
            activeArtifactId: null,
            tasksEnabled: false,
            resolveDownloadUrl: (_, p) => p,
            fetchBytes: (_) async => Uint8List(0),
            onOpenArtifact: (_) {},
            onResolvePermission: (_, {optionId, cancelled = false}) {},
            onEditUserMessage: (txt) => editedText = txt,
          ),
        ),
      );

      await tester.tap(find.byIcon(LucideIcons.pencil));
      await tester.pumpAndSettle();
      await tester.enterText(
        find.byKey(const ValueKey('message-edit-field')),
        'Changed text',
      );
      await tester.tap(find.byKey(const ValueKey('message-edit-cancel')));
      await tester.pumpAndSettle();

      expect(editedText, isNull);
      expect(find.text('Original text'), findsOneWidget);
    });
  });
}
