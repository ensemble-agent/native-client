import 'dart:async';
import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:ensemble_client/models/ensemble_types.dart';
import 'package:ensemble_client/services/ensemble_api_client.dart';
import 'package:ensemble_client/services/storage_service.dart';
import 'package:ensemble_client/state/app_controller.dart';
import 'package:ensemble_client/theme/ensemble_theme.dart';
import 'package:ensemble_client/widgets/composer.dart';
import 'package:ensemble_client/widgets/message_item.dart';

// Minimal valid 1x1 transparent PNG.
final _tinyPngBytes = base64Decode(
  'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII=',
);
final _tinyPngBase64 = base64Encode(_tinyPngBytes);

const _testUser = UserPublic(
  id: 'u1',
  username: 'tester',
  email: 'tester@example.com',
  role: 'user',
  createdAt: 1700000000000,
);

const _imgAttachment = ChatAttachment(
  id: 'att_img_1',
  name: 'diagram.png',
  workspacePath: 'uploads/diagram.png',
  mimeType: 'image/png',
  size: 128,
  category: 'image',
  attachedToContext: true,
);

const _docAttachment = ChatAttachment(
  id: 'att_doc_1',
  name: 'notes.md',
  workspacePath: 'uploads/notes.md',
  mimeType: 'text/markdown',
  size: 512,
  category: 'text',
  attachedToContext: true,
);

class _FakeBranchApiClient extends EnsembleApiClient {
  _FakeBranchApiClient() : super(baseUrl: 'http://localhost:3001');

  int truncateCalls = 0;
  int editCalls = 0;
  int switchCalls = 0;
  int createCalls = 0;
  String? lastEditConversationId;
  String? lastEditMessageId;
  String? lastEditContent;
  List<ChatAttachment>? lastEditAttachments;
  PermissionPolicy? lastEditPolicy;
  String? lastSwitchMessageId;
  PermissionPolicy? lastCreatedPolicy;

  Object? editError;
  Object? switchError;
  ({String? parentMessageId, List<ChatMessage> messages})? nextEditResult;
  ({List<ChatMessage> messages, ConversationContextUsage? usage})?
      nextSwitchResult;

  Completer<Conversation>? patchCompleter;

  @override
  Future<List<ChatMessage>> truncateConversationMessages(
    String id,
    int createdAt,
  ) async {
    truncateCalls++;
    return const [];
  }

  @override
  Future<({String? parentMessageId, List<ChatMessage> messages})> editMessage({
    required String conversationId,
    required String messageId,
    required String content,
    List<ChatAttachment>? attachments,
    String? modelEntryId,
    PermissionPolicy? permissionPolicy,
    ThinkingLevel? thinkingLevel,
    bool includeThinkingLevel = false,
  }) async {
    editCalls++;
    lastEditConversationId = conversationId;
    lastEditMessageId = messageId;
    lastEditContent = content;
    lastEditAttachments = attachments;
    lastEditPolicy = permissionPolicy;
    if (editError != null) throw editError!;
    return nextEditResult ?? (parentMessageId: null, messages: <ChatMessage>[]);
  }

  @override
  Future<({List<ChatMessage> messages, ConversationContextUsage? usage})>
      switchMessageVersion({
    required String conversationId,
    required String messageId,
  }) async {
    switchCalls++;
    lastSwitchMessageId = messageId;
    if (switchError != null) throw switchError!;
    return nextSwitchResult ?? (messages: <ChatMessage>[], usage: null);
  }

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
    lastCreatedPolicy = permissionPolicy;
    return Conversation(
      id: 'c_new_$createCalls',
      userId: 'u1',
      title: 'New chat',
      modelEntryId: modelEntryId ?? 'm1',
      permissionPolicy: permissionPolicy ?? PermissionPolicy.ask,
      thinkingLevel: thinkingLevel,
      containerStatus: 'none',
      createdAt: 1,
      updatedAt: 1,
    );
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
    if (patchCompleter != null) {
      return patchCompleter!.future;
    }
    return Conversation(
      id: id,
      userId: 'u1',
      title: title ?? 'Chat',
      modelEntryId: modelEntryId ?? 'm1',
      permissionPolicy: permissionPolicy ?? PermissionPolicy.ask,
      thinkingLevel: thinkingLevel,
      containerStatus: 'none',
      pinned: pinned ?? false,
      createdAt: 1,
      updatedAt: 2,
    );
  }
}

Widget _wrapTheme(Widget child, {Size? size}) {
  return MaterialApp(
    theme: buildEnsembleTheme(dark: true),
    home: Scaffold(
      body: size == null
          ? child
          : Center(
              child: SizedBox(
                width: size.width,
                height: size.height,
                child: child,
              ),
            ),
    ),
  );
}

void main() {
  group('ChatMessage branching & ToolCall image parsing', () {
    test('ChatMessage parses branch fields, copyWith, toJson, and equality', () {
      final raw = <String, dynamic>{
        'id': 'u_v2',
        'conversationId': 'c1',
        'userId': 'u1',
        'role': 'user',
        'content': 'Edited prompt',
        'attachments': [_imgAttachment.toJson()],
        'parentId': 'a_root',
        'selectedChildId': 'a_v2',
        'versionIndex': 1,
        'versionCount': 2,
        'siblingIds': ['u_v1', 'u_v2'],
        'createdAt': 200,
      };

      final msg = ChatMessage.fromJson(raw);
      expect(msg.parentId, 'a_root');
      expect(msg.selectedChildId, 'a_v2');
      expect(msg.versionIndex, 1);
      expect(msg.versionCount, 2);
      expect(msg.siblingIds, ['u_v1', 'u_v2']);
      expect(msg.attachments.single.category, 'image');
      expect(msg.attachments.single.attachedToContext, isTrue);

      final roundTrip = ChatMessage.fromJson(msg.toJson());
      expect(roundTrip, equals(msg));

      final modified = msg.copyWith(
        versionIndex: 0,
        siblingIds: ['u_v1', 'u_v2', 'u_v3'],
        versionCount: 3,
      );
      expect(modified, isNot(equals(msg)));
      expect(modified.versionCount, 3);
      expect(modified.siblingIds.length, 3);

      // Defaults when branch fields are omitted (older server payloads).
      final minimal = ChatMessage.fromJson({
        'id': 'm0',
        'conversationId': 'c1',
        'userId': 'u1',
        'role': 'user',
        'content': 'hi',
        'createdAt': 1,
      });
      expect(minimal.parentId, isNull);
      expect(minimal.selectedChildId, isNull);
      expect(minimal.versionIndex, 0);
      expect(minimal.versionCount, 1);
      expect(minimal.siblingIds, isEmpty);
    });

    test('ToolCallContentPart parses flat and nested ACP image content blocks', () {
      final flat = ToolCallContentPart.fromJson({
        'type': 'image',
        'mimeType': 'image/png',
        'data': _tinyPngBase64,
        'path': 'out.png',
      });
      expect(flat.type, 'image');
      expect(flat.mimeType, 'image/png');
      expect(flat.data, _tinyPngBase64);
      expect(flat.path, 'out.png');
      expect(ToolCallContentPart.fromJson(flat.toJson()), equals(flat));

      final nested = ToolCallContentPart.fromJson({
        'type': 'content',
        'content': {
          'type': 'image',
          'mimeType': 'image/webp',
          'data': _tinyPngBase64,
        },
      });
      expect(nested.type, 'image');
      expect(nested.mimeType, 'image/webp');
      expect(nested.data, _tinyPngBase64);
    });
  });

  group('AppController non-destructive branching & messages_replaced', () {
    test('messages_replaced replaces active messages and updates messageCount', () async {
      SharedPreferences.setMockInitialValues({});
      FlutterSecureStorage.setMockInitialValues({});
      final storage = await StorageService.create();
      final ctrl = AppController(
        storage: storage,
        apiClient: _FakeBranchApiClient(),
      );
      addTearDown(ctrl.dispose);

      ctrl.setSessionForTest(
        user: _testUser,
        activeConversationId: 'c1',
        messages: const [
          ChatMessage(
            id: 'old_1',
            conversationId: 'c1',
            userId: 'u1',
            role: 'user',
            content: 'Old',
            createdAt: 1,
          ),
        ],
      );
      ctrl.handleWsMessageForTest({
        'type': 'conversation_updated',
        'conversation': {
          'id': 'c1',
          'userId': 'u1',
          'title': 'Branch chat',
          'modelEntryId': 'm1',
          'permissionPolicy': 'ask',
          'containerStatus': 'none',
          'messageCount': 1,
          'createdAt': 1,
          'updatedAt': 1,
        },
      });

      // Event for another conversation is ignored.
      ctrl.handleWsMessageForTest({
        'type': 'messages_replaced',
        'conversationId': 'c_other',
        'messages': const [],
      });
      expect(ctrl.messages.map((m) => m.id), ['old_1']);

      // Event for active conversation replaces messages and updates messageCount.
      ctrl.handleWsMessageForTest({
        'type': 'messages_replaced',
        'conversationId': 'c1',
        'messages': [
          {
            'id': 'u_v1',
            'conversationId': 'c1',
            'userId': 'u1',
            'role': 'user',
            'content': 'Branch 1',
            'versionIndex': 0,
            'versionCount': 2,
            'siblingIds': ['u_v1', 'u_v2'],
            'createdAt': 10,
          },
          {
            'id': 'a_v1',
            'conversationId': 'c1',
            'userId': 'u1',
            'role': 'assistant',
            'content': 'Reply 1',
            'createdAt': 11,
          },
        ],
      });

      expect(ctrl.messages.map((m) => m.id), ['u_v1', 'a_v1']);
      expect(ctrl.messages.first.versionCount, 2);
      expect(ctrl.activeConversation?.messageCount, 2);
    });

    test('editUserMessage keeps attachments, clears following history, and switch restores original branch', () async {
      SharedPreferences.setMockInitialValues({});
      FlutterSecureStorage.setMockInitialValues({});
      final storage = await StorageService.create();
      final api = _FakeBranchApiClient();
      final ctrl = AppController(storage: storage, apiClient: api);
      addTearDown(ctrl.dispose);

      const u1 = ChatMessage(
        id: 'u1',
        conversationId: 'c1',
        userId: 'u1',
        role: 'user',
        content: 'First',
        attachments: [_imgAttachment],
        createdAt: 10,
      );
      const a1 = ChatMessage(
        id: 'a1',
        conversationId: 'c1',
        userId: 'u1',
        role: 'assistant',
        content: 'First reply',
        createdAt: 20,
      );
      const u2 = ChatMessage(
        id: 'u2',
        conversationId: 'c1',
        userId: 'u1',
        role: 'user',
        content: 'Older target',
        attachments: [_imgAttachment, _docAttachment],
        createdAt: 30,
      );
      const a2 = ChatMessage(
        id: 'a2',
        conversationId: 'c1',
        userId: 'u1',
        role: 'assistant',
        content: 'Downstream reply',
        createdAt: 40,
      );

      ctrl.setSessionForTest(
        user: _testUser,
        activeConversationId: 'c1',
        messages: const [u1, a1, u2, a2],
      );
      await ctrl.setPermissionPolicy(PermissionPolicy.autoAll);

      api.nextEditResult = (
        parentMessageId: 'a1',
        messages: const [u1, a1],
      );

      final edited = await ctrl.editUserMessage(
        u2,
        'Edited older prompt',
        attachments: const [_imgAttachment],
      );
      expect(edited, isTrue);
      expect(api.truncateCalls, 0);
      expect(api.editCalls, 1);
      expect(api.lastEditMessageId, 'u2');
      expect(api.lastEditContent, 'Edited older prompt');
      expect(api.lastEditAttachments, const [_imgAttachment]);
      expect(api.lastEditPolicy, PermissionPolicy.autoAll);
      expect(ctrl.messages.map((m) => m.id), ['u1', 'a1']);

      // Server emits new sibling user message.
      ctrl.handleWsMessageForTest({
        'type': 'message_created',
        'message': {
          'id': 'u2_v2',
          'conversationId': 'c1',
          'userId': 'u1',
          'role': 'user',
          'content': 'Edited older prompt',
          'attachments': [_imgAttachment.toJson()],
          'parentId': 'a1',
          'versionIndex': 1,
          'versionCount': 2,
          'siblingIds': ['u2', 'u2_v2'],
          'createdAt': 50,
        },
      });
      expect(ctrl.messages.map((m) => m.id), ['u1', 'a1', 'u2_v2']);

      // Switch back to original branch u2 -> restores downstream history & contextUsage.
      api.nextSwitchResult = (
        messages: [
          u1,
          a1,
          u2.copyWith(
            versionIndex: 0,
            versionCount: 2,
            siblingIds: const ['u2', 'u2_v2'],
          ),
          a2,
        ],
        usage: const ConversationContextUsage(
          usedTokens: 1200,
          contextWindowTokens: 128000,
          usedPercent: 0.9,
          thresholdPercent: 85,
          source: 'estimated',
          compactedCount: 0,
        ),
      );
      final switched = await ctrl.switchMessageVersion('u2');
      expect(switched, isTrue);
      expect(api.switchCalls, 1);
      expect(api.lastSwitchMessageId, 'u2');
      expect(ctrl.messages.map((m) => m.id), ['u1', 'a1', 'u2', 'a2']);
      expect(ctrl.contextUsage?.usedTokens, 1200);
    });

    test('regenerateMessage uses editMessage and preserves prevUser attachments', () async {
      SharedPreferences.setMockInitialValues({});
      FlutterSecureStorage.setMockInitialValues({});
      final storage = await StorageService.create();
      final api = _FakeBranchApiClient();
      final ctrl = AppController(storage: storage, apiClient: api);
      addTearDown(ctrl.dispose);

      const u1 = ChatMessage(
        id: 'u1',
        conversationId: 'c1',
        userId: 'u1',
        role: 'user',
        content: '',
        attachments: [_imgAttachment],
        createdAt: 10,
      );
      const a1 = ChatMessage(
        id: 'a1',
        conversationId: 'c1',
        userId: 'u1',
        role: 'assistant',
        content: 'Old reply',
        createdAt: 20,
      );

      ctrl.setSessionForTest(
        user: _testUser,
        activeConversationId: 'c1',
        messages: const [u1, a1],
      );

      api.nextEditResult = (parentMessageId: null, messages: const []);
      final ok = await ctrl.regenerateMessage(a1);
      expect(ok, isTrue);
      expect(api.truncateCalls, 0);
      expect(api.editCalls, 1);
      expect(api.lastEditMessageId, 'u1');
      expect(api.lastEditContent, '');
      expect(api.lastEditAttachments, const [_imgAttachment]);
    });

    test('editUserMessage shows toast on 404 without losing local messages', () async {
      SharedPreferences.setMockInitialValues({});
      FlutterSecureStorage.setMockInitialValues({});
      final storage = await StorageService.create();
      final api = _FakeBranchApiClient()
        ..editError = EnsembleApiException('Not found', 404);
      final ctrl = AppController(storage: storage, apiClient: api);
      addTearDown(ctrl.dispose);

      const u1 = ChatMessage(
        id: 'u1',
        conversationId: 'c1',
        userId: 'u1',
        role: 'user',
        content: 'Keep me',
        createdAt: 10,
      );
      ctrl.setSessionForTest(
        user: _testUser,
        activeConversationId: 'c1',
        messages: const [u1],
      );

      final ok = await ctrl.editUserMessage(u1, 'New text');
      expect(ok, isFalse);
      expect(ctrl.messages.map((m) => m.id), ['u1']);
      expect(ctrl.toastMessage, isNotNull);
      expect(ctrl.toastMessage!.toLowerCase(), contains('not supported'));
    });

    test('switchMessageVersion is blocked while streaming', () async {
      SharedPreferences.setMockInitialValues({});
      FlutterSecureStorage.setMockInitialValues({});
      final storage = await StorageService.create();
      final api = _FakeBranchApiClient();
      final ctrl = AppController(storage: storage, apiClient: api);
      addTearDown(ctrl.dispose);

      ctrl.setSessionForTest(
        user: _testUser,
        activeConversationId: 'c1',
        messages: const [
          ChatMessage(
            id: 'a1',
            conversationId: 'c1',
            userId: 'u1',
            role: 'assistant',
            content: 'Streaming...',
            isStreaming: true,
            createdAt: 10,
          ),
        ],
      );

      final ok = await ctrl.switchMessageVersion('u_other');
      expect(ok, isFalse);
      expect(api.switchCalls, 0);
      expect(ctrl.toastMessage, isNotNull);
    });
  });

  group('MessageItemView version switcher, attachments & tool image rendering', () {
    testWidgets('version switcher renders < 1/2 > at bounds and calls onSwitchVersion', (tester) async {
      String? switchedTo;
      final v1 = const ChatMessage(
        id: 'u_v1',
        conversationId: 'c1',
        userId: 'u1',
        role: 'user',
        content: 'Version one',
        versionIndex: 0,
        versionCount: 2,
        siblingIds: ['u_v1', 'u_v2'],
        createdAt: 1,
      );

      Widget buildView(ChatMessage msg, {bool isStreaming = false}) =>
          _wrapTheme(
            MessageItemView(
              message: msg,
              modelIcon: ModelIconKey.spark,
              artifacts: const [],
              activeArtifactId: null,
              tasksEnabled: false,
              isStreaming: isStreaming,
              resolveDownloadUrl: (_, p) => p,
              fetchBytes: (_) async => _tinyPngBytes,
              onOpenArtifact: (_) {},
              onResolvePermission: (_, {optionId, cancelled = false}) {},
              onSwitchVersion: (id) => switchedTo = id,
            ),
          );

      // Single version hides switcher.
      await tester.pumpWidget(
        buildView(v1.copyWith(versionCount: 1, siblingIds: const ['u_v1'])),
      );
      expect(find.byKey(const ValueKey('version-counter-u_v1')), findsNothing);

      // At 1/2: prev disabled, next enabled and switches to u_v2.
      await tester.pumpWidget(buildView(v1));
      expect(find.text('1/2'), findsOneWidget);
      final prevV1 = tester.widget<IconButton>(
        find.byKey(const ValueKey('version-prev-u_v1')),
      );
      final nextV1 = tester.widget<IconButton>(
        find.byKey(const ValueKey('version-next-u_v1')),
      );
      expect(prevV1.onPressed, isNull);
      expect(nextV1.onPressed, isNotNull);
      await tester.tap(find.byKey(const ValueKey('version-next-u_v1')));
      await tester.pump();
      expect(switchedTo, 'u_v2');

      // While streaming: both disabled.
      await tester.pumpWidget(buildView(v1, isStreaming: true));
      expect(
        tester
            .widget<IconButton>(find.byKey(const ValueKey('version-next-u_v1')))
            .onPressed,
        isNull,
      );

      // At 2/2: prev enabled and switches to u_v1, next disabled.
      switchedTo = null;
      final v2 = const ChatMessage(
        id: 'u_v2',
        conversationId: 'c1',
        userId: 'u1',
        role: 'user',
        content: 'Version two',
        versionIndex: 1,
        versionCount: 2,
        siblingIds: ['u_v1', 'u_v2'],
        createdAt: 2,
      );
      await tester.pumpWidget(buildView(v2));
      expect(find.text('2/2'), findsOneWidget);
      expect(
        tester
            .widget<IconButton>(find.byKey(const ValueKey('version-next-u_v2')))
            .onPressed,
        isNull,
      );
      await tester.tap(find.byKey(const ValueKey('version-prev-u_v2')));
      await tester.pump();
      expect(switchedTo, 'u_v1');
    });

    testWidgets('edit box carries attachments, allows remove, and allows empty text when attachment remains', (tester) async {
      String? savedText;
      List<ChatAttachment>? savedAttachments;

      const msg = ChatMessage(
        id: 'u_att',
        conversationId: 'c1',
        userId: 'u1',
        role: 'user',
        content: 'Check these',
        attachments: [_imgAttachment, _docAttachment],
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
            fetchBytes: (_) async => _tinyPngBytes,
            onOpenArtifact: (_) {},
            onResolvePermission: (_, {optionId, cancelled = false}) {},
            onEditUserMessageWithAttachments: (txt, atts) async {
              savedText = txt;
              savedAttachments = atts;
              return true;
            },
            onUploadAttachment: ({
              required conversationId,
              required filename,
              required mimeType,
              required bytes,
            }) async =>
                _imgAttachment,
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Tapping image thumbnail opens fullscreen lightbox dialog.
      await tester.tap(find.byType(Image).first);
      await tester.pumpAndSettle();
      expect(find.byType(InteractiveViewer), findsOneWidget);
      await tester.tap(find.byTooltip('Close'));
      await tester.pumpAndSettle();

      // Enter edit mode: both attachments and attach button render.
      await tester.tap(find.byIcon(LucideIcons.pencil));
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('edit-attachment-chip-att_img_1')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('edit-attachment-chip-att_doc_1')),
        findsOneWidget,
      );
      expect(find.byKey(const ValueKey('message-edit-attach')), findsOneWidget);

      // Remove doc attachment.
      await tester.tap(
        find.byKey(const ValueKey('edit-attachment-remove-att_doc_1')),
      );
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('edit-attachment-chip-att_doc_1')),
        findsNothing,
      );

      // Clear text: Send stays enabled because image attachment remains.
      await tester.enterText(
        find.byKey(const ValueKey('message-edit-field')),
        '   ',
      );
      await tester.pump();
      final saveBtn = find.byKey(const ValueKey('message-edit-save'));
      expect(tester.widget<FilledButton>(saveBtn).onPressed, isNotNull);

      await tester.tap(saveBtn);
      await tester.pumpAndSettle();

      expect(savedText, '');
      expect(savedAttachments, const [_imgAttachment]);
    });

    testWidgets('tool call rawOutput kind=image and content image blocks render cleanly', (tester) async {
      final msg = ChatMessage(
        id: 'a_img',
        conversationId: 'c1',
        userId: 'u1',
        role: 'assistant',
        content: 'Here is what I saw.',
        toolCalls: [
          ToolCallItem(
            toolCallId: 'tc_raw',
            title: 'Read image',
            kind: 'read',
            status: 'completed',
            rawOutput: {
              'kind': 'image',
              'mimeType': 'image/png',
              'path': 'screenshot.png',
              'data': _tinyPngBase64,
            },
          ),
          ToolCallItem(
            toolCallId: 'tc_block',
            title: 'Inspect chart',
            kind: 'read',
            status: 'completed',
            content: [
              ToolCallContentPart(
                type: 'image',
                mimeType: 'image/png',
                data: _tinyPngBase64,
                path: 'chart.png',
              ),
            ],
          ),
        ],
        createdAt: 1,
      );

      await tester.pumpWidget(
        _wrapTheme(
          SingleChildScrollView(
            child: MessageItemView(
              message: msg,
              modelIcon: ModelIconKey.spark,
              artifacts: const [],
              activeArtifactId: null,
              tasksEnabled: false,
              resolveDownloadUrl: (_, p) => p,
              fetchBytes: (_) async => _tinyPngBytes,
              onOpenArtifact: (_) {},
              onResolvePermission: (_, {optionId, cancelled = false}) {},
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.text('Read image'));
      await tester.tap(find.text('Inspect chart'));
      await tester.pumpAndSettle();

      expect(find.text('screenshot.png (image/png)'), findsOneWidget);
      expect(find.text('chart.png (image/png)'), findsOneWidget);
      expect(find.byType(Image), findsNWidgets(2));
      expect(tester.takeException(), isNull);
    });
  });

  group('Permission policy & Session mode sync', () {
    test('sendPrompt and non-permission setSessionMode never reset permissionPolicy', () async {
      SharedPreferences.setMockInitialValues({});
      FlutterSecureStorage.setMockInitialValues({});
      final storage = await StorageService.create();
      final api = _FakeBranchApiClient();
      final ctrl = AppController(storage: storage, apiClient: api);
      addTearDown(ctrl.dispose);

      final sent = <Map<String, dynamic>>[];
      ctrl.wsSendObserverForTest = sent.add;

      // Draft chat: pick auto-all, sendPrompt passes it and keeps it.
      ctrl.setSessionForTest(user: _testUser, activeConversationId: '');
      await ctrl.setPermissionPolicy(PermissionPolicy.autoAll);
      expect(ctrl.permissionPolicy, PermissionPolicy.autoAll);

      await ctrl.sendPrompt('Hello from draft');
      expect(api.lastCreatedPolicy, PermissionPolicy.autoAll);
      expect(ctrl.permissionPolicy, PermissionPolicy.autoAll);

      final sendEvt = sent.lastWhere((e) => e['type'] == 'send_prompt');
      expect(sendEvt['permissionPolicy'], 'auto-all');

      // Existing chat: switching non-permission Session Mode does not mutate policy.
      ctrl.handleWsMessageForTest({
        'type': 'session_state',
        'state': {
          'conversationId': ctrl.activeConversationId,
          'status': 'idle',
          'containerStatus': 'none',
          'permissionPolicy': 'auto-all',
          'modes': {
            'currentModeId': 'code',
            'availableModes': [
              {'id': 'code', 'name': 'Code'},
              {'id': 'architect', 'name': 'Architect'},
              {'id': 'ask', 'name': 'Ask'},
            ],
          },
        },
      });
      ctrl.setSessionMode('architect');
      expect(ctrl.permissionPolicy, PermissionPolicy.autoAll);

      // Sending another prompt keeps auto-all.
      await ctrl.sendPrompt('Follow up');
      expect(ctrl.permissionPolicy, PermissionPolicy.autoAll);
      final followEvt = sent.lastWhere((e) => e['type'] == 'send_prompt');
      expect(followEvt['permissionPolicy'], 'auto-all');

      // While a permission policy PATCH is in flight, stale session_state is ignored.
      api.patchCompleter = Completer<Conversation>();
      final patchFuture = ctrl.setPermissionPolicy(PermissionPolicy.autoRead);
      expect(ctrl.permissionPolicy, PermissionPolicy.autoRead);

      ctrl.handleWsMessageForTest({
        'type': 'session_state',
        'state': {
          'conversationId': ctrl.activeConversationId,
          'status': 'idle',
          'containerStatus': 'none',
          'permissionPolicy': 'auto-all',
        },
      });
      expect(ctrl.permissionPolicy, PermissionPolicy.autoRead);

      api.patchCompleter!.complete(
        Conversation(
          id: ctrl.activeConversationId,
          userId: 'u1',
          title: 'New chat',
          modelEntryId: 'm1',
          permissionPolicy: PermissionPolicy.autoRead,
          containerStatus: 'none',
          createdAt: 1,
          updatedAt: 2,
        ),
      );
      await patchFuture;
      expect(ctrl.permissionPolicy, PermissionPolicy.autoRead);
    });

    testWidgets('ComposerBox keeps non-permission modes (including Plan) visible when maxPermissionPolicy is ask', (tester) async {
      await tester.pumpWidget(
        _wrapTheme(
          ComposerBox(
            input: '',
            isStreaming: false,
            fileUploadsEnabled: false,
            voiceInputEnabled: false,
            liveVoiceEnabled: false,
            isRecordingVoice: false,
            transcribingVoice: false,
            isLiveCallActive: false,
            pendingAttachments: const [],
            permissionPolicy: PermissionPolicy.ask,
            maxPermissionPolicy: PermissionPolicy.ask,
            runtimeState: const SessionRuntimeState(
              conversationId: 'c1',
              status: 'idle',
              containerStatus: 'none',
              modes: AcpModeState(
                currentModeId: 'plan',
                availableModes: [
                  AcpModeOption(id: 'code', name: 'Code'),
                  AcpModeOption(id: 'plan', name: 'Plan'),
                  AcpModeOption(id: 'ask', name: 'Ask'),
                ],
              ),
            ),
            contextUsage: null,
            autoCompactEnabled: false,
            hasConversation: true,
            onInputChanged: (_) {},
            onSend: (_, {deliveryMode = 'steer'}) {},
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
          size: const Size(700, 180),
        ),
      );
      await tester.pumpAndSettle();

      // Both Tool Permissions and Session Mode pills remain visible.
      expect(
        find.byKey(const ValueKey('permission-policy-toggle')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('composer-mode-toggle')),
        findsOneWidget,
      );
      expect(find.text('Plan'), findsOneWidget);
    });
  });
}
