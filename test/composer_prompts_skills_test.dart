import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ensemble_client/models/ensemble_types.dart';
import 'package:ensemble_client/state/app_controller.dart';
import 'package:ensemble_client/theme/ensemble_theme.dart';
import 'package:ensemble_client/widgets/composer.dart';

const _testPrompts = <CustomPrompt>[
  CustomPrompt(
    id: 'p1',
    ownerUserId: 'u1',
    isGlobal: false,
    name: 'Code Review',
    slug: 'review',
    description: 'Thorough PR review checklist',
    content: 'Review this code carefully:\n{{input}}',
    enabled: true,
  ),
  CustomPrompt(
    id: 'p2',
    ownerUserId: 'admin',
    isGlobal: true,
    name: 'Summary',
    slug: 'summarize',
    description: 'Concise bullet summary',
    content: 'Summarize the following in 3 bullets.',
    enabled: true,
  ),
  CustomPrompt(
    id: 'p3',
    ownerUserId: 'u1',
    isGlobal: false,
    name: 'Disabled Prompt',
    slug: 'disabled-prompt',
    description: 'Should not appear',
    content: 'Hidden content',
    enabled: false,
  ),
];

const _testSkills = <CustomSkill>[
  CustomSkill(
    id: 's1',
    ownerUserId: 'u1',
    isGlobal: false,
    name: 'Direct Debug',
    slug: 'direct-debug',
    description: 'Skip basic advice and debug directly',
    instructions: 'Go straight to logs.',
    enabled: true,
    userDisabled: false,
  ),
  CustomSkill(
    id: 's2',
    ownerUserId: 'admin',
    isGlobal: true,
    name: 'UI Polish',
    slug: 'ui-polish',
    description: 'Server-wide design polish skill',
    instructions: 'Check spacing and alignment.',
    enabled: true,
    userDisabled: false,
  ),
  CustomSkill(
    id: 's3',
    ownerUserId: 'admin',
    isGlobal: true,
    name: 'Muted Skill',
    slug: 'muted-skill',
    description: 'Disabled by user',
    instructions: 'Should not appear.',
    enabled: true,
    userDisabled: true,
  ),
];

Widget _wrapComposer({
  String input = '',
  ValueChanged<String>? onInputChanged,
  void Function(String text, {String deliveryMode})? onSend,
  VoidCallback? onOpenPromptsSettings,
  VoidCallback? onOpenSkillsSettings,
  List<CustomPrompt> prompts = _testPrompts,
  List<CustomSkill> skills = _testSkills,
}) {
  return MaterialApp(
    theme: buildEnsembleTheme(dark: true),
    home: Scaffold(
      body: Align(
        alignment: Alignment.bottomCenter,
        child: Padding(
          padding: const EdgeInsets.all(12),
          child: ComposerBox(
            input: input,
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
            hasConversation: false,
            customPrompts: prompts,
            customSkills: skills,
            onOpenPromptsSettings: onOpenPromptsSettings,
            onOpenSkillsSettings: onOpenSkillsSettings,
            onInputChanged: onInputChanged ?? (_) {},
            onSend: onSend ?? (_, {deliveryMode = 'steer'}) {},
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
  group('AppController.expandCustomPromptText', () {
    test('substitutes {{input}} token when trailing text is provided', () {
      expect(
        AppController.expandCustomPromptText(
          '/review diff --staged',
          _testPrompts,
        ),
        'Review this code carefully:\ndiff --staged',
      );
    });

    test('strips {{input}} token when no trailing text is provided', () {
      expect(
        AppController.expandCustomPromptText('/review', _testPrompts),
        'Review this code carefully:',
      );
    });

    test('appends trailing text when prompt has no {{input}} token', () {
      expect(
        AppController.expandCustomPromptText(
          '/summarize release notes',
          _testPrompts,
        ),
        'Summarize the following in 3 bullets.\n\nrelease notes',
      );
    });

    test('returns raw text for disabled, unknown, or non-slash input', () {
      expect(
        AppController.expandCustomPromptText('/disabled-prompt hi', _testPrompts),
        '/disabled-prompt hi',
      );
      expect(
        AppController.expandCustomPromptText('/unknown hi', _testPrompts),
        '/unknown hi',
      );
      expect(
        AppController.expandCustomPromptText('hello world', _testPrompts),
        'hello world',
      );
    });
  });

  group('buildComposerSlashSuggestions', () {
    test('filters enabled prompts and non-userDisabled skills', () {
      final all = buildComposerSlashSuggestions(
        input: '/',
        prompts: _testPrompts,
        skills: _testSkills,
      );
      expect(
        all.map((s) => s.slug).toList(),
        ['review', 'summarize', 'direct-debug', 'ui-polish'],
      );
      expect(all[0].badge, 'My Prompt');
      expect(all[1].badge, 'Server Prompt');
      expect(all[2].badge, 'My Skill');
      expect(all[3].badge, 'Server Skill');

      final filtered = buildComposerSlashSuggestions(
        input: '/dir',
        prompts: _testPrompts,
        skills: _testSkills,
      );
      expect(filtered.map((s) => s.slug).toList(), ['direct-debug']);

      expect(
        buildComposerSlashSuggestions(
          input: '/review extra',
          prompts: _testPrompts,
          skills: _testSkills,
        ),
        isEmpty,
      );
    });
  });

  group('ComposerBox Prompts & Skills UI', () {
    testWidgets('typing / shows matching popover and tapping skill inserts it',
        (tester) async {
      String latestInput = '';
      await tester.pumpWidget(
        _wrapComposer(onInputChanged: (v) => latestInput = v),
      );
      await tester.pumpAndSettle();

      await tester.enterText(find.byType(EditableText), '/');
      await tester.pumpAndSettle();

      expect(
        find.byKey(const ValueKey('composer-slash-suggestions')),
        findsOneWidget,
      );
      expect(find.text('/review'), findsOneWidget);
      expect(find.text('/direct-debug'), findsOneWidget);
      expect(find.text('My Skill'), findsOneWidget);
      expect(find.text('Server Skill'), findsOneWidget);
      expect(find.text('/disabled-prompt'), findsNothing);
      expect(find.text('/muted-skill'), findsNothing);

      await tester.tap(find.byKey(const ValueKey('slash-suggestion-skill:s1')));
      await tester.pumpAndSettle();

      expect(
        latestInput,
        'Use the "Direct Debug" skill (.agents/skills/direct-debug/SKILL.md): ',
      );
      expect(
        find.byKey(const ValueKey('composer-slash-suggestions')),
        findsNothing,
      );
      expect(tester.takeException(), isNull);
    });

    testWidgets('tapping a prompt in slash popover strips {{input}}',
        (tester) async {
      String latestInput = '';
      await tester.pumpWidget(
        _wrapComposer(onInputChanged: (v) => latestInput = v),
      );
      await tester.pumpAndSettle();

      await tester.enterText(find.byType(EditableText), '/rev');
      await tester.pumpAndSettle();

      await tester.tap(
        find.byKey(const ValueKey('slash-suggestion-prompt:p1')),
      );
      await tester.pumpAndSettle();

      expect(latestInput, 'Review this code carefully:');
      expect(tester.takeException(), isNull);
    });

    testWidgets('Prompts & Skills picker opens cleanly at 390x844 and inserts',
        (tester) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      String latestInput = '';
      var openedPrompts = false;
      var openedSkills = false;
      await tester.pumpWidget(
        _wrapComposer(
          input: 'Context notes',
          onInputChanged: (v) => latestInput = v,
          onOpenPromptsSettings: () => openedPrompts = true,
          onOpenSkillsSettings: () => openedSkills = true,
        ),
      );
      await tester.pumpAndSettle();

      final directBtn =
          find.byKey(const ValueKey('composer-prompts-skills-toggle'));
      if (directBtn.evaluate().isNotEmpty) {
        await tester.tap(directBtn);
      } else {
        await tester.tap(find.byKey(const ValueKey('composer-more-toggle')));
        await tester.pumpAndSettle();
        await tester.tap(
          find.byKey(const ValueKey('composer-more-prompts-skills')),
        );
      }
      await tester.pumpAndSettle();

      expect(find.text('Prompts & Skills'), findsOneWidget);
      expect(find.byKey(const ValueKey('picker-prompt-p2')), findsOneWidget);
      expect(find.byKey(const ValueKey('picker-skill-s1')), findsOneWidget);
      expect(tester.takeException(), isNull);

      await tester.tap(find.byKey(const ValueKey('picker-skill-s1')));
      await tester.pumpAndSettle();

      expect(
        latestInput,
        'Context notes\n\nUse the "Direct Debug" skill (.agents/skills/direct-debug/SKILL.md): ',
      );
      expect(openedPrompts, isFalse);
      expect(openedSkills, isFalse);
      expect(tester.takeException(), isNull);
    });
  });
}
