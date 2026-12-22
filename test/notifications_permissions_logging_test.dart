import 'dart:io';
import 'package:ensemble_client/models/ensemble_types.dart';
import 'package:ensemble_client/services/app_logger.dart';
import 'package:ensemble_client/services/client_log_reporter.dart';
import 'package:ensemble_client/services/notification_service.dart';
import 'package:ensemble_client/services/storage_service.dart';
import 'package:ensemble_client/state/app_controller.dart';
import 'package:ensemble_client/theme/ensemble_theme.dart';
import 'package:ensemble_client/widgets/message_item.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _FakeNotifications implements NotificationService {
  final shown = <(ChatNotificationKind, String)>[];
  final cancelled = <String>[];

  @override
  Future<void> initialize(void Function(String conversationId) onTap) async {}
  @override
  Future<void> requestPermission() async {}
  @override
  Future<bool> show({
    required ChatNotificationKind kind,
    required String conversationId,
    required String title,
    required bool sound,
  }) async {
    shown.add((kind, conversationId));
    return true;
  }

  @override
  Future<void> cancel(String conversationId, [ChatNotificationKind? kind]) async =>
      cancelled.add(conversationId);
  @override
  Future<void> cancelAll() async {}
  @override
  Future<String?> consumeLaunchConversationId() async => null;
}

Map<String, dynamic> _permission(
  String id, {
  String status = 'pending',
  String? selected,
  String toolCallId = 'tc1',
  String title = 'Run ls',
}) =>
    {
      'requestId': id,
      'sessionId': 's1',
      'toolCall': {'toolCallId': toolCallId, 'title': title},
      'options': [
        {'optionId': 'yes', 'name': 'Allow', 'kind': 'allow_once'},
        {'optionId': 'no', 'name': 'Reject', 'kind': 'reject_once'},
      ],
      'status': status,
      'selectedOptionId': ?selected,
    };

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('permission decision labels', () {
    String? label(String status, [String? selected]) =>
        PermissionRequestItem.fromJson(
          _permission('r', status: status, selected: selected),
        ).decisionLabel;

    expect(label('pending'), isNull);
    expect(label('cancelled'), 'Cancelled');
    expect(label('resolved', 'yes'), 'Accepted');
    expect(label('resolved', 'no'), 'Declined');
  });

  testWidgets('only pending permissions render as cards', (tester) async {
    final msg = ChatMessage.fromJson({
      'id': 'm1',
      'conversationId': 'c1',
      'role': 'assistant',
      'content': '',
      'createdAt': 1,
      'blocks': [
        {'id': 'b1', 'type': 'tool_call', 'toolCallId': 'tc1'},
      ],
      'toolCalls': [
        {'toolCallId': 'tc1', 'title': 'List files', 'status': 'completed'},
      ],
      'permissions': [
        _permission('a', status: 'resolved', selected: 'no'),
        _permission('b',
            status: 'resolved',
            selected: 'yes',
            toolCallId: 'missing',
            title: 'Write file'),
        _permission('c', toolCallId: 'other', title: 'Delete file'),
      ],
    });

    await tester.pumpWidget(
      MaterialApp(
        theme: buildEnsembleTheme(dark: true),
        home: Scaffold(
          body: MessageItemView(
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
    );
    await tester.pumpAndSettle();

    expect(find.text('Declined'), findsOneWidget);
    expect(find.text('Write file · Accepted'), findsOneWidget);
    expect(find.text('Delete file'), findsOneWidget);
    expect(find.text('Allow'), findsOneWidget);
    expect(find.text('Run ls'), findsNothing);
  });

  test('notifies only for chats the user is not looking at', () async {
    SharedPreferences.setMockInitialValues({});
    FlutterSecureStorage.setMockInitialValues({});
    final fake = _FakeNotifications();
    final controller = AppController(
      storage: await StorageService.create(),
      notifications: fake,
    );
    addTearDown(controller.dispose);
    controller.setSessionForTest(
      user: const UserPublic(
        id: 'u1',
        username: 'u',
        email: 'u@example.com',
        role: 'user',
        createdAt: 1,
      ),
      activeConversationId: 'active',
    );

    void complete(String conv, {String? stopReason, String? error}) =>
        controller.handleWsMessageForTest({
          'type': 'turn_complete',
          'conversationId': conv,
          'messageId': 'm',
          'stopReason': ?stopReason,
          'error': ?error,
        });
    void ask(String conv, String id) => controller.handleWsMessageForTest({
          'type': 'permission_request',
          'conversationId': conv,
          'messageId': 'm',
          'permission': _permission(id),
        });
    Future<void> settle() => Future<void>.delayed(Duration.zero);

    complete('active');
    complete('other', stopReason: 'cancelled');
    ask('active', 'p0');
    await settle();
    expect(fake.shown, isEmpty);

    complete('other');
    complete('other', error: 'boom');
    ask('other', 'p1');
    ask('other', 'p1');
    await settle();
    expect(fake.shown, [
      (ChatNotificationKind.responseReady, 'other'),
      (ChatNotificationKind.turnError, 'other'),
      (ChatNotificationKind.permissionNeeded, 'other'),
    ]);

    fake.shown.clear();
    controller.setAppInBackground(true);
    complete('active');
    await settle();
    expect(fake.shown, [(ChatNotificationKind.responseReady, 'active')]);

    fake.shown.clear();
    await controller.setNotificationKindEnabled(
      ChatNotificationKind.responseReady,
      false,
    );
    complete('other');
    await controller.setNotificationsEnabled(false);
    complete('other', error: 'boom');
    await settle();
    expect(fake.shown, isEmpty);
  });

  test('log redaction removes credentials and queries', () {
    final out = AppLogger.redact(
      'GET https://user:pw@host/ws?token=abc123 /api/files?path=secret.txt '
      'Authorization: Bearer xyz.123\n{"password": "hunter2"} '
      'Cookie: ensemble_session=s3cret\n/api/shared/sharetoken',
    );
    for (final secret in [
      'abc123',
      'user:pw',
      'secret.txt',
      'xyz.123',
      'hunter2',
      's3cret',
      'sharetoken',
    ]) {
      expect(out, isNot(contains(secret)));
    }
    expect(
      AppLogger.describeError(const FormatException('bad', 'my prompt')),
      isNot(contains('my prompt')),
    );
  });

  test('log files rotate within the size cap', () async {
    final dir = await Directory.systemTemp.createTemp('ensemble_log');
    addTearDown(() => dir.delete(recursive: true));
    final logger = AppLogger(maxBytes: 300, maxFiles: 3);
    await logger.init(dir);
    for (var i = 0; i < 50; i++) {
      logger.info('entry $i');
    }
    final files = dir.listSync().whereType<File>().toList();
    expect(files, hasLength(3));
    expect(files.every((f) => f.lengthSync() <= 300), isTrue);
    expect(await logger.readAll(), contains('entry 49'));
  });

  test('client logs are batched and stop after a 404', () async {
    final sent = <Map<String, dynamic>>[];
    var status = 204;
    final reporter = ClientLogReporter(
      send: (body) async {
        sent.add(body);
        return status;
      },
      canSend: () => true,
      platform: 'linux',
      appVersion: () async => '1.2.3',
      interval: const Duration(hours: 1),
    );
    addTearDown(reporter.dispose);
    const entry = LogEntry(level: LogLevel.warn, message: 'm', ts: 1);
    for (var i = 0; i < 25; i++) {
      reporter.add(entry);
    }
    await reporter.flush();
    expect((sent.single['entries'] as List), hasLength(20));
    expect(sent.single['source'], 'native');
    expect(reporter.queuedCount, 5);

    status = 404;
    await reporter.flush();
    reporter.add(entry);
    await reporter.flush();
    expect(sent, hasLength(2));
    expect(reporter.queuedCount, 0);
  });
}
