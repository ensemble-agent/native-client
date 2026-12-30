import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:ensemble_client/main.dart';
import 'package:ensemble_client/models/ensemble_types.dart';
import 'package:ensemble_client/services/ensemble_api_client.dart';
import 'package:ensemble_client/services/storage_service.dart';
import 'package:ensemble_client/state/app_controller.dart';
import 'package:ensemble_client/theme/ensemble_theme.dart';
import 'package:ensemble_client/widgets/auth_view.dart';
import 'package:ensemble_client/widgets/startup_animation.dart';

class _FakeLogoutApiClient extends EnsembleApiClient {
  @override
  Future<void> logout() async {}
}

void main() {
  Future<AppController> createController({EnsembleApiClient? apiClient}) async {
    SharedPreferences.setMockInitialValues({});
    FlutterSecureStorage.setMockInitialValues({});
    final storage = await StorageService.create();
    return AppController(storage: storage, apiClient: apiClient);
  }

  test('StartupAnimation total duration stays strictly under 2 seconds', () {
    final total = StartupAnimation.holdDuration + StartupAnimation.exitDuration;
    expect(total, lessThan(const Duration(seconds: 2)));
  });

  testWidgets('plays startup animation when unauthenticated and finishes under 2s',
      (tester) async {
    final ctrl = await createController();
    addTearDown(ctrl.dispose);
    await ctrl.init();

    await tester.pumpWidget(EnsembleApp(controller: ctrl));
    await tester.pump();

    expect(find.byType(StartupAnimation), findsOneWidget);
    expect(find.byType(AuthView), findsOneWidget);

    // Still visible mid-animation on plain dark background.
    await tester.pump(const Duration(milliseconds: 900));
    expect(find.byType(StartupAnimation), findsOneWidget);

    // Finishes hold (1500ms) + exit dissolve (240ms) strictly under 2s.
    var extraMs = 0;
    while (find.byType(StartupAnimation).evaluate().isNotEmpty &&
        extraMs < 1100) {
      await tester.pump(const Duration(milliseconds: 100));
      extraMs += 100;
    }

    expect(find.byType(StartupAnimation), findsNothing);
    expect(900 + extraMs, lessThanOrEqualTo(1900));
    expect(find.byType(AuthView), findsOneWidget);
    expect(find.text('Sign In'), findsOneWidget);
  });

  testWidgets('skips startup animation when already authenticated',
      (tester) async {
    final ctrl = await createController();
    addTearDown(ctrl.dispose);
    ctrl.setSessionForTest(
      user: const UserPublic(
        id: 'u1',
        username: 'tester',
        email: 'tester@example.com',
        role: 'user',
        createdAt: 1700000000000,
      ),
    );

    await tester.pumpWidget(EnsembleApp(controller: ctrl));
    await tester.pump();

    expect(find.byType(StartupAnimation), findsNothing);
    expect(find.byType(AuthView), findsNothing);
  });

  testWidgets('does not replay startup animation on mid-session logout',
      (tester) async {
    final ctrl = await createController(apiClient: _FakeLogoutApiClient());
    addTearDown(ctrl.dispose);
    ctrl.setSessionForTest(
      user: const UserPublic(
        id: 'u1',
        username: 'tester',
        email: 'tester@example.com',
        role: 'user',
        createdAt: 1700000000000,
      ),
    );

    await tester.pumpWidget(EnsembleApp(controller: ctrl));
    await tester.pump();
    expect(find.byType(StartupAnimation), findsNothing);

    await ctrl.logout();
    await tester.pump();

    expect(find.byType(AuthView), findsOneWidget);
    expect(find.byType(StartupAnimation), findsNothing);
  });

  testWidgets('supports tap and Escape key to skip immediately', (tester) async {
    var completed = 0;
    await tester.pumpWidget(
      MaterialApp(
        theme: buildEnsembleTheme(dark: true),
        home: StartupAnimation(onComplete: () => completed++),
      ),
    );
    await tester.pump(const Duration(milliseconds: 100));
    expect(completed, 0);

    await tester.tap(find.byType(StartupAnimation));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 250));
    await tester.pump();
    expect(completed, 1);

    completed = 0;
    await tester.pumpWidget(
      MaterialApp(
        key: UniqueKey(),
        theme: buildEnsembleTheme(dark: false),
        home: StartupAnimation(onComplete: () => completed++),
      ),
    );
    await tester.pump(const Duration(milliseconds: 100));
    expect(completed, 0);

    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 250));
    await tester.pump();
    expect(completed, 1);
  });

  testWidgets('honors reduced motion / disableAnimations immediately',
      (tester) async {
    var completed = 0;
    await tester.pumpWidget(
      MediaQuery(
        data: const MediaQueryData(disableAnimations: true),
        child: MaterialApp(
          theme: buildEnsembleTheme(dark: true),
          home: StartupAnimation(onComplete: () => completed++),
        ),
      ),
    );
    await tester.pump();

    expect(completed, 1);
  });

  testWidgets('renders directly on plain theme background in light and dark mode',
      (tester) async {
    for (final isDark in [true, false]) {
      final expectedBg =
          isDark ? EnsembleTokens.dark.bg : EnsembleTokens.light.bg;
      await tester.pumpWidget(
        MaterialApp(
          key: UniqueKey(),
          theme: buildEnsembleTheme(dark: isDark),
          home: StartupAnimation(onComplete: () {}),
        ),
      );
      await tester.pump(const Duration(milliseconds: 900));

      final coloredBox = tester.widget<ColoredBox>(
        find
            .descendant(
              of: find.byType(StartupAnimation),
              matching: find.byType(ColoredBox),
            )
            .first,
      );
      expect(coloredBox.color, expectedBg);

      // Must wrap text in Material with no fallback yellow underline decoration.
      expect(
        find.descendant(
          of: find.byType(StartupAnimation),
          matching: find.byType(Material),
        ),
        findsOneWidget,
      );
      final letter = tester.widget<Text>(
        find
            .descendant(
              of: find.byType(StartupAnimation),
              matching: find.text('E'),
            )
            .first,
      );
      expect(letter.style?.decoration, TextDecoration.none);
    }
  });
}
