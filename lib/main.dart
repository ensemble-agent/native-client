import 'package:flutter/material.dart';
import 'screens/workspace_screen.dart';
import 'services/app_logger.dart';
import 'services/display_refresh_logger.dart';
import 'services/storage_service.dart';
import 'state/app_controller.dart';
import 'theme/ensemble_theme.dart';
import 'widgets/auth_view.dart';
import 'widgets/brand_icons.dart';
import 'widgets/smooth_scroll.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  AppLogger.instance.installErrorHandlers();
  await AppLogger.instance.init();
  DisplayRefreshLogger.instance.start();
  final storage = await StorageService.create();
  final controller = AppController(storage: storage);
  // Start bootstrap immediately; UI paints first frame with zero blocking delay.
  controller.init();
  runApp(EnsembleApp(controller: controller));
}

class EnsembleApp extends StatelessWidget {
  const EnsembleApp({super.key, required this.controller});
  final AppController controller;

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<bool>(
      valueListenable: controller.darkModeNotifier,
      builder: (context, isDark, child) {
        return SmoothWheelScrollScope(
          child: MaterialApp(
            title: 'Ensemble',
            debugShowCheckedModeBanner: false,
            theme: buildEnsembleTheme(dark: isDark),
            scrollBehavior: const EnsembleScrollBehavior(),
            home: child,
          ),
        );
      },
      child: _RootRouter(controller: controller),
    );
  }
}

class _RootRouter extends StatelessWidget {
  const _RootRouter({required this.controller});
  final AppController controller;

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: controller.authListenable,
      builder: (context, _) {
        final t = context.tokens;

        if (!controller.initialized) {
          return Scaffold(
            backgroundColor: t.bg,
            body: const Center(
              child: EnsembleAppBadge(size: 56),
            ),
          );
        }

        if (controller.user == null) {
          return AuthView(controller: controller);
        }

        return WorkspaceScreen(controller: controller);
      },
    );
  }
}
