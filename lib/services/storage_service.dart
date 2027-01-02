import 'dart:convert';
import 'dart:math';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../models/ensemble_types.dart';
import '../state/device_control_controller.dart';
import 'app_logger.dart';

class StorageService {
  StorageService._(this._prefs, this._secure);

  final SharedPreferences _prefs;
  final FlutterSecureStorage _secure;

  static const _keyServerUrl = 'ensemble.serverUrl';
  static const _keySessionCookie = 'ensemble.sessionCookie';
  static const _keyDarkMode = 'ensemble.darkMode';
  static const _keySidebarWidth = 'ensemble.sidebarWidth';
  static const _keyArtifactWidthPct = 'ensemble.artifactWidthPct';
  static const _keySelectedModelId = 'ensemble.selectedModelId';
  static const _keyDefaultPermissionPolicy = 'ensemble.defaultPermissionPolicy';
  static const _keyModelsCache = 'ensemble.modelsCache';
  static const _keyAssistantConfigured = 'ensemble.assistantConfigured';
  static const _keyAssistantDefaultModelId = 'ensemble.assistantDefaultModelId';
  static const _keyAssistantModelIdOverride = 'ensemble.assistantModelIdOverride';
  static const _keyAssistantAutoAttachScreen = 'ensemble.assistantAutoAttachScreen';
  static const _keyAssistantAutoFocusKeyboard =
      'ensemble.assistantAutoFocusKeyboard';
  static const _keyAssistantHapticsEnabled = 'ensemble.assistantHapticsEnabled';
  static const _keyAssistantQuickChipsEnabled =
      'ensemble.assistantQuickChipsEnabled';
  static const _keyAssistantAutoSend = 'ensemble.assistantAutoSend';
  static const _keyAssistantContinueCurrentChat =
      'ensemble.assistantContinueCurrentChat';
  static const _keyAssistantPromptPrefix = 'ensemble.assistantPromptPrefix';
  static const _keyDeviceId = 'ensemble.deviceId';
  static const int maxDeviceActivityEntries = 500;

  static Future<StorageService> create() async {
    final prefs = await SharedPreferences.getInstance();
    const secure = FlutterSecureStorage(
      aOptions: AndroidOptions(),
    );
    return StorageService._(prefs, secure);
  }

  String? getServerUrl() => _prefs.getString(_keyServerUrl);

  Future<void> setServerUrl(String url) async {
    await _prefs.setString(_keyServerUrl, url);
  }

  Future<String?> getSessionCookie() async {
    try {
      final val = await _secure
          .read(key: _keySessionCookie)
          .timeout(const Duration(seconds: 2));
      if (val != null && val.isNotEmpty) return val;
    } catch (e) {
      AppLogger.instance.warn(
        'Secure storage read fallback: ${AppLogger.describeError(e)}',
      );
    }
    return _prefs.getString(_keySessionCookie);
  }

  Future<void> setSessionCookie(String? cookie) async {
    if (cookie == null || cookie.isEmpty) {
      try {
        await _secure
            .delete(key: _keySessionCookie)
            .timeout(const Duration(seconds: 2));
      } catch (_) {}
      await _prefs.remove(_keySessionCookie);
      await _prefs.setBool(_keyAssistantConfigured, false);
      await _prefs.remove(_keyAssistantDefaultModelId);
      await _prefs.remove(_keyAssistantModelIdOverride);
      await _prefs.remove(_keyAssistantPromptPrefix);
      return;
    }
    var storedSecurely = false;
    try {
      await _secure
          .write(key: _keySessionCookie, value: cookie)
          .timeout(const Duration(seconds: 2));
      storedSecurely = true;
    } catch (e) {
      AppLogger.instance.warn(
        'Secure storage write fallback: ${AppLogger.describeError(e)}',
      );
    }
    if (storedSecurely) {
      await _prefs.remove(_keySessionCookie);
    } else {
      await _prefs.setString(_keySessionCookie, cookie);
    }
    await _prefs.setBool(_keyAssistantConfigured, true);
  }

  bool hasDarkModePreference() => _prefs.containsKey(_keyDarkMode);

  bool getDarkMode() => _prefs.getBool(_keyDarkMode) ?? true;

  Future<void> setDarkMode(bool dark) => _prefs.setBool(_keyDarkMode, dark);

  double getSidebarWidth() => _prefs.getDouble(_keySidebarWidth) ?? 260.0;

  Future<void> setSidebarWidth(double w) => _prefs.setDouble(_keySidebarWidth, w);

  double getArtifactWidthPct() => _prefs.getDouble(_keyArtifactWidthPct) ?? 48.0;

  Future<void> setArtifactWidthPct(double pct) =>
      _prefs.setDouble(_keyArtifactWidthPct, pct);

  String? getSelectedModelId() => _prefs.getString(_keySelectedModelId);

  Future<void> setSelectedModelId(String id) =>
      _prefs.setString(_keySelectedModelId, id);

  String? getDefaultModelId(String userId) {
    final val = _prefs.getString('ensemble.defaultModelId.$userId');
    return (val != null && val.isNotEmpty) ? val : null;
  }

  Future<void> setDefaultModelId(String userId, String? modelId) async {
    final key = 'ensemble.defaultModelId.$userId';
    final clean = modelId?.trim();
    if (clean == null || clean.isEmpty) {
      await _prefs.remove(key);
    } else {
      await _prefs.setString(key, clean);
    }
  }

  String? getAssistantDefaultModelId() {
    final val = _prefs.getString(_keyAssistantDefaultModelId);
    return (val != null && val.isNotEmpty) ? val : null;
  }

  Future<void> setAssistantDefaultModelId(String? modelId) async {
    final clean = modelId?.trim();
    if (clean == null || clean.isEmpty) {
      await _prefs.remove(_keyAssistantDefaultModelId);
    } else {
      await _prefs.setString(_keyAssistantDefaultModelId, clean);
    }
  }

  String? getAssistantModelIdOverride() {
    final val = _prefs.getString(_keyAssistantModelIdOverride);
    return (val != null && val.isNotEmpty) ? val : null;
  }

  Future<void> setAssistantModelIdOverride(String? modelId) async {
    final clean = modelId?.trim();
    if (clean == null || clean.isEmpty) {
      await _prefs.remove(_keyAssistantModelIdOverride);
    } else {
      await _prefs.setString(_keyAssistantModelIdOverride, clean);
    }
  }

  bool getAssistantAutoAttachScreen() =>
      _prefs.getBool(_keyAssistantAutoAttachScreen) ?? false;

  Future<void> setAssistantAutoAttachScreen(bool enabled) =>
      _prefs.setBool(_keyAssistantAutoAttachScreen, enabled);

  bool getAssistantAutoFocusKeyboard() =>
      _prefs.getBool(_keyAssistantAutoFocusKeyboard) ?? true;

  Future<void> setAssistantAutoFocusKeyboard(bool enabled) =>
      _prefs.setBool(_keyAssistantAutoFocusKeyboard, enabled);

  bool getAssistantHapticsEnabled() =>
      _prefs.getBool(_keyAssistantHapticsEnabled) ?? true;

  Future<void> setAssistantHapticsEnabled(bool enabled) =>
      _prefs.setBool(_keyAssistantHapticsEnabled, enabled);

  bool getAssistantQuickChipsEnabled() =>
      _prefs.getBool(_keyAssistantQuickChipsEnabled) ?? true;

  Future<void> setAssistantQuickChipsEnabled(bool enabled) =>
      _prefs.setBool(_keyAssistantQuickChipsEnabled, enabled);

  bool getAssistantAutoSend() =>
      _prefs.getBool(_keyAssistantAutoSend) ?? true;

  Future<void> setAssistantAutoSend(bool enabled) =>
      _prefs.setBool(_keyAssistantAutoSend, enabled);

  bool getAssistantContinueCurrentChat() =>
      _prefs.getBool(_keyAssistantContinueCurrentChat) ?? false;

  Future<void> setAssistantContinueCurrentChat(bool enabled) =>
      _prefs.setBool(_keyAssistantContinueCurrentChat, enabled);

  String getAssistantPromptPrefix() =>
      _prefs.getString(_keyAssistantPromptPrefix) ?? '';

  Future<void> setAssistantPromptPrefix(String prefix) async {
    final clean = prefix.trim();
    if (clean.isEmpty) {
      await _prefs.remove(_keyAssistantPromptPrefix);
    } else {
      await _prefs.setString(_keyAssistantPromptPrefix, clean);
    }
  }

  String? getDefaultPermissionPolicy() =>
      _prefs.getString(_keyDefaultPermissionPolicy);

  Future<void> setDefaultPermissionPolicy(String? policy) async {
    if (policy == null || policy.isEmpty) {
      await _prefs.remove(_keyDefaultPermissionPolicy);
    } else {
      await _prefs.setString(_keyDefaultPermissionPolicy, policy);
    }
  }

  String? getActiveConversationId(String userId) =>
      _prefs.getString('ensemble.activeConversation.$userId');

  Future<void> setActiveConversationId(String userId, String? convId) async {
    final key = 'ensemble.activeConversation.$userId';
    if (convId == null || convId.isEmpty) {
      await _prefs.setString(key, '__new__');
    } else {
      await _prefs.setString(key, convId);
    }
  }

  Map<String, String> getConversationDrafts(String userId) {
    final raw = _prefs.getString('ensemble.drafts.$userId');
    if (raw == null || raw.isEmpty) return {};
    try {
      final decoded = jsonDecode(raw);
      if (decoded is Map<String, dynamic>) {
        final byConv = decoded['byConversation'];
        if (byConv is Map<String, dynamic>) {
          return byConv.map((k, v) => MapEntry(k, v?.toString() ?? ''));
        }
      }
    } catch (_) {}
    return {};
  }

  String getNewChatDraft(String userId) {
    final raw = _prefs.getString('ensemble.drafts.$userId');
    if (raw == null || raw.isEmpty) return '';
    try {
      final decoded = jsonDecode(raw);
      if (decoded is Map<String, dynamic>) {
        return decoded['newChat']?.toString() ?? '';
      }
    } catch (_) {}
    return '';
  }

  Future<void> saveDrafts(
    String userId, {
    required Map<String, String> byConversation,
    required String newChat,
  }) async {
    await _prefs.setString(
      'ensemble.drafts.$userId',
      jsonEncode({
        'byConversation': byConversation,
        'newChat': newChat,
      }),
    );
  }

  Future<void> cacheModels(List<UserModelOption> models) async {
    await _prefs.setString(
      _keyModelsCache,
      jsonEncode(
        models.map((m) {
          final group = resolveModelProviderGroup(m);
          return {
            ...m.toCompactJson(),
            'groupKey': group.key,
            'groupLabel': group.label,
            'groupOrder': group.order,
          };
        }).toList(),
      ),
    );
  }

  List<UserModelOption> getCachedModels() {
    final raw = _prefs.getString(_keyModelsCache);
    if (raw == null || raw.isEmpty) return const [];
    try {
      final list = jsonDecode(raw);
      if (list is List) {
        return list
            .whereType<Map<String, dynamic>>()
            .map(UserModelOption.fromJson)
            .toList();
      }
    } catch (_) {}
    return const [];
  }

  Future<void> setAssistantConfigured(bool configured) =>
      _prefs.setBool(_keyAssistantConfigured, configured);

  bool isAssistantConfigured() =>
      (_prefs.getBool(_keyAssistantConfigured) ?? false) &&
      (getServerUrl()?.isNotEmpty ?? false);

  bool getNotificationsEnabled() =>
      _prefs.getBool('ensemble.notificationsEnabled') ?? true;

  Future<void> setNotificationsEnabled(bool enabled) =>
      _prefs.setBool('ensemble.notificationsEnabled', enabled);

  bool getNotificationSoundEnabled() =>
      _prefs.getBool('ensemble.notificationSoundEnabled') ?? true;

  Future<void> setNotificationSoundEnabled(bool enabled) =>
      _prefs.setBool('ensemble.notificationSoundEnabled', enabled);

  bool getNotificationKindEnabled(String kind) =>
      _prefs.getBool('ensemble.notify.$kind') ?? true;

  Future<void> setNotificationKindEnabled(String kind, bool enabled) =>
      _prefs.setBool('ensemble.notify.$kind', enabled);

  bool getNotificationPermissionRequested() =>
      _prefs.getBool('ensemble.notificationPermissionRequested') ?? false;

  Future<void> setNotificationPermissionRequested() =>
      _prefs.setBool('ensemble.notificationPermissionRequested', true);

  bool getMarkdownAutoFormatEnabled() =>
      _prefs.getBool('ensemble.markdownAutoFormatEnabled') ?? true;

  Future<void> setMarkdownAutoFormatEnabled(bool enabled) =>
      _prefs.setBool('ensemble.markdownAutoFormatEnabled', enabled);

  bool getAutoUpdatesEnabled() =>
      _prefs.getBool('ensemble.autoUpdatesEnabled') ?? true;

  Future<void> setAutoUpdatesEnabled(bool enabled) =>
      _prefs.setBool('ensemble.autoUpdatesEnabled', enabled);

  bool getTestUpdatesEnabled() =>
      _prefs.getBool('ensemble.testUpdatesEnabled') ?? false;

  Future<void> setTestUpdatesEnabled(bool enabled) =>
      _prefs.setBool('ensemble.testUpdatesEnabled', enabled);

  int? getLastUpdateCheckMs() => _prefs.getInt('ensemble.lastUpdateCheckMs');

  Future<void> setLastUpdateCheckMs(int epochMs) =>
      _prefs.setInt('ensemble.lastUpdateCheckMs', epochMs);

  String? getSkippedUpdateVersion() {
    final val = _prefs.getString('ensemble.skippedUpdateVersion');
    return (val != null && val.isNotEmpty) ? val : null;
  }

  Future<void> setSkippedUpdateVersion(String? version) async {
    if (version == null || version.trim().isEmpty) {
      await _prefs.remove('ensemble.skippedUpdateVersion');
    } else {
      await _prefs.setString('ensemble.skippedUpdateVersion', version.trim());
    }
  }

  String? getDeviceId() {
    final val = _prefs.getString(_keyDeviceId);
    return (val != null && val.isNotEmpty) ? val : null;
  }

  Future<String> getOrCreateDeviceId() async {
    final existing = getDeviceId();
    if (existing != null) return existing;
    final generated = _generateUuidV4();
    await _prefs.setString(_keyDeviceId, generated);
    return generated;
  }

  static String _generateUuidV4() {
    final rng = Random.secure();
    final bytes = List<int>.generate(16, (_) => rng.nextInt(256));
    bytes[6] = (bytes[6] & 0x0F) | 0x40;
    bytes[8] = (bytes[8] & 0x3F) | 0x80;
    String hex(int start, int end) => bytes
        .sublist(start, end)
        .map((b) => b.toRadixString(16).padLeft(2, '0'))
        .join();
    return '${hex(0, 4)}-${hex(4, 6)}-${hex(6, 8)}-${hex(8, 10)}-${hex(10, 16)}';
  }

  DeviceControlSettings getDeviceControlSettings(
    String userId, {
    String fallbackDeviceName = 'Device',
  }) {
    final raw = _prefs.getString('ensemble.deviceControlSettings.$userId');
    if (raw == null || raw.isEmpty) {
      return DeviceControlSettings.defaults(fallbackDeviceName);
    }
    try {
      final decoded = jsonDecode(raw);
      if (decoded is Map<String, dynamic>) {
        return DeviceControlSettings.fromJson(
          decoded,
          fallbackDeviceName: fallbackDeviceName,
        );
      }
    } catch (_) {}
    return DeviceControlSettings.defaults(fallbackDeviceName);
  }

  Future<void> saveDeviceControlSettings(
    String userId,
    DeviceControlSettings settings,
  ) async {
    await _prefs.setString(
      'ensemble.deviceControlSettings.$userId',
      jsonEncode(settings.toJson()),
    );
  }

  List<DeviceActivityEntry> getDeviceActivityLog(String userId) {
    final raw = _prefs.getString('ensemble.deviceActivityLog.$userId');
    if (raw == null || raw.isEmpty) return const [];
    try {
      final decoded = jsonDecode(raw);
      if (decoded is List) {
        return decoded
            .whereType<Map>()
            .map(
              (m) => DeviceActivityEntry.fromJson(Map<String, dynamic>.from(m)),
            )
            .take(maxDeviceActivityEntries)
            .toList();
      }
    } catch (_) {}
    return const [];
  }

  Future<void> saveDeviceActivityLog(
    String userId,
    List<DeviceActivityEntry> entries,
  ) async {
    final capped = entries.take(maxDeviceActivityEntries).toList();
    await _prefs.setString(
      'ensemble.deviceActivityLog.$userId',
      jsonEncode(capped.map((e) => e.toJson()).toList()),
    );
  }
}
