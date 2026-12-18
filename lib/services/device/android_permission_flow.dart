import '../../models/device_protocol.dart';
import '../../state/device_control_controller.dart';
import 'android_device_host.dart';
import 'device_executor.dart';

/// Sequential Android permission steps prompted when attaching Remote Control.
enum AndroidPermissionStep {
  notifications,
  screen,
  accessibility,
  installApps,
}

/// Explanation prompt presented before launching an Android permission dialog or
/// Settings screen.
class AndroidPermissionPrompt {
  const AndroidPermissionPrompt({
    required this.step,
    required this.capabilityKey,
    required this.title,
    required this.message,
    required this.positiveLabel,
    this.negativeLabel = 'Skip',
  });

  final AndroidPermissionStep step;
  final String capabilityKey;
  final String title;
  final String message;
  final String positiveLabel;
  final String negativeLabel;
}

/// Outcome of running [AndroidPermissionFlow.run].
class AndroidPermissionFlowResult {
  const AndroidPermissionFlowResult({
    required this.promptedSteps,
    required this.acceptedPromptSteps,
    required this.skippedOrDeniedSteps,
    required this.notificationsStatus,
    required this.capabilityStatus,
    required this.missingLabels,
  });

  final List<AndroidPermissionStep> promptedSteps;
  final Set<AndroidPermissionStep> acceptedPromptSteps;
  final Set<AndroidPermissionStep> skippedOrDeniedSteps;
  final CapabilityStatus notificationsStatus;
  final Map<DeviceCapability, CapabilityStatus> capabilityStatus;
  final List<String> missingLabels;

  bool get hasMissingPermissions => missingLabels.isNotEmpty;
}

typedef NotificationStatusReader = Future<CapabilityStatus> Function();
typedef NotificationRequester = Future<bool> Function();
typedef CapabilityStatusReader = Future<CapabilityStatus> Function(
  DeviceCapability capability,
);
typedef CapabilityRequester = Future<void> Function(
  DeviceCapability capability,
);
typedef PermissionPromptPresenter = Future<bool> Function(
  AndroidPermissionPrompt prompt,
);
typedef PermissionSummaryPresenter = Future<void> Function(
  String title,
  String message,
);

/// State machine that checks and sequentially requests missing Android
/// permissions required for the user's enabled Remote Control capabilities.
class AndroidPermissionFlow {
  AndroidPermissionFlow({
    required this.readNotificationStatus,
    required this.requestNotificationPermission,
    required this.readCapabilityStatus,
    required this.requestCapabilityPermission,
    required this.presentPrompt,
    required this.presentSummary,
  });

  factory AndroidPermissionFlow.fromPlatform({
    required AndroidDeviceHost host,
    required DeviceExecutor executor,
  }) {
    return AndroidPermissionFlow(
      readNotificationStatus: host.notificationCapabilityStatus,
      requestNotificationPermission: host.requestNotificationCapability,
      readCapabilityStatus: executor.capabilityStatus,
      requestCapabilityPermission: executor.requestCapability,
      presentPrompt: (prompt) => host.showPermissionPrompt(
        capability: prompt.capabilityKey,
        title: prompt.title,
        message: prompt.message,
        positiveLabel: prompt.positiveLabel,
        negativeLabel: prompt.negativeLabel,
      ),
      presentSummary: (title, message) => host.showPermissionSummary(
        title: title,
        message: message,
      ),
    );
  }

  final NotificationStatusReader readNotificationStatus;
  final NotificationRequester requestNotificationPermission;
  final CapabilityStatusReader readCapabilityStatus;
  final CapabilityRequester requestCapabilityPermission;
  final PermissionPromptPresenter presentPrompt;
  final PermissionSummaryPresenter presentSummary;

  static const List<AndroidPermissionStep> orderedSteps =
      <AndroidPermissionStep>[
    AndroidPermissionStep.notifications,
    AndroidPermissionStep.screen,
    AndroidPermissionStep.accessibility,
    AndroidPermissionStep.installApps,
  ];

  bool _isStepNeeded(
    AndroidPermissionStep step,
    DeviceControlSettings settings,
  ) {
    switch (step) {
      case AndroidPermissionStep.notifications:
        return true;
      case AndroidPermissionStep.screen:
        return settings.capabilityEnabled[DeviceCapability.screen] == true;
      case AndroidPermissionStep.accessibility:
        return settings.capabilityEnabled[DeviceCapability.input] == true ||
            settings.capabilityEnabled[DeviceCapability.uiTree] == true;
      case AndroidPermissionStep.installApps:
        return settings.capabilityEnabled[DeviceCapability.apps] == true;
    }
  }

  Future<CapabilityStatus> _readStepStatus(
    AndroidPermissionStep step,
    DeviceControlSettings settings,
  ) async {
    switch (step) {
      case AndroidPermissionStep.notifications:
        return readNotificationStatus();
      case AndroidPermissionStep.screen:
        return readCapabilityStatus(DeviceCapability.screen);
      case AndroidPermissionStep.accessibility:
        if (settings.capabilityEnabled[DeviceCapability.input] == true) {
          final inputStatus = await readCapabilityStatus(DeviceCapability.input);
          if (inputStatus.state == CapabilityState.missing) {
            return inputStatus;
          }
          if (settings.capabilityEnabled[DeviceCapability.uiTree] != true) {
            return inputStatus;
          }
        }
        return readCapabilityStatus(DeviceCapability.uiTree);
      case AndroidPermissionStep.installApps:
        return readCapabilityStatus(DeviceCapability.apps);
    }
  }

  AndroidPermissionPrompt _buildPrompt(
    AndroidPermissionStep step,
    CapabilityStatus status,
  ) {
    switch (step) {
      case AndroidPermissionStep.notifications:
        return const AndroidPermissionPrompt(
          step: AndroidPermissionStep.notifications,
          capabilityKey: 'notifications',
          title: 'Allow notifications',
          message:
              'Ensemble uses a notification to keep Remote Control active and show approval prompts when you switch apps.',
          positiveLabel: 'Continue',
        );
      case AndroidPermissionStep.screen:
        return const AndroidPermissionPrompt(
          step: AndroidPermissionStep.screen,
          capabilityKey: 'screen',
          title: 'Allow screen capture',
          message:
              'Allow Ensemble to capture your screen so the assistant can see what is displayed. Android asks for this permission each session.',
          positiveLabel: 'Continue',
        );
      case AndroidPermissionStep.accessibility:
        final hint = status.hint ?? '';
        final hasRestrictedNote = hint.toLowerCase().contains('restricted');
        final message = hasRestrictedNote
            ? 'Turn on Ensemble Remote Control in Accessibility settings so the assistant can tap, type, and read screen elements.\n\nOn Android 13+, if restricted, open App info → ⋮ → Allow restricted settings first.'
            : 'Turn on Ensemble Remote Control in Accessibility settings so the assistant can tap, type, and read screen elements.';
        return AndroidPermissionPrompt(
          step: AndroidPermissionStep.accessibility,
          capabilityKey: 'accessibility',
          title: 'Enable Accessibility service',
          message: message,
          positiveLabel: 'Open Settings',
        );
      case AndroidPermissionStep.installApps:
        return const AndroidPermissionPrompt(
          step: AndroidPermissionStep.installApps,
          capabilityKey: 'apps',
          title: 'Allow installing apps',
          message:
              'Allow Ensemble to install APK packages sent by the assistant. System confirmation is still shown before any app installs.',
          positiveLabel: 'Open Settings',
        );
    }
  }

  Future<void> _requestStep(
    AndroidPermissionStep step,
    DeviceControlSettings settings,
  ) async {
    switch (step) {
      case AndroidPermissionStep.notifications:
        await requestNotificationPermission();
      case AndroidPermissionStep.screen:
        await requestCapabilityPermission(DeviceCapability.screen);
      case AndroidPermissionStep.accessibility:
        final cap = settings.capabilityEnabled[DeviceCapability.input] == true
            ? DeviceCapability.input
            : DeviceCapability.uiTree;
        await requestCapabilityPermission(cap);
      case AndroidPermissionStep.installApps:
        await requestCapabilityPermission(DeviceCapability.apps);
    }
  }

  /// Checks every permission needed by [settings] and prompts sequentially for
  /// any that are missing. Returns the final live capability snapshot.
  Future<AndroidPermissionFlowResult> run(
    DeviceControlSettings settings, {
    bool showSummary = true,
    bool Function()? shouldContinue,
  }) async {
    final prompted = <AndroidPermissionStep>[];
    final accepted = <AndroidPermissionStep>{};
    final skippedOrDenied = <AndroidPermissionStep>{};

    var cancelled = false;
    for (final step in orderedSteps) {
      if (shouldContinue != null && !shouldContinue()) {
        cancelled = true;
        break;
      }
      if (!_isStepNeeded(step, settings)) continue;

      final current = await _readStepStatus(step, settings);
      if (shouldContinue != null && !shouldContinue()) {
        cancelled = true;
        break;
      }
      if (current.state != CapabilityState.missing) continue;

      prompted.add(step);
      final prompt = _buildPrompt(step, current);
      final userAccepted = await presentPrompt(prompt);
      if (shouldContinue != null && !shouldContinue()) {
        cancelled = true;
        break;
      }

      if (!userAccepted) {
        skippedOrDenied.add(step);
        continue;
      }

      accepted.add(step);
      await _requestStep(step, settings);
      if (shouldContinue != null && !shouldContinue()) {
        cancelled = true;
        break;
      }

      final after = await _readStepStatus(step, settings);
      if (after.state == CapabilityState.missing) {
        skippedOrDenied.add(step);
      }
    }

    if (cancelled || (shouldContinue != null && !shouldContinue())) {
      return AndroidPermissionFlowResult(
        promptedSteps: List<AndroidPermissionStep>.unmodifiable(prompted),
        acceptedPromptSteps: Set<AndroidPermissionStep>.unmodifiable(accepted),
        skippedOrDeniedSteps:
            Set<AndroidPermissionStep>.unmodifiable(skippedOrDenied),
        notificationsStatus:
            const CapabilityStatus(CapabilityState.unsupported),
        capabilityStatus: const <DeviceCapability, CapabilityStatus>{},
        missingLabels: const <String>[],
      );
    }

    final notificationsStatus = await readNotificationStatus();
    final capabilityStatus = <DeviceCapability, CapabilityStatus>{};
    for (final cap in DeviceCapability.values) {
      capabilityStatus[cap] = await readCapabilityStatus(cap);
    }

    final missingLabels = _computeMissingLabels(
      settings: settings,
      notificationsStatus: notificationsStatus,
      capabilityStatus: capabilityStatus,
    );

    final result = AndroidPermissionFlowResult(
      promptedSteps: List<AndroidPermissionStep>.unmodifiable(prompted),
      acceptedPromptSteps: Set<AndroidPermissionStep>.unmodifiable(accepted),
      skippedOrDeniedSteps:
          Set<AndroidPermissionStep>.unmodifiable(skippedOrDenied),
      notificationsStatus: notificationsStatus,
      capabilityStatus:
          Map<DeviceCapability, CapabilityStatus>.unmodifiable(capabilityStatus),
      missingLabels: List<String>.unmodifiable(missingLabels),
    );

    if (showSummary &&
        result.hasMissingPermissions &&
        (shouldContinue == null || shouldContinue())) {
      await presentMissingSummary(result);
    }

    return result;
  }

  /// Presents a brief dialog listing capabilities that remain off after
  /// attaching with partial permissions.
  Future<void> presentMissingSummary(AndroidPermissionFlowResult result) async {
    if (!result.hasMissingPermissions) return;
    final bullets = result.missingLabels.map((label) => '• $label').join('\n');
    await presentSummary(
      'Remote control active',
      'Attached with available capabilities. These are currently off:\n$bullets\n\nYou can grant them anytime in Settings → Remote Control.',
    );
  }

  static List<String> _computeMissingLabels({
    required DeviceControlSettings settings,
    required CapabilityStatus notificationsStatus,
    required Map<DeviceCapability, CapabilityStatus> capabilityStatus,
  }) {
    final labels = <String>[];
    if (notificationsStatus.state == CapabilityState.missing) {
      labels.add('Notifications (status & approval prompts)');
    }
    if (settings.capabilityEnabled[DeviceCapability.screen] == true &&
        capabilityStatus[DeviceCapability.screen]?.state ==
            CapabilityState.missing) {
      labels.add('Screen capture');
    }
    final inputMissing =
        settings.capabilityEnabled[DeviceCapability.input] == true &&
            capabilityStatus[DeviceCapability.input]?.state ==
                CapabilityState.missing;
    final uiTreeMissing =
        settings.capabilityEnabled[DeviceCapability.uiTree] == true &&
            capabilityStatus[DeviceCapability.uiTree]?.state ==
                CapabilityState.missing;
    if (inputMissing && uiTreeMissing) {
      labels.add('Input & UI tree (Accessibility)');
    } else if (inputMissing) {
      labels.add('Input (Accessibility)');
    } else if (uiTreeMissing) {
      labels.add('UI tree (Accessibility)');
    }
    if (settings.capabilityEnabled[DeviceCapability.apps] == true &&
        capabilityStatus[DeviceCapability.apps]?.state ==
            CapabilityState.missing) {
      labels.add('Install unknown apps');
    }
    return labels;
  }
}
