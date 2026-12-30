import 'dart:async';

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
import 'widgets/startup_animation.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  AppLogger.instance.installErrorHandlers();
  await AppLogger.instance.init();
  DisplayRefreshLogger.instance.start();
  final storage = await StorageService.create();
  final controller = AppController(storage: storage);
  // Start bootstrap immediately; UI paints first frame with zero blocking delay.
  controller.init();
  unawaited(controller.updater.start());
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

class _RootRouter extends StatefulWidget {
  const _RootRouter({required this.controller});
  final AppController controller;

  @override
  State<_RootRouter> createState() => _RootRouterState();
}

class _RootRouterState extends State<_RootRouter> {
  bool _startupIntroResolved = false;
  bool _showStartupAnimation = false;

  @override
  void initState() {
    super.initState();
    _syncStartupIntro();
  }

  void _syncStartupIntro() {
    if (_startupIntroResolved || !widget.controller.initialized) return;
    _startupIntroResolved = true;
    _showStartupAnimation = widget.controller.user == null;
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: widget.controller.authListenable,
      builder: (context, _) {
        final t = context.tokens;

        if (!widget.controller.initialized) {
          return Scaffold(
            backgroundColor: t.bg,
            body: const Center(
              child: EnsembleAppBadge(size: 56),
            ),
          );
        }

        if (!_startupIntroResolved) {
          _startupIntroResolved = true;
          _showStartupAnimation = widget.controller.user == null;
        }

        if (widget.controller.user == null) {
          if (_showStartupAnimation) {
            return Stack(
              fit: StackFit.expand,
              children: [
                AuthView(controller: widget.controller),
                StartupAnimation(
                  onComplete: () {
                    if (mounted) {
                      setState(() => _showStartupAnimation = false);
                    }
                  },
                ),
              ],
            );
          }
          return AuthView(controller: widget.controller);
        }

        return WorkspaceScreen(controller: widget.controller);
      },
    );
  }
}
