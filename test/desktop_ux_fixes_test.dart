import 'package:ensemble_client/models/ensemble_types.dart';
import 'package:ensemble_client/services/storage_service.dart';
import 'package:ensemble_client/state/app_controller.dart';
import 'package:ensemble_client/state/device_control_controller.dart';
import 'package:ensemble_client/theme/ensemble_theme.dart';
import 'package:ensemble_client/widgets/composer.dart';
import 'package:ensemble_client/widgets/live_markdown_prompt.dart';
import 'package:ensemble_client/widgets/settings_modal.dart';
import 'package:ensemble_client/widgets/smooth_scroll.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _samplePrompts = <CustomPrompt>[
  CustomPrompt(
    id: 'p1',
    ownerUserId: 'u1',
    isGlobal: false,
    name: 'Code Review',
    slug: 'review',
    description: 'Review code carefully',
    content: 'Review this code carefully.',
    enabled: true,
  ),
];

const _sampleSkills = <CustomSkill>[
  CustomSkill(
    id: 's1',
    ownerUserId: 'u1',
    isGlobal: false,
    name: 'Direct Debug',
    slug: 'direct-debug',
    description: 'Start at the technical layer',
    instructions: 'Go straight to logs.',
    enabled: true,
    userDisabled: false,
  ),
];

const _sampleMcpServers = <UserMcpServerView>[
  UserMcpServerView(
    id: 'm1',
    name: 'Filesystem',
    description: 'Workspace file access',
    transport: 'http',
  ),
];

Widget _wrapComposer({
  required String input,
  required ValueChanged<String> onInputChanged,
  required void Function(String text, {String deliveryMode}) onSend,
  FocusNode? focusNode,
}) {
  return MaterialApp(
    theme: buildEnsembleTheme(dark: true),
    scrollBehavior: const EnsembleScrollBehavior(),
    home: Scaffold(
      body: Align(
        alignment: Alignment.bottomCenter,
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: ComposerBox(
            input: input,
            focusNode: focusNode,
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
            autoCompactEnabled: true,
            hasConversation: false,
            customMcpEnabled: true,
            userMcpServers: _sampleMcpServers,
            effectiveChatMcpSet: const {'m1'},
            customPrompts: _samplePrompts,
            customSkills: _sampleSkills,
            onOpenPromptsSettings: () {},
            onOpenSkillsSettings: () {},
            onInputChanged: onInputChanged,
            onSend: onSend,
            onCancelTurn: () {},
            onChangePermissionPolicy: (_) {},
            onChangeMode: (_) {},
            onAttachBytes: ({
              required String name,
              required bytes,
              String? mimeType,
              String? filePath,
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
}

void main() {
  test('insertPromptNewlineInController inserts newline and keeps cursor', () {
    final ctrl = TextEditingController(
      text: 'hello world',
    )..selection = const TextSelection.collapsed(offset: 5);
    String? lastChanged;

    insertPromptNewlineInController(
      ctrl,
      markdownAutoFormatEnabled: true,
      onChanged: (v) => lastChanged = v,
    );

    expect(ctrl.text, 'hello\n world');
    expect(ctrl.selection, const TextSelection.collapsed(offset: 6));
    expect(lastChanged, 'hello\n world');
    ctrl.dispose();
  });

  testWidgets('Shift+Enter inserts newline without submitting on desktop',
      (tester) async {
    tester.view.physicalSize = const Size(1280, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final focusNode = FocusNode();
    addTearDown(focusNode.dispose);
    String latestInput = 'first line';
    var sendCount = 0;

    await tester.pumpWidget(
      _wrapComposer(
        input: latestInput,
        focusNode: focusNode,
        onInputChanged: (v) => latestInput = v,
        onSend: (_, {String deliveryMode = 'steer'}) => sendCount++,
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.byType(TextField));
    await tester.pumpAndSettle();

    final field = tester.widget<TextField>(find.byType(TextField));
    expect(field.textInputAction, TextInputAction.newline);
    expect(field.keyboardType, TextInputType.multiline);

    await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
    await tester.pumpAndSettle();

    expect(sendCount, 0);
    expect(latestInput, 'first line\n');
    expect(tester.takeException(), isNull);
  });

  testWidgets(
      'Shift+Enter inside **bold** keeps focus and visible cursor after block split',
      (tester) async {
    tester.view.physicalSize = const Size(1280, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final focusNode = FocusNode();
    addTearDown(focusNode.dispose);
    String latestInput = '';

    await tester.pumpWidget(
      _wrapComposer(
        input: latestInput,
        focusNode: focusNode,
        onInputChanged: (v) => latestInput = v,
        onSend: (_, {String deliveryMode = 'steer'}) {},
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.byType(TextField));
    await tester.pumpAndSettle();

    final initialEditable =
        tester.state<EditableTextState>(find.byType(EditableText));
    initialEditable.updateEditingValue(
      const TextEditingValue(
        text: '**hello world**',
        selection: TextSelection.collapsed(offset: 7),
      ),
    );
    await tester.pump();

    await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
    await tester.pumpAndSettle();

    expect(latestInput, '**hello\n world**');
    expect(focusNode.hasFocus, isTrue);
    expect(find.byType(EditableText), findsOneWidget);
    final splitEditable =
        tester.state<EditableTextState>(find.byType(EditableText));
    expect(splitEditable.textEditingValue.selection.isValid, isTrue);
    expect(
      splitEditable.textEditingValue.selection,
      const TextSelection.collapsed(offset: 0),
    );

    // Ctrl+A right after Shift+Enter selects the entire prompt without collapsing.
    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyA);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await tester.pumpAndSettle();

    final selectedEditable =
        tester.state<EditableTextState>(find.byType(EditableText));
    expect(selectedEditable.textEditingValue.text, '**hello\n world**');
    expect(selectedEditable.textEditingValue.selection.start, 0);
    expect(selectedEditable.textEditingValue.selection.end, '**hello\n world**'.length);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
      'Ctrl+A keeps full selection in unified multi-line markdown (plain line + bold line)',
      (tester) async {
    tester.view.physicalSize = const Size(1280, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final focusNode = FocusNode();
    addTearDown(focusNode.dispose);
    String latestInput = '';

    await tester.pumpWidget(
      _wrapComposer(
        input: latestInput,
        focusNode: focusNode,
        onInputChanged: (v) => latestInput = v,
        onSend: (_, {String deliveryMode = 'steer'}) {},
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.byType(TextField));
    await tester.pumpAndSettle();

    const text = 'hello\n**world**';
    final editable = tester.state<EditableTextState>(find.byType(EditableText));
    editable.updateEditingValue(
      TextEditingValue(
        text: text,
        selection: const TextSelection.collapsed(offset: text.length),
      ),
    );
    await tester.pump();

    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyA);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await tester.pumpAndSettle();

    final after = tester.state<EditableTextState>(find.byType(EditableText));
    expect(after.textEditingValue.text, text);
    expect(after.textEditingValue.selection.start, 0);
    expect(after.textEditingValue.selection.end, text.length);
    expect(tester.takeException(), isNull);
  }, variant: const TargetPlatformVariant(<TargetPlatform>{TargetPlatform.linux}));

  testWidgets(
      'SettingsModal scales up on desktop and hides tab bar scrollbar on narrow desktop',
      (tester) async {
    SharedPreferences.setMockInitialValues({});
    FlutterSecureStorage.setMockInitialValues({});
    final storage = await StorageService.create();
    final ctrl = AppController(
      storage: storage,
      deviceControl: NoopDeviceControlController(supported: false),
    );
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
    addTearDown(ctrl.dispose);

    // Wide desktop: expands well beyond legacy 640x600 size.
    tester.view.physicalSize = const Size(1920, 1080);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.pumpWidget(
      MaterialApp(
        theme: buildEnsembleTheme(dark: true),
        scrollBehavior: const EnsembleScrollBehavior(),
        home: SettingsModal(controller: ctrl),
      ),
    );
    await tester.pumpAndSettle();

    final wideModalSize = tester.getSize(
      find.ancestor(
        of: find.text('Settings'),
        matching: find.byType(Container),
      ).first,
    );
    expect(wideModalSize.width, greaterThanOrEqualTo(1000));
    expect(wideModalSize.height, greaterThanOrEqualTo(800));
    expect(tester.takeException(), isNull);

    // Narrow desktop: tabs scroll without rendering a horizontal Scrollbar.
    tester.view.physicalSize = const Size(660, 700);
    await tester.pumpAndSettle();

    final tabScroll = find.byKey(const ValueKey('settings-mobile-tabs-scroll'));
    expect(tabScroll, findsOneWidget);
    expect(
      find.descendant(of: tabScroll, matching: find.byType(Scrollbar)),
      findsNothing,
    );
    final dummyCtrl = ScrollController();
    addTearDown(dummyCtrl.dispose);
    final scrollCfg = tester.widget<ScrollConfiguration>(
      find.ancestor(
        of: tabScroll,
        matching: find.byType(ScrollConfiguration),
      ).first,
    );
    expect(
      scrollCfg.behavior.buildScrollbar(
        tester.element(tabScroll),
        const SizedBox(),
        ScrollableDetails(
          direction: AxisDirection.right,
          controller: dummyCtrl,
        ),
      ),
      isA<SizedBox>(),
    );
    expect(tester.takeException(), isNull);
  }, variant: const TargetPlatformVariant(<TargetPlatform>{TargetPlatform.linux}));

  testWidgets(
      'Prompts & MCP menus open as anchored popovers on desktop (not BottomSheet)',
      (tester) async {
    tester.view.physicalSize = const Size(1280, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.pumpWidget(
      _wrapComposer(
        input: '',
        onInputChanged: (_) {},
        onSend: (_, {String deliveryMode = 'steer'}) {},
      ),
    );
    await tester.pumpAndSettle();

    // Prompts & Skills opens anchored popover (no BottomSheet).
    await tester.tap(find.byKey(const ValueKey('composer-prompts-skills-toggle')));
    await tester.pumpAndSettle();
    expect(find.text('Prompts & Skills'), findsOneWidget);
    expect(find.byType(BottomSheet), findsNothing);

    await tester.tap(find.byTooltip('Close'));
    await tester.pumpAndSettle();

    // MCP opens anchored popover (no BottomSheet) with bordered action buttons.
    await tester.tap(find.byKey(const ValueKey('composer-mcp-toggle')));
    await tester.pumpAndSettle();
    expect(find.text('Chat MCP Servers (1/1)'), findsOneWidget);
    expect(find.text('Enable all'), findsOneWidget);
    expect(find.text('Disable all'), findsOneWidget);
    final enableBox = tester.widget<Container>(
      find
          .ancestor(
            of: find.text('Enable all'),
            matching: find.byType(Container),
          )
          .first,
    );
    final enableDeco = enableBox.decoration! as BoxDecoration;
    expect(enableDeco.border, isNotNull);
    expect(enableDeco.borderRadius, BorderRadius.circular(8));
    expect(find.byType(BottomSheet), findsNothing);
    expect(tester.takeException(), isNull);
  }, variant: const TargetPlatformVariant(<TargetPlatform>{TargetPlatform.linux}));

  testWidgets(
      'SmoothScrollController clamps anchor: 1.0 chat so user cannot scroll above message 0',
      (tester) async {
    final beforeKey = GlobalKey();
    final afterKey = GlobalKey();
    const anchorKey = ValueKey<String>('test_anchor');
    final ctrl = SmoothScrollController(
      beforeSliverKey: beforeKey,
      afterSliverKey: afterKey,
    );
    addTearDown(ctrl.dispose);

    // Short chat (total 350 < viewport 600): scroll range must be 0.
    await tester.pumpWidget(
      MaterialApp(
        theme: buildEnsembleTheme(dark: true),
        home: Scaffold(
          body: SizedBox(
            width: 600,
            height: 600,
            child: CustomScrollView(
              controller: ctrl,
              anchor: 1.0,
              center: anchorKey,
              slivers: [
                SliverList(
                  key: beforeKey,
                  delegate: SliverChildListDelegate([
                    const SizedBox(height: 150),
                  ]),
                ),
                const SliverToBoxAdapter(
                  key: anchorKey,
                  child: SizedBox.shrink(),
                ),
                SliverList(
                  key: afterKey,
                  delegate: SliverChildListDelegate([
                    const SizedBox(height: 200),
                  ]),
                ),
              ],
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(ctrl.position.minScrollExtent, closeTo(200.0, 0.5));
    expect(ctrl.position.maxScrollExtent, closeTo(200.0, 0.5));
    expect(ctrl.offset, closeTo(200.0, 0.5));

    // Overflowing chat (before 300 + after 500 = 800 > viewport 600):
    // top clamps cleanly at viewport - before = 300 (zero blank space above).
    await tester.pumpWidget(
      MaterialApp(
        theme: buildEnsembleTheme(dark: true),
        home: Scaffold(
          body: SizedBox(
            width: 600,
            height: 600,
            child: CustomScrollView(
              controller: ctrl,
              anchor: 1.0,
              center: anchorKey,
              slivers: [
                SliverList(
                  key: beforeKey,
                  delegate: SliverChildListDelegate([
                    const SizedBox(height: 300),
                  ]),
                ),
                const SliverToBoxAdapter(
                  key: anchorKey,
                  child: SizedBox.shrink(),
                ),
                SliverList(
                  key: afterKey,
                  delegate: SliverChildListDelegate([
                    const SizedBox(height: 500),
                  ]),
                ),
              ],
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(ctrl.position.minScrollExtent, closeTo(300.0, 0.5));
    expect(ctrl.position.maxScrollExtent, closeTo(500.0, 0.5));
  });
}
