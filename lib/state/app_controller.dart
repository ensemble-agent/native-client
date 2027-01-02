import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:path_provider/path_provider.dart';
import 'package:record/record.dart';
import '../models/ensemble_types.dart';
import '../services/app_logger.dart';
import '../services/app_updater.dart';
import '../services/audio_route_service.dart';
import '../services/client_log_reporter.dart';
import '../services/device/android_device_host.dart';
import '../services/display_refresh_logger.dart';
import '../services/ensemble_api_client.dart';
import '../services/ensemble_ws_client.dart';
import '../services/notification_service.dart';
import '../services/storage_service.dart';
import 'device_control_controller.dart';
import 'device_control_controller_impl.dart';
import 'streaming_update_batcher.dart';

class SignalNotifier extends ChangeNotifier {
  void notify() => notifyListeners();
}

class AppController extends ChangeNotifier {
  AppController({
    required StorageService storage,
    EnsembleApiClient? apiClient,
    StreamingUpdateBatcher? streamBatcher,
    DeviceControlController? deviceControl,
    AndroidDeviceHost? androidDeviceHost,
    NotificationService? notifications,
    AppUpdater? updater,
  })  : _storage = storage,
        _notifications = notifications ?? LocalNotificationService(),
        _streamBatcher = streamBatcher ?? StreamingUpdateBatcher(),
        _androidDeviceHost = androidDeviceHost ?? AndroidDeviceHost.instance,
        _api = apiClient ??
            EnsembleApiClient(
              baseUrl: storage.getServerUrl() ?? '',
              onCookieChanged: storage.setSessionCookie,
            ) {
    _updater = updater ?? AppUpdater(storage: _storage);
    _ws = EnsembleWsClient(
      onMessage: _handleWsMessage,
      onConnected: _handleWsConnected,
      onConnectionChanged: (connected) {
        if (_wsConnected != connected) {
          _wsConnected = connected;
          if (connected) {
            _hasEverConnectedWs = true;
          } else {
            _deviceControlImpl?.onWsDisconnected();
          }
          _authNotifier.notify();
        }
      },
    );
    if (deviceControl != null) {
      _deviceControl = deviceControl;
      _deviceControlImpl =
          deviceControl is DeviceControlControllerImpl ? deviceControl : null;
      _ownsDeviceControl = false;
    } else {
      final impl = DeviceControlControllerImpl(
        storage: _storage,
        sendWs: _ws.sendIfConnected,
        isWsConnected: () => _ws.isConnected,
        serverOriginProvider: () {
          final url = _api.baseUrl;
          if (url.isEmpty) return Uri();
          return Uri.tryParse(url) ?? Uri();
        },
        sessionCookieProvider: () => _api.sessionCookie,
        conversationTitleProvider: (convId) {
          for (final c in _conversations) {
            if (c.id == convId) return c.title;
          }
          return null;
        },
      );
      _deviceControl = impl;
      _deviceControlImpl = impl;
      _ownsDeviceControl = true;
    }
    _deviceControl.addListener(_syncAndroidForegroundLifecycle);
    _conversationsNotifier.addListener(_syncAndroidForegroundLifecycle);
    _androidDeviceHost.bindController(_deviceControl);
    if (_storage.hasDarkModePreference()) {
      _setDarkModeValue(_storage.getDarkMode());
    } else if (!Platform.isLinux) {
      _setDarkModeValue(
        PlatformDispatcher.instance.platformBrightness == Brightness.dark,
      );
    } else {
      _setDarkModeValue(true);
    }
    sidebarWidthNotifier.value = _storage.getSidebarWidth().clamp(200.0, 420.0);
    artifactWidthPctNotifier.value =
        _storage.getArtifactWidthPct().clamp(24.0, 78.0);
    _models = _storage.getCachedModels();
    _selectedModelId = _storage.getSelectedModelId() ?? '';
    _defaultPermissionPolicy =
        PermissionPolicy.parse(_storage.getDefaultPermissionPolicy());
    if (_defaultPermissionPolicy != null) {
      _permissionPolicy = _defaultPermissionPolicy!;
    }
    _notificationsEnabled = _storage.getNotificationsEnabled();
    _notificationSoundEnabled = _storage.getNotificationSoundEnabled();
    _markdownAutoFormatEnabled = _storage.getMarkdownAutoFormatEnabled();
    _notificationKinds = {
      for (final k in ChatNotificationKind.values)
        if (_storage.getNotificationKindEnabled(k.name)) k,
    };
    _logReporter = ClientLogReporter(
      send: _api.postClientLogs,
      canSend: () => _user != null && _api.sessionCookie != null,
      platform: Platform.operatingSystem,
      appVersion: _appVersion,
    );
    AppLogger.instance.remoteSink = _logReporter.add;
  }

  static Future<String> _appVersion() async {
    try {
      return (await PackageInfo.fromPlatform()).version;
    } catch (_) {
      return 'unknown';
    }
  }

  static const MethodChannel _assistantChannel =
      MethodChannel('dev.ensemble.ensemble_client/assistant');
  static const MethodChannel _audioChannel =
      MethodChannel('dev.ensemble.ensemble_client/audio');
  static const MethodChannel _windowChannel =
      MethodChannel('dev.ensemble.ensemble_client/window');

  final StorageService _storage;
  final EnsembleApiClient _api;
  final StreamingUpdateBatcher _streamBatcher;
  late final AppUpdater _updater;
  late final EnsembleWsClient _ws;

  AppUpdater get updater => _updater;
  late final ClientLogReporter _logReporter;
  final NotificationService _notifications;
  AudioRecorder? _dictationRecorder;
  AudioRecorder get _recorder => _dictationRecorder ??= AudioRecorder();

  final SignalNotifier _authNotifier = SignalNotifier();
  final SignalNotifier _assistantNotifier = SignalNotifier();
  final SignalNotifier _conversationsNotifier = SignalNotifier();
  final SignalNotifier _messagesNotifier = SignalNotifier();
  final SignalNotifier _artifactsNotifier = SignalNotifier();
  final SignalNotifier _browserNotifier = SignalNotifier();
  final SignalNotifier _runtimeNotifier = SignalNotifier();
  final SignalNotifier _composerNotifier = SignalNotifier();

  final ValueNotifier<bool> darkModeNotifier = ValueNotifier<bool>(true);
  final ValueNotifier<double> sidebarWidthNotifier = ValueNotifier<double>(260.0);
  final ValueNotifier<double> artifactWidthPctNotifier = ValueNotifier<double>(48.0);
  final ValueNotifier<LiveVoiceState?> liveVoiceNotifier =
      ValueNotifier<LiveVoiceState?>(null);
  final ValueNotifier<String?> toastNotifier = ValueNotifier<String?>(null);
  final ValueNotifier<String?> toastConversationIdNotifier =
      ValueNotifier<String?>(null);
  late DeviceControlController _deviceControl;
  DeviceControlControllerImpl? _deviceControlImpl;
  bool _ownsDeviceControl = false;

  DeviceControlController get deviceControl => _deviceControl;
  set deviceControl(DeviceControlController value) {
    if (identical(_deviceControl, value)) return;
    _deviceControl.removeListener(_syncAndroidForegroundLifecycle);
    _androidDeviceHost.unbindController();
    if (_ownsDeviceControl) {
      _deviceControl.dispose();
    }
    _deviceControl = value;
    _deviceControlImpl =
        value is DeviceControlControllerImpl ? value : null;
    _ownsDeviceControl = false;
    _deviceControl.addListener(_syncAndroidForegroundLifecycle);
    _conversationsNotifier.addListener(_syncAndroidForegroundLifecycle);
    _androidDeviceHost.bindController(_deviceControl);
  }
  final AndroidDeviceHost _androidDeviceHost;
  bool _androidForegroundRunning = false;

  Listenable get authListenable => _authNotifier;
  Listenable get assistantListenable => _assistantNotifier;
  Listenable get conversationsListenable => _conversationsNotifier;
  Listenable get messagesListenable => _messagesNotifier;
  Listenable get artifactsListenable => _artifactsNotifier;
  Listenable get browserListenable => _browserNotifier;
  Listenable get runtimeListenable => _runtimeNotifier;
  Listenable get composerListenable => _composerNotifier;

  bool _initialized = false;
  bool _loadingAuth = false;
  String? _connectionError;
  UserPublic? _user;
  AuthStatusResponse? _authStatus;
  bool _wsConnected = false;
  bool _hasEverConnectedWs = false;

  List<UserModelOption> _models = [];
  List<Project> _projects = [];
  List<Conversation> _conversations = [];
  String _activeConversationId = '';
  List<ChatMessage> _messages = [];
  final Set<String> _newMessageIds = <String>{};
  bool _initialLoadCompleted = false;
  bool _lastIsStreaming = false;
  List<ArtifactItem> _artifacts = [];
  String? _activeArtifactId;
  BrowserSessionState? _browserState;
  bool _browserPanelOpen = false;
  SessionRuntimeState? _runtimeState;
  ContainerProgress? _containerProgress;
  ConversationContextUsage? _contextUsage;
  List<QueuedPromptItem> _queuedPrompts = [];

  String _selectedModelId = '';
  ThinkingLevel? _thinkingLevel;
  PermissionPolicy _permissionPolicy = PermissionPolicy.ask;
  PermissionPolicy? _defaultPermissionPolicy;
  PermissionPolicy? _confirmedPermissionPolicy;

  // Answer-ready notifications preferences
  bool _notificationsEnabled = true;
  bool _notificationSoundEnabled = true;
  bool _markdownAutoFormatEnabled = true;
  bool _appInBackground = false;
  Set<ChatNotificationKind> _notificationKinds = {};
  final Set<String> _notifiedPermissionIds = <String>{};
  final Set<String> _subscribedConversationIds = <String>{};
  String? _pendingNotificationConversationId;

  // Per-chat MCP server overrides
  List<UserMcpServerView> _userMcpServers = const [];
  bool _customMcpEnabled = true;
  List<String>? _draftMcpServerIds;

  // Custom prompts & skills (user + server-wide)
  List<CustomPrompt> _customPrompts = const [];
  bool _customPromptsEnabled = true;
  List<CustomSkill> _customSkills = const [];
  bool _customSkillsEnabled = true;

  // Thread workflows (referenced chats)
  List<String> _referencedChatIds = const [];

  String _composerInput = '';
  int _composerTextRevision = 0;
  Map<String, String> _draftsByConversation = {};
  String _newChatDraft = '';
  List<PendingComposerAttachment> _pendingAttachments = [];
  Timer? _draftSaveTimer;

  Timer? _progressClearTimer;
  int _openSeq = 0;
  int _messagesMutationSeq = 0;
  bool _disposed = false;
  final Map<String, int> _localPolicyVersion = <String, int>{};
  final Map<String, int> _inFlightPolicyWrites = <String, int>{};
  final Map<String, ({int version, Conversation conv})> _burstBestConv =
      <String, ({int version, Conversation conv})>{};
  final Map<String, bool> _burstHadOverlap = <String, bool>{};
  bool _creatingNewChat = false;
  bool _sendingPrompt = false;
  final Set<String> _userStoppedConversations = <String>{};
  final Set<String> _userStoppedAcknowledged = <String>{};

  void _clearUserStopped(String convId) {
    _userStoppedConversations.remove(convId);
    _userStoppedAcknowledged.remove(convId);
  }

  @visibleForTesting
  void Function(Map<String, dynamic> payload)? wsSendObserverForTest;

  void _sendWs(Map<String, dynamic> payload) {
    wsSendObserverForTest?.call(payload);
    _ws.send(payload);
  }

  void _notifyIfAlive(SignalNotifier notifier) {
    if (!_disposed) notifier.notify();
  }
  Timer? _toastTimer;
  Timer? _syncTimer;

  // Assistant handoff deduplication & animation trigger
  int _assistantLaunchNonce = 0;
  bool _assistantOpening = false;
  bool _handlingAssistant = false;
  Completer<void>? _initCompleter;
  ({
    String? requestId,
    String prompt,
    String? modelId,
    String? screenshotPath,
  })? _queuedAssistantSubmission;
  final Set<String> _handledAssistantRequestIds = <String>{};

  // Voice dictation state
  bool _isRecordingVoice = false;
  bool _transcribingVoice = false;
  String? _dictationPath;

  // Live Voice Call state
  int _liveCallSeq = 0;
  bool _lastLiveCallActive = false;
  WebSocket? _liveWs;
  AudioRecorder? _liveRecorder;
  StreamSubscription<Uint8List>? _liveMicSub;
  DateTime? _liveEchoTailUntil;
  bool _livePlaybackInitialized = false;
  int? _activePlaybackSeq;
  final AudioRouteService _audioRouteService =
      AudioRouteService(channel: _audioChannel);

  // Getters
  EnsembleApiClient get apiClient => _api;
  bool get initialized => _initialized;
  bool get isRecordingVoice => _isRecordingVoice;
  bool get transcribingVoice => _transcribingVoice;
  LiveVoiceState? get liveVoiceState => liveVoiceNotifier.value;
  ValueNotifier<AudioRouteState> get audioRouteNotifier =>
      _audioRouteService.stateNotifier;
  AudioRouteState get audioRouteState => _audioRouteService.state;
  bool get isLiveCallActive {
    final s = liveVoiceNotifier.value;
    return s != null && s.status != 'closed' && s.status != 'error';
  }
  bool get loadingAuth => _loadingAuth;
  String? get connectionError => _connectionError;
  String get serverUrl => _api.baseUrl;
  UserPublic? get user => _user;
  AuthStatusResponse? get authStatus => _authStatus;
  bool get darkMode => darkModeNotifier.value;
  bool get wsConnected => _wsConnected;
  bool get showConnectionLostBanner => _hasEverConnectedWs && !_wsConnected && _user != null;

  void reconnectNow() {
    _ws.reconnectNow();
    unawaited(syncFromBackground(quiet: true));
  }
  bool get chatSharingEnabled => _authStatus?.chatSharingEnabled ?? true;
  bool get allowPublicChatSharing => _authStatus?.allowPublicChatSharing ?? true;
  bool get chatCollaborationEnabled =>
      _authStatus?.chatCollaborationEnabled ?? true;
  bool get notificationsEnabledByAdmin =>
      _authStatus?.notificationsEnabled ?? true;
  bool get notificationsEnabled => _notificationsEnabled;
  bool get notificationSoundEnabled => _notificationSoundEnabled;
  bool get markdownAutoFormatEnabled => _markdownAutoFormatEnabled;
  List<UserMcpServerView> get userMcpServers => _userMcpServers;
  bool get customMcpEnabled =>
      _customMcpEnabled && (_authStatus?.customMcpEnabled ?? true);
  List<CustomPrompt> get customPrompts => _customPrompts;
  bool get customPromptsEnabled => _customPromptsEnabled;
  List<CustomSkill> get customSkills => _customSkills;
  bool get customSkillsEnabled => _customSkillsEnabled;
  List<String>? get chatMcpOverride => _activeConversationId.isNotEmpty
      ? activeConversation?.mcpServerIds
      : _draftMcpServerIds;
  List<String> get defaultEnabledMcpIds => _userMcpServers
      .where((s) => !s.userDisabled)
      .map((s) => s.id)
      .toList();
  Set<String> get effectiveChatMcpSet {
    final base = chatMcpOverride ?? defaultEnabledMcpIds;
    final known = _userMcpServers.map((s) => s.id).toSet();
    return base.where(known.contains).toSet();
  }
  List<String> get referencedChatIds => _referencedChatIds;

  void setAppInBackground(bool inBackground) {
    _appInBackground = inBackground;
    if (!inBackground && _activeConversationId.isNotEmpty) {
      unawaited(_notifications.cancel(_activeConversationId));
    }
  }

  bool isNotificationKindEnabled(ChatNotificationKind kind) =>
      _notificationKinds.contains(kind);

  Future<void> setNotificationKindEnabled(
    ChatNotificationKind kind,
    bool enabled,
  ) async {
    enabled ? _notificationKinds.add(kind) : _notificationKinds.remove(kind);
    await _storage.setNotificationKindEnabled(kind.name, enabled);
    _notifyIfAlive(_runtimeNotifier);
  }

  Future<void> _notifyChat(ChatNotificationKind kind, String convId) async {
    if (_disposed ||
        convId.isEmpty ||
        !notificationsEnabledByAdmin ||
        !_notificationsEnabled ||
        !_notificationKinds.contains(kind)) {
      return;
    }
    final isOtherChat = convId != _activeConversationId;
    if (!_appInBackground && !isOtherChat) return;
    var title = 'Ensemble';
    for (final c in _conversations) {
      if (c.id == convId) {
        title = c.title;
        break;
      }
    }
    unawaited(HapticFeedback.lightImpact());
    if (isOtherChat) {
      showToast(
        switch (kind) {
          ChatNotificationKind.responseReady => '$title is ready.',
          ChatNotificationKind.turnError => '$title finished with an error.',
          ChatNotificationKind.permissionNeeded => '$title needs your approval.',
        },
        conversationId: convId,
      );
    }
    final sound = _notificationSoundEnabled;
    final shown = await _notifications.show(
      kind: kind,
      conversationId: convId,
      title: title,
      sound: sound,
    );
    if (!shown && sound) {
      unawaited(SystemSound.play(SystemSoundType.alert));
    }
  }

  void _notifyPermission(String convId, PermissionRequestItem perm) {
    if (perm.status != 'pending' ||
        _userStoppedConversations.contains(convId) ||
        !_notifiedPermissionIds.add(perm.requestId)) {
      return;
    }
    unawaited(_notifyChat(ChatNotificationKind.permissionNeeded, convId));
  }

  Future<void> _requestNotificationPermissionOnce() async {
    if (!notificationsEnabledByAdmin ||
        !_notificationsEnabled ||
        _storage.getNotificationPermissionRequested()) {
      return;
    }
    await _storage.setNotificationPermissionRequested();
    await _notifications.requestPermission();
  }

  Future<void> _openFromNotification(String convId) async {
    if (_disposed || convId.isEmpty) return;
    if (!_initialized || _user == null) {
      _pendingNotificationConversationId = convId;
      return;
    }
    await _presentWindow();
    if (!_conversations.any((c) => c.id == convId)) return;
    if (convId == _activeConversationId) {
      await _notifications.cancel(convId);
      return;
    }
    await openConversation(convId);
  }

  Future<void> _presentWindow() async {
    if (!Platform.isLinux && !Platform.isWindows) return;
    try {
      await _windowChannel.invokeMethod('present');
    } catch (e) {
      AppLogger.instance.warn(
        'Could not focus window: ${AppLogger.describeError(e)}',
      );
    }
  }

  Future<void> _initNotifications() async {
    await _notifications.initialize(
      (convId) => unawaited(_openFromNotification(convId)),
    );
    final launched = await _notifications.consumeLaunchConversationId();
    if (launched != null) _pendingNotificationConversationId = launched;
    final pending = _pendingNotificationConversationId;
    if (pending != null && _user != null) {
      _pendingNotificationConversationId = null;
      await _openFromNotification(pending);
    }
  }

  Future<void> setNotificationsEnabled(bool enabled) async {
    _notificationsEnabled = enabled;
    await _storage.setNotificationsEnabled(enabled);
    _notifyIfAlive(_runtimeNotifier);
  }

  Future<void> setNotificationSoundEnabled(bool enabled) async {
    _notificationSoundEnabled = enabled;
    await _storage.setNotificationSoundEnabled(enabled);
    _notifyIfAlive(_runtimeNotifier);
  }

  Future<void> setMarkdownAutoFormatEnabled(bool enabled) async {
    _markdownAutoFormatEnabled = enabled;
    await _storage.setMarkdownAutoFormatEnabled(enabled);
    _notifyIfAlive(_composerNotifier);
  }

  void addReferencedChat(String chatId) {
    final trimmed = chatId.trim();
    if (trimmed.isEmpty || trimmed == _activeConversationId) return;
    if (_referencedChatIds.contains(trimmed)) return;
    if (_referencedChatIds.length >= 5) {
      showToast('You can reference up to 5 chats per message.');
      return;
    }
    _referencedChatIds = [..._referencedChatIds, trimmed];
    _notifyIfAlive(_composerNotifier);
  }

  void toggleReferencedChat(String chatId) {
    if (_referencedChatIds.contains(chatId)) {
      removeReferencedChat(chatId);
    } else {
      addReferencedChat(chatId);
    }
  }

  void removeReferencedChat(String chatId) {
    final next = _referencedChatIds.where((id) => id != chatId).toList();
    if (next.length != _referencedChatIds.length) {
      _referencedChatIds = next;
      _notifyIfAlive(_composerNotifier);
    }
  }

  void clearReferencedChats() {
    if (_referencedChatIds.isNotEmpty) {
      _referencedChatIds = const [];
      _notifyIfAlive(_composerNotifier);
    }
  }

  Future<void> refreshMcpServers() async {
    if (_disposed || _user == null) return;
    try {
      final res = await _api.fetchUserMcpServers();
      if (_disposed) return;
      _userMcpServers = res.servers;
      _customMcpEnabled = res.customMcpEnabled;
      _notifyIfAlive(_composerNotifier);
      _notifyIfAlive(_runtimeNotifier);
    } catch (_) {}
  }

  Future<void> refreshPromptsAndSkills() async {
    if (_disposed || _user == null) return;
    try {
      final results = await Future.wait([
        _api.fetchUserPrompts().catchError(
              (_) => (
                prompts: _customPrompts,
                customPromptsEnabled: _customPromptsEnabled,
              ),
            ),
        _api.fetchUserSkills().catchError(
              (_) => (
                skills: _customSkills,
                customSkillsEnabled: _customSkillsEnabled,
              ),
            ),
      ]);
      if (_disposed) return;
      final promptRes =
          results[0] as ({List<CustomPrompt> prompts, bool customPromptsEnabled});
      final skillRes =
          results[1] as ({List<CustomSkill> skills, bool customSkillsEnabled});
      _customPrompts = promptRes.prompts;
      _customPromptsEnabled = promptRes.customPromptsEnabled;
      _customSkills = skillRes.skills;
      _customSkillsEnabled = skillRes.customSkillsEnabled;
      _notifyIfAlive(_composerNotifier);
    } catch (_) {}
  }

  /// Expands a leading `/slug [input]` custom prompt command, matching web's
  /// `expandCustomPromptText` in `src/App.tsx`.
  static String expandCustomPromptText(
    String rawText,
    List<CustomPrompt> prompts,
  ) {
    final trimmed = rawText.trim();
    if (!trimmed.startsWith('/')) return trimmed;
    final spaceIdx = trimmed.indexOf(RegExp(r'\s'));
    final cmdSlug =
        (spaceIdx == -1 ? trimmed.substring(1) : trimmed.substring(1, spaceIdx))
            .toLowerCase();
    final trailing =
        spaceIdx == -1 ? '' : trimmed.substring(spaceIdx + 1).trim();
    CustomPrompt? matched;
    for (final p in prompts) {
      if (p.enabled &&
          p.slug.isNotEmpty &&
          p.slug.toLowerCase() == cmdSlug) {
        matched = p;
        break;
      }
    }
    if (matched == null) return trimmed;
    final inputToken = RegExp(r'\{\{\s*input\s*\}\}', caseSensitive: false);
    if (inputToken.hasMatch(matched.content)) {
      return matched.content.replaceAll(inputToken, trailing).trim();
    }
    return trailing.isNotEmpty
        ? '${matched.content}\n\n$trailing'
        : matched.content;
  }

  Future<void> toggleChatMcpServer(String serverId) async {
    final base = List<String>.from(chatMcpOverride ?? defaultEnabledMcpIds);
    if (base.contains(serverId)) {
      base.remove(serverId);
    } else {
      base.add(serverId);
    }
    if (_activeConversationId.isEmpty) {
      _draftMcpServerIds = base;
      _notifyIfAlive(_composerNotifier);
      return;
    }
    final convId = _activeConversationId;
    final idx = _conversations.indexWhere((c) => c.id == convId);
    final prevOverride = idx >= 0 ? _conversations[idx].mcpServerIds : null;
    if (idx >= 0) {
      _upsertConversation(_conversations[idx].copyWith(mcpServerIds: base));
      _notifyIfAlive(_conversationsNotifier);
    }
    _notifyIfAlive(_composerNotifier);
    try {
      final updated = await _api.patchConversation(
        convId,
        mcpServerIds: base,
        setMcpServerIds: true,
      );
      if (!_disposed) {
        _upsertConversation(updated);
        _notifyIfAlive(_conversationsNotifier);
        _notifyIfAlive(_composerNotifier);
      }
    } catch (e) {
      if (!_disposed && idx >= 0) {
        _upsertConversation(
          _conversations[idx].copyWith(
            mcpServerIds: prevOverride,
            clearMcpServerIds: prevOverride == null,
          ),
        );
        _notifyIfAlive(_conversationsNotifier);
        _notifyIfAlive(_composerNotifier);
        showToast('Failed to update MCP servers: $e');
      }
    }
  }

  Future<void> resetChatMcpServers() async {
    if (_activeConversationId.isEmpty) {
      _draftMcpServerIds = null;
      _notifyIfAlive(_composerNotifier);
      return;
    }
    final convId = _activeConversationId;
    final idx = _conversations.indexWhere((c) => c.id == convId);
    final prevOverride = idx >= 0 ? _conversations[idx].mcpServerIds : null;
    if (idx >= 0) {
      _upsertConversation(
        _conversations[idx].copyWith(clearMcpServerIds: true),
      );
      _notifyIfAlive(_conversationsNotifier);
    }
    _notifyIfAlive(_composerNotifier);
    try {
      final updated = await _api.patchConversation(
        convId,
        mcpServerIds: null,
        setMcpServerIds: true,
      );
      if (!_disposed) {
        _upsertConversation(updated);
        _notifyIfAlive(_conversationsNotifier);
        _notifyIfAlive(_composerNotifier);
      }
    } catch (e) {
      if (!_disposed && idx >= 0) {
        _upsertConversation(
          _conversations[idx].copyWith(
            mcpServerIds: prevOverride,
            clearMcpServerIds: prevOverride == null,
          ),
        );
        _notifyIfAlive(_conversationsNotifier);
        _notifyIfAlive(_composerNotifier);
        showToast('Failed to reset MCP servers: $e');
      }
    }
  }
  double get sidebarWidth => sidebarWidthNotifier.value;
  double get artifactWidthPct => artifactWidthPctNotifier.value;

  List<UserModelOption> get models => _models;
  List<Project> get projects => _projects;
  List<Conversation> get conversations => _conversations;
  String get activeConversationId => _activeConversationId;
  List<ChatMessage> get messages => _messages;
  bool shouldAnimateMessageEntrance(String messageId) =>
      _newMessageIds.contains(messageId);
  void markMessageEntrancePlayed(String messageId) {
    _newMessageIds.remove(messageId);
  }
  List<ArtifactItem> get artifacts => _artifacts;
  String? get activeArtifactId => _activeArtifactId;
  SessionRuntimeState? get runtimeState => _runtimeState;
  ContainerProgress? get containerProgress => _containerProgress;
  ConversationContextUsage? get contextUsage => _contextUsage;
  List<QueuedPromptItem> get queuedPrompts => _queuedPrompts;
  Set<String> get runningConversationIds => {
        if (isStreaming && _activeConversationId.isNotEmpty)
          _activeConversationId,
      };

  void cancelQueuedPrompt(String queueId) {
    if (_disposed || _activeConversationId.isEmpty) return;
    _sendWs({
      'type': 'cancel_queued_prompt',
      'conversationId': _activeConversationId,
      'queueId': queueId,
    });
  }

  void runQueuedPrompt(String queueId, {String deliveryMode = 'steer'}) {
    if (_disposed || _activeConversationId.isEmpty) return;
    _sendWs({
      'type': 'run_queued_prompt',
      'conversationId': _activeConversationId,
      'queueId': queueId,
      'deliveryMode': deliveryMode,
    });
  }

  String? get defaultModelId {
    final user = _user;
    if (user == null) return null;
    return _storage.getDefaultModelId(user.id);
  }

  Future<void> setDefaultModelId(String? modelId) async {
    final user = _user;
    if (_disposed || user == null) return;
    final clean = modelId?.trim();
    final normalized = (clean == null || clean.isEmpty) ? null : clean;
    await _storage.setDefaultModelId(user.id, normalized);
    await _storage.setAssistantDefaultModelId(normalized);
    if (_disposed) return;
    _notifyIfAlive(_runtimeNotifier);
    _notifyIfAlive(_conversationsNotifier);
    await _syncAssistantStateToNative();
  }

  String? get assistantModelIdOverride =>
      _storage.getAssistantModelIdOverride();

  Future<void> setAssistantModelIdOverride(String? modelId) async {
    await _storage.setAssistantModelIdOverride(modelId);
    if (_disposed) return;
    _notifyIfAlive(_assistantNotifier);
    await _syncAssistantStateToNative();
  }

  bool get assistantAutoAttachScreen => _storage.getAssistantAutoAttachScreen();

  Future<void> setAssistantAutoAttachScreen(bool enabled) async {
    await _storage.setAssistantAutoAttachScreen(enabled);
    if (_disposed) return;
    _notifyIfAlive(_assistantNotifier);
    await _syncAssistantStateToNative();
  }

  bool get assistantAutoFocusKeyboard =>
      _storage.getAssistantAutoFocusKeyboard();

  Future<void> setAssistantAutoFocusKeyboard(bool enabled) async {
    await _storage.setAssistantAutoFocusKeyboard(enabled);
    if (_disposed) return;
    _notifyIfAlive(_assistantNotifier);
    await _syncAssistantStateToNative();
  }

  bool get assistantHapticsEnabled => _storage.getAssistantHapticsEnabled();

  Future<void> setAssistantHapticsEnabled(bool enabled) async {
    await _storage.setAssistantHapticsEnabled(enabled);
    if (_disposed) return;
    _notifyIfAlive(_assistantNotifier);
    await _syncAssistantStateToNative();
  }

  bool get assistantQuickChipsEnabled =>
      _storage.getAssistantQuickChipsEnabled();

  Future<void> setAssistantQuickChipsEnabled(bool enabled) async {
    await _storage.setAssistantQuickChipsEnabled(enabled);
    if (_disposed) return;
    _notifyIfAlive(_assistantNotifier);
    await _syncAssistantStateToNative();
  }

  bool get assistantAutoSend => _storage.getAssistantAutoSend();

  Future<void> setAssistantAutoSend(bool enabled) async {
    await _storage.setAssistantAutoSend(enabled);
    if (_disposed) return;
    _notifyIfAlive(_assistantNotifier);
    await _syncAssistantStateToNative();
  }

  bool get assistantContinueCurrentChat =>
      _storage.getAssistantContinueCurrentChat();

  Future<void> setAssistantContinueCurrentChat(bool enabled) async {
    await _storage.setAssistantContinueCurrentChat(enabled);
    if (_disposed) return;
    _notifyIfAlive(_assistantNotifier);
    await _syncAssistantStateToNative();
  }

  String get assistantPromptPrefix => _storage.getAssistantPromptPrefix();

  Future<void> setAssistantPromptPrefix(String prefix) async {
    await _storage.setAssistantPromptPrefix(prefix);
    if (_disposed) return;
    _notifyIfAlive(_assistantNotifier);
    await _syncAssistantStateToNative();
  }

  /// Combines an optional assistant prompt prefix with the submitted prompt.
  static String applyAssistantPromptPrefix(String prefix, String prompt) {
    final cleanPrefix = prefix.trim();
    final cleanPrompt = prompt.trim();
    if (cleanPrefix.isEmpty) return cleanPrompt;
    if (cleanPrompt.isEmpty) return cleanPrefix;
    return '$cleanPrefix\n\n$cleanPrompt';
  }

  void discardNewChatDraft() {
    if (_disposed) return;
    _newChatDraft = '';
    if (_activeConversationId.isEmpty) {
      _composerInput = '';
      _composerTextRevision++;
      _notifyIfAlive(_composerNotifier);
    }
    _persistDraftsNow();
    _notifyIfAlive(_conversationsNotifier);
  }

  String get selectedModelId => _selectedModelId;
  ThinkingLevel? get thinkingLevel => _thinkingLevel;
  PermissionPolicy get permissionPolicy => _permissionPolicy;
  PermissionPolicy get defaultPermissionPolicy =>
      _defaultPermissionPolicy ?? PermissionPolicy.ask;

  PermissionPolicy _resolveInitialPermissionPolicy(UserModelOption? model) {
    final maxAllowed = model?.maxPermissionPolicy ?? PermissionPolicy.autoAll;
    return clampPermissionPolicy(
      model?.userPermissionPolicy ??
          _defaultPermissionPolicy ??
          model?.defaultPermissionPolicy ??
          PermissionPolicy.ask,
      maxAllowed,
    );
  }

  Future<void> setDefaultPermissionPolicy(PermissionPolicy policy) async {
    if (_disposed) return;
    _defaultPermissionPolicy = policy;
    await _storage.setDefaultPermissionPolicy(policy.wire);
    if (_disposed) return;
    if (_activeConversationId.isEmpty) {
      _permissionPolicy = _resolveInitialPermissionPolicy(selectedModel);
    }
    _notifyIfAlive(_runtimeNotifier);
  }

  String get composerInput => _composerInput;
  int get composerTextRevision => _composerTextRevision;
  bool get isSendingPrompt => _sendingPrompt;
  Map<String, String> get draftsByConversation => _draftsByConversation;
  String get newChatDraft => _newChatDraft;
  List<PendingComposerAttachment> get pendingAttachments => _pendingAttachments;
  String? get toastMessage => toastNotifier.value;
  int get assistantLaunchNonce => _assistantLaunchNonce;
  bool get assistantOpening => _assistantOpening;

  void _setLiveVoiceState(LiveVoiceState? next) {
    if (_disposed) return;
    liveVoiceNotifier.value = next;
    final active = isLiveCallActive;
    if (active != _lastLiveCallActive) {
      _lastLiveCallActive = active;
      _notifyIfAlive(_composerNotifier);
    }
  }

  void _notifyMessagesChanged() {
    if (_disposed) return;
    _notifyIfAlive(_messagesNotifier);
    final streaming = isStreaming;
    if (streaming != _lastIsStreaming) {
      _lastIsStreaming = streaming;
      _notifyIfAlive(_runtimeNotifier);
    }
  }

  void _syncStreamingFlag() {
    final streaming = isStreaming;
    if (streaming != _lastIsStreaming) {
      _lastIsStreaming = streaming;
      _runtimeNotifier.notify();
    }
  }

  void _setDarkModeValue(bool next) {
    if (darkModeNotifier.value != next) {
      darkModeNotifier.value = next;
    }
  }

  bool get isStreaming =>
      _messages.any((m) => m.isStreaming) ||
      _runtimeState?.status == 'streaming';

  Conversation? get activeConversation {
    if (_activeConversationId.isEmpty) return null;
    for (final c in _conversations) {
      if (c.id == _activeConversationId) return c;
    }
    return null;
  }

  UserModelOption? get selectedModel {
    if (_models.isEmpty) return null;
    for (final m in _models) {
      if (m.id == _selectedModelId) return m;
    }
    return _models.first;
  }

  ArtifactItem? get activeArtifact {
    if (_activeArtifactId == null) return null;
    for (final a in _artifacts) {
      if (a.id == _activeArtifactId) return a;
    }
    return null;
  }

  Future<void> init() async {
    final completer = Completer<void>();
    _initCompleter = completer;
    _setupAssistantChannel();
    unawaited(_setupWindowThemeChannel());
    unawaited(_deviceControlImpl?.ensureInitialized());
    try {
      final savedUrl = _storage.getServerUrl() ?? '';
      final savedCookie = await _storage.getSessionCookie();
      if (savedUrl.isNotEmpty) {
        _api.configure(baseUrl: savedUrl, sessionCookie: savedCookie);
        await checkServerAndSession();
      }
    } finally {
      _initialized = true;
      if (!completer.isCompleted) completer.complete();
      _initCompleter = null;
      _authNotifier.notify();
    }
    final queued = _queuedAssistantSubmission;
    _queuedAssistantSubmission = null;
    if (queued != null) {
      await handleAssistantSubmission(
        requestId: queued.requestId,
        prompt: queued.prompt,
        modelId: queued.modelId,
        screenshotPath: queued.screenshotPath,
      );
    }
    await _checkPendingAssistantLaunch();
    await _initNotifications();
  }

  void _setupAssistantChannel() {
    if (!Platform.isAndroid) return;
    _assistantChannel.setMethodCallHandler((call) async {
      if (call.method == 'onAssistantPrompt') {
        final args = call.arguments;
        if (args is Map) {
          final requestId = args['requestId']?.toString();
          final prompt = args['prompt']?.toString() ?? '';
          final modelId = args['modelId']?.toString();
          final screenshotPath = args['screenshotPath']?.toString();
          if (!_initialized) {
            _queuedAssistantSubmission = (
              requestId: requestId,
              prompt: prompt,
              modelId: modelId,
              screenshotPath: screenshotPath,
            );
            return true;
          }
          unawaited(
            handleAssistantSubmission(
              requestId: requestId,
              prompt: prompt,
              modelId: modelId,
              screenshotPath: screenshotPath,
            ),
          );
          return true;
        }
        return false;
      }
      return null;
    });
  }

  Future<void> _setupWindowThemeChannel() async {
    if (!Platform.isLinux) {
      _prevPlatformBrightnessCb =
          PlatformDispatcher.instance.onPlatformBrightnessChanged;
      PlatformDispatcher.instance.onPlatformBrightnessChanged = () {
        _prevPlatformBrightnessCb?.call();
        if (!_storage.hasDarkModePreference()) {
          final next =
              PlatformDispatcher.instance.platformBrightness == Brightness.dark;
          if (next != darkMode) {
            _setDarkModeValue(next);
            _syncAssistantStateToNative();
          }
        }
      };
      return;
    }

    _windowChannel.setMethodCallHandler((call) async {
      if (call.method == 'onSystemDarkModeChanged' &&
          !_storage.hasDarkModePreference()) {
        final args = call.arguments;
        final next = args is Map ? (args['dark'] as bool? ?? true) : true;
        if (next != darkMode) {
          _setDarkModeValue(next);
          await _syncWindowThemeToNative();
        }
      } else if (call.method == 'displayInfoChanged') {
        DisplayRefreshLogger.instance.handleNativeDisplayChanged(call.arguments);
      }
      return null;
    });

    if (!_storage.hasDarkModePreference()) {
      try {
        final sysDark =
            await _windowChannel.invokeMethod<bool>('getSystemDarkMode');
        if (sysDark != null && sysDark != darkMode) {
          _setDarkModeValue(sysDark);
        }
      } catch (_) {}
    }
    await _syncWindowThemeToNative();
  }

  Future<void> _syncWindowThemeToNative() async {
    if (!Platform.isLinux) return;
    try {
      await _windowChannel.invokeMethod('setDarkMode', {'dark': darkMode});
    } catch (_) {}
  }

  void Function()? _prevPlatformBrightnessCb;

  Future<void> _checkPendingAssistantLaunch() async {
    if (!Platform.isAndroid) return;
    try {
      final res = await _assistantChannel.invokeMethod<dynamic>('consumePendingAssistantPrompt');
      if (res is Map && res['prompt'] != null) {
        await handleAssistantSubmission(
          requestId: res['requestId']?.toString(),
          prompt: res['prompt']?.toString() ?? '',
          modelId: res['modelId']?.toString(),
          screenshotPath: res['screenshotPath']?.toString(),
        );
      }
    } catch (e) {
      debugPrint('consumePendingAssistantPrompt ignored: $e');
    }
  }

  Future<void> _syncAssistantStateToNative() async {
    if (!Platform.isAndroid) return;
    try {
      await _assistantChannel.invokeMethod('syncAssistantConfig', {
        'configured': _user != null && _api.baseUrl.isNotEmpty,
        'serverUrl': _api.baseUrl,
        'selectedModelId': _selectedModelId,
        'defaultModelId': defaultModelId ?? '',
        'assistantModelIdOverride': assistantModelIdOverride ?? '',
        'autoAttachScreen': assistantAutoAttachScreen,
        'autoFocusKeyboard': assistantAutoFocusKeyboard,
        'hapticsEnabled': assistantHapticsEnabled,
        'quickChipsEnabled': assistantQuickChipsEnabled,
        'autoSend': assistantAutoSend,
        'continueCurrentChat': assistantContinueCurrentChat,
        'promptPrefix': assistantPromptPrefix,
        'models': _models.map((m) {
          final group = resolveModelProviderGroup(m);
          return {
            ...m.toCompactJson(),
            'groupKey': group.key,
            'groupLabel': group.label,
            'groupOrder': group.order,
          };
        }).toList(),
        'darkMode': darkMode,
      });
    } catch (e) {
      debugPrint('syncAssistantConfig ignored: $e');
    }
  }

  Future<void> handleAssistantSubmission({
    String? requestId,
    required String prompt,
    String? modelId,
    String? screenshotPath,
  }) async {
    if (_handlingAssistant) return;
    if (requestId != null && requestId.isNotEmpty) {
      if (_handledAssistantRequestIds.contains(requestId)) return;
      _handledAssistantRequestIds.add(requestId);
      if (_handledAssistantRequestIds.length > 32) {
        _handledAssistantRequestIds.remove(_handledAssistantRequestIds.first);
      }
    }

    final trimmed = prompt.trim();
    if (trimmed.isEmpty && (screenshotPath == null || screenshotPath.isEmpty)) {
      return;
    }

    _handlingAssistant = true;
    _assistantOpening = true;
    _assistantLaunchNonce++;
    _assistantNotifier.notify();

    try {
      // Wait for any in-flight init() so we never run _bootstrapWorkspace() twice
      // and race openConversation(savedConvId) against startNewChat()/sendPrompt().
      final pendingInit = _initCompleter;
      if (pendingInit != null) {
        await pendingInit.future;
      }

      // Ensure session is ready if launched cold from pre-warmed engine
      if (_user == null && _api.baseUrl.isNotEmpty) {
        final cookie = await _storage.getSessionCookie();
        if (cookie != null && cookie.isNotEmpty) {
          _api.configure(sessionCookie: cookie);
          await checkServerAndSession();
        }
      }

      if (_user == null) {
        _assistantOpening = false;
        showToast('Please sign in to Ensemble first.');
        _assistantNotifier.notify();
        return;
      }

      if (modelId != null &&
          modelId.isNotEmpty &&
          _models.any((m) => m.id == modelId)) {
        _selectedModelId = modelId;
        await _storage.setSelectedModelId(modelId);
        final model = selectedModel;
        _thinkingLevel = model?.defaultThinkingLevel ??
            (model?.thinkingLevels?.isNotEmpty == true
                ? model!.thinkingLevels!.first
                : null);
        _permissionPolicy = _resolveInitialPermissionPolicy(model);
        _runtimeNotifier.notify();
      }

      // Start a fresh blank conversation unless the user opted to continue
      // their current active conversation from the Android Assistant.
      final continueActive =
          assistantContinueCurrentChat && _activeConversationId.isNotEmpty;
      if (!continueActive) {
        _newChatDraft = '';
        await startNewChat();
      }

      final effectivePrompt = trimmed.isNotEmpty
          ? applyAssistantPromptPrefix(assistantPromptPrefix, trimmed)
          : '';

      if (effectivePrompt.isNotEmpty) {
        _composerInput = effectivePrompt;
        _composerTextRevision++;
        _notifyIfAlive(_composerNotifier);
      }

      if (screenshotPath != null && screenshotPath.isNotEmpty) {
        final file = File(screenshotPath);
        if (await file.exists()) {
          final bytes = await file.readAsBytes();
          await stageAttachmentBytes(
            name: 'screen-${DateTime.now().millisecondsSinceEpoch}.png',
            bytes: bytes,
            mimeType: 'image/png',
            filePath: screenshotPath,
          );
        } else {
          showToast('Captured screenshot could not be found.');
        }
      }

      if (!assistantAutoSend) {
        showToast('Assistant request ready in composer.');
        return;
      }

      final connected = await _ws.ensureConnected(
        timeout: const Duration(seconds: 6),
      );
      if (!connected) {
        showToast(
          'Reconnecting to Ensemble — prompt ready in composer to send.',
        );
        return;
      }

      await sendPrompt(effectivePrompt);
    } catch (e) {
      AppLogger.instance.error(
        'Assistant submission error: ${AppLogger.describeError(e)}',
      );
      showToast('Failed to send assistant request: $e');
    } finally {
      _handlingAssistant = false;
      Future.delayed(const Duration(milliseconds: 520), () {
        _assistantOpening = false;
        _assistantNotifier.notify();
      });
    }
  }

  Future<bool> checkServerAndSession([String? newServerUrl]) async {
    _loadingAuth = true;
    _connectionError = null;
    _authNotifier.notify();

    try {
      if (newServerUrl != null) {
        final normalized = EnsembleApiClient.normalizeBaseUrl(newServerUrl);
        _api.configure(baseUrl: normalized);
        await _storage.setServerUrl(normalized);
      }
      final status = await _api.fetchAuthStatus();
      _authStatus = status;
      _user = status.user;
      if (_user != null) {
        await _bootstrapWorkspace();
      } else {
        await _deviceControlImpl?.onSignedOut();
        _ws.disconnect();
        _logReporter.reset();
        await _storage.setAssistantConfigured(false);
        await _syncAssistantStateToNative();
      }
      return true;
    } catch (e) {
      _connectionError = e.toString();
      AppLogger.instance.warn(
        'Server connection failed: ${AppLogger.describeError(e)}',
      );
      return false;
    } finally {
      _loadingAuth = false;
      _authNotifier.notify();
    }
  }

  Future<void> login({
    required String serverUrl,
    required String identifier,
    required String password,
  }) async {
    _loadingAuth = true;
    _connectionError = null;
    _authNotifier.notify();

    try {
      final normalized = EnsembleApiClient.normalizeBaseUrl(serverUrl);
      _api.configure(baseUrl: normalized);
      await _storage.setServerUrl(normalized);
      _authStatus = await _api.fetchAuthStatus();
      final u = await _api.login(identifier: identifier, password: password);
      _user = u;
      await _storage.setAssistantConfigured(true);
      await _bootstrapWorkspace();
    } finally {
      _loadingAuth = false;
      _authNotifier.notify();
    }
  }

  Future<void> register({
    required String serverUrl,
    required String username,
    required String email,
    required String password,
  }) async {
    _loadingAuth = true;
    _connectionError = null;
    _authNotifier.notify();

    try {
      final normalized = EnsembleApiClient.normalizeBaseUrl(serverUrl);
      _api.configure(baseUrl: normalized);
      await _storage.setServerUrl(normalized);
      _authStatus = await _api.fetchAuthStatus();
      final u = await _api.register(
        username: username,
        email: email,
        password: password,
      );
      _user = u;
      await _storage.setAssistantConfigured(true);
      await _bootstrapWorkspace();
    } finally {
      _loadingAuth = false;
      _authNotifier.notify();
    }
  }

  Future<void> logout() async {
    _syncTimer?.cancel();
    _syncTimer = null;
    _flushDraftsNow();
    _streamBatcher.clear();
    await stopLiveVoiceCall();
    await _deviceControlImpl?.onSignedOut();
    _ws.disconnect();
    _logReporter.reset();
    _notifiedPermissionIds.clear();
    _subscribedConversationIds.clear();
    _pendingNotificationConversationId = null;
    unawaited(_notifications.cancelAll());
    await _api.logout();
    _user = null;
    _conversations = [];
    _projects = [];
    _userMcpServers = const [];
    _customMcpEnabled = true;
    _draftMcpServerIds = null;
    _customPrompts = const [];
    _customPromptsEnabled = true;
    _customSkills = const [];
    _customSkillsEnabled = true;
    _activeConversationId = '';
    _messages = [];
    _newMessageIds.clear();
    _initialLoadCompleted = false;
    _artifacts = [];
    _activeArtifactId = null;
    _contextUsage = null;
    _runtimeState = null;
    _containerProgress = null;
    _sendingPrompt = false;
    _userStoppedConversations.clear();
    _userStoppedAcknowledged.clear();
    _composerInput = '';
    _composerTextRevision++;
    _pendingAttachments = [];
    await _syncAssistantStateToNative();
    _authNotifier.notify();
    _conversationsNotifier.notify();
    _notifyMessagesChanged();
    _artifactsNotifier.notify();
    _runtimeNotifier.notify();
    _composerNotifier.notify();
  }

  Future<void> _bootstrapWorkspace() async {
    final user = _user;
    if (user == null) return;

    final results = await Future.wait([
      _api.fetchModels(),
      _api.fetchConversations(),
      _api.fetchProjects().catchError((_) => <Project>[]),
      _api
          .fetchUserMcpServers()
          .catchError((_) => (servers: <UserMcpServerView>[], customMcpEnabled: true)),
      _api.fetchUserPrompts().catchError(
            (_) => (prompts: <CustomPrompt>[], customPromptsEnabled: true),
          ),
      _api.fetchUserSkills().catchError(
            (_) => (skills: <CustomSkill>[], customSkillsEnabled: true),
          ),
    ]);

    _models = results[0] as List<UserModelOption>;
    _conversations = results[1] as List<Conversation>;
    _projects = results[2] as List<Project>;
    final mcpRes =
        results[3] as ({List<UserMcpServerView> servers, bool customMcpEnabled});
    _userMcpServers = mcpRes.servers;
    _customMcpEnabled = mcpRes.customMcpEnabled;
    final promptRes =
        results[4] as ({List<CustomPrompt> prompts, bool customPromptsEnabled});
    _customPrompts = promptRes.prompts;
    _customPromptsEnabled = promptRes.customPromptsEnabled;
    final skillRes =
        results[5] as ({List<CustomSkill> skills, bool customSkillsEnabled});
    _customSkills = skillRes.skills;
    _customSkillsEnabled = skillRes.customSkillsEnabled;
    await _storage.cacheModels(_models);

    final deviceDefaultId = _storage.getDefaultModelId(user.id);
    await _storage.setAssistantDefaultModelId(deviceDefaultId);
    if (deviceDefaultId != null &&
        _models.any((m) => m.id == deviceDefaultId)) {
      _selectedModelId = deviceDefaultId;
    } else if (_selectedModelId.isEmpty ||
        !_models.any((m) => m.id == _selectedModelId)) {
      _selectedModelId = _models.isNotEmpty ? _models.first.id : '';
      if (_selectedModelId.isNotEmpty) {
        await _storage.setSelectedModelId(_selectedModelId);
      }
    }

    final model = selectedModel;
    _permissionPolicy = _resolveInitialPermissionPolicy(model);
    _thinkingLevel = model?.defaultThinkingLevel ??
        (model?.thinkingLevels?.isNotEmpty == true
            ? model!.thinkingLevels!.first
            : null);

    _draftsByConversation = _storage.getConversationDrafts(user.id);
    _newChatDraft = _storage.getNewChatDraft(user.id);

    await _deviceControlImpl?.setUser(user.id);

    final cookie = _api.sessionCookie;
    if (cookie != null && cookie.isNotEmpty) {
      _ws.connect(baseUrl: _api.baseUrl, cookie: cookie);
    }

    final assistantPending =
        _handlingAssistant || _queuedAssistantSubmission != null;
    final savedConvId = _storage.getActiveConversationId(user.id);
    if (!assistantPending && _conversations.isNotEmpty && savedConvId != '__new__') {
      final targetId =
          savedConvId != null && _conversations.any((c) => c.id == savedConvId)
              ? savedConvId
              : _conversations.first.id;
      await openConversation(targetId);
    } else {
      _activeConversationId = '';
      _composerInput = assistantPending ? '' : _newChatDraft;
      _composerTextRevision++;
      _initialLoadCompleted = true;
      await _refreshContextPreview();
    }

    await _syncAssistantStateToNative();
    _logReporter.resume();
    _startSyncTimer();
    _conversationsNotifier.notify();
    _runtimeNotifier.notify();
    _composerNotifier.notify();
  }

  void _startSyncTimer() {
    _syncTimer?.cancel();
    if (_user == null) return;
    // Rely on WebSocket for live updates; only run a slow fallback resync.
    _syncTimer = Timer.periodic(const Duration(minutes: 2), (_) {
      if (_ws.isConnected && isStreaming) return;
      syncFromBackground(quiet: true);
    });
  }

  static bool _listsIdenticalOrEqual<T>(List<T> a, List<T> b) {
    if (identical(a, b)) return true;
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (!identical(a[i], b[i]) && a[i] != b[i]) return false;
    }
    return true;
  }

  Future<void> syncFromBackground({bool quiet = false}) async {
    if (_disposed || _user == null) return;
    _ws.ensureConnected();
    final versionsAtStart = Map<String, int>.of(_localPolicyVersion);
    final inFlightAtStart = Set<String>.of(_inFlightPolicyWrites.keys);
    try {
      final list = await _api.fetchConversations();
      if (_disposed) return;
      final byId = {for (final c in _conversations) c.id: c};
      final merged = list.map((c) {
        final prev = byId[c.id];
        var resolved =
            prev != null && prev.isRunning ? c.copyWith(isRunning: true) : c;
        final policyGuarded = inFlightAtStart.contains(c.id) ||
            (_localPolicyVersion[c.id] ?? 0) != (versionsAtStart[c.id] ?? 0) ||
            _inFlightPolicyWrites.containsKey(c.id);
        if (policyGuarded) {
          final preservedPolicy = prev?.permissionPolicy ??
              (c.id == _activeConversationId ? _permissionPolicy : null);
          if (preservedPolicy != null) {
            resolved = resolved.copyWith(permissionPolicy: preservedPolicy);
          }
        }
        return (prev != null && prev == resolved) ? prev : resolved;
      }).toList();
      merged.sort((a, b) {
        final pinCmp = (b.pinned ? 1 : 0).compareTo(a.pinned ? 1 : 0);
        if (pinCmp != 0) return pinCmp;
        return b.updatedAt.compareTo(a.updatedAt);
      });
      if (!_listsIdenticalOrEqual(_conversations, merged)) {
        _conversations = merged;
        _notifyIfAlive(_conversationsNotifier);
      }
      if (_activeConversationId.isNotEmpty) {
        await _syncConversationQuietly(_activeConversationId);
      }
    } catch (e) {
      if (!quiet) debugPrint('Background sync error: $e');
    }
  }

  Future<void> toggleVoiceDictation() async {
    if (_user == null || _transcribingVoice) return;
    if (_isRecordingVoice) {
      _isRecordingVoice = false;
      _transcribingVoice = true;
      _composerNotifier.notify();
      try {
        final path = await _recorder.stop();
        final filePath = path ?? _dictationPath;
        _dictationPath = null;
        if (filePath != null && filePath.isNotEmpty) {
          final file = File(filePath);
          if (await file.exists()) {
            final bytes = await file.readAsBytes();
            if (bytes.length > 64) {
              final text = await _api.transcribeAudio(
                bytes: bytes,
                filename: 'dictation.wav',
                mimeType: 'audio/wav',
              );
              final clean = text.trim();
              if (clean.isNotEmpty) {
                final prefix = _composerInput.trim().isEmpty
                    ? ''
                    : (_composerInput.endsWith(' ') ? '' : ' ');
                setComposerInput('$_composerInput$prefix$clean', external: true);
              }
            }
            try {
              await file.delete();
            } catch (_) {}
          }
        }
      } catch (e) {
        showToast('Voice transcription failed: $e');
      } finally {
        _transcribingVoice = false;
        _composerNotifier.notify();
      }
      return;
    }

    try {
      final hasPerm = await _recorder.hasPermission();
      if (!hasPerm) {
        showToast('Microphone permission is required for voice input.');
        return;
      }
      final tmp = await getTemporaryDirectory();
      final outPath =
          '${tmp.path}/ensemble_dict_${DateTime.now().millisecondsSinceEpoch}.wav';
      _dictationPath = outPath;
      await _recorder.start(
        const RecordConfig(
          encoder: AudioEncoder.wav,
          sampleRate: 16000,
          numChannels: 1,
          echoCancel: true,
          noiseSuppress: true,
          autoGain: true,
        ),
        path: outPath,
      );
      _isRecordingVoice = true;
      _composerNotifier.notify();
    } catch (e) {
      _isRecordingVoice = false;
      showToast('Could not start microphone: $e');
      _composerNotifier.notify();
    }
  }

  Future<void> toggleLiveVoiceCall() async {
    if (isLiveCallActive || liveVoiceState?.status == 'connecting') {
      await stopLiveVoiceCall();
    } else {
      await startLiveVoiceCall();
    }
  }

  Future<void> startLiveVoiceCall() async {
    if (_user == null) return;
    await stopLiveVoiceCall();
    final seq = ++_liveCallSeq;

    final recorder = AudioRecorder();
    _liveRecorder = recorder;
    final hasPerm = await recorder.hasPermission();
    if (seq != _liveCallSeq) {
      unawaited(recorder.dispose());
      return;
    }
    if (!hasPerm) {
      showToast('Microphone permission denied');
      unawaited(recorder.dispose());
      if (_liveRecorder == recorder) _liveRecorder = null;
      return;
    }

    _setLiveVoiceState(LiveVoiceState(
      status: 'connecting',
      conversationId: _activeConversationId,
    ));

    final cookie = _api.sessionCookie ?? '';
    final uri = _api.wsUriFor('/ws/realtime', {
      if (_activeConversationId.isNotEmpty)
        'conversationId': _activeConversationId,
      if (_selectedModelId.isNotEmpty) 'modelEntryId': _selectedModelId,
    });

    try {
      final ws = await WebSocket.connect(
        uri.toString(),
        headers: {if (cookie.isNotEmpty) 'Cookie': cookie},
      ).timeout(const Duration(seconds: 12));
      if (seq != _liveCallSeq) {
        unawaited(ws.close());
        return;
      }
      _liveWs = ws;

      if (Platform.isAndroid) {
        try {
          _activePlaybackSeq = seq;
          _audioRouteService.attach();
          final rawRoute = await _audioChannel
              .invokeMethod<Object?>('initLivePlayback', {'sampleRate': 24000});
          if (seq != _liveCallSeq) {
            // Only tear down native playback/route if no newer call owns it.
            if (_activePlaybackSeq == null &&
                !_livePlaybackInitialized &&
                !isLiveCallActive) {
              unawaited(
                _audioChannel
                    .invokeMethod<void>('stopLivePlayback')
                    .catchError((_) {}),
              );
              _audioRouteService.detach();
              _audioRouteService.reset();
            }
            unawaited(ws.close());
            return;
          }
          _livePlaybackInitialized = true;
          if (rawRoute is Map) {
            _audioRouteService.applyRawState(rawRoute);
          } else {
            unawaited(_audioRouteService.refresh());
          }
        } catch (e) {
          if (_activePlaybackSeq == seq) _activePlaybackSeq = null;
          debugPrint('initLivePlayback unavailable: $e');
        }
      }

      ws.listen(
        (raw) {
          if (seq != _liveCallSeq || raw is! String) return;
          try {
            final msg = jsonDecode(raw) as Map<String, dynamic>;
            _handleLiveVoiceWsMessage(seq, msg);
          } catch (_) {}
        },
        onDone: () {
          if (seq == _liveCallSeq && _liveWs == ws) {
            unawaited(stopLiveVoiceCall(keepError: liveVoiceState?.status == 'error'));
          }
        },
        onError: (Object err) {
          AppLogger.instance.warn(
            'Live Voice socket error: ${AppLogger.describeError(err)}',
          );
          if (seq == _liveCallSeq && _liveWs == ws) {
            _setLiveVoiceState((liveVoiceState ?? const LiveVoiceState(status: 'error'))
                .copyWith(status: 'error', error: err.toString()));
            unawaited(stopLiveVoiceCall(keepError: true));
          }
        },
        cancelOnError: true,
      );
    } catch (e) {
      AppLogger.instance.warn(
        'Live Voice connection failed: ${AppLogger.describeError(e)}',
      );
      if (seq != _liveCallSeq) return;
      _setLiveVoiceState(LiveVoiceState(
        status: 'error',
        error: 'Live Voice connection failed: $e',
        conversationId: _activeConversationId,
      ));
    }
  }

  void _handleLiveVoiceWsMessage(int seq, Map<String, dynamic> msg) {
    final current = liveVoiceState;
    if (seq != _liveCallSeq || current == null) return;
    final type = msg['type']?.toString() ?? '';
    switch (type) {
      case 'ready':
        final convId = msg['conversationId']?.toString() ?? current.conversationId ?? '';
        if (convId.isNotEmpty && _activeConversationId.isEmpty) {
          openConversation(convId);
        }
        _setLiveVoiceState(current.copyWith(
          status: 'listening',
          conversationId: convId,
          model: msg['model']?.toString() ?? '',
          liveModel: msg['liveModel']?.toString() ?? '',
        ));
        unawaited(_startLiveMicCapture());
        return;

      case 'audio':
        final b64 = msg['data']?.toString();
        if (b64 != null && b64.isNotEmpty) {
          _liveEchoTailUntil =
              DateTime.now().add(const Duration(milliseconds: 350));
          _setLiveVoiceState(current.copyWith(status: 'speaking'));
          if (Platform.isAndroid && _livePlaybackInitialized) {
            try {
              final bytes = base64Decode(b64);
              _audioChannel.invokeMethod('feedPcm16', {'bytes': bytes});
            } catch (_) {}
          }
        }
        return;

      case 'response_done':
        _setLiveVoiceState(current.copyWith(status: 'listening'));
        if (_activeConversationId.isNotEmpty) {
          _syncConversationQuietly(_activeConversationId);
        }
        return;

      case 'speech_started':
        if (Platform.isAndroid && _livePlaybackInitialized) {
          try {
            _audioChannel.invokeMethod('flushLivePlayback');
          } catch (_) {}
        }
        _setLiveVoiceState(current.copyWith(
          status: 'listening',
          assistantTranscript: '',
        ));
        return;

      case 'user_transcript':
        final next = msg['text'] is String
            ? msg['text'].toString()
            : '${current.userTranscript}${msg['delta']?.toString() ?? ''}';
        _setLiveVoiceState(current.copyWith(userTranscript: next));
        return;

      case 'assistant_transcript':
        final next = msg['text'] is String
            ? msg['text'].toString()
            : '${current.assistantTranscript}${msg['delta']?.toString() ?? ''}';
        _setLiveVoiceState(current.copyWith(assistantTranscript: next));
        return;

      case 'agent_status':
        _setLiveVoiceState(current.copyWith(
          delegating: msg['status'] == 'delegating',
          delegatingPrompt: msg['prompt']?.toString() ?? '',
        ));
        return;

      case 'error':
        if (msg['fatal'] == false) return;
        _setLiveVoiceState(current.copyWith(
          status: 'error',
          error: msg['error']?.toString() ?? 'Live Voice error',
        ));
        return;
    }
  }

  Future<void> _startLiveMicCapture() async {
    final rec = _liveRecorder;
    final ws = _liveWs;
    if (rec == null || ws == null) return;
    try {
      final stream = await rec.startStream(
        const RecordConfig(
          encoder: AudioEncoder.pcm16bits,
          sampleRate: 24000,
          numChannels: 1,
          echoCancel: true,
          noiseSuppress: true,
          autoGain: true,
          androidConfig: AndroidRecordConfig(manageBluetooth: false),
          audioRouteChange: AudioRouteChangeMode.follow,
        ),
      );
      await _liveMicSub?.cancel();
      _liveMicSub = stream.listen((chunk) {
        final curWs = _liveWs;
        final state = liveVoiceState;
        if (curWs == null ||
            curWs.readyState != WebSocket.open ||
            state == null ||
            state.muted) {
          return;
        }
        // Compute normalized RMS for visualizer & echo gate
        double sumSq = 0;
        final sampleCount = chunk.length ~/ 2;
        if (sampleCount > 0) {
          final bd = ByteData.sublistView(chunk);
          for (var i = 0; i < sampleCount; i++) {
            final s = bd.getInt16(i * 2, Endian.little) / 32768.0;
            sumSq += s * s;
          }
          final rms = min(1.0, sqrt(sumSq / sampleCount) * 4.0);
          final inEchoWindow = state.status == 'speaking' ||
              (_liveEchoTailUntil != null &&
                  DateTime.now().isBefore(_liveEchoTailUntil!));
          final echoSuppressed = inEchoWindow && rms < 0.08;
          final level = echoSuppressed ? 0.0 : rms;
          if ((level - state.micLevel).abs() > 0.05) {
            _setLiveVoiceState(state.copyWith(micLevel: level));
          }
          if (echoSuppressed) {
            final silent = Uint8List(chunk.length);
            curWs.add(jsonEncode({'type': 'audio', 'data': base64Encode(silent)}));
          } else {
            curWs.add(jsonEncode({'type': 'audio', 'data': base64Encode(chunk)}));
          }
        }
      });
    } catch (e) {
      debugPrint('Live mic stream error: $e');
      _setLiveVoiceState((liveVoiceState ?? const LiveVoiceState(status: 'error'))
          .copyWith(status: 'error', error: 'Mic capture failed: $e'));
    }
  }

  void toggleLiveCallMute() {
    final s = liveVoiceState;
    if (s == null) return;
    _setLiveVoiceState(s.copyWith(muted: !s.muted, micLevel: 0));
  }

  Future<void> toggleLiveCallSpeaker() async {
    await _audioRouteService.toggleSpeaker();
  }

  Future<void> setLiveCallAudioRoute(AudioRoute route) async {
    await _audioRouteService.setRoute(route);
  }

  void interruptLiveCall() {
    if (Platform.isAndroid && _livePlaybackInitialized) {
      try {
        _audioChannel.invokeMethod('flushLivePlayback');
      } catch (_) {}
    }
    final ws = _liveWs;
    if (ws != null && ws.readyState == WebSocket.open) {
      ws.add(jsonEncode({'type': 'interrupt'}));
    }
    final s = liveVoiceState;
    if (s != null) {
      _setLiveVoiceState(s.copyWith(
        status: 'listening',
        assistantTranscript: '',
      ));
    }
  }

  Future<void> stopLiveVoiceCall({bool keepError = false}) async {
    _liveCallSeq++;

    // Synchronously update UI immediately on first press
    final micSub = _liveMicSub;
    _liveMicSub = null;
    final rec = _liveRecorder;
    _liveRecorder = null;
    final ws = _liveWs;
    _liveWs = null;
    final shouldFlushAudio = _livePlaybackInitialized;
    _livePlaybackInitialized = false;
    _activePlaybackSeq = null;

    if (!keepError || liveVoiceState?.status != 'error') {
      _setLiveVoiceState(null);
    }

    try {
      await micSub?.cancel();
    } catch (_) {}
    try {
      await rec?.stop();
      await rec?.dispose();
    } catch (_) {}
    try {
      await ws?.close();
    } catch (_) {}

    if (Platform.isAndroid && shouldFlushAudio) {
      try {
        await _audioChannel.invokeMethod('stopLivePlayback');
      } catch (_) {}
    }
    _audioRouteService.detach();
    _audioRouteService.reset();
  }

  Future<void> refreshModels() async {
    if (_user == null) return;
    _models = await _api.fetchModels();
    await _storage.cacheModels(_models);
    await _syncAssistantStateToNative();
    _conversationsNotifier.notify();
    _runtimeNotifier.notify();
  }

  Future<List<UserModelOption>> fetchAllModelsForSettings() {
    return _api.fetchModels(includeHidden: true);
  }

  Future<void> toggleHiddenModel(String entryId, bool hidden) async {
    await _api.toggleHiddenModel(entryId, hidden);
    await refreshModels();
  }

  void toggleTheme() {
    _setDarkModeValue(!darkMode);
    _storage.setDarkMode(darkMode);
    _syncAssistantStateToNative();
    _syncWindowThemeToNative();
  }

  void setSidebarWidth(double width, {bool persist = false}) {
    final clamped = width.clamp(200.0, 420.0);
    if (sidebarWidthNotifier.value != clamped) {
      sidebarWidthNotifier.value = clamped;
    }
    if (persist) {
      _storage.setSidebarWidth(clamped);
    }
  }

  void persistSidebarWidth() {
    _storage.setSidebarWidth(sidebarWidthNotifier.value);
  }

  void setArtifactWidthPct(double pct, {bool persist = false}) {
    final clamped = pct.clamp(24.0, 78.0);
    if (artifactWidthPctNotifier.value != clamped) {
      artifactWidthPctNotifier.value = clamped;
    }
    if (persist) {
      _storage.setArtifactWidthPct(clamped);
    }
  }

  void persistArtifactWidthPct() {
    _storage.setArtifactWidthPct(artifactWidthPctNotifier.value);
  }

  void setComposerInput(String text, {bool external = false}) {
    _composerInput = text;
    final user = _user;
    final draftsEnabled = _authStatus?.draftsEnabled ?? true;
    if (user != null && draftsEnabled) {
      if (_activeConversationId.isNotEmpty) {
        if (text.trim().isEmpty) {
          _draftsByConversation.remove(_activeConversationId);
        } else {
          _draftsByConversation[_activeConversationId] = text;
        }
      } else {
        _newChatDraft = text.trim().isEmpty ? '' : text;
      }
      _scheduleDraftSave(user.id);
    }
    if (external) {
      _composerTextRevision++;
      _composerNotifier.notify();
    }
  }

  void _scheduleDraftSave(String userId) {
    _draftSaveTimer?.cancel();
    _draftSaveTimer = Timer(const Duration(milliseconds: 500), () {
      _draftSaveTimer = null;
      _storage.saveDrafts(
        userId,
        byConversation: Map<String, String>.of(_draftsByConversation),
        newChat: _newChatDraft,
      );
      _conversationsNotifier.notify();
    });
  }

  void _flushDraftsNow() {
    if (_draftSaveTimer != null) {
      _draftSaveTimer!.cancel();
      _draftSaveTimer = null;
      final user = _user;
      if (user != null) {
        _storage.saveDrafts(
          user.id,
          byConversation: Map<String, String>.of(_draftsByConversation),
          newChat: _newChatDraft,
        );
      }
    }
  }

  void _persistDraftsNow() {
    _draftSaveTimer?.cancel();
    _draftSaveTimer = null;
    final user = _user;
    if (user != null) {
      _storage.saveDrafts(
        user.id,
        byConversation: Map<String, String>.of(_draftsByConversation),
        newChat: _newChatDraft,
      );
    }
  }

  void _clearSentDraft({
    required String convId,
    required bool clearNewChat,
    bool clearComposer = true,
  }) {
    _draftsByConversation.remove(convId);
    if (clearNewChat) {
      _newChatDraft = '';
    }
    if (clearComposer) {
      _composerInput = '';
      _composerTextRevision++;
    }
    _persistDraftsNow();
    if (clearComposer) {
      _notifyIfAlive(_composerNotifier);
    }
    _notifyIfAlive(_conversationsNotifier);
  }

  void _applyConversationPolicyIfCurrent(
    Conversation conv,
    int capturedVersion, {
    bool policyFieldOnly = false,
  }) {
    if (_disposed) return;
    if ((_localPolicyVersion[conv.id] ?? 0) != capturedVersion) return;
    final existing =
        _conversations.where((c) => c.id == conv.id).firstOrNull;
    final nextConv = (policyFieldOnly && existing != null)
        ? existing.copyWith(permissionPolicy: conv.permissionPolicy)
        : conv;
    _upsertConversation(nextConv);
    _notifyIfAlive(_conversationsNotifier);
    if (_activeConversationId == conv.id) {
      _confirmedPermissionPolicy = conv.permissionPolicy;
      _permissionPolicy = conv.permissionPolicy;
    }
  }

  Future<void> _runPolicyPatch({
    required String targetConvId,
    required PermissionPolicy previousPolicy,
    required Future<Conversation> Function() sendPatch,
    bool policyFieldOnly = false,
  }) async {
    final version = (_localPolicyVersion[targetConvId] ?? 0) + 1;
    _localPolicyVersion[targetConvId] = version;
    final inFlightBefore = _inFlightPolicyWrites[targetConvId] ?? 0;
    if (inFlightBefore > 0) {
      _burstHadOverlap[targetConvId] = true;
    }
    _inFlightPolicyWrites[targetConvId] = inFlightBefore + 1;
    _confirmedPermissionPolicy ??= previousPolicy;

    Conversation? updated;
    var failed = false;
    try {
      updated = await sendPatch();
    } catch (e) {
      failed = true;
      debugPrint('Failed to update conversation policy: $e');
    }

    final remaining = (_inFlightPolicyWrites[targetConvId] ?? 1) - 1;
    if (remaining <= 0) {
      _inFlightPolicyWrites.remove(targetConvId);
    } else {
      _inFlightPolicyWrites[targetConvId] = remaining;
    }

    if (updated != null) {
      final prevBest = _burstBestConv[targetConvId];
      if (prevBest == null || version >= prevBest.version) {
        _burstBestConv[targetConvId] = (version: version, conv: updated);
      }
    }

    if (_disposed) {
      if (remaining <= 0) {
        _burstHadOverlap.remove(targetConvId);
        _burstBestConv.remove(targetConvId);
      }
      return;
    }

    if (updated != null) {
      _applyConversationPolicyIfCurrent(
        updated,
        version,
        policyFieldOnly: policyFieldOnly,
      );
    }

    if (remaining <= 0) {
      // Bump version when the burst settles so any read started while a write
      // was in flight cannot overwrite the settled state (#69).
      _localPolicyVersion[targetConvId] =
          (_localPolicyVersion[targetConvId] ?? 0) + 1;
      final hadOverlap = _burstHadOverlap.remove(targetConvId) ?? false;
      final best = _burstBestConv.remove(targetConvId);
      if (hadOverlap || failed) {
        final refetchVersion = _localPolicyVersion[targetConvId] ?? 0;
        try {
          final detail = await _api.fetchConversationDetail(targetConvId);
          if (_disposed) return;
          if ((_localPolicyVersion[targetConvId] ?? 0) == refetchVersion &&
              !_inFlightPolicyWrites.containsKey(targetConvId)) {
            _applyConversationPolicyIfCurrent(
              detail.conversation,
              refetchVersion,
            );
          }
        } catch (_) {
          if (_disposed) return;
          if ((_localPolicyVersion[targetConvId] ?? 0) == refetchVersion &&
              !_inFlightPolicyWrites.containsKey(targetConvId)) {
            if (best != null) {
              final existing = _conversations
                  .where((c) => c.id == targetConvId)
                  .firstOrNull;
              _upsertConversation(
                (policyFieldOnly && existing != null)
                    ? existing.copyWith(
                        permissionPolicy: best.conv.permissionPolicy,
                      )
                    : best.conv,
              );
              _notifyIfAlive(_conversationsNotifier);
              if (_activeConversationId == targetConvId) {
                _confirmedPermissionPolicy = best.conv.permissionPolicy;
                _permissionPolicy = best.conv.permissionPolicy;
              }
            } else if (_activeConversationId == targetConvId) {
              _permissionPolicy = _conversations
                      .where((c) => c.id == targetConvId)
                      .firstOrNull
                      ?.permissionPolicy ??
                  _confirmedPermissionPolicy ??
                  previousPolicy;
            }
          }
        }
      }
    }
  }

  Future<void> selectModel(UserModelOption model) async {
    if (_disposed) return;
    final targetConvId = _activeConversationId;
    final previousPolicy = activeConversation?.permissionPolicy ??
        _confirmedPermissionPolicy ??
        _permissionPolicy;
    _selectedModelId = model.id;
    await _storage.setSelectedModelId(model.id);
    if (_disposed) return;

    final nextThinking = (model.thinkingLevels != null &&
            model.thinkingLevels!.isNotEmpty)
        ? (model.thinkingLevels!.contains(_thinkingLevel)
            ? _thinkingLevel
            : (model.defaultThinkingLevel ?? model.thinkingLevels!.first))
        : null;
    _thinkingLevel = nextThinking;

    final maxAllowed = model.maxPermissionPolicy ?? PermissionPolicy.autoAll;
    _permissionPolicy = targetConvId.isEmpty
        ? _resolveInitialPermissionPolicy(model)
        : clampPermissionPolicy(
            model.userPermissionPolicy ??
                _defaultPermissionPolicy ??
                model.defaultPermissionPolicy ??
                _permissionPolicy,
            maxAllowed,
          );

    if (targetConvId.isNotEmpty) {
      _notifyIfAlive(_runtimeNotifier);
      final patchedThinking = _thinkingLevel;
      final patchedPolicy = _permissionPolicy;
      await _runPolicyPatch(
        targetConvId: targetConvId,
        previousPolicy: previousPolicy,
        sendPatch: () => _api.patchConversation(
          targetConvId,
          modelEntryId: model.id,
          thinkingLevel: patchedThinking,
          permissionPolicy: patchedPolicy,
        ),
      );
    } else {
      await _refreshContextPreview();
    }
    if (_disposed) return;
    await _syncAssistantStateToNative();
    _notifyIfAlive(_runtimeNotifier);
  }

  Future<void> selectThinkingLevel(ThinkingLevel level) async {
    if (_disposed) return;
    final targetConvId = _activeConversationId;
    _thinkingLevel = level;
    if (targetConvId.isNotEmpty) {
      final startVersion = _localPolicyVersion[targetConvId] ?? 0;
      _ws.send({
        'type': 'set_thinking_level',
        'conversationId': targetConvId,
        'thinkingLevel': level.wire,
      });
      final updated = await _api.patchConversation(
        targetConvId,
        thinkingLevel: level,
      );
      if (_disposed) return;
      if ((_localPolicyVersion[targetConvId] ?? 0) == startVersion &&
          !_inFlightPolicyWrites.containsKey(targetConvId)) {
        _upsertConversation(updated);
      } else {
        final idx = _conversations.indexWhere((c) => c.id == targetConvId);
        if (idx >= 0) {
          _upsertConversation(
            _conversations[idx].copyWith(
              thinkingLevel: updated.thinkingLevel,
              updatedAt: updated.updatedAt,
            ),
          );
        }
      }
      _notifyIfAlive(_conversationsNotifier);
    }
    _notifyIfAlive(_runtimeNotifier);
  }

  Future<void> setPermissionPolicy(PermissionPolicy policy) async {
    if (_disposed) return;
    final targetConvId = _activeConversationId;
    final previousPolicy = activeConversation?.permissionPolicy ??
        _confirmedPermissionPolicy ??
        _permissionPolicy;
    final maxAllowed =
        selectedModel?.maxPermissionPolicy ?? PermissionPolicy.autoAll;
    final clamped = clampPermissionPolicy(policy, maxAllowed);
    _permissionPolicy = clamped;
    _notifyIfAlive(_runtimeNotifier);
    if (targetConvId.isNotEmpty) {
      await _runPolicyPatch(
        targetConvId: targetConvId,
        previousPolicy: previousPolicy,
        policyFieldOnly: true,
        sendPatch: () => _api.patchConversation(
          targetConvId,
          permissionPolicy: clamped,
        ),
      );
      _notifyIfAlive(_runtimeNotifier);
    }
  }

  void setSessionMode(String modeId) {
    if (_activeConversationId.isEmpty) return;
    _ws.send({
      'type': 'set_mode',
      'conversationId': _activeConversationId,
      'modeId': modeId,
    });
  }

  Future<void> startNewChat() async {
    if (_creatingNewChat) return;
    _creatingNewChat = true;
    try {
      _openSeq++;
      _messagesMutationSeq++;
      _flushDraftsNow();
      _streamBatcher.clear();
      _activeConversationId = '';
      _messages = [];
      _newMessageIds.clear();
      _initialLoadCompleted = true;
      _artifacts = [];
      _activeArtifactId = null;
      _browserState = null;
      _browserPanelOpen = false;
      _runtimeState = null;
      _containerProgress = null;
      _queuedPrompts = [];
      _pendingAttachments = [];
      _referencedChatIds = const [];
      _draftMcpServerIds = null;
      final user = _user;
      final deviceDefaultId =
          user != null ? _storage.getDefaultModelId(user.id) : null;
      if (deviceDefaultId != null &&
          _models.any((m) => m.id == deviceDefaultId)) {
        _selectedModelId = deviceDefaultId;
      }
      final model = selectedModel;
      _confirmedPermissionPolicy = null;
      _permissionPolicy = _resolveInitialPermissionPolicy(model);
      _composerInput = _newChatDraft;
      _composerTextRevision++;
      if (_user != null) {
        await _storage.setActiveConversationId(_user!.id, null);
      }
      await _refreshContextPreview();
      if (_disposed) return;
      _notifyIfAlive(_conversationsNotifier);
      _notifyMessagesChanged();
      _notifyIfAlive(_artifactsNotifier);
      _notifyIfAlive(_browserNotifier);
      _notifyIfAlive(_runtimeNotifier);
      _notifyIfAlive(_composerNotifier);
    } finally {
      _creatingNewChat = false;
    }
  }

  Future<void> openConversation(String convId) async {
    if (_disposed) return;
    final seq = ++_openSeq;
    _messagesMutationSeq++;
    final openVersion = _localPolicyVersion[convId] ?? 0;
    final openHadInFlight = _inFlightPolicyWrites.containsKey(convId);
    _flushDraftsNow();
    _streamBatcher.clear();
    _activeConversationId = convId;
    _confirmedPermissionPolicy = activeConversation?.permissionPolicy;
    _activeArtifactId = null;
    _browserState = null;
    _browserPanelOpen = false;
    _pendingAttachments = [];
    _newMessageIds.clear();
    _initialLoadCompleted = false;
    _composerInput = _draftsByConversation[convId] ?? '';
    _composerTextRevision++;
    if (_user != null) {
      await _storage.setActiveConversationId(_user!.id, convId);
      if (_disposed) return;
    }
    _notifyIfAlive(_conversationsNotifier);
    _notifyIfAlive(_artifactsNotifier);
    _notifyIfAlive(_browserNotifier);
    _notifyIfAlive(_composerNotifier);
    if (_authStatus?.browserEnabled ?? true) {
      unawaited(_refreshBrowserState(convId));
    }

    _subscribedConversationIds.add(convId);
    _ws.send({'type': 'subscribe', 'conversationId': convId});
    unawaited(_notifications.cancel(convId));

    try {
      final detail = await _api.fetchConversationDetail(convId);
      if (_disposed || seq != _openSeq || _activeConversationId != convId) {
        return;
      }
      final policyUnchanged =
          (_localPolicyVersion[convId] ?? 0) == openVersion &&
          !(openHadInFlight && !_inFlightPolicyWrites.containsKey(convId));
      if (policyUnchanged) {
        _upsertConversation(detail.conversation);
        _permissionPolicy = detail.conversation.permissionPolicy;
        _confirmedPermissionPolicy = detail.conversation.permissionPolicy;
      } else {
        final existing =
            _conversations.where((c) => c.id == convId).firstOrNull;
        _upsertConversation(
          detail.conversation.copyWith(
            permissionPolicy:
                existing?.permissionPolicy ?? _permissionPolicy,
          ),
        );
      }
      _messages = mergeMessagesWithLive(_messages, detail.messages, convId);
      _initialLoadCompleted = true;
      _artifacts = detail.artifacts;
      _runtimeState = detail.runtimeState;
      _contextUsage = detail.contextUsage;
      _selectedModelId = detail.conversation.modelEntryId;
      _thinkingLevel = detail.conversation.thinkingLevel;
      final progress = detail.runtimeState?.progress;
      _containerProgress = _isActiveSetupProgress(progress) ? progress : null;
      _notifyIfAlive(_conversationsNotifier);
      _notifyMessagesChanged();
      _notifyIfAlive(_artifactsNotifier);
      _notifyIfAlive(_browserNotifier);
      _notifyIfAlive(_runtimeNotifier);
    } catch (e) {
      AppLogger.instance.warn(
        'Failed to load conversation: ${AppLogger.describeError(e)}',
      );
    }
  }

  Future<void> _refreshContextPreview() async {
    if (_disposed || _user == null) return;
    try {
      final preview = await _api.fetchContextPreview(
        modelEntryId: _selectedModelId,
      );
      if (_disposed) return;
      _contextUsage = preview;
      _notifyIfAlive(_runtimeNotifier);
    } catch (_) {}
  }

  Future<void> stageAttachmentBytes({
    required String name,
    required Uint8List bytes,
    String? mimeType,
    String? filePath,
  }) async {
    final maxMb = _authStatus?.maxUploadSizeMb ?? 0;
    if (maxMb > 0 && bytes.length > maxMb * 1024 * 1024) {
      showToast('$name exceeds the $maxMb MB upload limit');
      return;
    }
    final resolvedMime =
        (mimeType != null && mimeType.isNotEmpty) ? mimeType : detectMimeType(name);
    final localId =
        'att_${DateTime.now().millisecondsSinceEpoch}_${Random().nextInt(9999)}';
    final staged = PendingComposerAttachment(
      localId: localId,
      name: name,
      size: bytes.length,
      mimeType: resolvedMime,
      status: _activeConversationId.isNotEmpty ? 'uploading' : 'staged',
      bytes: bytes,
      filePath: filePath,
    );
    _pendingAttachments = [..._pendingAttachments, staged];
    _composerNotifier.notify();

    if (_activeConversationId.isNotEmpty) {
      await _uploadPendingAttachment(_activeConversationId, staged);
    }
  }

  Future<PendingComposerAttachment> _uploadPendingAttachment(
    String conversationId,
    PendingComposerAttachment item,
  ) async {
    try {
      final bytes = item.bytes;
      if (bytes == null) {
        throw EnsembleApiException('Attachment bytes missing');
      }
      final uploaded = await _api.uploadAttachment(
        conversationId: conversationId,
        filename: item.name,
        mimeType: item.mimeType,
        bytes: bytes,
      );
      final updated = item.copyWith(status: 'ready', attachment: uploaded);
      _pendingAttachments = _pendingAttachments
          .map((p) => p.localId == item.localId ? updated : p)
          .toList();
      _composerNotifier.notify();
      return updated;
    } catch (e) {
      final errored = item.copyWith(status: 'error', error: e.toString());
      _pendingAttachments = _pendingAttachments
          .map((p) => p.localId == item.localId ? errored : p)
          .toList();
      _composerNotifier.notify();
      return errored;
    }
  }

  void removePendingAttachment(String localId) {
    _pendingAttachments =
        _pendingAttachments.where((p) => p.localId != localId).toList();
    _composerNotifier.notify();
  }

  Future<void> sendPrompt(
    String rawText, {
    String deliveryMode = 'steer',
  }) async {
    if (_sendingPrompt) {
      _notifyIfAlive(_composerNotifier);
      return;
    }
    final text = expandCustomPromptText(rawText, _customPrompts);
    final hasAttachments = _pendingAttachments.any(
      (p) => p.status == 'staged' || p.status == 'ready',
    );
    if (text.isEmpty && !hasAttachments) {
      _composerTextRevision++;
      _notifyIfAlive(_composerNotifier);
      return;
    }
    if (_pendingAttachments.any((p) => p.status == 'uploading')) {
      _composerTextRevision++;
      _notifyIfAlive(_composerNotifier);
      return;
    }

    _sendingPrompt = true;
    final startedInNewChat = _activeConversationId.isEmpty;
    final startOpenSeq = _openSeq;
    _notifyIfAlive(_composerNotifier);

    try {
      var convId = _activeConversationId;
      if (convId.isEmpty) {
        final conv = await _api.createConversation(
          modelEntryId: _selectedModelId.isNotEmpty ? _selectedModelId : null,
          permissionPolicy: _permissionPolicy,
          thinkingLevel: _thinkingLevel,
          mcpServerIds: _draftMcpServerIds,
        );
        if (_disposed) return;
        convId = conv.id;
        if (_openSeq != startOpenSeq || _activeConversationId.isNotEmpty) {
          _draftsByConversation.remove(convId);
          _persistDraftsNow();
          return;
        }
        _activeConversationId = convId;
        _initialLoadCompleted = true;
        _permissionPolicy = conv.permissionPolicy;
        _confirmedPermissionPolicy = conv.permissionPolicy;
        _upsertConversation(conv);
        // Clear pending draft immediately on the id switch so a racing save
        // timer cannot resurrect the new-chat draft or copy it to convId.
        _clearSentDraft(
          convId: convId,
          clearNewChat: startedInNewChat,
          clearComposer: false,
        );
        if (_user != null) {
          await _storage.setActiveConversationId(_user!.id, convId);
          if (_disposed) return;
        }
        _subscribedConversationIds.add(convId);
        _sendWs({'type': 'subscribe', 'conversationId': convId});
        _notifyIfAlive(_conversationsNotifier);
        _notifyIfAlive(_runtimeNotifier);
      }

      // Upload any staged attachments
      final readyAttachments = <ChatAttachment>[];
      for (final p in List<PendingComposerAttachment>.from(_pendingAttachments)) {
        if (p.status == 'ready' && p.attachment != null) {
          readyAttachments.add(p.attachment!);
        } else if (p.status == 'staged') {
          final res = await _uploadPendingAttachment(convId, p);
          if (_disposed) return;
          if (res.status == 'ready' && res.attachment != null) {
            readyAttachments.add(res.attachment!);
          } else if (res.status == 'error') {
            showToast(
              'Failed to attach ${p.name}${res.error != null ? ': ${res.error}' : ''}',
            );
          }
        }
      }

      final outgoingRefIds = chatCollaborationEnabled
          ? _referencedChatIds.where((id) => id != convId).toList()
          : const <String>[];
      _referencedChatIds = const [];
      _draftMcpServerIds = null;
      _pendingAttachments = [];
      _clearSentDraft(
        convId: convId,
        clearNewChat: startedInNewChat,
        clearComposer: _openSeq == startOpenSeq,
      );

      _clearUserStopped(convId);
      _ws.ensureConnected();
      _sendWs({
        'type': 'send_prompt',
        'conversationId': convId,
        'content': text,
        if (readyAttachments.isNotEmpty)
          'attachments': readyAttachments.map((a) => a.toJson()).toList(),
        if (outgoingRefIds.isNotEmpty)
          'referencedConversationIds': outgoingRefIds,
        'modelEntryId': _selectedModelId,
        'permissionPolicy': _permissionPolicy.wire,
        if (_thinkingLevel != null) 'thinkingLevel': _thinkingLevel!.wire,
        'deliveryMode': deliveryMode,
      });
      unawaited(_requestNotificationPermissionOnce());
    } catch (_) {
      if (!_disposed) {
        _composerTextRevision++;
        _notifyIfAlive(_composerNotifier);
      }
      rethrow;
    } finally {
      _sendingPrompt = false;
      _notifyIfAlive(_composerNotifier);
    }
  }

  static bool _isStoppedProgressStep(String step) {
    final normalized = step.trim().toLowerCase();
    return normalized == 'stopped' ||
        normalized == 'cancelled' ||
        normalized == 'canceled';
  }

  static bool _isActiveSetupProgress(ContainerProgress? progress) {
    if (progress == null) return false;
    final normalized = progress.step.trim().toLowerCase();
    return normalized != 'ready' &&
        normalized != 'error' &&
        !_isStoppedProgressStep(normalized);
  }

  static bool _isCancelledStopReason(String? reason) {
    final normalized = reason?.trim().toLowerCase();
    return normalized == 'cancelled' || normalized == 'canceled';
  }

  static bool _isCleanCancelError(String? error) {
    if (error == null || error.trim().isEmpty) return true;
    final lower = error.toLowerCase();
    return lower.contains('connection closed') ||
        lower.contains('acp connection') ||
        lower.contains('aborted') ||
        lower.contains('cancelled') ||
        lower.contains('canceled');
  }

  SessionRuntimeState _stoppedRuntimeState(SessionRuntimeState state) {
    return SessionRuntimeState(
      conversationId: state.conversationId,
      status: state.containerStatus == 'running' ? 'ready' : 'idle',
      containerStatus: state.containerStatus,
      progress: null,
      modes: state.modes,
      permissionPolicy: state.permissionPolicy,
      thinkingLevel: state.thinkingLevel,
      contextUsage: state.contextUsage,
      notice: null,
      error: null,
    );
  }

  ChatMessage _stoppedMessage(
    ChatMessage m, {
    String? stopReason,
    bool clearError = false,
  }) {
    return ChatMessage(
      id: m.id,
      conversationId: m.conversationId,
      userId: m.userId,
      role: m.role,
      content: m.content,
      attachments: m.attachments,
      thought: m.thought,
      blocks: m.blocks,
      toolCalls: m.toolCalls,
      plan: m.plan,
      permissions: m.permissions,
      trace: m.trace,
      modelEntryId: m.modelEntryId,
      modelDisplayName: m.modelDisplayName,
      stopReason: stopReason ?? m.stopReason ?? 'cancelled',
      error: clearError ? null : m.error,
      isStreaming: false,
      createdAt: m.createdAt,
      parentId: m.parentId,
      selectedChildId: m.selectedChildId,
      versionIndex: m.versionIndex,
      versionCount: m.versionCount,
      siblingIds: m.siblingIds,
    );
  }

  void _setConversationMessageCount(String convId, int count) {
    final idx = _conversations.indexWhere((c) => c.id == convId);
    if (idx < 0 || _conversations[idx].messageCount == count) return;
    final next = List<Conversation>.of(_conversations);
    next[idx] = next[idx].copyWith(messageCount: count);
    _conversations = next;
    _notifyIfAlive(_conversationsNotifier);
  }

  void _setConversationRunning(String convId, bool running) {
    final idx = _conversations.indexWhere((c) => c.id == convId);
    if (idx < 0 || _conversations[idx].isRunning == running) return;
    final next = List<Conversation>.of(_conversations);
    next[idx] = next[idx].copyWith(isRunning: running);
    _conversations = next;
    _notifyIfAlive(_conversationsNotifier);
  }

  bool _clearSetupStateForConversation(String convId) {
    var changed = false;
    _progressClearTimer?.cancel();
    _progressClearTimer = null;
    if (convId == _activeConversationId && _containerProgress != null) {
      _containerProgress = null;
      changed = true;
    }
    final state = _runtimeState;
    if (state != null && state.conversationId == convId) {
      final needsReset = state.progress != null ||
          (state.notice != null && state.notice!.isNotEmpty) ||
          (state.error != null && state.error!.isNotEmpty) ||
          state.status == 'streaming' ||
          state.status == 'error' ||
          state.status == 'starting' ||
          state.status == 'connecting';
      if (needsReset) {
        _runtimeState = _stoppedRuntimeState(state);
        changed = true;
      }
    }
    return changed;
  }

  void cancelTurn() {
    final convId = _activeConversationId;
    if (convId.isEmpty) return;
    _userStoppedConversations.add(convId);
    _userStoppedAcknowledged.remove(convId);
    _clearSetupStateForConversation(convId);
    _flushPendingStreamUpdates(notify: false);
    var messagesChanged = false;
    final nextMessages = List<ChatMessage>.of(_messages);
    for (var i = 0; i < nextMessages.length; i++) {
      final m = nextMessages[i];
      if (m.conversationId == convId && m.isStreaming) {
        nextMessages[i] = _stoppedMessage(
          m,
          stopReason: m.stopReason ?? 'cancelled',
          clearError: true,
        );
        messagesChanged = true;
      }
    }
    if (messagesChanged) {
      _messages = nextMessages;
    }
    _setConversationRunning(convId, false);
    _lastIsStreaming = isStreaming;
    _notifyIfAlive(_runtimeNotifier);
    if (messagesChanged) {
      _notifyIfAlive(_messagesNotifier);
    }
    _sendWs({
      'type': 'cancel_turn',
      'conversationId': convId,
    });
  }

  void resolvePermission(
    String requestId, {
    String? optionId,
    bool cancelled = false,
  }) {
    if (_activeConversationId.isEmpty) return;
    _ws.send({
      'type': 'resolve_permission',
      'conversationId': _activeConversationId,
      'requestId': requestId,
      if (optionId != null) 'optionId': optionId,
      if (cancelled) 'cancelled': true,
    });
  }

  Future<void> togglePinConversation(Conversation conv) async {
    if (_disposed) return;
    final startVersion = _localPolicyVersion[conv.id] ?? 0;
    final updated = await _api.patchConversation(conv.id, pinned: !conv.pinned);
    if (_disposed) return;
    if ((_localPolicyVersion[conv.id] ?? 0) == startVersion &&
        !_inFlightPolicyWrites.containsKey(conv.id)) {
      _upsertConversation(updated);
    } else {
      final idx = _conversations.indexWhere((c) => c.id == conv.id);
      if (idx >= 0) {
        _upsertConversation(
          _conversations[idx].copyWith(
            pinned: updated.pinned,
            updatedAt: updated.updatedAt,
          ),
        );
      }
    }
    _notifyIfAlive(_conversationsNotifier);
  }

  String shareUrlForToken(String token) => _api.shareUrlForToken(token);

  Future<Conversation> updateConversationShare(
    String conversationId, {
    required String mode,
    int? expiresAt,
    bool includeExpiresAt = false,
    bool? oneTime,
  }) async {
    final updated = await _api.updateConversationShare(
      conversationId,
      mode: mode,
      expiresAt: expiresAt,
      includeExpiresAt: includeExpiresAt,
      oneTime: oneTime,
    );
    if (_disposed) return updated;
    _upsertConversation(updated);
    _notifyIfAlive(_conversationsNotifier);
    return updated;
  }

  Future<List<Conversation>> fetchUserSharedLinks() =>
      _api.fetchUserSharedLinks();

  Future<SharedChatPayload> fetchSharedChat(String token) =>
      _api.fetchSharedChat(token);

  void upsertConversationFromExternal(Conversation updated) {
    if (_disposed) return;
    _upsertConversation(updated);
    _notifyIfAlive(_conversationsNotifier);
  }

  Future<void> deleteConversation(String convId) async {
    if (_disposed) return;
    await _api.deleteConversation(convId);
    if (_disposed) return;
    _clearUserStopped(convId);
    if (_draftsByConversation.remove(convId) != null) {
      _persistDraftsNow();
    }
    _conversations = _conversations.where((c) => c.id != convId).toList();
    if (_activeConversationId == convId) {
      if (_conversations.isNotEmpty) {
        await openConversation(_conversations.first.id);
      } else {
        await startNewChat();
      }
    } else {
      _notifyIfAlive(_conversationsNotifier);
    }
  }

  Future<void> endChatSession() async {
    if (_disposed || _activeConversationId.isEmpty) return;
    final updated = await _api.endChatSession(_activeConversationId);
    if (_disposed) return;
    _upsertConversation(updated);
    showToast('Chat container stopped');
    _notifyIfAlive(_conversationsNotifier);
  }

  Future<void> compactActiveConversation() async {
    if (_disposed || _activeConversationId.isEmpty) return;
    final res = await _api.compactConversation(_activeConversationId);
    if (_disposed) return;
    _upsertConversation(res.conversation);
    _contextUsage = res.usage;
    showToast('Context compacted');
    _notifyIfAlive(_conversationsNotifier);
    _notifyIfAlive(_runtimeNotifier);
  }

  Future<bool> regenerateMessage(ChatMessage assistantMsg) async {
    if (_disposed || _activeConversationId.isEmpty) return false;
    final idx = _messages.indexWhere((m) => m.id == assistantMsg.id);
    if (idx <= 0) return false;
    ChatMessage? prevUser;
    for (var i = idx - 1; i >= 0; i--) {
      if (_messages[i].role == 'user') {
        prevUser = _messages[i];
        break;
      }
    }
    if (prevUser == null) return false;
    return editUserMessage(
      prevUser,
      prevUser.content,
      attachments: prevUser.attachments,
    );
  }

  Future<bool> editUserMessage(
    ChatMessage userMsg,
    String newText, {
    List<ChatAttachment>? attachments,
  }) async {
    if (_disposed || _activeConversationId.isEmpty) return false;
    final convId = _activeConversationId;
    final openSeqAtStart = _openSeq;
    final mutationSeqAtStart = _messagesMutationSeq;
    final trimmed = newText.trim();
    final effectiveAttachments = attachments;
    if (trimmed.isEmpty &&
        (effectiveAttachments == null
            ? userMsg.attachments.isEmpty
            : effectiveAttachments.isEmpty)) {
      return false;
    }

    try {
      final res = await _api.editMessage(
        conversationId: convId,
        messageId: userMsg.id,
        content: trimmed,
        attachments: effectiveAttachments,
        modelEntryId: _selectedModelId.isNotEmpty ? _selectedModelId : null,
        permissionPolicy: _permissionPolicy,
        thinkingLevel: _thinkingLevel,
      );
      if (_disposed ||
          openSeqAtStart != _openSeq ||
          _activeConversationId != convId) {
        return false;
      }
      _clearUserStopped(convId);
      if (_messagesMutationSeq == mutationSeqAtStart &&
          res.messages.isNotEmpty) {
        _streamBatcher.clear();
        _messages = res.messages;
        _setConversationMessageCount(convId, res.messages.length);
        _notifyMessagesChanged();
      }
      return true;
    } on EnsembleApiException catch (e) {
      if (!_disposed) {
        if (e.statusCode == 404) {
          showToast(
            'Editing with prompt versions is not supported by this server version.',
          );
        } else if (e.statusCode == 409) {
          showToast('Cannot edit message right now: ${e.message}');
        } else {
          showToast('Failed to edit message: ${e.message}');
        }
      }
      return false;
    } catch (e) {
      if (!_disposed) {
        showToast('Failed to edit message: $e');
      }
      return false;
    }
  }

  Future<bool> switchMessageVersion(String messageId) async {
    if (_disposed || _activeConversationId.isEmpty || messageId.isEmpty) {
      return false;
    }
    if (isStreaming) {
      showToast('Wait for the current response to finish before switching versions.');
      return false;
    }
    final convId = _activeConversationId;
    final openSeqAtStart = _openSeq;
    final mutationSeqAtStart = _messagesMutationSeq;
    try {
      final res = await _api.switchMessageVersion(
        conversationId: convId,
        messageId: messageId,
      );
      if (_disposed ||
          openSeqAtStart != _openSeq ||
          _activeConversationId != convId) {
        return false;
      }
      if (_messagesMutationSeq == mutationSeqAtStart) {
        _flushPendingStreamUpdates(notify: false);
        _streamBatcher.clear();
        _messages = res.messages;
        _setConversationMessageCount(convId, res.messages.length);
        _notifyMessagesChanged();
      }
      if (res.usage != null) {
        _contextUsage = res.usage;
        _notifyIfAlive(_runtimeNotifier);
      }
      return true;
    } on EnsembleApiException catch (e) {
      if (!_disposed) {
        if (e.statusCode == 409) {
          showToast('Cannot switch versions while a response is streaming.');
        } else if (e.statusCode == 404) {
          showToast(
            'Prompt versioning is not supported by this server version.',
          );
        } else {
          showToast('Failed to switch version: ${e.message}');
        }
      }
      return false;
    } catch (e) {
      if (!_disposed) {
        showToast('Failed to switch version: $e');
      }
      return false;
    }
  }

  bool get browserEnabledByAdmin => _authStatus?.browserEnabled ?? true;
  BrowserSessionState? get browserState => _browserState;
  bool get browserPanelOpen => _browserPanelOpen;

  Future<void> _refreshBrowserState(String convId) async {
    try {
      final res = await _api.fetchBrowserState(convId);
      if (_disposed || _activeConversationId != convId) return;
      _browserState = res.state;
      if (!res.enabled) _browserPanelOpen = false;
      _notifyIfAlive(_browserNotifier);
    } catch (_) {
      if (_disposed || _activeConversationId != convId) return;
      _browserState = null;
      _notifyIfAlive(_browserNotifier);
    }
  }

  void openBrowserPanel() {
    if (_activeConversationId.isEmpty || !browserEnabledByAdmin) return;
    _activeArtifactId = null;
    _browserPanelOpen = true;
    _browserState ??= BrowserSessionState.stopped(_activeConversationId);
    _artifactsNotifier.notify();
    _browserNotifier.notify();
    unawaited(_refreshBrowserState(_activeConversationId));
  }

  void closeBrowserPanel() {
    if (!_browserPanelOpen) return;
    _browserPanelOpen = false;
    _browserNotifier.notify();
  }

  void toggleBrowserPanel() {
    if (_browserPanelOpen) {
      closeBrowserPanel();
    } else {
      openBrowserPanel();
    }
  }

  Future<void> startBrowserSession() async {
    final convId = _activeConversationId;
    if (_disposed || convId.isEmpty || !browserEnabledByAdmin) return;
    try {
      final st = await _api.startBrowserSession(convId);
      if (_disposed || _activeConversationId != convId) return;
      _browserState = st;
      _browserNotifier.notify();
    } catch (e) {
      if (!_disposed) {
        showToast('Failed to start browser: $e');
      }
    }
  }

  Future<void> stopBrowserSession() async {
    final convId = _activeConversationId;
    if (_disposed || convId.isEmpty) return;
    try {
      final st = await _api.stopBrowserSession(convId);
      if (_disposed || _activeConversationId != convId) return;
      _browserState = st;
      _browserNotifier.notify();
    } catch (e) {
      if (!_disposed) {
        showToast('Failed to stop browser: $e');
      }
    }
  }

  void openArtifact(ArtifactItem artifact) {
    _upsertArtifact(artifact);
    _activeArtifactId = artifact.id;
    if (_browserPanelOpen) {
      _browserPanelOpen = false;
      _browserNotifier.notify();
    }
    _artifactsNotifier.notify();
  }

  void closeArtifact() {
    _activeArtifactId = null;
    _artifactsNotifier.notify();
  }

  Future<void> refreshArtifact(String artifactId) async {
    if (_activeConversationId.isEmpty) return;
    final fresh =
        await _api.fetchArtifactDetail(_activeConversationId, artifactId);
    _upsertArtifact(fresh);
    _artifactsNotifier.notify();
  }

  String workspaceDownloadUrl(
    String conversationId,
    String path, {
    bool inline = false,
  }) =>
      _api.workspaceDownloadUrl(conversationId, path, inline: inline);

  Future<Uint8List> downloadAuthenticatedBytes(String url) =>
      _api.downloadAuthenticatedBytes(url);

  Future<void> downloadToFile(String url, File target) =>
      _api.downloadToFile(url, target);

  void showToast(String message, {String? conversationId}) {
    _toastTimer?.cancel();
    toastConversationIdNotifier.value =
        (conversationId != null && conversationId.isNotEmpty)
            ? conversationId
            : null;
    toastNotifier.value = message;
    _toastTimer = Timer(const Duration(seconds: 3), () {
      toastNotifier.value = null;
      toastConversationIdNotifier.value = null;
    });
  }

  void dismissToast() {
    _toastTimer?.cancel();
    _toastTimer = null;
    toastNotifier.value = null;
    toastConversationIdNotifier.value = null;
  }

  void _handleWsConnected(bool isReconnect) {
    unawaited(_deviceControlImpl?.onWsConnected(isReconnect));
    if (isReconnect) {
      // A new socket has no subscriptions; keep hearing about running chats.
      for (final c in _conversations) {
        if (c.isRunning &&
            c.id != _activeConversationId &&
            _subscribedConversationIds.contains(c.id)) {
          _ws.send({'type': 'subscribe', 'conversationId': c.id});
        }
      }
    }
    if (_activeConversationId.isNotEmpty) {
      final lastKnownLeafId = _messages.isNotEmpty ? _messages.last.id : null;
      _ws.send({
        'type': 'subscribe',
        'conversationId': _activeConversationId,
        if (isReconnect) 'lastKnownLeafId': lastKnownLeafId,
      });
    }
    // Sync on reconnect (or if workspace hasn't loaded yet) so missed events
    // while disconnected are reconciled without redundant initial fetches.
    if (isReconnect || _conversations.isEmpty) {
      unawaited(syncFromBackground(quiet: true));
    }
  }

  Future<void> _syncConversationQuietly(String convId) async {
    if (_disposed || convId.isEmpty || _activeConversationId != convId) return;
    final syncVersion = _localPolicyVersion[convId] ?? 0;
    final syncHadInFlight = _inFlightPolicyWrites.containsKey(convId);
    try {
      final detail = await _api.fetchConversationDetail(convId);
      if (_disposed || _activeConversationId != convId) return;
      _flushPendingStreamUpdates(notify: false);

      final userStopped = _userStoppedConversations.contains(convId);
      final incomingMessages = userStopped
          ? detail.messages
              .asMap()
              .entries
              .map((entry) {
                final m = entry.value;
                final isTail = entry.key == detail.messages.length - 1;
                if (m.isStreaming ||
                    _isCancelledStopReason(m.stopReason) ||
                    (m.error != null &&
                        m.error!.isNotEmpty &&
                        (isTail || _isCleanCancelError(m.error)))) {
                  return _stoppedMessage(
                    m,
                    stopReason: m.stopReason ?? 'cancelled',
                    clearError: true,
                  );
                }
                return m;
              })
              .toList()
          : detail.messages;
      final mergedMessages =
          mergeMessagesWithLive(_messages, incomingMessages, convId);
      final messagesChanged = !_listsIdenticalOrEqual(_messages, mergedMessages);
      if (messagesChanged) {
        _messages = mergedMessages;
        _notifyMessagesChanged();
      }

      final prevArtById = {for (final a in _artifacts) a.id: a};
      final mergedArtifacts = detail.artifacts
          .map((a) {
            final prev = prevArtById[a.id];
            return (prev != null && prev == a) ? prev : a;
          })
          .toList();
      if (!_listsIdenticalOrEqual(_artifacts, mergedArtifacts)) {
        _artifacts = mergedArtifacts;
        _notifyIfAlive(_artifactsNotifier);
      }

      var runtimeChanged = false;
      final incomingRuntimeState =
          (userStopped && detail.runtimeState != null)
              ? _stoppedRuntimeState(detail.runtimeState!)
              : detail.runtimeState;
      if (_runtimeState != incomingRuntimeState) {
        _runtimeState = incomingRuntimeState;
        runtimeChanged = true;
      }
      if (userStopped && _containerProgress != null) {
        _progressClearTimer?.cancel();
        _progressClearTimer = null;
        _containerProgress = null;
        runtimeChanged = true;
      }
      if (detail.contextUsage != null && _contextUsage != detail.contextUsage) {
        _contextUsage = detail.contextUsage;
        runtimeChanged = true;
      }
      final canApplyPolicy =
          (_localPolicyVersion[convId] ?? 0) == syncVersion &&
          !syncHadInFlight &&
          !_inFlightPolicyWrites.containsKey(convId);
      final prevConv = activeConversation;
      final nextConv = canApplyPolicy
          ? detail.conversation
          : detail.conversation.copyWith(
              permissionPolicy:
                  prevConv?.permissionPolicy ?? _permissionPolicy,
            );
      if (prevConv != nextConv) {
        _upsertConversation(nextConv);
        _notifyIfAlive(_conversationsNotifier);
      }
      if (canApplyPolicy) {
        _confirmedPermissionPolicy = detail.conversation.permissionPolicy;
        if (_permissionPolicy != detail.conversation.permissionPolicy) {
          _permissionPolicy = detail.conversation.permissionPolicy;
          runtimeChanged = true;
        }
      }
      if (runtimeChanged) {
        _lastIsStreaming = isStreaming;
        _notifyIfAlive(_runtimeNotifier);
      }
    } catch (_) {}
  }

  void _flushPendingStreamUpdates({bool notify = true}) {
    final updated = _streamBatcher.applyTo(_messages);
    if (updated != null) {
      _messages = updated;
      if (notify) {
        _notifyMessagesChanged();
      } else {
        _syncStreamingFlag();
      }
    }
  }

  void _updateMessageAt(
    String messageId,
    ChatMessage Function(ChatMessage current) transform,
  ) {
    if (_messages.isEmpty) return;
    final idx = _messages.last.id == messageId
        ? _messages.length - 1
        : _messages.indexWhere((m) => m.id == messageId);
    if (idx < 0) return;
    final current = _messages[idx];
    final updated = transform(current);
    if (identical(updated, current)) return;
    final next = List<ChatMessage>.of(_messages);
    next[idx] = updated;
    _messages = next;
  }

  @visibleForTesting
  void setSessionForTest({
    required UserPublic user,
    String activeConversationId = '',
    List<ChatMessage> messages = const [],
  }) {
    _user = user;
    _initialized = true;
    _activeConversationId = activeConversationId;
    _confirmedPermissionPolicy = activeConversation?.permissionPolicy;
    _messages = messages;
    _initialLoadCompleted = true;
    _authNotifier.notify();
    _conversationsNotifier.notify();
    _notifyMessagesChanged();
  }

  @visibleForTesting
  void handleWsMessageForTest(Map<String, dynamic> msg) => _handleWsMessage(msg);

  void _handleWsMessage(Map<String, dynamic> msg) {
    final type = msg['type']?.toString();
    switch (type) {
      case 'conversation_updated':
        final conv =
            Conversation.fromJson(msg['conversation'] as Map<String, dynamic>);
        final canApplyPolicy = !_inFlightPolicyWrites.containsKey(conv.id);
        final existing =
            _conversations.where((c) => c.id == conv.id).firstOrNull;
        final nextConv = canApplyPolicy
            ? conv
            : conv.copyWith(
                permissionPolicy: existing?.permissionPolicy ??
                    (conv.id == _activeConversationId
                        ? (_confirmedPermissionPolicy ?? _permissionPolicy)
                        : conv.permissionPolicy),
              );
        if (canApplyPolicy && conv.id == _activeConversationId) {
          _confirmedPermissionPolicy = conv.permissionPolicy;
          if (_permissionPolicy != conv.permissionPolicy) {
            _permissionPolicy = conv.permissionPolicy;
            _notifyIfAlive(_runtimeNotifier);
          }
        }
        final userStopped = _userStoppedConversations.contains(conv.id);
        final effectiveConv = (userStopped && nextConv.isRunning)
            ? nextConv.copyWith(isRunning: false)
            : nextConv;
        _upsertConversation(
          effectiveConv,
          allowClearRunning: userStopped,
        );
        _notifyIfAlive(_conversationsNotifier);
        return;

      case 'conversation_running':
        final convId = msg['conversationId']?.toString() ?? '';
        final running = msg['running'] as bool? ?? false;
        if (running) {
          if (_userStoppedAcknowledged.contains(convId)) {
            _clearUserStopped(convId);
          } else if (_userStoppedConversations.contains(convId)) {
            return;
          }
        } else if (_userStoppedConversations.contains(convId)) {
          _userStoppedAcknowledged.add(convId);
        }
        if (!running &&
            convId == _activeConversationId &&
            _containerProgress != null &&
            _containerProgress!.step != 'ready') {
          _progressClearTimer?.cancel();
          _progressClearTimer = null;
          _containerProgress = null;
          _notifyIfAlive(_runtimeNotifier);
        }
        final idx = _conversations.indexWhere((c) => c.id == convId);
        if (idx < 0 && convId.isNotEmpty) {
          unawaited(syncFromBackground(quiet: true));
        } else if (idx >= 0 && _conversations[idx].isRunning != running) {
          final next = List<Conversation>.of(_conversations);
          next[idx] = next[idx].copyWith(isRunning: running);
          _conversations = next;
          _conversationsNotifier.notify();
        }
        return;

      case 'messages_replaced':
        final convId = msg['conversationId']?.toString() ?? '';
        if (convId != _activeConversationId) return;
        _messagesMutationSeq++;
        _flushPendingStreamUpdates(notify: false);
        _streamBatcher.clear();
        final raw = msg['messages'];
        final nextMessages = raw is List
            ? raw
                .whereType<Map<String, dynamic>>()
                .map(ChatMessage.fromJson)
                .toList()
            : const <ChatMessage>[];
        _messages = nextMessages;
        _setConversationMessageCount(convId, nextMessages.length);
        _notifyMessagesChanged();
        return;

      case 'message_snapshot':
        var incoming =
            ChatMessage.fromJson(msg['message'] as Map<String, dynamic>);
        if (incoming.conversationId != _activeConversationId) {
          for (final p in incoming.permissions) {
            _notifyPermission(incoming.conversationId, p);
          }
          return;
        }
        _messagesMutationSeq++;
        _flushPendingStreamUpdates(notify: false);
        final replace = msg['replace'] as bool? ?? false;
        final idx = _messages.indexWhere((m) => m.id == incoming.id);
        if (incoming.role == 'user' && idx < 0 && _initialLoadCompleted) {
          _clearUserStopped(incoming.conversationId);
        }
        if (_userStoppedConversations.contains(incoming.conversationId)) {
          final existingMsg = idx >= 0 ? _messages[idx] : null;
          final isLatestOrNew = idx < 0 ||
              idx == _messages.length - 1 ||
              (existingMsg?.isStreaming ?? false);
          if (incoming.isStreaming ||
              _isCancelledStopReason(incoming.stopReason) ||
              (incoming.error != null &&
                  incoming.error!.isNotEmpty &&
                  (isLatestOrNew || _isCleanCancelError(incoming.error)))) {
            incoming = _stoppedMessage(
              incoming,
              stopReason: incoming.stopReason ?? 'cancelled',
              clearError: true,
            );
          }
        }
        if (idx < 0) {
          if (_initialLoadCompleted) {
            _newMessageIds.add(incoming.id);
          }
          _messages = [..._messages, incoming];
        } else {
          final existing = _messages[idx];
          if (!replace &&
              existing.isStreaming &&
              incoming.isStreaming &&
              existing.completenessScore > incoming.completenessScore) {
            return;
          }
          final next = List<ChatMessage>.of(_messages);
          next[idx] = incoming;
          _messages = next;
        }
        _notifyMessagesChanged();
        return;

      case 'container_progress':
        final convId = msg['conversationId']?.toString();
        if (convId != _activeConversationId) return;
        if (convId != null && _userStoppedConversations.contains(convId)) {
          return;
        }
        _progressClearTimer?.cancel();
        final progress =
            ContainerProgress.fromJson(msg['progress'] as Map<String, dynamic>);
        if (_isStoppedProgressStep(progress.step)) {
          _containerProgress = null;
          _runtimeNotifier.notify();
          return;
        }
        _containerProgress = progress;
        if (progress.step == 'ready') {
          _progressClearTimer = Timer(const Duration(milliseconds: 1100), () {
            if (_containerProgress?.step == 'ready') {
              _containerProgress = null;
              _runtimeNotifier.notify();
            }
          });
        }
        _runtimeNotifier.notify();
        return;

      case 'context_usage':
        if (msg['conversationId']?.toString() == _activeConversationId) {
          _contextUsage = ConversationContextUsage.fromJson(
              msg['usage'] as Map<String, dynamic>);
          _runtimeNotifier.notify();
        }
        return;

      case 'queue_updated':
        if (msg['conversationId']?.toString() == _activeConversationId) {
          final raw = msg['queue'];
          _queuedPrompts = raw is List
              ? raw
                  .whereType<Map<String, dynamic>>()
                  .map(QueuedPromptItem.fromJson)
                  .toList()
              : [];
          _runtimeNotifier.notify();
        }
        return;

      case 'session_state':
        final rawState =
            SessionRuntimeState.fromJson(msg['state'] as Map<String, dynamic>);
        if (rawState.conversationId != _activeConversationId) return;
        final userStopped =
            _userStoppedConversations.contains(rawState.conversationId);
        final state = userStopped ? _stoppedRuntimeState(rawState) : rawState;
        _runtimeState = state;
        if (state.permissionPolicy != null &&
            !_inFlightPolicyWrites.containsKey(state.conversationId)) {
          _permissionPolicy = state.permissionPolicy!;
          _confirmedPermissionPolicy = state.permissionPolicy!;
        }
        if (userStopped) {
          _progressClearTimer?.cancel();
          _progressClearTimer = null;
          _containerProgress = null;
        } else if (_isActiveSetupProgress(state.progress)) {
          _containerProgress = state.progress;
        } else if (_isStoppedProgressStep(state.progress?.step ?? '') ||
            state.status == 'ready' ||
            state.status == 'streaming' ||
            state.status == 'idle' ||
            state.status == 'cancelled' ||
            state.status == 'canceled' ||
            state.status == 'stopped') {
          if (_containerProgress != null && _containerProgress!.step != 'ready') {
            _progressClearTimer?.cancel();
            _progressClearTimer = null;
            _containerProgress = null;
          }
        }
        _lastIsStreaming = isStreaming;
        _runtimeNotifier.notify();
        return;

      case 'message_created':
        var incoming =
            ChatMessage.fromJson(msg['message'] as Map<String, dynamic>);
        if (incoming.conversationId != _activeConversationId) return;
        _messagesMutationSeq++;
        final isNewMessage = !_messages.any((m) => m.id == incoming.id);
        if (incoming.role == 'user' && isNewMessage) {
          _clearUserStopped(incoming.conversationId);
        }
        if (_userStoppedConversations.contains(incoming.conversationId) &&
            (incoming.isStreaming ||
                _isCancelledStopReason(incoming.stopReason) ||
                (incoming.error != null && incoming.error!.isNotEmpty))) {
          incoming = _stoppedMessage(
            incoming,
            stopReason: incoming.stopReason ?? 'cancelled',
            clearError: true,
          );
        }
        if (!_messages.any((m) => m.id == incoming.id)) {
          if (_initialLoadCompleted) {
            _newMessageIds.add(incoming.id);
          }
          _messages = [..._messages, incoming];
          _notifyMessagesChanged();
        }
        return;

      case 'artifact_updated':
        if (msg['conversationId']?.toString() != _activeConversationId) return;
        _flushPendingStreamUpdates(notify: false);
        final art =
            ArtifactItem.fromJson(msg['artifact'] as Map<String, dynamic>);
        _upsertArtifact(art);
        final msgId = msg['messageId']?.toString();
        if (msgId != null && msgId.isNotEmpty) {
          var updatedMessage = false;
          _updateMessageAt(msgId, (m) {
            if (m.blocks.any((b) => b.type == 'artifact' && b.artifactId == art.id)) {
              return m;
            }
            updatedMessage = true;
            return m.copyWith(blocks: [
              ...m.blocks,
              MessageBlock(
                id: 'blk_art_${art.id}',
                type: 'artifact',
                artifactId: art.id,
              ),
            ]);
          });
          if (updatedMessage) _notifyMessagesChanged();
        }
        if (msg['focus'] == true) {
          _activeArtifactId = art.id;
          if (_browserPanelOpen) {
            _browserPanelOpen = false;
            _browserNotifier.notify();
          }
        }
        _artifactsNotifier.notify();
        return;

      case 'browser_state':
        if (msg['conversationId']?.toString() != _activeConversationId) return;
        final rawSt = msg['state'];
        if (rawSt is Map<String, dynamic>) {
          _browserState = BrowserSessionState.fromJson(rawSt);
          if (msg['openHint'] == true && browserEnabledByAdmin) {
            _activeArtifactId = null;
            _browserPanelOpen = true;
            _artifactsNotifier.notify();
          }
          _browserNotifier.notify();
        }
        return;

      case 'turn_delta':
        final convId = msg['conversationId']?.toString() ?? '';
        if (convId != _activeConversationId) return;
        if (_userStoppedConversations.contains(convId)) return;
        final messageId = msg['messageId']?.toString() ?? '';
        final deltaType = msg['deltaType']?.toString() ?? 'text';
        final delta = msg['delta']?.toString() ?? '';
        _streamBatcher.enqueueTextDelta(
          messageId: messageId,
          deltaType: deltaType,
          delta: delta,
          onFlush: _flushPendingStreamUpdates,
        );
        return;

      case 'tool_call_update':
        final convId = msg['conversationId']?.toString() ?? '';
        if (convId != _activeConversationId) return;
        if (_userStoppedConversations.contains(convId)) return;
        final messageId = msg['messageId']?.toString() ?? '';
        final toolCall =
            ToolCallItem.fromJson(msg['toolCall'] as Map<String, dynamic>);
        _streamBatcher.enqueueToolCallUpdate(
          messageId: messageId,
          toolCall: toolCall,
          onFlush: _flushPendingStreamUpdates,
        );
        return;

      case 'plan_update':
        if (msg['conversationId']?.toString() != _activeConversationId) return;
        _flushPendingStreamUpdates(notify: false);
        final messageId = msg['messageId']?.toString() ?? '';
        final rawPlan = msg['plan'] as List? ?? const [];
        final plan = rawPlan
            .whereType<Map<String, dynamic>>()
            .map(PlanEntryItem.fromJson)
            .toList();
        _updateMessageAt(messageId, (m) => m.copyWith(plan: plan));
        _notifyMessagesChanged();
        return;

      case 'permission_request':
        final convId = msg['conversationId']?.toString() ?? '';
        final perm = PermissionRequestItem.fromJson(
            msg['permission'] as Map<String, dynamic>);
        _notifyPermission(convId, perm);
        if (convId != _activeConversationId) return;
        _flushPendingStreamUpdates(notify: false);
        final messageId = msg['messageId']?.toString() ?? '';
        _updateMessageAt(
          messageId,
          (m) => m.copyWith(permissions: [
            ...m.permissions.where((p) => p.requestId != perm.requestId),
            perm,
          ]),
        );
        _notifyMessagesChanged();
        return;

      case 'permission_resolved':
        unawaited(_notifications.cancel(
          msg['conversationId']?.toString() ?? '',
          ChatNotificationKind.permissionNeeded,
        ));
        if (msg['conversationId']?.toString() != _activeConversationId) return;
        _flushPendingStreamUpdates(notify: false);
        final messageId = msg['messageId']?.toString() ?? '';
        final requestId = msg['requestId']?.toString() ?? '';
        final status = msg['status']?.toString() ?? 'resolved';
        final selectedOptionId = msg['selectedOptionId']?.toString();
        _updateMessageAt(messageId, (m) {
          return m.copyWith(
            permissions: m.permissions
                .map((p) => p.requestId == requestId
                    ? p.copyWith(
                        status: status, selectedOptionId: selectedOptionId)
                    : p)
                .toList(),
          );
        });
        _notifyMessagesChanged();
        return;

      case 'acp_trace':
        final convId = msg['conversationId']?.toString() ?? '';
        if (convId != _activeConversationId) return;
        if (_userStoppedConversations.contains(convId)) return;
        final messageId = msg['messageId']?.toString() ?? '';
        final entry =
            AcpTraceEntry.fromJson(msg['entry'] as Map<String, dynamic>);
        _streamBatcher.enqueueTraceEntry(
          messageId: messageId,
          entry: entry,
          onFlush: _flushPendingStreamUpdates,
        );
        return;

      case 'turn_complete':
        final convId = msg['conversationId']?.toString() ?? '';
        final stopReason = msg['stopReason']?.toString();
        final isCancelled = _isCancelledStopReason(stopReason);
        final isOtherChat = convId != _activeConversationId;
        unawaited(_notifications.cancel(
          convId,
          ChatNotificationKind.permissionNeeded,
        ));
        if (!isCancelled && !_userStoppedConversations.contains(convId)) {
          unawaited(_notifyChat(
            (msg['error']?.toString() ?? '').isNotEmpty
                ? ChatNotificationKind.turnError
                : ChatNotificationKind.responseReady,
            convId,
          ));
        }
        if (isOtherChat) return;
        _flushPendingStreamUpdates(notify: false);
        final messageId = msg['messageId']?.toString() ?? '';
        final rawError = msg['error']?.toString();
        final userStopped = _userStoppedConversations.contains(convId);
        final suppressError =
            userStopped || (isCancelled && _isCleanCancelError(rawError));
        if (userStopped || isCancelled) {
          final runtimeChanged = _clearSetupStateForConversation(convId);
          _setConversationRunning(convId, false);
          if (runtimeChanged) {
            _lastIsStreaming = isStreaming;
            _notifyIfAlive(_runtimeNotifier);
          }
        } else if (_containerProgress != null &&
            _containerProgress!.step != 'ready') {
          _progressClearTimer?.cancel();
          _progressClearTimer = null;
          _containerProgress = null;
          _notifyIfAlive(_runtimeNotifier);
        }
        if (messageId.isEmpty) {
          if (userStopped || isCancelled) {
            var changed = false;
            final next = List<ChatMessage>.of(_messages);
            for (var i = 0; i < next.length; i++) {
              if (next[i].conversationId == convId && next[i].isStreaming) {
                next[i] = _stoppedMessage(
                  next[i],
                  stopReason: stopReason ?? 'cancelled',
                  clearError: true,
                );
                changed = true;
              }
            }
            if (changed) _messages = next;
          }
        } else {
          _updateMessageAt(
            messageId,
            (m) => suppressError
                ? _stoppedMessage(
                    m,
                    stopReason: stopReason ?? m.stopReason ?? 'cancelled',
                    clearError: true,
                  )
                : m.copyWith(
                    isStreaming: false,
                    stopReason: stopReason,
                    error: rawError ?? m.error,
                  ),
          );
        }
        _notifyMessagesChanged();
        return;

      case 'error':
        final convId = msg['conversationId']?.toString() ?? _activeConversationId;
        if (_userStoppedConversations.contains(convId) &&
            convId == _activeConversationId) {
          if (_clearSetupStateForConversation(convId)) {
            _lastIsStreaming = isStreaming;
            _notifyIfAlive(_runtimeNotifier);
          }
        }
        return;

      case 'device_registered':
      case 'device_register_rejected':
      case 'device_tool_call':
      case 'device_tool_cancel':
      case 'device_state':
        _deviceControlImpl?.handleWsMessage(msg);
        return;
    }
  }

  String? _lastOverlaySyncKey;

  void _syncAndroidForegroundLifecycle() {
    if (!Platform.isAndroid &&
        identical(_androidDeviceHost, AndroidDeviceHost.instance)) {
      return;
    }
    final attached = deviceControl.attachedConversationIds.isNotEmpty;
    final anyAttachedRunning = attached &&
        deviceControl.attachedConversationIds.any((id) {
          for (final c in _conversations) {
            if (c.id == id && c.isRunning) return true;
          }
          return false;
        });
    final working =
        attached && (anyAttachedRunning || deviceControl.currentActivity != null);
    final overlayKey =
        '${deviceControl.settings.showAgentCursor}:${deviceControl.settings.showWorkingBorder}:$working';
    if (overlayKey != _lastOverlaySyncKey) {
      _lastOverlaySyncKey = overlayKey;
      unawaited(
        _androidDeviceHost.setVisualOverlayState(
          showCursor: deviceControl.settings.showAgentCursor,
          showBorder: deviceControl.settings.showWorkingBorder,
          working: working,
        ),
      );
    }
    if (!attached) {
      if (_androidForegroundRunning) {
        _androidForegroundRunning = false;
        unawaited(_androidDeviceHost.stopForeground());
      }
      return;
    }

    if (!_androidForegroundRunning) {
      _androidForegroundRunning = true;
      final activity = deviceControl.currentActivity;
      final status = activity != null
          ? '${activity.tool}: ${activity.summary}'
          : 'Remote control active';
      unawaited(_androidDeviceHost.startForeground(status: status));
    }
  }

  void _upsertConversation(
    Conversation conv, {
    bool allowClearRunning = false,
  }) {
    final idx = _conversations.indexWhere((c) => c.id == conv.id);
    final next = [..._conversations];
    if (idx >= 0) {
      next[idx] = allowClearRunning
          ? conv
          : conv.copyWith(isRunning: conv.isRunning || next[idx].isRunning);
    } else {
      next.insert(0, conv);
    }
    next.sort((a, b) {
      final pinCmp = (b.pinned ? 1 : 0).compareTo(a.pinned ? 1 : 0);
      if (pinCmp != 0) return pinCmp;
      return b.updatedAt.compareTo(a.updatedAt);
    });
    _conversations = next;
  }

  void _upsertArtifact(ArtifactItem art) {
    final idx = _artifacts.indexWhere((a) => a.id == art.id);
    if (idx >= 0) {
      final next = [..._artifacts];
      next[idx] = art;
      _artifacts = next;
    } else {
      _artifacts = [art, ..._artifacts];
    }
  }

  @visibleForTesting
  static List<ChatMessage> mergeMessagesWithLive(
    List<ChatMessage> prev,
    List<ChatMessage> incoming,
    String conversationId,
  ) {
    final prevMap = <String, ChatMessage>{};
    for (final m in prev) {
      if (m.conversationId == conversationId) prevMap[m.id] = m;
    }
    final merged = incoming.map((m) {
      final existing = prevMap[m.id];
      if (existing != null) {
        if (existing == m) {
          return existing;
        }
        if (existing.isStreaming &&
            m.isStreaming &&
            existing.completenessScore > m.completenessScore) {
          return existing;
        }
      }
      return m;
    }).toList();
    final seen = merged.map((m) => m.id).toSet();
    for (final m in prev) {
      if (m.conversationId == conversationId &&
          m.isStreaming &&
          !seen.contains(m.id)) {
        merged.add(m);
      }
    }
    return merged;
  }

  @override
  void dispose() {
    _disposed = true;
    _flushDraftsNow();
    _streamBatcher.clear();
    _progressClearTimer?.cancel();
    _toastTimer?.cancel();
    _syncTimer?.cancel();
    _draftSaveTimer?.cancel();
    _updater.dispose();
    _deviceControl.removeListener(_syncAndroidForegroundLifecycle);
    _androidDeviceHost.unbindController();
    if (_androidForegroundRunning) {
      _androidForegroundRunning = false;
      unawaited(_androidDeviceHost.stopForeground());
    }
    if (_ownsDeviceControl) {
      _deviceControl.dispose();
    }
    if (_dictationRecorder != null) {
      unawaited(_dictationRecorder!.dispose().catchError((_) {}));
    }
    unawaited(stopLiveVoiceCall());
    if (AppLogger.instance.remoteSink == _logReporter.add) {
      AppLogger.instance.remoteSink = null;
    }
    _logReporter.dispose();
    _ws.dispose();
    _api.close();
    _authNotifier.dispose();
    _assistantNotifier.dispose();
    _conversationsNotifier.dispose();
    _messagesNotifier.dispose();
    _artifactsNotifier.dispose();
    _browserNotifier.dispose();
    _runtimeNotifier.dispose();
    _composerNotifier.dispose();
    darkModeNotifier.dispose();
    sidebarWidthNotifier.dispose();
    artifactWidthPctNotifier.dispose();
    liveVoiceNotifier.dispose();
    toastNotifier.dispose();
    toastConversationIdNotifier.dispose();
    super.dispose();
  }
}
