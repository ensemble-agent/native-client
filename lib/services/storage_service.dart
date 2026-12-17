import 'dart:convert';
import 'package:flutter/foundation.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../models/ensemble_types.dart';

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
  static const _keyModelsCache = 'ensemble.modelsCache';
  static const _keyAssistantConfigured = 'ensemble.assistantConfigured';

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
      debugPrint('Secure storage read fallback: $e');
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
      return;
    }
    try {
      await _secure
          .write(key: _keySessionCookie, value: cookie)
          .timeout(const Duration(seconds: 2));
    } catch (e) {
      debugPrint('Secure storage write fallback: $e');
    }
    await _prefs.setString(_keySessionCookie, cookie);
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
      jsonEncode(models.map((m) => m.toCompactJson()).toList()),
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
}
