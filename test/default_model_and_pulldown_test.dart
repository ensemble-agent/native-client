import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:ensemble_client/models/ensemble_types.dart';
import 'package:ensemble_client/theme/ensemble_theme.dart';
import 'package:ensemble_client/widgets/brand_icons.dart';
import 'package:ensemble_client/widgets/model_picker.dart';
import 'package:ensemble_client/widgets/themed_select.dart';

void main() {
  testWidgets('EnsembleThemedDropdown renders provider group headers and leading icons',
      (tester) async {
    const models = [
      UserModelOption(
        id: 'm-gem',
        displayName: 'Gemini Pro',
        iconKey: ModelIconKey.gemini,
      ),
      UserModelOption(
        id: 'm-cld',
        displayName: 'Claude Sonnet',
        iconKey: ModelIconKey.claude,
      ),
    ];
    final groups = groupModelsByProvider(models);
    String selected = '';

    await tester.pumpWidget(
      MaterialApp(
        theme: buildEnsembleTheme(dark: true),
        home: Scaffold(
          body: Center(
            child: EnsembleThemedDropdown<String>(
              selectedValue: selected,
              options: [
                const ThemedSelectOption<String>(
                  value: '',
                  label: 'Use last selected',
                ),
                for (final g in groups)
                  for (final m in g.models)
                    ThemedSelectOption<String>(
                      value: m.id,
                      label: m.displayName,
                      groupLabel: g.label,
                      groupLeading: ModelIcon(iconKey: g.iconKey, size: 12),
                      leading: ModelIcon(iconKey: m.iconKey, size: 16),
                    ),
              ],
              onSelected: (v) => selected = v,
              triggerBuilder: (_, toggle, _) => ElevatedButton(
                onPressed: toggle,
                child: const Text('Open Default'),
              ),
            ),
          ),
        ),
      ),
    );

    await tester.tap(find.text('Open Default'));
    await tester.pumpAndSettle();

    expect(find.text('GEMINI'), findsOneWidget);
    expect(find.text('CLAUDE'), findsOneWidget);
    expect(find.byType(ModelIcon), findsNWidgets(4));

    await tester.tap(find.text('Claude Sonnet'));
    await tester.pumpAndSettle();
    expect(selected, 'm-cld');
  });

  testWidgets('ModelPickerTriggerState.openPicker opens picker once without stacking',
      (tester) async {
    final key = GlobalKey<ModelPickerTriggerState>();
    const models = [
      UserModelOption(
        id: 'm-gem',
        displayName: 'Gemini Pro',
        iconKey: ModelIconKey.gemini,
      ),
      UserModelOption(
        id: 'm-cld',
        displayName: 'Claude Sonnet',
        iconKey: ModelIconKey.claude,
      ),
    ];

    await tester.pumpWidget(
      MaterialApp(
        theme: buildEnsembleTheme(dark: true),
        home: Scaffold(
          body: Align(
            alignment: Alignment.topLeft,
            child: ModelPickerTrigger(
              key: key,
              models: models,
              selectedModelId: 'm-gem',
              thinkingLevel: null,
              splitByProvider: true,
              onSelectModel: (_) {},
              onSelectThinkingLevel: (_) {},
            ),
          ),
        ),
      ),
    );

    key.currentState!.openPicker();
    key.currentState!.openPicker();
    await tester.pumpAndSettle();

    // Only one picker dialog is mounted (so Claude lab pill appears once).
    expect(find.text('Claude'), findsOneWidget);
    await tester.tap(find.text('Claude'));
    await tester.pumpAndSettle();
    expect(find.text('Claude Sonnet'), findsOneWidget);

    await tester.tap(find.text('Claude Sonnet'));
    await tester.pumpAndSettle();
  });
}
