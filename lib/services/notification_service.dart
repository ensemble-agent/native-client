import 'dart:io';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'app_logger.dart';

enum ChatNotificationKind {
  responseReady('Your response is ready'),
  turnError('The response finished with an error'),
  permissionNeeded('Your approval is needed to continue');

  const ChatNotificationKind(this.body);
  final String body;
}

abstract class NotificationService {
  Future<void> initialize(void Function(String conversationId) onTap);

  /// Prompts for the OS permission where one has to be requested (Android).
  Future<void> requestPermission();

  /// Returns false when no system notification could be posted.
  Future<bool> show({
    required ChatNotificationKind kind,
    required String conversationId,
    required String title,
    required bool sound,
  });

  Future<void> cancel(String conversationId, [ChatNotificationKind? kind]);

  Future<void> cancelAll();

  /// Conversation whose notification tap started the app, if any.
  Future<String?> consumeLaunchConversationId();
}

class LocalNotificationService implements NotificationService {
  final FlutterLocalNotificationsPlugin _plugin =
      FlutterLocalNotificationsPlugin();
  void Function(String conversationId)? _onTap;
  Future<bool>? _ready;

  @override
  Future<void> initialize(void Function(String conversationId) onTap) async {
    _onTap = onTap;
    await _ensureReady();
  }

  Future<bool> _ensureReady() => _ready ??= _initPlugin();

  Future<bool> _initPlugin() async {
    try {
      final ok = await _plugin.initialize(
        settings: const InitializationSettings(
          android: AndroidInitializationSettings('ic_notification'),
          // Permission is requested when a notification is first shown.
          macOS: DarwinInitializationSettings(),
          linux: LinuxInitializationSettings(defaultActionName: 'Open'),
          windows: WindowsInitializationSettings(
            appName: 'Ensemble',
            appUserModelId: 'dev.ensemble.ensemble_client',
            guid: '6f1c2b9e-4a7d-4c53-9e0b-2d8a5f31c7b4',
          ),
        ),
        onDidReceiveNotificationResponse: (response) {
          final id = response.payload;
          if (id != null && id.isNotEmpty) _onTap?.call(id);
        },
      );
      return ok ?? false;
    } catch (e) {
      _logFailure('initialization', e);
      return false;
    }
  }

  @override
  Future<void> requestPermission() async {
    if (!Platform.isAndroid || !await _ensureReady()) return;
    try {
      final granted = await _plugin
          .resolvePlatformSpecificImplementation<
              AndroidFlutterLocalNotificationsPlugin>()
          ?.requestNotificationsPermission();
      if (granted == false) {
        AppLogger.instance.warn('Notification permission denied');
      }
    } catch (e) {
      _logFailure('permission request', e);
    }
  }

  @override
  Future<bool> show({
    required ChatNotificationKind kind,
    required String conversationId,
    required String title,
    required bool sound,
  }) async {
    if (!await _ensureReady()) return false;
    try {
      if (Platform.isAndroid) {
        final enabled = await _plugin
            .resolvePlatformSpecificImplementation<
                AndroidFlutterLocalNotificationsPlugin>()
            ?.areNotificationsEnabled();
        if (enabled == false) return false;
      }
      await _plugin.show(
        id: notificationId(conversationId, kind),
        title: title,
        body: kind.body,
        payload: conversationId,
        notificationDetails: NotificationDetails(
          // A channel's sound is fixed at creation, hence one channel each.
          android: AndroidNotificationDetails(
            sound ? 'chat_events' : 'chat_events_silent',
            sound ? 'Chat updates' : 'Chat updates (silent)',
            channelDescription:
                'Finished responses, errors and permission requests',
            importance: Importance.high,
            priority: Priority.high,
            playSound: sound,
          ),
          macOS: DarwinNotificationDetails(presentSound: sound),
          linux: LinuxNotificationDetails(
            sound: sound ? ThemeLinuxSound('message-new-instant') : null,
            suppressSound: !sound,
          ),
          windows: WindowsNotificationDetails(
            audio: sound ? null : WindowsNotificationAudio.silent(),
          ),
        ),
      );
      return true;
    } catch (e) {
      _logFailure('delivery', e);
      return false;
    }
  }

  @override
  Future<void> cancel(
    String conversationId, [
    ChatNotificationKind? kind,
  ]) async {
    if (_ready == null || !await _ensureReady()) return;
    try {
      for (final k in kind == null ? ChatNotificationKind.values : [kind]) {
        await _plugin.cancel(id: notificationId(conversationId, k));
      }
    } catch (_) {
      // Unpackaged Windows apps cannot withdraw toasts.
    }
  }

  @override
  Future<void> cancelAll() async {
    if (_ready == null || !await _ensureReady()) return;
    try {
      await _plugin.cancelAll();
    } catch (_) {}
  }

  @override
  Future<String?> consumeLaunchConversationId() async {
    if (!Platform.isAndroid || !await _ensureReady()) return null;
    try {
      final details = await _plugin.getNotificationAppLaunchDetails();
      if (details?.didNotificationLaunchApp != true) return null;
      return details?.notificationResponse?.payload;
    } catch (e) {
      _logFailure('launch details', e);
      return null;
    }
  }

  static void _logFailure(String what, Object e) => AppLogger.instance.warn(
        'Notification $what failed: ${AppLogger.describeError(e)}',
      );

  /// Stable across restarts so a tap or cancel finds the same notification.
  static int notificationId(String conversationId, ChatNotificationKind kind) {
    var hash = 0x811c9dc5;
    for (final unit in conversationId.codeUnits) {
      hash = ((hash ^ unit) * 0x01000193) & 0x0fffffff;
    }
    return hash * 4 + kind.index;
  }
}
