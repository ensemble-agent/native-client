import 'package:ensemble_client/models/ensemble_types.dart';
import 'package:ensemble_client/services/storage_service.dart';
import 'package:ensemble_client/state/app_controller.dart';
import 'package:ensemble_client/theme/ensemble_theme.dart';
import 'package:ensemble_client/widgets/settings_modal.dart';
import 'package:flutter/material.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('StorageService persists assistant preferences and clears sensitive ones on sign-out',
      () async {
    SharedPreferences.setMockInitialValues({});
    FlutterSecureStorage.setMockInitialValues({});
    final storage = await StorageService.create();

    await storage.setSessionCookie('sid=abc');
    await storage.setAssistantModelIdOverride('claude-4');
    await storage.setAssistantAutoAttachScreen(true);
    await storage.setAssistantAutoFocusKeyboard(false);
    await storage.setAssistantHapticsEnabled(false);
    await storage.setAssistantQuickChipsEnabled(false);
    await storage.setAssistantAutoSend(false);
    await storage.setAssistantContinueCurrentChat(true);
    await storage.setAssistantPromptPrefix('  Be concise.  ');

    expect(storage.getAssistantModelIdOverride(), 'claude-4');
    expect(storage.getAssistantAutoAttachScreen(), isTrue);
    expect(storage.getAssistantAutoFocusKeyboard(), isFalse);
    expect(storage.getAssistantHapticsEnabled(), isFalse);
    expect(storage.getAssistantQuickChipsEnabled(), isFalse);
    expect(storage.getAssistantAutoSend(), isFalse);
    expect(storage.getAssistantContinueCurrentChat(), isTrue);
    expect(storage.getAssistantPromptPrefix(), 'Be concise.');

    await storage.setSessionCookie(null);
    expect(storage.getAssistantModelIdOverride(), isNull);
    expect(storage.getAssistantPromptPrefix(), '');
  });

  test('applyAssistantPromptPrefix formats cleanly', () {
    expect(AppController.applyAssistantPromptPrefix('', 'Hello'), 'Hello');
    expect(AppController.applyAssistantPromptPrefix('  ', 'Hello'), 'Hello');
    expect(
      AppController.applyAssistantPromptPrefix('Be brief.', 'Explain TCP'),
      'Be brief.\n\nExplain TCP',
    );
    expect(
      AppController.applyAssistantPromptPrefix('Be brief.', '   '),
      'Be brief.',
    );
  });

  testWidgets('Assistant settings tab renders all sections cleanly on mobile',
      (tester) async {
    SharedPreferences.setMockInitialValues({});
    FlutterSecureStorage.setMockInitialValues({});
    final storage = await StorageService.create();
    await storage.cacheModels(const [
      UserModelOption(
        id: 'claude-4',
        displayName: 'Claude Sonnet',
        iconKey: ModelIconKey.claude,
      ),
      UserModelOption(
        id: 'gpt-5',
        displayName: 'GPT-5',
        iconKey: ModelIconKey.openai,
      ),
    ]);
    final ctrl = AppController(storage: storage);
    addTearDown(ctrl.dispose);

    ctrl.setSessionForTest(
      user: const UserPublic(
        id: 'u1',
        username: 'tester',
        email: 'tester@example.com',
        role: 'user',
        createdAt: 1,
      ),
      activeConversationId: '',
    );

    await tester.binding.setSurfaceSize(const Size(390, 844));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    await tester.pumpWidget(
      MaterialApp(
        theme: buildEnsembleTheme(dark: true),
        home: Scaffold(
          body: SettingsModal(
            controller: ctrl,
            initialTab: 7,
            forceAssistantTab: true,
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.byKey(const ValueKey('settings-assistant')), findsOneWidget);
    expect(find.text('ANDROID DIGITAL ASSISTANT'), findsOneWidget);
    expect(find.text('Choose Digital Assistant'), findsOneWidget);
    expect(find.text('MODEL & HANDOFF'), findsOneWidget);
    expect(find.text('Assistant model'), findsOneWidget);
    expect(find.text('Continue active chat'), findsOneWidget);
    expect(find.text('Send immediately'), findsOneWidget);

    final scrollable = find.descendant(
      of: find.byKey(const ValueKey('settings-assistant')),
      matching: find.byType(Scrollable),
    );
    await tester.scrollUntilVisible(
      find.text('OVERLAY & SCREEN CAPTURE'),
      200,
      scrollable: scrollable,
    );
    expect(find.text('OVERLAY & SCREEN CAPTURE'), findsOneWidget);
    expect(find.text('Auto-attach screen'), findsOneWidget);
    expect(find.text('Quick prompt chips'), findsOneWidget);

    await tester.scrollUntilVisible(
      find.text('DEFAULT PROMPT PREFIX'),
      200,
      scrollable: scrollable,
    );

    final prefixField =
        find.byKey(const ValueKey('assistant-prompt-prefix-input'));
    await tester.ensureVisible(prefixField);
    await tester.enterText(prefixField, 'Reply in 2 bullets.');
    await tester.pump();
    final saveBtn = find.text('Save prefix');
    await tester.ensureVisible(saveBtn);
    await tester.pumpAndSettle();
    await tester.tap(saveBtn);
    await tester.pumpAndSettle();
    expect(ctrl.assistantPromptPrefix, 'Reply in 2 bullets.');

    expect(tester.takeException(), isNull);
  });
}
