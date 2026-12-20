import 'package:ensemble_client/models/device_protocol.dart';
import 'package:ensemble_client/models/ensemble_types.dart';
import 'package:ensemble_client/screens/workspace_screen.dart';
import 'package:ensemble_client/services/device/device_executor.dart';
import 'package:ensemble_client/services/storage_service.dart';
import 'package:ensemble_client/state/app_controller.dart';
import 'package:ensemble_client/state/device_control_controller.dart';
import 'package:ensemble_client/theme/ensemble_theme.dart';
import 'package:ensemble_client/widgets/composer.dart';
import 'package:ensemble_client/widgets/device_activity_log.dart';
import 'package:ensemble_client/widgets/device_approval_dialog.dart';
import 'package:ensemble_client/widgets/device_control_banner.dart';
import 'package:ensemble_client/widgets/settings_modal.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _SpyDeviceControlController extends NoopDeviceControlController {
  _SpyDeviceControlController({
    super.supported = true,
    super.platform = DevicePlatform.linux,
    super.deviceId = 'dev-1',
    super.settings,
    super.registered = false,
    super.registrationError,
    super.attachedConversationIds,
    super.currentActivity,
    super.activityLog,
    super.pendingApprovals,
    super.capabilityStatus,
  });

  final List<DeviceControlSettings> updatedSettings = [];
  final List<(String, bool)> setAttachedCalls = [];
  final List<(String, ApprovalDecision)> resolvedApprovals = [];
  final List<DeviceCapability> requestedCapabilities = [];
  int refreshCalls = 0;
  int stopAllCalls = 0;
  int clearLogCalls = 0;

  @override
  Future<void> updateSettings(DeviceControlSettings s) async {
    updatedSettings.add(s);
    await super.updateSettings(s);
  }

  @override
  Future<void> setAttached(String conversationId, bool attached) async {
    setAttachedCalls.add((conversationId, attached));
    await super.setAttached(conversationId, attached);
  }

  @override
  void resolveApproval(String id, ApprovalDecision decision) {
    resolvedApprovals.add((id, decision));
    super.resolveApproval(id, decision);
  }

  @override
  Future<void> refreshCapabilities() async {
    refreshCalls++;
    notifyListeners();
  }

  @override
  Future<void> requestCapability(DeviceCapability c) async {
    requestedCapabilities.add(c);
    notifyListeners();
  }

  @override
  Future<void> stopAll() async {
    stopAllCalls++;
    await super.stopAll();
  }

  @override
  void clearActivityLog() {
    clearLogCalls++;
    super.clearActivityLog();
  }
}

Future<AppController> _createAppController({
  _SpyDeviceControlController? deviceControl,
  String activeConversationId = 'c1',
}) async {
  SharedPreferences.setMockInitialValues({});
  FlutterSecureStorage.setMockInitialValues({});
  final storage = await StorageService.create();
  final ctrl = AppController(storage: storage);
  if (deviceControl != null) {
    ctrl.deviceControl = deviceControl;
  }
  ctrl.setSessionForTest(
    user: const UserPublic(
      id: 'u1',
      username: 'tester',
      email: 't@example.com',
      role: 'user',
      createdAt: 1700000000000,
    ),
    activeConversationId: activeConversationId,
  );
  return ctrl;
}

void main() {
  testWidgets(
      'Settings Remote Control tab renders controls and toggles call updateSettings',
      (tester) async {
    tester.view.physicalSize = const Size(1280, 900);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final dc = _SpyDeviceControlController(
      supported: true,
      platform: DevicePlatform.linux,
      deviceId: 'dev-linux-1',
      settings: DeviceControlSettings.defaults('Workstation'),
      registered: false,
      registrationError: 'disabled_by_admin',
      capabilityStatus: const {
        DeviceCapability.shell: CapabilityStatus(CapabilityState.granted),
        DeviceCapability.screen: CapabilityStatus(
          CapabilityState.unsupported,
          'No display server',
        ),
        DeviceCapability.input: CapabilityStatus(
          CapabilityState.missing,
          'Accessibility permission required',
        ),
      },
    );
    final ctrl = await _createAppController(deviceControl: dc);
    addTearDown(ctrl.dispose);

    await tester.pumpWidget(
      MaterialApp(
        theme: buildEnsembleTheme(dark: true),
        home: Scaffold(body: Center(child: SettingsModal(controller: ctrl))),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.text('Remote Control'));
    await tester.pumpAndSettle();

    final remoteScrollable = find.descendant(
      of: find.byKey(const ValueKey('settings-remote-control')),
      matching: find.byWidgetPredicate(
        (w) => w is Scrollable && w.axisDirection == AxisDirection.down,
      ),
    );

    expect(find.text('Allow this device to be controlled'), findsOneWidget);
    expect(find.text('Confirm risky'), findsOneWidget);

    // Master switch toggles enabled -> true (at top of list).
    await tester.tap(find.byKey(const ValueKey('remote-master-switch')));
    await tester.pumpAndSettle();
    expect(dc.updatedSettings.last.enabled, isTrue);
    expect(find.text('disabled_by_admin'), findsOneWidget);

    // Device name update.
    final nameField = find.widgetWithText(TextField, 'Workstation');
    await tester.enterText(nameField, 'Studio Box');
    await tester.pump();
    await tester.tap(find.text('Save'));
    await tester.pumpAndSettle();
    expect(dc.updatedSettings.last.deviceName, 'Studio Box');

    // Approval mode selector updates approvalMode.
    await tester.scrollUntilVisible(
      find.text('Confirm risky'),
      150,
      scrollable: remoteScrollable,
    );
    await tester.tap(find.text('Confirm risky'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Approve every action').last);
    await tester.pumpAndSettle();
    expect(dc.updatedSettings.last.approvalMode, ApprovalMode.approveAll);

    // Capability switch toggles shell -> false, and unsupported screen is shown.
    await tester.scrollUntilVisible(
      find.byKey(const ValueKey('cap-switch-shell')),
      150,
      scrollable: remoteScrollable,
    );
    expect(find.text('Run commands'), findsWidgets);
    expect(find.text('Unsupported on this device'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('cap-switch-shell')));
    await tester.pumpAndSettle();
    expect(dc.updatedSettings.last.capabilityEnabled[DeviceCapability.shell],
        isFalse);

    // Add command to allowlist.
    final allowField =
        find.widgetWithText(TextField, 'Add command (e.g. pytest)');
    await tester.scrollUntilVisible(
      allowField,
      150,
      scrollable: remoteScrollable,
    );
    await tester.enterText(allowField, 'pytest');
    await tester.tap(find.widgetWithText(OutlinedButton, 'Add'));
    await tester.pumpAndSettle();
    expect(dc.updatedSettings.last.commandAllowlist, contains('pytest'));

    // Grant missing capability & refresh.
    await tester.scrollUntilVisible(
      find.text('Grant'),
      150,
      scrollable: remoteScrollable,
    );
    await tester.tap(find.text('Grant'));
    await tester.pump();
    expect(dc.requestedCapabilities, [DeviceCapability.input]);

    await tester.scrollUntilVisible(
      find.text('Refresh'),
      -100,
      scrollable: remoteScrollable,
    );
    await tester.tap(find.text('Refresh'));
    await tester.pump();
    expect(dc.refreshCalls, 1);

    // Stop all & Activity log.
    await tester.scrollUntilVisible(
      find.text('Stop all'),
      150,
      scrollable: remoteScrollable,
    );
    expect(find.text('Activity log'), findsOneWidget);
    await tester.tap(find.text('Stop all'));
    await tester.pump();
    expect(dc.stopAllCalls, 1);
  });

  testWidgets('Settings Remote Control hides working dir on Android and notes unsupported',
      (tester) async {
    tester.view.physicalSize = const Size(1000, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final dc = _SpyDeviceControlController(
      supported: false,
      platform: DevicePlatform.android,
      settings: DeviceControlSettings.defaults('Pixel'),
    );
    final ctrl = await _createAppController(deviceControl: dc);
    addTearDown(ctrl.dispose);

    await tester.pumpWidget(
      MaterialApp(
        theme: buildEnsembleTheme(dark: false),
        home: Scaffold(body: Center(child: SettingsModal(controller: ctrl))),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.text('Remote Control'));
    await tester.pumpAndSettle();

    expect(find.text('Working directory'), findsNothing);
    expect(
      find.text('Device execution backend is inactive in this session.'),
      findsOneWidget,
    );
  });

  testWidgets('Composer Share this device pill obeys visibility and toggles setAttached',
      (tester) async {
    tester.view.physicalSize = const Size(1280, 900);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final dc = _SpyDeviceControlController(
      settings: DeviceControlSettings.defaults('Laptop'),
      registered: false,
    );
    final ctrl = await _createAppController(
      deviceControl: dc,
      activeConversationId: 'c1',
    );
    addTearDown(ctrl.dispose);

    await tester.pumpWidget(
      MaterialApp(
        theme: buildEnsembleTheme(dark: false),
        home: WorkspaceScreen(controller: ctrl),
      ),
    );
    await tester.pumpAndSettle();

    // Hidden when disabled & unregistered.
    expect(find.text('Share this device'), findsNothing);

    // Visible once enabled even while still unregistered.
    await dc.updateSettings(dc.settings.copyWith(enabled: true));
    await tester.pumpAndSettle();
    expect(find.text('Share this device'), findsOneWidget);

    // Tapping while unregistered triggers enable/register path and setAttached(c1, true).
    final updatesBeforeTap = dc.updatedSettings.length;
    await tester.tap(find.text('Share this device'));
    await tester.pump();
    expect(dc.updatedSettings.length, updatesBeforeTap + 1);
    expect(dc.setAttachedCalls, [('c1', true)]);
    expect(dc.isAttached('c1'), isTrue);

    // Tapping again detaches.
    await tester.tap(find.text('Share this device'));
    await tester.pump();
    expect(dc.setAttachedCalls.last, ('c1', false));
    expect(dc.isAttached('c1'), isFalse);

    // Hidden when disabled_by_admin.
    dc.registrationError = 'disabled_by_admin';
    dc.notify();
    await tester.pump();
    expect(find.text('Share this device'), findsNothing);

    // Visible in a new chat when allowed; tapping arms and attaches once conversation is created.
    dc.registrationError = null;
    dc.registered = true;
    dc.notify();
    ctrl.setSessionForTest(
      user: ctrl.user!,
      activeConversationId: '',
    );
    await tester.pumpAndSettle();
    expect(find.text('Share this device'), findsOneWidget);

    await tester.tap(find.text('Share this device'));
    await tester.pump();
    ctrl.setSessionForTest(
      user: ctrl.user!,
      activeConversationId: 'c2',
    );
    await tester.pump();
    expect(dc.setAttachedCalls.last, ('c2', true));
    expect(dc.isAttached('c2'), isTrue);
  });

  testWidgets('Composer pill works on narrow mobile width without overflow',
      (tester) async {
    tester.view.physicalSize = const Size(375, 812);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.pumpWidget(
      MaterialApp(
        theme: buildEnsembleTheme(dark: true),
        home: Scaffold(
          body: Center(
            child: ComposerBox(
              input: '',
              isStreaming: false,
              fileUploadsEnabled: true,
              voiceInputEnabled: true,
              liveVoiceEnabled: true,
              isRecordingVoice: false,
              transcribingVoice: false,
              isLiveCallActive: false,
              pendingAttachments: const [],
              permissionPolicy: PermissionPolicy.ask,
              maxPermissionPolicy: PermissionPolicy.autoAll,
              runtimeState: null,
              contextUsage: null,
              autoCompactEnabled: true,
              hasConversation: true,
              canShareDevice: true,
              isDeviceShared: true,
              onToggleShareDevice: () {},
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
          ),
        ),
      ),
    );
    await tester.pump();
    expect(find.byKey(const ValueKey('share-device-toggle')), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('DeviceControlBanner displays summary, count, and Stop calls stopAll',
      (tester) async {
    var stopped = 0;
    await tester.pumpWidget(
      MaterialApp(
        theme: buildEnsembleTheme(dark: true),
        home: Scaffold(
          body: DeviceControlBanner(
            attachedCount: 2,
            deviceName: 'Kitchen laptop',
            currentActivity: DeviceActivityEntry(
              id: 'a1',
              conversationId: 'c1',
              tool: 'shell_exec',
              summary: 'flutter test --reporter expanded',
              at: DateTime.now(),
              status: DeviceActivityStatus.running,
            ),
            onStop: () => stopped++,
          ),
        ),
      ),
    );
    await tester.pump(const Duration(milliseconds: 260));

    expect(find.text('Remote control active'), findsOneWidget);
    expect(find.text('2 chats'), findsOneWidget);
    expect(find.textContaining('shell_exec'), findsOneWidget);

    await tester.tap(find.text('Stop'));
    await tester.pump();
    expect(stopped, 1);
  });

  testWidgets(
      'WorkspaceScreen shows banner when attached and Stop calls stopAll',
      (tester) async {
    tester.view.physicalSize = const Size(1280, 900);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final dc = _SpyDeviceControlController(
      settings: DeviceControlSettings.defaults('Desk').copyWith(enabled: true),
      registered: true,
      attachedConversationIds: {'c1'},
      currentActivity: DeviceActivityEntry(
        id: 'act_live',
        conversationId: 'c1',
        tool: 'shell_exec',
        summary: 'flutter test',
        at: DateTime.now(),
        status: DeviceActivityStatus.running,
      ),
    );
    final ctrl = await _createAppController(deviceControl: dc);
    addTearDown(ctrl.dispose);

    await tester.pumpWidget(
      MaterialApp(
        theme: buildEnsembleTheme(dark: true),
        home: WorkspaceScreen(controller: ctrl),
      ),
    );
    await tester.pump(const Duration(milliseconds: 300));

    expect(find.text('Remote control active'), findsOneWidget);
    expect(find.text('1 chat'), findsOneWidget);

    await tester.tap(find.text('Stop'));
    await tester.pump(const Duration(milliseconds: 300));
    expect(dc.stopAllCalls, 1);
    expect(find.text('Remote control active'), findsNothing);
  });

  testWidgets('DeviceApprovalDialog resolves buttons and Escape to right decisions',
      (tester) async {
    final decisions = <ApprovalDecision>[];
    final approval = PendingDeviceApproval(
      id: 'apr_1',
      conversationId: 'c1',
      conversationTitle: 'Deploy Sprint',
      tool: 'shell_exec',
      args: const {'command': 'rm -rf build && flutter build apk'},
      summary: 'Run shell command',
      cwd: '/home/user/app',
      expiresAt: DateTime.now().add(const Duration(seconds: 95)),
    );

    Widget buildDialog() => MaterialApp(
          theme: buildEnsembleTheme(dark: true),
          home: Scaffold(
            body: Center(
              child: DeviceApprovalDialog(
                approval: approval,
                onResolve: decisions.add,
              ),
            ),
          ),
        );

    await tester.pumpWidget(buildDialog());
    await tester.pump();

    expect(find.text('Approve device action'), findsOneWidget);
    expect(find.text('shell_exec'), findsOneWidget);
    expect(find.text('Deploy Sprint'), findsOneWidget);
    expect(find.text('rm -rf build && flutter build apk'), findsOneWidget);
    expect(find.text('/home/user/app'), findsOneWidget);

    await tester.tap(find.text('Allow once'));
    await tester.pump();
    await tester.tap(find.text('Allow for this chat'));
    await tester.pump();
    await tester.tap(find.text('Deny'));
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pump();

    expect(decisions, [
      ApprovalDecision.allowOnce,
      ApprovalDecision.allowForChat,
      ApprovalDecision.deny,
      ApprovalDecision.deny,
    ]);
  });

  testWidgets('DeviceApprovalDialog works on mobile width and WorkspaceScreen handles queue',
      (tester) async {
    tester.view.physicalSize = const Size(375, 720);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final dc = _SpyDeviceControlController(
      settings: DeviceControlSettings.defaults('Phone').copyWith(enabled: true),
      registered: true,
      pendingApprovals: [
        PendingDeviceApproval(
          id: 'apr_1',
          conversationId: 'c1',
          conversationTitle: 'First Chat',
          tool: 'fs_delete',
          args: const {'path': '/tmp/foo', 'recursive': true},
          summary: 'Delete /tmp/foo',
          expiresAt: DateTime.now().add(const Duration(seconds: 120)),
        ),
        PendingDeviceApproval(
          id: 'apr_2',
          conversationId: 'c1',
          conversationTitle: 'Second Chat',
          tool: 'app_install',
          args: const {'path': '/sdcard/app.apk'},
          summary: 'Install APK',
          expiresAt: DateTime.now().add(const Duration(seconds: 120)),
        ),
      ],
    );
    final ctrl = await _createAppController(deviceControl: dc);
    addTearDown(ctrl.dispose);

    await tester.pumpWidget(
      MaterialApp(
        theme: buildEnsembleTheme(dark: false),
        home: WorkspaceScreen(controller: ctrl),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('fs_delete'), findsOneWidget);
    expect(find.text('1 of 2 pending requests'), findsOneWidget);
    expect(tester.takeException(), isNull);

    await tester.tap(find.text('Allow once'));
    await tester.pumpAndSettle();
    expect(dc.resolvedApprovals, [('apr_1', ApprovalDecision.allowOnce)]);

    // Second item in queue appears automatically.
    expect(find.text('app_install'), findsOneWidget);

    await tester.tap(find.text('Deny'));
    await tester.pumpAndSettle();
    expect(dc.resolvedApprovals.last, ('apr_2', ApprovalDecision.deny));
    expect(find.byType(DeviceApprovalDialog), findsNothing);
  });

  testWidgets('DeviceActivityLogDialog renders newest first, filters, and clears',
      (tester) async {
    tester.view.physicalSize = const Size(1000, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final dc = _SpyDeviceControlController(
      activityLog: [
        DeviceActivityEntry(
          id: 'e_old',
          conversationId: 'c1',
          tool: 'device_info',
          summary: 'read device info',
          at: DateTime.utc(2026, 12, 1, 10, 0, 0),
          status: DeviceActivityStatus.succeeded,
          duration: const Duration(milliseconds: 45),
        ),
        DeviceActivityEntry(
          id: 'e_new',
          conversationId: 'c2',
          tool: 'shell_exec',
          summary: 'rm -rf /',
          at: DateTime.utc(2026, 12, 1, 11, 0, 0),
          status: DeviceActivityStatus.denied,
          duration: const Duration(milliseconds: 250),
          error: 'denied_by_user',
        ),
      ],
    );

    const conversations = [
      Conversation(
        id: 'c1',
        userId: 'u1',
        title: 'Build App',
        modelEntryId: 'm1',
        permissionPolicy: PermissionPolicy.ask,
        containerStatus: 'none',
        createdAt: 1,
        updatedAt: 1,
      ),
      Conversation(
        id: 'c2',
        userId: 'u1',
        title: 'Risky Chat',
        modelEntryId: 'm1',
        permissionPolicy: PermissionPolicy.ask,
        containerStatus: 'none',
        createdAt: 2,
        updatedAt: 2,
      ),
    ];

    await tester.pumpWidget(
      MaterialApp(
        theme: buildEnsembleTheme(dark: true),
        home: Scaffold(
          body: Center(
            child: DeviceActivityLogDialog(
              controller: dc,
              conversations: conversations,
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('Activity Log'), findsOneWidget);
    expect(find.text('shell_exec'), findsOneWidget);
    expect(find.text('device_info'), findsOneWidget);
    expect(find.text('250ms'), findsOneWidget);
    expect(find.text('denied_by_user'), findsOneWidget);

    // Newest entry appears above older entry.
    final shellY = tester.getTopLeft(find.text('shell_exec')).dy;
    final infoY = tester.getTopLeft(find.text('device_info')).dy;
    expect(shellY, lessThan(infoY));

    // Filter by Build App (c1).
    await tester.tap(find.text('All conversations'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Build App').last);
    await tester.pumpAndSettle();

    expect(find.text('device_info'), findsOneWidget);
    expect(find.text('shell_exec'), findsNothing);

    // Clear removes all entries.
    await tester.tap(find.text('Clear'));
    await tester.pumpAndSettle();
    expect(dc.clearLogCalls, 1);
    expect(find.text('No device activity yet'), findsOneWidget);
  });

  testWidgets(
      'Activity log, banner, and Settings Remote Control tab do not overflow at 320, 360, and 375 px',
      (tester) async {
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    for (final width in [320.0, 360.0, 375.0]) {
      tester.view.physicalSize = Size(width, 812);
      tester.view.devicePixelRatio = 1.0;

      final dc = _SpyDeviceControlController(
        supported: true,
        platform: DevicePlatform.linux,
        settings: DeviceControlSettings.defaults('Very Long Laptop Device Name')
            .copyWith(
          enabled: true,
          approvalMode: ApprovalMode.fullTrust,
          workingDirectory: '/home/user/projects/ensemble-native-client',
        ),
        registered: true,
        attachedConversationIds: {'c1', 'c2'},
        currentActivity: DeviceActivityEntry(
          id: 'act_run',
          conversationId: 'c1',
          tool: 'shell_exec',
          summary:
              'flutter test --reporter expanded test/device/ui_test.dart --plain-name narrow',
          at: DateTime.utc(2026, 12, 1, 10, 0, 0),
          status: DeviceActivityStatus.running,
        ),
        activityLog: [
          DeviceActivityEntry(
            id: 'e1',
            conversationId: 'c1',
            tool: 'fs_download',
            summary: 'https://example.com/builds/app-release-universal.apk',
            at: DateTime.utc(2026, 12, 1, 10, 0, 0),
            status: DeviceActivityStatus.succeeded,
            duration: const Duration(seconds: 2),
          ),
          DeviceActivityEntry(
            id: 'e2',
            conversationId: 'c2',
            tool: 'shell_exec',
            summary: 'rm -rf /tmp/staging_artifacts && ./gradlew assemble',
            at: DateTime.utc(2026, 12, 1, 11, 0, 0),
            status: DeviceActivityStatus.denied,
            duration: const Duration(milliseconds: 250),
            error: 'denied_by_user',
          ),
        ],
        capabilityStatus: const {
          DeviceCapability.shell: CapabilityStatus(CapabilityState.granted),
          DeviceCapability.input: CapabilityStatus(
            CapabilityState.missing,
            'Accessibility service must be enabled in system settings',
          ),
        },
      );

      // 1. Activity log at narrow width.
      await tester.pumpWidget(
        MaterialApp(
          theme: buildEnsembleTheme(dark: true),
          home: Scaffold(
            body: Align(
              alignment: Alignment.bottomCenter,
              child: DeviceActivityLogDialog(
                controller: dc,
                conversations: const [
                  Conversation(
                    id: 'c1',
                    userId: 'u1',
                    title: 'Very Long Conversation Title For Mobile Header',
                    modelEntryId: 'm1',
                    permissionPolicy: PermissionPolicy.ask,
                    containerStatus: 'none',
                    createdAt: 1,
                    updatedAt: 1,
                  ),
                ],
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('fs_download'), findsOneWidget);
      expect(find.text('shell_exec'), findsOneWidget);
      expect(tester.takeException(), isNull);

      // 2. DeviceControlBanner at narrow width.
      await tester.pumpWidget(
        MaterialApp(
          theme: buildEnsembleTheme(dark: true),
          home: Scaffold(
            body: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 12),
              child: DeviceControlBanner(
                attachedCount: 2,
                currentActivity: dc.currentActivity,
                deviceName: dc.settings.deviceName,
                onStop: dc.stopAll,
                onOpenLog: () {},
              ),
            ),
          ),
        ),
      );
      await tester.pump(const Duration(milliseconds: 260));
      expect(find.text('Remote control active'), findsOneWidget);
      expect(tester.takeException(), isNull);

      // 3. Settings General & Remote Control tabs across full scroll at narrow width.
      final ctrl = await _createAppController(deviceControl: dc);
      await tester.pumpWidget(
        MaterialApp(
          theme: buildEnsembleTheme(dark: true),
          home: SettingsModal(controller: ctrl),
        ),
      );
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);

      await tester.ensureVisible(find.text('Remote Control'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Remote Control'));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);

      final remoteScrollable = find.descendant(
        of: find.byKey(const ValueKey('settings-remote-control')),
        matching: find.byWidgetPredicate(
          (w) => w is Scrollable && w.axisDirection == AxisDirection.down,
        ),
      );
      await tester.scrollUntilVisible(
        find.text('Stop all'),
        160,
        scrollable: remoteScrollable,
      );
      expect(find.text('Stop all'), findsOneWidget);
      expect(tester.takeException(), isNull);
      ctrl.dispose();
    }
  });
}
