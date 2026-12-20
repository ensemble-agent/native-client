import 'package:flutter/material.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:ensemble_client/models/device_protocol.dart';
import 'package:ensemble_client/models/ensemble_types.dart';
import 'package:ensemble_client/services/storage_service.dart';
import 'package:ensemble_client/state/app_controller.dart';
import 'package:ensemble_client/state/device_control_controller.dart';
import 'package:ensemble_client/theme/ensemble_theme.dart';
import 'package:ensemble_client/widgets/composer.dart';
import 'package:ensemble_client/widgets/model_picker.dart';
import 'package:ensemble_client/widgets/settings_modal.dart';

const _phoneSizes = <({String name, Size size})>[
  (name: '360x640', size: Size(360, 640)),
  (name: '412x915', size: Size(412, 915)),
];

const _testModels = <UserModelOption>[
  UserModelOption(
    id: 'gem-pro',
    displayName: 'Gemini 2.5 Pro Experimental',
    description: 'High-reasoning multimodal model',
    iconKey: ModelIconKey.gemini,
    thinkingLevels: ThinkingLevel.values,
    defaultThinkingLevel: ThinkingLevel.medium,
  ),
  UserModelOption(
    id: 'gpt-5',
    displayName: 'GPT-5',
    description: 'Flagship reasoning model',
    iconKey: ModelIconKey.openai,
    thinkingLevels: [ThinkingLevel.low, ThinkingLevel.medium, ThinkingLevel.high],
    defaultThinkingLevel: ThinkingLevel.medium,
  ),
  UserModelOption(
    id: 'claude-4',
    displayName: 'Claude Sonnet 4',
    iconKey: ModelIconKey.claude,
  ),
  UserModelOption(
    id: 'deepseek-r1',
    displayName: 'DeepSeek R1',
    iconKey: ModelIconKey.deepseek,
  ),
  UserModelOption(
    id: 'qwen-max',
    displayName: 'Qwen 3 Max',
    iconKey: ModelIconKey.qwen,
  ),
  UserModelOption(
    id: 'grok-4',
    displayName: 'Grok 4',
    iconKey: ModelIconKey.grok,
  ),
];

void _expectNoOverlaps(List<Rect> rects, {String reason = ''}) {
  for (var i = 0; i < rects.length; i++) {
    for (var j = i + 1; j < rects.length; j++) {
      final inter = rects[i].intersect(rects[j]);
      expect(
        inter.width > 0.5 && inter.height > 0.5,
        isFalse,
        reason: '$reason rect[$i]=${rects[i]} overlaps rect[$j]=${rects[j]}',
      );
    }
  }
}

void main() {
  group('Mobile layout responsiveness (360x640 and 412x915)', () {
    for (final entry in _phoneSizes) {
      testWidgets(
          'ModelPicker sheet uses full width with non-overlapping lab pills and thinking levels at ${entry.name}',
          (tester) async {
        tester.view.physicalSize = entry.size;
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        var selectedModelId = 'gem-pro';
        ThinkingLevel? selectedThinking = ThinkingLevel.medium;

        await tester.pumpWidget(
          MaterialApp(
            theme: buildEnsembleTheme(dark: true),
            home: Scaffold(
              body: SafeArea(
                child: Align(
                  alignment: Alignment.topLeft,
                  child: ModelPickerTrigger(
                    models: _testModels,
                    selectedModelId: selectedModelId,
                    thinkingLevel: selectedThinking,
                    splitByProvider: true,
                    onSelectModel: (m) => selectedModelId = m.id,
                    onSelectThinkingLevel: (lvl) => selectedThinking = lvl,
                    onManageVisibility: () {},
                  ),
                ),
              ),
            ),
          ),
        );

        final triggerBox = tester.getRect(find.byType(ModelPickerTrigger));
        await tester.tap(find.byType(ModelPickerTrigger));
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);

        // Mobile picker opens at the top beneath the header trigger and uses full screen width.
        final sheetBox =
            tester.getRect(find.byKey(const ValueKey('mobile-model-picker-sheet')));
        expect(sheetBox.width, closeTo(entry.size.width, 1.0));
        expect(sheetBox.top, greaterThanOrEqualTo(triggerBox.bottom));
        expect(sheetBox.top, lessThan(triggerBox.bottom + 24.0));
        expect(sheetBox.top, lessThan(entry.size.height * 0.25));

        // Lab pills do not overlap each other.
        final labLabels = ['Gemini', 'GPT / OpenAI', 'Claude'];
        final labRects = [
          for (final label in labLabels) tester.getRect(find.text(label).first),
        ];
        _expectNoOverlaps(labRects, reason: 'model lab pills ${entry.name}');

        // All 7 thinking levels on active model render without overlap or overflow.
        final levelRects = [
          for (final lvl in ThinkingLevel.values)
            tester.getRect(find.text(lvl.shortLabel).last),
        ];
        _expectNoOverlaps(levelRects, reason: 'thinking levels ${entry.name}');

        // Switching lab updates model list cleanly.
        await tester.tap(find.text('GPT / OpenAI').first);
        await tester.pumpAndSettle();
        expect(find.text('GPT-5'), findsOneWidget);
        expect(tester.takeException(), isNull);
      });

      testWidgets(
          'SettingsModal tabs stay on a single line without overlap and remain readable at ${entry.name}',
          (tester) async {
        tester.view.physicalSize = entry.size;
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        SharedPreferences.setMockInitialValues({});
        FlutterSecureStorage.setMockInitialValues({});
        final storage = await StorageService.create();
        final dc = NoopDeviceControlController(
          supported: true,
          platform: DevicePlatform.android,
        );
        final ctrl = AppController(storage: storage, deviceControl: dc);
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

        await tester.pumpWidget(
          MaterialApp(
            theme: buildEnsembleTheme(dark: true),
            home: SettingsModal(controller: ctrl),
          ),
        );
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);

        final tabLabels = ['General', 'Models', 'Shared', 'Remote Control'];
        final tabRects = <Rect>[];
        for (final label in tabLabels) {
          final finder = find.text(label);
          expect(finder, findsOneWidget, reason: 'missing tab "$label"');
          final rect = tester.getRect(finder);
          expect(rect.left, greaterThanOrEqualTo(0));
          tabRects.add(rect);
        }
        _expectNoOverlaps(tabRects, reason: 'settings tabs ${entry.name}');
        // All tabs sit on a single horizontal line (no wrapping onto two lines).
        for (var i = 1; i < tabRects.length; i++) {
          expect(
            (tabRects[i].center.dy - tabRects.first.center.dy).abs(),
            lessThan(2.0),
            reason:
                'settings tab "${tabLabels[i]}" wrapped onto another line at ${entry.name}',
          );
        }

        // Tapping Remote Control switches tab cleanly without overflow.
        await tester.ensureVisible(find.text('Remote Control'));
        await tester.pumpAndSettle();
        final remoteRect = tester.getRect(find.text('Remote Control'));
        expect(remoteRect.right, lessThanOrEqualTo(entry.size.width));
        await tester.tap(find.text('Remote Control'));
        await tester.pumpAndSettle();
        expect(find.text('Allow this device to be controlled'), findsOneWidget);
        expect(tester.takeException(), isNull);
      });

      testWidgets(
          'ComposerBox fits on one row with zero horizontal scroll and keeps remote + permission toggles one tap away at ${entry.name}',
          (tester) async {
        tester.view.physicalSize = entry.size;
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        var shareTaps = 0;
        PermissionPolicy? lastPolicy;

        Widget buildComposer({bool isStreaming = false, String input = ''}) {
          return MaterialApp(
            theme: buildEnsembleTheme(dark: true),
            home: Scaffold(
              body: Align(
                alignment: Alignment.bottomCenter,
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 12),
                  child: ComposerBox(
                    input: input,
                    isStreaming: isStreaming,
                    fileUploadsEnabled: true,
                    voiceInputEnabled: true,
                    liveVoiceEnabled: true,
                    isRecordingVoice: false,
                    transcribingVoice: false,
                    isLiveCallActive: false,
                    pendingAttachments: const [],
                    permissionPolicy: PermissionPolicy.ask,
                    maxPermissionPolicy: PermissionPolicy.autoAll,
                    runtimeState: const SessionRuntimeState(
                      conversationId: 'c1',
                      status: 'idle',
                      containerStatus: 'none',
                      modes: AcpModeState(
                        currentModeId: 'chat',
                        availableModes: [
                          AcpModeOption(id: 'chat', name: 'Chat'),
                          AcpModeOption(id: 'code', name: 'Code'),
                        ],
                      ),
                    ),
                    contextUsage: const ConversationContextUsage(
                      usedTokens: 12000,
                      contextWindowTokens: 128000,
                      usedPercent: 9.4,
                      thresholdPercent: 80,
                      source: 'estimated',
                      compactedCount: 0,
                      canCompact: true,
                      segments: [
                        ContextBreakdownSegment(
                          key: 'history',
                          label: 'History',
                          tokens: 12000,
                          percent: 9.4,
                        ),
                      ],
                    ),
                    autoCompactEnabled: true,
                    hasConversation: true,
                    canShareDevice: true,
                    isDeviceShared: false,
                    onToggleShareDevice: () => shareTaps++,
                    onInputChanged: (_) {},
                    onSend: (_, {deliveryMode = 'steer'}) {},
                    onCancelTurn: () {},
                    onChangePermissionPolicy: (p) => lastPolicy = p,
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
        }

        await tester.pumpWidget(buildComposer());
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);

        // No horizontal Scrollable inside ComposerBox on phone widths.
        final horizontalScrollables = find.descendant(
          of: find.byType(ComposerBox),
          matching: find.byWidgetPredicate(
            (w) =>
                w is Scrollable &&
                (w.axisDirection == AxisDirection.left ||
                    w.axisDirection == AxisDirection.right),
          ),
        );
        expect(horizontalScrollables, findsNothing);

        final permFinder = find.byKey(const ValueKey('permission-policy-toggle'));
        final modeFinder = find.byKey(const ValueKey('composer-mode-toggle'));
        final shareFinder = find.byKey(const ValueKey('share-device-toggle'));

        expect(permFinder, findsOneWidget);
        expect(modeFinder, findsOneWidget);
        expect(shareFinder, findsOneWidget);

        // All controls stay on one horizontal row inside viewport bounds.
        final permRect = tester.getRect(permFinder);
        final modeRect = tester.getRect(modeFinder);
        final shareRect = tester.getRect(shareFinder);
        expect((permRect.center.dy - shareRect.center.dy).abs(), lessThan(4.0));
        expect((modeRect.center.dy - shareRect.center.dy).abs(), lessThan(4.0));
        expect(shareRect.right, lessThanOrEqualTo(entry.size.width));
        _expectNoOverlaps(
          [permRect, modeRect, shareRect],
          reason: 'composer toggles ${entry.name}',
        );

        // Remote control toggle is one tap away.
        await tester.tap(shareFinder);
        await tester.pump();
        expect(shareTaps, 1);

        // Permission control is one tap away.
        await tester.tap(permFinder);
        await tester.pumpAndSettle();
        await tester.tap(find.text('Auto-approve all').last);
        await tester.pumpAndSettle();
        expect(lastPolicy, PermissionPolicy.autoAll);

        // Also fits when streaming with Steer + Stop buttons visible.
        await tester.pumpWidget(
          buildComposer(isStreaming: true, input: 'Refine this'),
        );
        await tester.pump();
        expect(tester.takeException(), isNull);
        expect(shareFinder, findsOneWidget);
        expect(permFinder, findsOneWidget);
      });
    }

    testWidgets('Desktop layout keeps full Composer pill labels, segmented Settings tabs, and ModelPicker popover',
        (tester) async {
      tester.view.physicalSize = const Size(1280, 900);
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
                contextUsage: const ConversationContextUsage(
                  usedTokens: 12000,
                  contextWindowTokens: 128000,
                  usedPercent: 9.4,
                  thresholdPercent: 80,
                  source: 'estimated',
                  compactedCount: 0,
                  canCompact: true,
                ),
                autoCompactEnabled: true,
                hasConversation: true,
                canShareDevice: true,
                isDeviceShared: false,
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

      expect(find.text('Share this device'), findsOneWidget);
      expect(find.text('Ask'), findsOneWidget);
      expect(tester.takeException(), isNull);

      // Desktop Context->Mic gap stays 4dp while Mic->LiveCall stays 6dp (#64).
      final contextRect =
          tester.getRect(find.byKey(const ValueKey('composer-context-toggle')));
      final micRect =
          tester.getRect(find.byKey(const ValueKey('composer-mic-toggle')));
      final liveRect = tester
          .getRect(find.byKey(const ValueKey('composer-live-call-toggle')));
      expect(micRect.left - contextRect.right, closeTo(4.0, 0.01));
      expect(liveRect.left - micRect.right, closeTo(6.0, 0.01));

      SharedPreferences.setMockInitialValues({});
      FlutterSecureStorage.setMockInitialValues({});
      final storage = await StorageService.create();
      final dc = NoopDeviceControlController(
        supported: true,
        platform: DevicePlatform.linux,
      );
      final ctrl = AppController(storage: storage, deviceControl: dc);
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

      await tester.pumpWidget(
        MaterialApp(
          theme: buildEnsembleTheme(dark: true),
          home: Scaffold(body: Center(child: SettingsModal(controller: ctrl))),
        ),
      );
      await tester.pumpAndSettle();
      final tabRects = [
        for (final label in ['General', 'Models', 'Shared', 'Remote Control'])
          tester.getRect(find.text(label)),
      ];
      _expectNoOverlaps(tabRects, reason: 'desktop settings tabs');
      expect((tabRects.first.center.dy - tabRects.last.center.dy).abs(), lessThan(2.0));
      expect(tester.takeException(), isNull);
    });

    for (final entry in const [
      (name: 'desktop 1280x900', size: Size(1280, 900)),
      (name: 'tablet 900x1000', size: Size(900, 1000)),
    ]) {
      testWidgets(
          'ModelPicker popover shows all 7 thinking levels with zero horizontal scroll at ${entry.name}',
          (tester) async {
        tester.view.physicalSize = entry.size;
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        ThinkingLevel? selectedThinking = ThinkingLevel.medium;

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
                    thinkingLevel: selectedThinking,
                    splitByProvider: true,
                    onSelectModel: (_) {},
                    onSelectThinkingLevel: (lvl) => selectedThinking = lvl,
                    onManageVisibility: () {},
                  ),
                ),
              ),
            ),
          ),
        );

        await tester.tap(find.byType(ModelPickerTrigger));
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);

        expect(find.text('Providers'), findsOneWidget);

        // No horizontal scrollables inside the thinking-level section.
        final thinkingSection = find
            .ancestor(
              of: find.text('Thinking level'),
              matching: find.byType(Column),
            )
            .first;
        final horizontalScrollables = find.descendant(
          of: thinkingSection,
          matching: find.byWidgetPredicate(
            (w) =>
                w is Scrollable &&
                (w.axisDirection == AxisDirection.left ||
                    w.axisDirection == AxisDirection.right),
          ),
        );
        expect(horizontalScrollables, findsNothing);

        final thinkingSectionRect = tester.getRect(thinkingSection);

        // All 7 levels are visible inside the popover bounds and do not overlap.
        final levelRects = <Rect>[];
        for (final lvl in ThinkingLevel.values) {
          final finder = find.text(lvl.shortLabel).last;
          expect(finder, findsOneWidget);
          final rect = tester.getRect(finder);
          expect(rect.left, greaterThanOrEqualTo(thinkingSectionRect.left));
          expect(rect.right, lessThanOrEqualTo(thinkingSectionRect.right));
          levelRects.add(rect);
        }
        _expectNoOverlaps(levelRects, reason: 'desktop thinking levels ${entry.name}');

        // Last thinking level ('Max') is directly tappable without scrolling.
        await tester.tap(find.text(ThinkingLevel.max.shortLabel).last);
        await tester.pumpAndSettle();
        expect(selectedThinking, ThinkingLevel.max);
        expect(tester.takeException(), isNull);
      });
    }

    testWidgets(
        'ComposerBox at 360dp keeps Tool Permissions control visible for Antigravity modes and hides it for matched bypass modes',
        (tester) async {
      tester.view.physicalSize = const Size(360, 640);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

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

      PermissionPolicy? lastPolicy;

      Widget buildComposer({
        required List<AcpModeOption> modes,
        required String currentModeId,
        required PermissionPolicy policy,
        PermissionPolicy maxPermissionPolicy = PermissionPolicy.autoAll,
        bool isStreaming = false,
        String input = '',
        int inputRevision = 0,
      }) {
        return MaterialApp(
          theme: buildEnsembleTheme(dark: true),
          home: Scaffold(
            body: Align(
              alignment: Alignment.bottomCenter,
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 12),
                child: ComposerBox(
                  input: input,
                  inputRevision: inputRevision,
                  isStreaming: isStreaming,
                  fileUploadsEnabled: true,
                  voiceInputEnabled: true,
                  liveVoiceEnabled: true,
                  isRecordingVoice: false,
                  transcribingVoice: false,
                  isLiveCallActive: false,
                  pendingAttachments: const [],
                  permissionPolicy: policy,
                  maxPermissionPolicy: maxPermissionPolicy,
                  runtimeState: SessionRuntimeState(
                    conversationId: 'c1',
                    status: isStreaming ? 'streaming' : 'idle',
                    containerStatus: 'none',
                    modes: AcpModeState(
                      currentModeId: currentModeId,
                      availableModes: modes,
                    ),
                  ),
                  contextUsage: const ConversationContextUsage(
                    usedTokens: 12000,
                    contextWindowTokens: 128000,
                    usedPercent: 9.4,
                    thresholdPercent: 80,
                    source: 'estimated',
                    compactedCount: 0,
                    canCompact: true,
                  ),
                  autoCompactEnabled: true,
                  hasConversation: true,
                  canShareDevice: true,
                  isDeviceShared: false,
                  onToggleShareDevice: () {},
                  onInputChanged: (_) {},
                  onSend: (_, {deliveryMode = 'steer'}) {},
                  onCancelTurn: () {},
                  onChangePermissionPolicy: (p) => lastPolicy = p,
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
      }

      // Antigravity modes in 'auto' mode still show Tool Permissions control at 360dp.
      await tester.pumpWidget(
        buildComposer(
          modes: antigravityModes,
          currentModeId: 'auto',
          policy: PermissionPolicy.ask,
        ),
      );
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);

      final horizontalScrollables = find.descendant(
        of: find.byType(ComposerBox),
        matching: find.byWidgetPredicate(
          (w) =>
              w is Scrollable &&
              (w.axisDirection == AxisDirection.left ||
                  w.axisDirection == AxisDirection.right),
        ),
      );
      expect(horizontalScrollables, findsNothing);

      final permFinder = find.byKey(const ValueKey('permission-policy-toggle'));
      final modeFinder = find.byKey(const ValueKey('composer-mode-toggle'));
      final shareFinder = find.byKey(const ValueKey('share-device-toggle'));
      expect(permFinder, findsOneWidget);
      expect(modeFinder, findsOneWidget);
      expect(shareFinder, findsOneWidget);
      expect(find.bySemanticsLabel('Mode: Auto'), findsOneWidget);

      final permRect = tester.getRect(permFinder);
      final modeRect = tester.getRect(modeFinder);
      final shareRect = tester.getRect(shareFinder);
      expect((permRect.center.dy - shareRect.center.dy).abs(), lessThan(4.0));
      expect((modeRect.center.dy - shareRect.center.dy).abs(), lessThan(4.0));
      expect(shareRect.right, lessThanOrEqualTo(360.0));
      _expectNoOverlaps(
        [permRect, modeRect, shareRect],
        reason: 'antigravity 360dp composer toggles',
      );

      // One tap opens Tool Permissions and lets the user pick Auto-approve all.
      await tester.tap(permFinder);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Auto-approve all').last);
      await tester.pumpAndSettle();
      expect(lastPolicy, PermissionPolicy.autoAll);

      // Also fits while streaming with Steer + Stop buttons actually rendered at 360dp,
      // keeping permission + remote control one tap away and moving lower-priority controls into More.
      await tester.pumpWidget(
        buildComposer(
          modes: antigravityModes,
          currentModeId: 'auto',
          policy: PermissionPolicy.autoAll,
          isStreaming: true,
          input: 'Refine this',
          inputRevision: 1,
        ),
      );
      await tester.pump();
      expect(tester.takeException(), isNull);
      expect(find.text('Steer'), findsOneWidget);
      expect(permFinder, findsOneWidget);
      expect(shareFinder, findsOneWidget);
      expect(find.byKey(const ValueKey('composer-more-toggle')), findsOneWidget);

      // Claude modes with matching bypassPermissions policy hide the duplicate control
      // and treat the mode pill as the permission control.
      await tester.pumpWidget(
        buildComposer(
          modes: claudeModes,
          currentModeId: 'default',
          policy: PermissionPolicy.ask,
        ),
      );
      await tester.pumpAndSettle();
      expect(permFinder, findsNothing);
      expect(modeFinder, findsOneWidget);
      expect(find.bySemanticsLabel('Permissions: Default'), findsOneWidget);

      // Restricted maxPermissionPolicy filters out disallowed modes from the menu.
      await tester.pumpWidget(
        buildComposer(
          modes: claudeModes,
          currentModeId: 'default',
          policy: PermissionPolicy.ask,
          maxPermissionPolicy: PermissionPolicy.ask,
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(modeFinder);
      await tester.pumpAndSettle();
      expect(find.text('Bypass Permissions'), findsNothing);
      expect(find.text('Accept Edits'), findsOneWidget);
      await tester.tapAt(const Offset(10, 10));
      await tester.pumpAndSettle();

      // Claude/Codex mode diverging from stored policy keeps Tool Permissions visible.
      await tester.pumpWidget(
        buildComposer(
          modes: claudeModes,
          currentModeId: 'bypassPermissions',
          policy: PermissionPolicy.ask,
        ),
      );
      await tester.pumpAndSettle();
      expect(permFinder, findsOneWidget);
      expect(modeFinder, findsOneWidget);
      expect(find.bySemanticsLabel('Mode: Bypass Permissions'), findsOneWidget);
    });

    testWidgets(
        'ComposerBox at 360x640 with every control in streaming and live-call states keeps all tap targets >= 32x32 with zero FittedBox and zero overflow',
        (tester) async {
      const antigravityModes = [
        AcpModeOption(id: 'default', name: 'Default'),
        AcpModeOption(id: 'accept-edits', name: 'Accept edits'),
        AcpModeOption(id: 'auto', name: 'Auto'),
        AcpModeOption(id: 'plan', name: 'Plan'),
      ];

      String? selectedMode;
      PermissionPolicy? selectedPolicy;
      var shareTaps = 0;

      Widget buildFullComposer({
        required bool isStreaming,
        required bool isLiveCallActive,
      }) {
        return MaterialApp(
          theme: buildEnsembleTheme(dark: true),
          home: Scaffold(
            body: Align(
              alignment: Alignment.bottomCenter,
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 12),
                child: ComposerBox(
                  input: 'Refine this',
                  inputRevision: 1,
                  isStreaming: isStreaming,
                  fileUploadsEnabled: true,
                  voiceInputEnabled: true,
                  liveVoiceEnabled: true,
                  isRecordingVoice: false,
                  transcribingVoice: false,
                  isLiveCallActive: isLiveCallActive,
                  pendingAttachments: const [],
                  permissionPolicy: PermissionPolicy.ask,
                  maxPermissionPolicy: PermissionPolicy.autoAll,
                  runtimeState: SessionRuntimeState(
                    conversationId: 'c1',
                    status: isStreaming ? 'streaming' : 'idle',
                    containerStatus: 'none',
                    modes: const AcpModeState(
                      currentModeId: 'auto',
                      availableModes: antigravityModes,
                    ),
                  ),
                  contextUsage: const ConversationContextUsage(
                    usedTokens: 12000,
                    contextWindowTokens: 128000,
                    usedPercent: 9.4,
                    thresholdPercent: 80,
                    source: 'estimated',
                    compactedCount: 0,
                    canCompact: true,
                    segments: [
                      ContextBreakdownSegment(
                        key: 'history',
                        label: 'History',
                        tokens: 12000,
                        percent: 9.4,
                      ),
                    ],
                  ),
                  autoCompactEnabled: true,
                  hasConversation: true,
                  canShareDevice: true,
                  isDeviceShared: false,
                  onToggleShareDevice: () => shareTaps++,
                  onInputChanged: (_) {},
                  onSend: (_, {deliveryMode = 'steer'}) {},
                  onCancelTurn: () {},
                  onChangePermissionPolicy: (p) => selectedPolicy = p,
                  onChangeMode: (m) => selectedMode = m,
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
      }

      void assertMinTapTargets(List<Finder> finders, double maxRight) {
        final rects = <Rect>[];
        for (final f in finders) {
          expect(f, findsOneWidget);
          final r = tester.getRect(f);
          expect(r.width, greaterThanOrEqualTo(32.0),
              reason: '$f width < 32: $r');
          expect(r.height, greaterThanOrEqualTo(32.0),
              reason: '$f height < 32: $r');
          expect(r.left, greaterThanOrEqualTo(0.0));
          expect(r.right, lessThanOrEqualTo(maxRight));
          rects.add(r);
        }
        _expectNoOverlaps(rects, reason: 'composer bar at $maxRight');
      }

      // 1. 360x640 streaming with Steer + Stop + all controls enabled.
      tester.view.physicalSize = const Size(360, 640);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      await tester.pumpWidget(
        buildFullComposer(isStreaming: true, isLiveCallActive: false),
      );
      await tester.pump();
      expect(tester.takeException(), isNull);
      expect(
        find.descendant(
          of: find.byType(ComposerBox),
          matching: find.byType(FittedBox),
        ),
        findsNothing,
      );
      expect(
        find.descendant(
          of: find.byType(ComposerBox),
          matching: find.byWidgetPredicate(
            (w) =>
                w is Scrollable &&
                (w.axisDirection == AxisDirection.left ||
                    w.axisDirection == AxisDirection.right),
          ),
        ),
        findsNothing,
      );

      final attachFinder = find.byKey(const ValueKey('composer-attach-toggle'));
      final permFinder = find.byKey(const ValueKey('permission-policy-toggle'));
      final shareFinder = find.byKey(const ValueKey('share-device-toggle'));
      final moreFinder = find.byKey(const ValueKey('composer-more-toggle'));
      final steerFinder = find.byKey(const ValueKey('composer-steer-button'));
      final stopFinder = find.byKey(const ValueKey('composer-stop-button'));
      final modeFinder = find.byKey(const ValueKey('composer-mode-toggle'));
      final contextFinder = find.byKey(const ValueKey('composer-context-toggle'));

      assertMinTapTargets(
        [attachFinder, permFinder, shareFinder, moreFinder, steerFinder, stopFinder],
        360.0,
      );

      // Permission and Remote Control remain 1 tap away.
      await tester.tap(shareFinder);
      await tester.pump();
      expect(shareTaps, 1);

      await tester.tap(permFinder);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Auto-approve all').last);
      await tester.pumpAndSettle();
      expect(selectedPolicy, PermissionPolicy.autoAll);

      // Lower-priority controls (Mode + Context) are accessible in the More popover.
      await tester.tap(moreFinder);
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(find.text('Mode'), findsOneWidget);
      expect(find.text('Context Window'), findsOneWidget);
      await tester.tap(find.text('Plan').last);
      await tester.pumpAndSettle();
      expect(selectedMode, 'plan');

      // 2. 360x640 idle with active Live Call + Mic + Send + all controls.
      await tester.pumpWidget(
        buildFullComposer(isStreaming: false, isLiveCallActive: true),
      );
      await tester.pump();
      expect(tester.takeException(), isNull);
      expect(
        find.descendant(
          of: find.byType(ComposerBox),
          matching: find.byType(FittedBox),
        ),
        findsNothing,
      );
      final micFinder = find.byKey(const ValueKey('composer-mic-toggle'));
      final liveFinder = find.byKey(const ValueKey('composer-live-call-toggle'));
      final sendFinder = find.byKey(const ValueKey('composer-send-button'));
      assertMinTapTargets(
        [
          attachFinder,
          permFinder,
          shareFinder,
          moreFinder,
          contextFinder,
          micFinder,
          liveFinder,
          sendFinder,
        ],
        360.0,
      );

      // 3. 412x915 streaming keeps all controls directly on the bar with no More menu.
      tester.view.physicalSize = const Size(412, 915);
      await tester.pumpWidget(
        buildFullComposer(isStreaming: true, isLiveCallActive: false),
      );
      await tester.pump();
      expect(tester.takeException(), isNull);
      expect(moreFinder, findsNothing);
      assertMinTapTargets(
        [
          attachFinder,
          permFinder,
          modeFinder,
          shareFinder,
          contextFinder,
          steerFinder,
          stopFinder,
        ],
        412.0,
      );
    });
  });
}
