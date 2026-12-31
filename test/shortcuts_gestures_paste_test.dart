import 'package:ensemble_client/models/device_protocol.dart';
import 'package:ensemble_client/models/ensemble_types.dart';
import 'package:ensemble_client/screens/workspace_screen.dart';
import 'package:ensemble_client/services/clipboard_attachment_service.dart';
import 'package:ensemble_client/services/storage_service.dart';
import 'package:ensemble_client/state/app_controller.dart';
import 'package:ensemble_client/state/device_control_controller.dart';
import 'package:ensemble_client/theme/ensemble_theme.dart';
import 'package:ensemble_client/widgets/composer.dart';
import 'package:ensemble_client/widgets/model_picker.dart';
import 'package:ensemble_client/widgets/settings_modal.dart';
import 'package:ensemble_client/widgets/sidebar.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _testModels = <UserModelOption>[
  UserModelOption(
    id: 'gem-pro',
    displayName: 'Gemini 2.5 Pro',
    iconKey: ModelIconKey.gemini,
  ),
  UserModelOption(
    id: 'claude-4',
    displayName: 'Claude Sonnet 4',
    iconKey: ModelIconKey.claude,
  ),
];

UserPublic _testUser() => const UserPublic(
      id: 'u1',
      username: 'tester',
      email: 'tester@example.com',
      role: 'user',
      createdAt: 1700000000000,
    );

Conversation _conv(String id, String title, {int offsetMs = 0, bool pinned = false}) {
  final now = DateTime.now().millisecondsSinceEpoch;
  return Conversation(
    id: id,
    userId: 'u1',
    title: title,
    modelEntryId: 'gem-pro',
    permissionPolicy: PermissionPolicy.ask,
    containerStatus: 'none',
    pinned: pinned,
    createdAt: now - offsetMs,
    updatedAt: now - offsetMs,
  );
}

Future<AppController> _createController({
  DevicePlatform platform = DevicePlatform.linux,
  List<Conversation> conversations = const [],
  String activeConversationId = '',
  List<ChatMessage> messages = const [],
}) async {
  SharedPreferences.setMockInitialValues({});
  FlutterSecureStorage.setMockInitialValues({});
  final storage = await StorageService.create();
  final dc = NoopDeviceControlController(supported: true, platform: platform);
  final ctrl = AppController(storage: storage, deviceControl: dc);
  ctrl.setSessionForTest(
    user: _testUser(),
    activeConversationId: activeConversationId,
    messages: messages,
  );
  for (final c in conversations) {
    ctrl.upsertConversationFromExternal(c);
  }
  return ctrl;
}

void main() {
  tearDown(() {
    ClipboardAttachmentService.testReader = null;
    debugDefaultTargetPlatformOverride = null;
  });

  group('ClipboardAttachmentService format detection', () {
    test('detects PNG, JPEG, GIF, WEBP, and falls back to PNG', () {
      expect(
        ClipboardAttachmentService.detectImageFormatFromBytes(
          Uint8List.fromList([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0]),
        ),
        (ext: 'png', mimeType: 'image/png'),
      );
      expect(
        ClipboardAttachmentService.detectImageFormatFromBytes(
          Uint8List.fromList([0xFF, 0xD8, 0xFF, 0xE0]),
        ),
        (ext: 'jpg', mimeType: 'image/jpeg'),
      );
      expect(
        ClipboardAttachmentService.detectImageFormatFromBytes(
          Uint8List.fromList([0x47, 0x49, 0x46, 0x38, 0x39, 0x61]),
        ),
        (ext: 'gif', mimeType: 'image/gif'),
      );
      expect(
        ClipboardAttachmentService.detectImageFormatFromBytes(
          Uint8List.fromList([
            0x52, 0x49, 0x46, 0x46, 0, 0, 0, 0, 0x57, 0x45, 0x42, 0x50,
          ]),
        ),
        (ext: 'webp', mimeType: 'image/webp'),
      );
      expect(
        ClipboardAttachmentService.detectImageFormatFromBytes(
          Uint8List.fromList([1, 2, 3, 4]),
        ),
        (ext: 'png', mimeType: 'image/png'),
      );
    });
  });

  group('ComposerBox clipboard paste & Up-arrow edit', () {
    Widget buildComposer({
      String input = '',
      int inputRevision = 0,
      required Future<void> Function({
        required String name,
        required Uint8List bytes,
        String? mimeType,
        String? filePath,
      }) onAttachBytes,
      VoidCallback? onEditLastUserMessage,
      ValueChanged<String>? onInputChanged,
    }) {
      return MaterialApp(
        theme: buildEnsembleTheme(dark: true),
        home: Scaffold(
          body: Center(
            child: ComposerBox(
              input: input,
              inputRevision: inputRevision,
              isStreaming: false,
              fileUploadsEnabled: true,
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
              hasConversation: true,
              onInputChanged: onInputChanged ?? (_) {},
              onSend: (_, {deliveryMode = 'steer'}) {},
              onCancelTurn: () {},
              onChangePermissionPolicy: (_) {},
              onChangeMode: (_) {},
              onAttachBytes: onAttachBytes,
              onRemoveAttachment: (_) {},
              onCompactContext: () async {},
              onToggleVoiceInput: () {},
              onToggleLiveCall: () {},
              onEditLastUserMessage: onEditLastUserMessage,
            ),
          ),
        ),
      );
    }

    testWidgets('Ctrl+V attaches clipboard image bytes', (tester) async {
      final attached = <({String name, String? mimeType, int len})>[];
      final pngBytes = Uint8List.fromList(
        [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 1, 2, 3],
      );
      ClipboardAttachmentService.testReader = () async => [
            ClipboardAttachmentItem(
              name: 'pasted-image.png',
              bytes: pngBytes,
              mimeType: 'image/png',
            ),
          ];

      await tester.pumpWidget(
        buildComposer(
          onAttachBytes: ({
            required name,
            required bytes,
            mimeType,
            filePath,
          }) async {
            attached.add((name: name, mimeType: mimeType, len: bytes.length));
          },
        ),
      );

      await tester.tap(find.byType(TextField));
      await tester.pump();
      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyV);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await tester.pumpAndSettle();

      expect(attached, hasLength(1));
      expect(attached.first.name, 'pasted-image.png');
      expect(attached.first.mimeType, 'image/png');
      expect(attached.first.len, pngBytes.length);
    });

    testWidgets('Cmd+V on macOS attaches clipboard file item', (tester) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
      final attached = <({String name, String? mimeType, String? path})>[];
      ClipboardAttachmentService.testReader = () async => [
            ClipboardAttachmentItem(
              name: 'notes.txt',
              bytes: Uint8List.fromList('hello'.codeUnits),
              mimeType: 'text/plain',
              filePath: '/tmp/notes.txt',
            ),
          ];

      await tester.pumpWidget(
        buildComposer(
          onAttachBytes: ({
            required name,
            required bytes,
            mimeType,
            filePath,
          }) async {
            attached.add((name: name, mimeType: mimeType, path: filePath));
          },
        ),
      );

      await tester.tap(find.byType(TextField));
      await tester.pump();
      await tester.sendKeyDownEvent(LogicalKeyboardKey.metaLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyV);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.metaLeft);
      await tester.pumpAndSettle();

      expect(attached, hasLength(1));
      expect(attached.first.name, 'notes.txt');
      expect(attached.first.path, '/tmp/notes.txt');
      debugDefaultTargetPlatformOverride = null;
    });

    testWidgets('Ctrl+V falls back to plain text paste when no media in clipboard',
        (tester) async {
      var attachedCount = 0;
      ClipboardAttachmentService.testReader = () async => const [];

      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(SystemChannels.platform, (call) async {
        if (call.method == 'Clipboard.getData') {
          return <String, dynamic>{'text': 'pasted plain text'};
        }
        if (call.method == 'Clipboard.hasStrings') {
          return <String, dynamic>{'value': true};
        }
        return null;
      });
      addTearDown(() {
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(SystemChannels.platform, null);
      });

      await tester.pumpWidget(
        buildComposer(
          onAttachBytes: ({
            required name,
            required bytes,
            mimeType,
            filePath,
          }) async {
            attachedCount++;
          },
        ),
      );

      await tester.tap(find.byType(TextField));
      await tester.pump();
      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyV);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await tester.pumpAndSettle();

      expect(attachedCount, 0);
      expect(find.text('pasted plain text'), findsOneWidget);
    });

    testWidgets('Up arrow triggers edit only when composer is empty',
        (tester) async {
      var editCalls = 0;
      await tester.pumpWidget(
        buildComposer(
          input: '',
          onAttachBytes: ({
            required name,
            required bytes,
            mimeType,
            filePath,
          }) async {},
          onEditLastUserMessage: () => editCalls++,
        ),
      );

      await tester.tap(find.byType(TextField));
      await tester.pump();
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
      await tester.pump();
      expect(editCalls, 1);

      // Typing multiline text prevents Up arrow from stealing cursor navigation.
      await tester.enterText(find.byType(TextField), 'line 1\nline 2');
      await tester.pump();
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
      await tester.pump();
      expect(editCalls, 1);
    });
  });

  group('WorkspaceScreen keyboard shortcuts', () {
    testWidgets('supports navigation, new chat, sidebar toggle, search, settings, edit last prompt, and Escape',
        (tester) async {
      tester.view.physicalSize = const Size(1280, 900);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final c1 = _conv('c1', 'First Chat', offsetMs: 1000);
      final c2 = _conv('c2', 'Second Chat', offsetMs: 2000);
      final m1 = ChatMessage(
        id: 'm1',
        conversationId: 'c1',
        userId: 'u1',
        role: 'user',
        content: 'Initial user prompt',
        createdAt: DateTime.now().millisecondsSinceEpoch - 5000,
      );
      final ctrl = await _createController(
        conversations: [c1, c2],
        activeConversationId: 'c1',
        messages: [m1],
      );
      addTearDown(ctrl.dispose);

      await tester.pumpWidget(
        MaterialApp(
          theme: buildEnsembleTheme(dark: true),
          home: WorkspaceScreen(controller: ctrl),
        ),
      );
      await tester.pumpAndSettle();

      // Ctrl+Shift+E opens edit box on last user prompt.
      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyE);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('message-edit-box')), findsOneWidget);

      // Escape cancels edit box cleanly.
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('message-edit-box')), findsNothing);

      // Ctrl+Shift+] switches to next chat (c2).
      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.bracketRight);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await tester.pumpAndSettle();
      expect(ctrl.activeConversationId, 'c2');

      // Alt+Up switches back to previous chat (c1).
      await tester.sendKeyDownEvent(LogicalKeyboardKey.altLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.altLeft);
      await tester.pumpAndSettle();
      expect(ctrl.activeConversationId, 'c1');

      // Ctrl+2 jumps to chat #2.
      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.digit2);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await tester.pumpAndSettle();
      expect(ctrl.activeConversationId, 'c2');

      // Ctrl+N starts a new chat.
      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyN);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await tester.pumpAndSettle();
      expect(ctrl.activeConversationId, isEmpty);

      // Ctrl+B toggles sidebar closed then Ctrl+K re-opens sidebar and shows search.
      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyB);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await tester.pumpAndSettle();
      expect(find.byType(EnsembleSidebar), findsNothing);

      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyK);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await tester.pumpAndSettle();
      expect(find.byType(EnsembleSidebar), findsOneWidget);
      expect(find.widgetWithText(TextField, 'Search chats...'), findsOneWidget);

      // Ctrl+, opens Settings modal and Escape closes it.
      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.comma);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await tester.pumpAndSettle();
      expect(find.byType(SettingsModal), findsOneWidget);

      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      expect(find.byType(SettingsModal), findsNothing);
    });
  });

  group('Mobile gestures, placement, sidebar clamp, and logo', () {
    testWidgets('SettingsModal dismisses with swipe-down from header and from top of body',
        (tester) async {
      tester.view.physicalSize = const Size(360, 640);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final ctrl = await _createController(activeConversationId: 'c1');
      addTearDown(ctrl.dispose);

      Future<void> openModal() async {
        await tester.pumpWidget(
          MaterialApp(
            theme: buildEnsembleTheme(dark: true),
            home: Scaffold(
              body: Builder(
                builder: (ctx) => TextButton(
                  onPressed: () {
                    showGeneralDialog<void>(
                      context: ctx,
                      barrierDismissible: true,
                      barrierLabel: 'Settings',
                      pageBuilder: (_, _, _) => SettingsModal(controller: ctrl),
                    );
                  },
                  child: const Text('Open Settings'),
                ),
              ),
            ),
          ),
        );
        await tester.tap(find.text('Open Settings'));
        await tester.pumpAndSettle();
        expect(find.byType(SettingsModal), findsOneWidget);
      }

      // Dismiss from drag handle
      await openModal();
      final handleCenter =
          tester.getCenter(find.byKey(const ValueKey('settings-mobile-drag-handle')));
      await tester.dragFrom(handleCenter, const Offset(0, 180));
      await tester.pumpAndSettle();
      expect(find.byType(SettingsModal), findsNothing);

      // Dismiss from top of scrollable body at scroll offset 0
      await openModal();
      final bodyTop = tester.getCenter(find.text('Dark mode'));
      await tester.dragFrom(bodyTop, const Offset(0, 200));
      await tester.pumpAndSettle();
      expect(find.byType(SettingsModal), findsNothing);
    });

    testWidgets('Mobile ModelPicker opens at top under trigger and dismisses on swipe-down, swipe-up, and outside tap',
        (tester) async {
      tester.view.physicalSize = const Size(360, 640);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      await tester.pumpWidget(
        MaterialApp(
          theme: buildEnsembleTheme(dark: true),
          home: Scaffold(
            body: SafeArea(
              child: Align(
                alignment: Alignment.topLeft,
                child: ModelPickerTrigger(
                  models: _testModels,
                  selectedModelId: 'gem-pro',
                  thinkingLevel: null,
                  splitByProvider: false,
                  onSelectModel: (_) {},
                  onSelectThinkingLevel: (_) {},
                ),
              ),
            ),
          ),
        ),
      );

      final triggerRect = tester.getRect(find.byType(ModelPickerTrigger));
      final sheetFinder = find.byKey(const ValueKey('mobile-model-picker-sheet'));

      // 1. Opens directly beneath trigger and dismisses on swipe-down.
      await tester.tap(find.byType(ModelPickerTrigger));
      await tester.pumpAndSettle();
      final sheetRect = tester.getRect(sheetFinder);
      expect(sheetRect.top, greaterThanOrEqualTo(triggerRect.bottom));
      expect(sheetRect.top, lessThan(triggerRect.bottom + 20));
      await tester.dragFrom(sheetRect.center, const Offset(0, 160));
      await tester.pumpAndSettle();
      expect(sheetFinder, findsNothing);

      // 2. Dismisses on swipe-up from drag handle.
      await tester.tap(find.byType(ModelPickerTrigger));
      await tester.pumpAndSettle();
      final handleCenter =
          tester.getCenter(find.byKey(const ValueKey('model-picker-mobile-drag-handle')));
      await tester.dragFrom(handleCenter, const Offset(0, -160));
      await tester.pumpAndSettle();
      expect(sheetFinder, findsNothing);

      // 3. Dismisses on swipe-up from the dimmed backdrop underneath the sheet.
      await tester.tap(find.byType(ModelPickerTrigger));
      await tester.pumpAndSettle();
      final openSheetRect = tester.getRect(sheetFinder);
      final underSheetPoint = Offset(
        openSheetRect.center.dx,
        (openSheetRect.bottom + 80.0).clamp(0.0, 620.0),
      );
      await tester.dragFrom(underSheetPoint, const Offset(0, -160));
      await tester.pumpAndSettle();
      expect(sheetFinder, findsNothing);

      // 4. Dismisses on outside tap below sheet.
      await tester.tap(find.byType(ModelPickerTrigger));
      await tester.pumpAndSettle();
      await tester.tapAt(const Offset(180, 600));
      await tester.pumpAndSettle();
      expect(sheetFinder, findsNothing);
    });

    testWidgets('Mobile sidebar stays clamped at left edge on over-pull and shows full "Ensemble" logo',
        (tester) async {
      tester.view.physicalSize = const Size(360, 640);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final ctrl = await _createController(
        conversations: [_conv('c1', 'Hello')],
        activeConversationId: 'c1',
      );
      addTearDown(ctrl.dispose);

      await tester.pumpWidget(
        MaterialApp(
          theme: buildEnsembleTheme(dark: true),
          home: WorkspaceScreen(controller: ctrl),
        ),
      );
      await tester.pumpAndSettle();

      // Open mobile drawer
      await tester.tap(find.byTooltip('Open sidebar'));
      await tester.pumpAndSettle();

      final sidebarFinder = find.byType(EnsembleSidebar);
      expect(sidebarFinder, findsOneWidget);

      // Full "Ensemble" wordmark is visible without ellipsis/truncation.
      final logoTextFinder = find.descendant(
        of: sidebarFinder,
        matching: find.text('Ensemble'),
      );
      expect(logoTextFinder, findsOneWidget);
      final renderParagraph = tester.renderObject<RenderParagraph>(logoTextFinder);
      expect(
        renderParagraph.didExceedMaxLines,
        isFalse,
        reason: 'Ensemble logo text should not truncate on mobile drawer',
      );

      // Fling strongly to the right and verify left edge stays pinned at x <= 0.
      final gesture = await tester.startGesture(const Offset(120, 320));
      await gesture.moveBy(const Offset(240, 0));
      await tester.pump();
      expect(tester.getRect(sidebarFinder).left, lessThanOrEqualTo(0.01));
      await gesture.up();
      await tester.pump(const Duration(milliseconds: 50));
      expect(tester.getRect(sidebarFinder).left, lessThanOrEqualTo(0.01));
      await tester.pumpAndSettle();
      expect(tester.getRect(sidebarFinder).left, closeTo(0.0, 0.01));
    });
  });
}
