import 'dart:io';
import 'package:ensemble_client/models/ensemble_types.dart';
import 'package:ensemble_client/screens/workspace_screen.dart';
import 'package:ensemble_client/services/ensemble_api_client.dart';
import 'package:ensemble_client/services/notification_service.dart';
import 'package:ensemble_client/services/storage_service.dart';
import 'package:ensemble_client/state/app_controller.dart';
import 'package:ensemble_client/theme/ensemble_theme.dart';
import 'package:flutter/material.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _NoopNotifications implements NotificationService {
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
  }) async =>
      true;
  @override
  Future<void> cancel(String conversationId, [ChatNotificationKind? kind]) async {}
  @override
  Future<void> cancelAll() async {}
  @override
  Future<String?> consumeLaunchConversationId() async => null;
}

class _FakePortsApiClient extends EnsembleApiClient {
  _FakePortsApiClient() : super(baseUrl: 'https://ensemble.example');

  final List<String> openedConversationIds = [];
  List<PortForward> forwards = [
    const PortForward(
      id: 'fwd-1',
      userId: 'u1',
      conversationId: 'c1',
      containerName: 'box-1',
      containerPort: 3000,
      label: 'Dev Server',
      publicAccess: false,
      shareToken: 'tok123',
      status: 'active',
      createdAt: 1000,
    ),
  ];
  List<DetectedContainerPort> detected = [
    const DetectedContainerPort(
      port: 5173,
      address: '0.0.0.0',
      processName: 'vite',
      isHttp: true,
      title: 'Vite App',
    ),
  ];

  @override
  Future<ConversationDetailResponse> fetchConversationDetail(String id) async {
    openedConversationIds.add(id);
    return ConversationDetailResponse(
      conversation: Conversation(
        id: id,
        userId: 'u1',
        title: id == 'c2' ? 'Second chat' : 'First chat',
        modelEntryId: 'm1',
        permissionPolicy: PermissionPolicy.ask,
        containerStatus: 'none',
        createdAt: 1,
        updatedAt: 2,
      ),
      messages: const [],
      artifacts: const [],
      runtimeState: null,
    );
  }

  @override
  Future<List<PortForward>> fetchPortForwards(String conversationId) async =>
      forwards;

  @override
  Future<List<DetectedContainerPort>> scanConversationPorts(
    String conversationId,
  ) async =>
      detected;

  @override
  Future<PortForward> createPortForward(
    String conversationId, {
    required int port,
    String? label,
    bool publicAccess = false,
  }) async {
    final created = PortForward(
      id: 'fwd-$port',
      userId: 'u1',
      conversationId: conversationId,
      containerName: 'box-1',
      containerPort: port,
      label: label ?? 'Port $port',
      publicAccess: publicAccess,
      shareToken: 'tok-$port',
      status: 'active',
      createdAt: 2000,
    );
    forwards = [created, ...forwards];
    return created;
  }

  @override
  Future<PortForward> updatePortForward(
    String id, {
    bool? publicAccess,
    String? label,
    String? status,
  }) async {
    final idx = forwards.indexWhere((f) => f.id == id);
    final old = forwards[idx];
    final updated = PortForward(
      id: old.id,
      userId: old.userId,
      conversationId: old.conversationId,
      containerName: old.containerName,
      containerPort: old.containerPort,
      label: label ?? old.label,
      publicAccess: publicAccess ?? old.publicAccess,
      shareToken: old.shareToken,
      status: status ?? old.status,
      createdAt: old.createdAt,
    );
    forwards = [
      for (final f in forwards) f.id == id ? updated : f,
    ];
    return updated;
  }

  @override
  Future<void> deletePortForward(String id) async {
    forwards = forwards.where((f) => f.id != id).toList();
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
  test('Android notification icon uses Ensemble chevron logo', () {
    final xml =
        File('android/app/src/main/res/drawable/ic_notification.xml')
            .readAsStringSync();
    expect(xml, contains('M32,9 L53,20.9'));
    expect(xml, isNot(contains('M4,4h16a2,2')));
  });

  test('buildPortProxyUrl includes token for private forwards only', () {
    final api = _FakePortsApiClient();
    const priv = PortForward(
      id: 'abc',
      userId: 'u1',
      conversationId: 'c1',
      containerName: 'box',
      containerPort: 3000,
      label: 'Web',
      publicAccess: false,
      shareToken: 'sec',
      status: 'active',
      createdAt: 1,
    );
    const pub = PortForward(
      id: 'abc',
      userId: 'u1',
      conversationId: 'c1',
      containerName: 'box',
      containerPort: 3000,
      label: 'Web',
      publicAccess: true,
      shareToken: 'sec',
      status: 'active',
      createdAt: 1,
    );
    expect(api.buildPortProxyUrl(priv), 'https://ensemble.example/p/abc/?token=sec');
    expect(api.buildPortProxyUrl(pub), 'https://ensemble.example/p/abc/');
  });

  testWidgets('Mobile 3-dots menu opens Ports modal and exposes detected port',
      (tester) async {
    SharedPreferences.setMockInitialValues({});
    FlutterSecureStorage.setMockInitialValues({});
    final storage = await StorageService.create();
    final api = _FakePortsApiClient();
    final ctrl = AppController(
      storage: storage,
      apiClient: api,
      notifications: _NoopNotifications(),
    );
    addTearDown(ctrl.dispose);

    ctrl.setSessionForTest(user: _testUser, activeConversationId: 'c1');
    ctrl.handleWsMessageForTest({
      'type': 'conversation_updated',
      'conversation': {
        'id': 'c1',
        'userId': 'u1',
        'title': 'First chat',
        'modelEntryId': 'm1',
        'permissionPolicy': 'ask',
        'containerStatus': 'ready',
        'createdAt': 1,
        'updatedAt': 2,
      },
    });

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

    await tester.tap(find.byIcon(LucideIcons.ellipsis));
    await tester.pumpAndSettle();
    expect(find.text('Ports'), findsOneWidget);

    await tester.tap(find.text('Ports'));
    await tester.pumpAndSettle();

    expect(find.text('Dev Server'), findsOneWidget);
    expect(find.text('Vite App'), findsOneWidget);
    expect(find.text('Expose'), findsOneWidget);

    await tester.tap(find.text('Expose'));
    await tester.pumpAndSettle();
    expect(find.text('Vite App'), findsOneWidget);
    expect(find.text('Expose'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('Clicking in-app completion toast navigates to that chat',
      (tester) async {
    SharedPreferences.setMockInitialValues({});
    FlutterSecureStorage.setMockInitialValues({});
    final storage = await StorageService.create();
    final api = _FakePortsApiClient();
    final ctrl = AppController(
      storage: storage,
      apiClient: api,
      notifications: _NoopNotifications(),
    );
    addTearDown(ctrl.dispose);

    ctrl.setSessionForTest(user: _testUser, activeConversationId: 'c1');
    ctrl.handleWsMessageForTest({
      'type': 'conversation_updated',
      'conversation': {
        'id': 'c1',
        'userId': 'u1',
        'title': 'First chat',
        'modelEntryId': 'm1',
        'permissionPolicy': 'ask',
        'containerStatus': 'none',
        'createdAt': 1,
        'updatedAt': 2,
      },
    });
    ctrl.handleWsMessageForTest({
      'type': 'conversation_updated',
      'conversation': {
        'id': 'c2',
        'userId': 'u1',
        'title': 'Second chat',
        'modelEntryId': 'm1',
        'permissionPolicy': 'ask',
        'containerStatus': 'none',
        'createdAt': 3,
        'updatedAt': 4,
      },
    });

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

    // Background chat finishes generating -> shows clickable in-app toast.
    ctrl.handleWsMessageForTest({
      'type': 'turn_complete',
      'conversationId': 'c2',
      'stopReason': 'end_turn',
    });
    await tester.pumpAndSettle();

    expect(find.text('Second chat is ready.'), findsOneWidget);
    expect(find.byIcon(LucideIcons.chevronRight), findsOneWidget);

    await tester.tap(find.text('Second chat is ready.'));
    await tester.pumpAndSettle();

    expect(ctrl.activeConversationId, 'c2');
    expect(ctrl.toastNotifier.value, isNull);
    expect(api.openedConversationIds, contains('c2'));

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(seconds: 4));
  });
}
