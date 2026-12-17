import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';
import 'package:record/record.dart';
import '../models/ensemble_types.dart';
import '../services/ensemble_api_client.dart';
import '../services/ensemble_ws_client.dart';
import '../services/storage_service.dart';

class AppController extends ChangeNotifier {
  AppController({
    required StorageService storage,
    EnsembleApiClient? apiClient,
  })  : _storage = storage,
        _api = apiClient ??
            EnsembleApiClient(
              baseUrl: storage.getServerUrl() ?? '',
              onCookieChanged: storage.setSessionCookie,
            ) {
    _ws = EnsembleWsClient(
      onMessage: _handleWsMessage,
      onConnected: _handleWsConnected,
      onConnectionChanged: (connected) {
        _wsConnected = connected;
        notifyListeners();
      },
    );
    if (_storage.hasDarkModePreference()) {
      _setDarkModeValue(_storage.getDarkMode());
    } else if (!Platform.isLinux) {
      _setDarkModeValue(
        PlatformDispatcher.instance.platformBrightness == Brightness.dark,
      );
    } else {
      _setDarkModeValue(true);
    }
    _sidebarWidth = _storage.getSidebarWidth().clamp(200.0, 420.0);
    _artifactWidthPct = _storage.getArtifactWidthPct().clamp(24.0, 78.0);
    _models = _storage.getCachedModels();
    _selectedModelId = _storage.getSelectedModelId() ?? '';
  }

  static const MethodChannel _assistantChannel =
      MethodChannel('dev.ensemble.ensemble_client/assistant');
  static const MethodChannel _audioChannel =
      MethodChannel('dev.ensemble.ensemble_client/audio');
  static const MethodChannel _windowChannel =
      MethodChannel('dev.ensemble.ensemble_client/window');

  final StorageService _storage;
  final EnsembleApiClient _api;
  late final EnsembleWsClient _ws;
  final AudioRecorder _dictationRecorder = AudioRecorder();

  bool _initialized = false;
  bool _loadingAuth = false;
  String? _connectionError;
  UserPublic? _user;
  AuthStatusResponse? _authStatus;
  final ValueNotifier<bool> darkModeNotifier = ValueNotifier<bool>(true);
  bool _wsConnected = false;

  double _sidebarWidth = 260.0;
  double _artifactWidthPct = 48.0;

  List<UserModelOption> _models = [];
  List<Project> _projects = [];
  List<Conversation> _conversations = [];
  String _activeConversationId = '';
  List<ChatMessage> _messages = [];
  List<ArtifactItem> _artifacts = [];
  String? _activeArtifactId;
  SessionRuntimeState? _runtimeState;
  ContainerProgress? _containerProgress;
  ConversationContextUsage? _contextUsage;
  List<QueuedPromptItem> _queuedPrompts = [];

  String _selectedModelId = '';
  ThinkingLevel? _thinkingLevel;
  PermissionPolicy _permissionPolicy = PermissionPolicy.ask;

  String _composerInput = '';
  Map<String, String> _draftsByConversation = {};
  String _newChatDraft = '';
  List<PendingComposerAttachment> _pendingAttachments = [];

  Timer? _progressClearTimer;
  int _openSeq = 0;
  bool _creatingNewChat = false;
  String? _toastMessage;
  Timer? _toastTimer;
  Timer? _syncTimer;

  // Assistant handoff deduplication & animation trigger
  int _assistantLaunchNonce = 0;
  bool _assistantOpening = false;
  bool _handlingAssistant = false;
  final Set<String> _handledAssistantRequestIds = <String>{};

  // Voice dictation state
  bool _isRecordingVoice = false;
  bool _transcribingVoice = false;
  String? _dictationPath;

  // Live Voice Call state
  int _liveCallSeq = 0;
  LiveVoiceState? _liveVoiceState;
  WebSocket? _liveWs;
  AudioRecorder? _liveRecorder;
  StreamSubscription<Uint8List>? _liveMicSub;
  DateTime? _liveEchoTailUntil;
  bool _livePlaybackInitialized = false;

  // Getters
  EnsembleApiClient get apiClient => _api;
  bool get initialized => _initialized;
  bool get isRecordingVoice => _isRecordingVoice;
  bool get transcribingVoice => _transcribingVoice;
  LiveVoiceState? get liveVoiceState => _liveVoiceState;
  bool get isLiveCallActive =>
      _liveVoiceState != null &&
      _liveVoiceState!.status != 'closed' &&
      _liveVoiceState!.status != 'error';
  bool get loadingAuth => _loadingAuth;
  String? get connectionError => _connectionError;
  String get serverUrl => _api.baseUrl;
  UserPublic? get user => _user;
  AuthStatusResponse? get authStatus => _authStatus;
  bool get darkMode => darkModeNotifier.value;

  void _setDarkModeValue(bool next) {
    if (darkModeNotifier.value != next) {
      darkModeNotifier.value = next;
    }
  }
  bool get wsConnected => _wsConnected;
  bool get chatSharingEnabled => _authStatus?.chatSharingEnabled ?? true;
  bool get allowPublicChatSharing => _authStatus?.allowPublicChatSharing ?? true;
  double get sidebarWidth => _sidebarWidth;
  double get artifactWidthPct => _artifactWidthPct;

  List<UserModelOption> get models => _models;
  List<Project> get projects => _projects;
  List<Conversation> get conversations => _conversations;
  String get activeConversationId => _activeConversationId;
  List<ChatMessage> get messages => _messages;
  List<ArtifactItem> get artifacts => _artifacts;
  String? get activeArtifactId => _activeArtifactId;
  SessionRuntimeState? get runtimeState => _runtimeState;
  ContainerProgress? get containerProgress => _containerProgress;
  ConversationContextUsage? get contextUsage => _contextUsage;
  List<QueuedPromptItem> get queuedPrompts => _queuedPrompts;

  String get selectedModelId => _selectedModelId;
  ThinkingLevel? get thinkingLevel => _thinkingLevel;
  PermissionPolicy get permissionPolicy => _permissionPolicy;

  String get composerInput => _composerInput;
  Map<String, String> get draftsByConversation => _draftsByConversation;
  String get newChatDraft => _newChatDraft;
  List<PendingComposerAttachment> get pendingAttachments => _pendingAttachments;
  String? get toastMessage => _toastMessage;
  int get assistantLaunchNonce => _assistantLaunchNonce;
  bool get assistantOpening => _assistantOpening;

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
    _setupAssistantChannel();
    unawaited(_setupWindowThemeChannel());
    final savedUrl = _storage.getServerUrl() ?? '';
    final savedCookie = await _storage.getSessionCookie();
    if (savedUrl.isNotEmpty) {
      _api.configure(baseUrl: savedUrl, sessionCookie: savedCookie);
      await checkServerAndSession();
    }
    _initialized = true;
    notifyListeners();
    await _checkPendingAssistantLaunch();
  }

  void _setupAssistantChannel() {
    if (!Platform.isAndroid) return;
    _assistantChannel.setMethodCallHandler((call) async {
      if (call.method == 'onAssistantPrompt') {
        final args = call.arguments;
        if (args is Map) {
          await handleAssistantSubmission(
            requestId: args['requestId']?.toString(),
            prompt: args['prompt']?.toString() ?? '',
            modelId: args['modelId']?.toString(),
            screenshotPath: args['screenshotPath']?.toString(),
          );
        }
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
            notifyListeners();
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
          notifyListeners();
        }
      }
      return null;
    });

    if (!_storage.hasDarkModePreference()) {
      try {
        final sysDark =
            await _windowChannel.invokeMethod<bool>('getSystemDarkMode');
        if (sysDark != null && sysDark != darkMode) {
          _setDarkModeValue(sysDark);
          notifyListeners();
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
        'models': _models.map((m) => m.toCompactJson()).toList(),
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
    notifyListeners();

    try {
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
        notifyListeners();
        return;
      }

      await _ws.ensureConnected(timeout: const Duration(seconds: 6));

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
        _permissionPolicy = clampPermissionPolicy(
          model?.userPermissionPolicy ??
              model?.defaultPermissionPolicy ??
              _permissionPolicy,
          model?.maxPermissionPolicy ?? PermissionPolicy.autoAll,
        );
      }

      // Reset to a fresh blank draft conversation so there is no stale attachment/state
      _newChatDraft = '';
      await startNewChat();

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
        }
      }

      await sendPrompt(trimmed);
    } catch (e) {
      debugPrint('Assistant submission error: $e');
      showToast('Failed to send assistant request: $e');
    } finally {
      _handlingAssistant = false;
      Future.delayed(const Duration(milliseconds: 520), () {
        _assistantOpening = false;
        notifyListeners();
      });
    }
  }

  Future<bool> checkServerAndSession([String? newServerUrl]) async {
    _loadingAuth = true;
    _connectionError = null;
    notifyListeners();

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
        _ws.disconnect();
        await _storage.setAssistantConfigured(false);
        await _syncAssistantStateToNative();
      }
      return true;
    } catch (e) {
      _connectionError = e.toString();
      return false;
    } finally {
      _loadingAuth = false;
      notifyListeners();
    }
  }

  Future<void> login({
    required String serverUrl,
    required String identifier,
    required String password,
  }) async {
    _loadingAuth = true;
    _connectionError = null;
    notifyListeners();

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
      notifyListeners();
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
    notifyListeners();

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
      notifyListeners();
    }
  }

  Future<void> logout() async {
    _syncTimer?.cancel();
    _syncTimer = null;
    await stopLiveVoiceCall();
    _ws.disconnect();
    await _api.logout();
    _user = null;
    _conversations = [];
    _projects = [];
    _activeConversationId = '';
    _messages = [];
    _artifacts = [];
    _activeArtifactId = null;
    _contextUsage = null;
    _runtimeState = null;
    _containerProgress = null;
    _composerInput = '';
    _pendingAttachments = [];
    await _syncAssistantStateToNative();
    notifyListeners();
  }

  Future<void> _bootstrapWorkspace() async {
    final user = _user;
    if (user == null) return;

    final results = await Future.wait([
      _api.fetchModels(),
      _api.fetchConversations(),
      _api.fetchProjects().catchError((_) => <Project>[]),
    ]);

    _models = results[0] as List<UserModelOption>;
    _conversations = results[1] as List<Conversation>;
    _projects = results[2] as List<Project>;
    await _storage.cacheModels(_models);

    if (_selectedModelId.isEmpty ||
        !_models.any((m) => m.id == _selectedModelId)) {
      _selectedModelId = _models.isNotEmpty ? _models.first.id : '';
      if (_selectedModelId.isNotEmpty) {
        await _storage.setSelectedModelId(_selectedModelId);
      }
    }

    final model = selectedModel;
    _permissionPolicy = model?.defaultPermissionPolicy ?? PermissionPolicy.ask;
    _thinkingLevel = model?.defaultThinkingLevel ??
        (model?.thinkingLevels?.isNotEmpty == true
            ? model!.thinkingLevels!.first
            : null);

    _draftsByConversation = _storage.getConversationDrafts(user.id);
    _newChatDraft = _storage.getNewChatDraft(user.id);

    final cookie = _api.sessionCookie;
    if (cookie != null && cookie.isNotEmpty) {
      _ws.connect(baseUrl: _api.baseUrl, cookie: cookie);
    }

    final savedConvId = _storage.getActiveConversationId(user.id);
    if (_conversations.isNotEmpty && savedConvId != '__new__') {
      final targetId =
          savedConvId != null && _conversations.any((c) => c.id == savedConvId)
              ? savedConvId
              : _conversations.first.id;
      await openConversation(targetId);
    } else {
      _activeConversationId = '';
      _composerInput = _newChatDraft;
      await _refreshContextPreview();
    }

    await _syncAssistantStateToNative();
    _startSyncTimer();
    notifyListeners();
  }

  void _startSyncTimer() {
    _syncTimer?.cancel();
    if (_user == null) return;
    _syncTimer = Timer.periodic(const Duration(seconds: 12), (_) {
      syncFromBackground(quiet: true);
    });
  }

  Future<void> syncFromBackground({bool quiet = false}) async {
    if (_user == null) return;
    _ws.ensureConnected();
    try {
      final list = await _api.fetchConversations();
      final byId = {for (final c in _conversations) c.id: c};
      final merged = list.map((c) {
        final prev = byId[c.id];
        return prev != null && prev.isRunning ? c.copyWith(isRunning: true) : c;
      }).toList();
      merged.sort((a, b) {
        final pinCmp = (b.pinned ? 1 : 0).compareTo(a.pinned ? 1 : 0);
        if (pinCmp != 0) return pinCmp;
        return b.updatedAt.compareTo(a.updatedAt);
      });
      _conversations = merged;
      if (_activeConversationId.isNotEmpty) {
        await _syncConversationQuietly(_activeConversationId);
      } else {
        notifyListeners();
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
      notifyListeners();
      try {
        final path = await _dictationRecorder.stop();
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
                setComposerInput('$_composerInput$prefix$clean');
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
        notifyListeners();
      }
      return;
    }

    try {
      final hasPerm = await _dictationRecorder.hasPermission();
      if (!hasPerm) {
        showToast('Microphone permission is required for voice input.');
        return;
      }
      final tmp = await getTemporaryDirectory();
      final outPath =
          '${tmp.path}/ensemble_dict_${DateTime.now().millisecondsSinceEpoch}.wav';
      _dictationPath = outPath;
      await _dictationRecorder.start(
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
      notifyListeners();
    } catch (e) {
      _isRecordingVoice = false;
      showToast('Could not start microphone: $e');
      notifyListeners();
    }
  }

  Future<void> toggleLiveVoiceCall() async {
    if (isLiveCallActive || _liveVoiceState?.status == 'connecting') {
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

    _liveVoiceState = LiveVoiceState(
      status: 'connecting',
      conversationId: _activeConversationId,
    );
    notifyListeners();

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
          await _audioChannel.invokeMethod('initLivePlayback', {'sampleRate': 24000});
          _livePlaybackInitialized = true;
        } catch (e) {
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
            unawaited(stopLiveVoiceCall(keepError: _liveVoiceState?.status == 'error'));
          }
        },
        onError: (Object err) {
          if (seq == _liveCallSeq && _liveWs == ws) {
            _liveVoiceState = (_liveVoiceState ?? const LiveVoiceState(status: 'error'))
                .copyWith(status: 'error', error: err.toString());
            notifyListeners();
            unawaited(stopLiveVoiceCall(keepError: true));
          }
        },
        cancelOnError: true,
      );
    } catch (e) {
      if (seq != _liveCallSeq) return;
      _liveVoiceState = LiveVoiceState(
        status: 'error',
        error: 'Live Voice connection failed: $e',
        conversationId: _activeConversationId,
      );
      notifyListeners();
    }
  }

  void _handleLiveVoiceWsMessage(int seq, Map<String, dynamic> msg) {
    if (seq != _liveCallSeq || _liveVoiceState == null) return;
    final type = msg['type']?.toString() ?? '';
    final current = _liveVoiceState!;
    switch (type) {
      case 'ready':
        final convId = msg['conversationId']?.toString() ?? current.conversationId ?? '';
        if (convId.isNotEmpty && _activeConversationId.isEmpty) {
          openConversation(convId);
        }
        _liveVoiceState = current.copyWith(
          status: 'listening',
          conversationId: convId,
          model: msg['model']?.toString() ?? '',
          liveModel: msg['liveModel']?.toString() ?? '',
        );
        notifyListeners();
        unawaited(_startLiveMicCapture());
        return;

      case 'audio':
        final b64 = msg['data']?.toString();
        if (b64 != null && b64.isNotEmpty) {
          _liveEchoTailUntil =
              DateTime.now().add(const Duration(milliseconds: 350));
          _liveVoiceState = current.copyWith(status: 'speaking');
          notifyListeners();
          if (Platform.isAndroid && _livePlaybackInitialized) {
            try {
              final bytes = base64Decode(b64);
              _audioChannel.invokeMethod('feedPcm16', {'bytes': bytes});
            } catch (_) {}
          }
        }
        return;

      case 'response_done':
        _liveVoiceState = current.copyWith(status: 'listening');
        notifyListeners();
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
        _liveVoiceState = current.copyWith(
          status: 'listening',
          assistantTranscript: '',
        );
        notifyListeners();
        return;

      case 'user_transcript':
        final next = msg['text'] is String
            ? msg['text'].toString()
            : '${current.userTranscript}${msg['delta']?.toString() ?? ''}';
        _liveVoiceState = current.copyWith(userTranscript: next);
        notifyListeners();
        return;

      case 'assistant_transcript':
        final next = msg['text'] is String
            ? msg['text'].toString()
            : '${current.assistantTranscript}${msg['delta']?.toString() ?? ''}';
        _liveVoiceState = current.copyWith(assistantTranscript: next);
        notifyListeners();
        return;

      case 'agent_status':
        _liveVoiceState = current.copyWith(
          delegating: msg['status'] == 'delegating',
          delegatingPrompt: msg['prompt']?.toString() ?? '',
        );
        notifyListeners();
        return;

      case 'error':
        if (msg['fatal'] == false) return;
        _liveVoiceState = current.copyWith(
          status: 'error',
          error: msg['error']?.toString() ?? 'Live Voice error',
        );
        notifyListeners();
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
        ),
      );
      await _liveMicSub?.cancel();
      _liveMicSub = stream.listen((chunk) {
        final curWs = _liveWs;
        final state = _liveVoiceState;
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
            _liveVoiceState = state.copyWith(micLevel: level);
            notifyListeners();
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
      _liveVoiceState = (_liveVoiceState ?? const LiveVoiceState(status: 'error'))
          .copyWith(status: 'error', error: 'Mic capture failed: $e');
      notifyListeners();
    }
  }

  void toggleLiveCallMute() {
    final s = _liveVoiceState;
    if (s == null) return;
    _liveVoiceState = s.copyWith(muted: !s.muted, micLevel: 0);
    notifyListeners();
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
    if (_liveVoiceState != null) {
      _liveVoiceState = _liveVoiceState!.copyWith(
        status: 'listening',
        assistantTranscript: '',
      );
      notifyListeners();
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

    if (!keepError || _liveVoiceState?.status != 'error') {
      _liveVoiceState = null;
    }
    notifyListeners();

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
  }

  Future<void> refreshModels() async {
    if (_user == null) return;
    _models = await _api.fetchModels();
    await _storage.cacheModels(_models);
    await _syncAssistantStateToNative();
    notifyListeners();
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
    notifyListeners();
  }

  void setSidebarWidth(double width) {
    _sidebarWidth = width.clamp(200.0, 420.0);
    _storage.setSidebarWidth(_sidebarWidth);
    notifyListeners();
  }

  void setArtifactWidthPct(double pct) {
    _artifactWidthPct = pct.clamp(24.0, 78.0);
    _storage.setArtifactWidthPct(_artifactWidthPct);
    notifyListeners();
  }

  void setComposerInput(String text) {
    _composerInput = text;
    final user = _user;
    if (user != null) {
      if (_activeConversationId.isNotEmpty) {
        if (text.trim().isEmpty) {
          _draftsByConversation.remove(_activeConversationId);
        } else {
          _draftsByConversation[_activeConversationId] = text;
        }
      } else {
        _newChatDraft = text;
      }
      _storage.saveDrafts(
        user.id,
        byConversation: _draftsByConversation,
        newChat: _newChatDraft,
      );
    }
    notifyListeners();
  }

  Future<void> selectModel(UserModelOption model) async {
    _selectedModelId = model.id;
    await _storage.setSelectedModelId(model.id);

    final nextThinking = (model.thinkingLevels != null &&
            model.thinkingLevels!.isNotEmpty)
        ? (model.thinkingLevels!.contains(_thinkingLevel)
            ? _thinkingLevel
            : (model.defaultThinkingLevel ?? model.thinkingLevels!.first))
        : null;
    _thinkingLevel = nextThinking;

    final maxAllowed = model.maxPermissionPolicy ?? PermissionPolicy.autoAll;
    _permissionPolicy = clampPermissionPolicy(
      model.userPermissionPolicy ??
          model.defaultPermissionPolicy ??
          _permissionPolicy,
      maxAllowed,
    );

    if (_activeConversationId.isNotEmpty) {
      final updated = await _api.patchConversation(
        _activeConversationId,
        modelEntryId: model.id,
        thinkingLevel: _thinkingLevel,
        permissionPolicy: _permissionPolicy,
      );
      _upsertConversation(updated);
    } else {
      await _refreshContextPreview();
    }
    await _syncAssistantStateToNative();
    notifyListeners();
  }

  Future<void> selectThinkingLevel(ThinkingLevel level) async {
    _thinkingLevel = level;
    if (_activeConversationId.isNotEmpty) {
      _ws.send({
        'type': 'set_thinking_level',
        'conversationId': _activeConversationId,
        'thinkingLevel': level.wire,
      });
      final updated = await _api.patchConversation(
        _activeConversationId,
        thinkingLevel: level,
      );
      _upsertConversation(updated);
    }
    notifyListeners();
  }

  Future<void> setPermissionPolicy(PermissionPolicy policy) async {
    final maxAllowed =
        selectedModel?.maxPermissionPolicy ?? PermissionPolicy.autoAll;
    _permissionPolicy = clampPermissionPolicy(policy, maxAllowed);
    if (_activeConversationId.isNotEmpty) {
      final updated = await _api.patchConversation(
        _activeConversationId,
        permissionPolicy: _permissionPolicy,
      );
      _upsertConversation(updated);
    }
    notifyListeners();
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
      _activeConversationId = '';
      _messages = [];
      _artifacts = [];
      _activeArtifactId = null;
      _runtimeState = null;
      _containerProgress = null;
      _queuedPrompts = [];
      _pendingAttachments = [];
      _composerInput = _newChatDraft;
      if (_user != null) {
        await _storage.setActiveConversationId(_user!.id, null);
      }
      await _refreshContextPreview();
      notifyListeners();
    } finally {
      _creatingNewChat = false;
    }
  }

  Future<void> openConversation(String convId) async {
    final seq = ++_openSeq;
    _activeConversationId = convId;
    _activeArtifactId = null;
    _pendingAttachments = [];
    _composerInput = _draftsByConversation[convId] ?? '';
    if (_user != null) {
      await _storage.setActiveConversationId(_user!.id, convId);
    }
    notifyListeners();

    _ws.send({'type': 'subscribe', 'conversationId': convId});

    try {
      final detail = await _api.fetchConversationDetail(convId);
      if (seq != _openSeq || _activeConversationId != convId) return;
      _upsertConversation(detail.conversation);
      _messages = _mergeMessagesWithLive(_messages, detail.messages, convId);
      _artifacts = detail.artifacts;
      _runtimeState = detail.runtimeState;
      _contextUsage = detail.contextUsage;
      _selectedModelId = detail.conversation.modelEntryId;
      _permissionPolicy = detail.conversation.permissionPolicy;
      _thinkingLevel = detail.conversation.thinkingLevel;
      final progress = detail.runtimeState?.progress;
      _containerProgress =
          (progress != null && progress.step != 'ready' && progress.step != 'error')
              ? progress
              : null;
      notifyListeners();
    } catch (e) {
      debugPrint('Failed to load conversation: $e');
    }
  }

  Future<void> _refreshContextPreview() async {
    if (_user == null) return;
    try {
      _contextUsage = await _api.fetchContextPreview(
        modelEntryId: _selectedModelId,
      );
      notifyListeners();
    } catch (_) {}
  }

  Future<void> stageAttachmentBytes({
    required String name,
    required Uint8List bytes,
    String? mimeType,
    String? filePath,
  }) async {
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
    notifyListeners();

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
      notifyListeners();
      return updated;
    } catch (e) {
      final errored = item.copyWith(status: 'error', error: e.toString());
      _pendingAttachments = _pendingAttachments
          .map((p) => p.localId == item.localId ? errored : p)
          .toList();
      notifyListeners();
      return errored;
    }
  }

  void removePendingAttachment(String localId) {
    _pendingAttachments =
        _pendingAttachments.where((p) => p.localId != localId).toList();
    notifyListeners();
  }

  Future<void> sendPrompt(
    String rawText, {
    String deliveryMode = 'steer',
  }) async {
    final text = rawText.trim();
    final hasAttachments = _pendingAttachments.any(
      (p) => p.status == 'staged' || p.status == 'ready',
    );
    if (text.isEmpty && !hasAttachments) return;
    if (_pendingAttachments.any((p) => p.status == 'uploading')) return;

    var convId = _activeConversationId;
    if (convId.isEmpty) {
      final conv = await _api.createConversation(
        modelEntryId: _selectedModelId.isNotEmpty ? _selectedModelId : null,
        permissionPolicy: _permissionPolicy,
        thinkingLevel: _thinkingLevel,
      );
      convId = conv.id;
      _activeConversationId = convId;
      _upsertConversation(conv);
      if (_user != null) {
        await _storage.setActiveConversationId(_user!.id, convId);
      }
      _ws.send({'type': 'subscribe', 'conversationId': convId});
      notifyListeners();
    }

    // Upload any staged attachments
    final readyAttachments = <ChatAttachment>[];
    for (final p in List<PendingComposerAttachment>.from(_pendingAttachments)) {
      if (p.status == 'ready' && p.attachment != null) {
        readyAttachments.add(p.attachment!);
      } else if (p.status == 'staged') {
        final res = await _uploadPendingAttachment(convId, p);
        if (res.status == 'ready' && res.attachment != null) {
          readyAttachments.add(res.attachment!);
        }
      }
    }

    setComposerInput('');
    _pendingAttachments = [];
    notifyListeners();

    _ws.ensureConnected();
    _ws.send({
      'type': 'send_prompt',
      'conversationId': convId,
      'content': text,
      if (readyAttachments.isNotEmpty)
        'attachments': readyAttachments.map((a) => a.toJson()).toList(),
      'modelEntryId': _selectedModelId,
      'permissionPolicy': _permissionPolicy.wire,
      if (_thinkingLevel != null) 'thinkingLevel': _thinkingLevel!.wire,
      'deliveryMode': deliveryMode,
    });
  }

  void cancelTurn() {
    if (_activeConversationId.isEmpty) return;
    _ws.send({
      'type': 'cancel_turn',
      'conversationId': _activeConversationId,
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
    final updated = await _api.patchConversation(conv.id, pinned: !conv.pinned);
    _upsertConversation(updated);
    notifyListeners();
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
    _upsertConversation(updated);
    notifyListeners();
    return updated;
  }

  Future<List<Conversation>> fetchUserSharedLinks() =>
      _api.fetchUserSharedLinks();

  Future<SharedChatPayload> fetchSharedChat(String token) =>
      _api.fetchSharedChat(token);

  void upsertConversationFromExternal(Conversation updated) {
    _upsertConversation(updated);
    notifyListeners();
  }

  Future<void> deleteConversation(String convId) async {
    await _api.deleteConversation(convId);
    _conversations = _conversations.where((c) => c.id != convId).toList();
    if (_activeConversationId == convId) {
      if (_conversations.isNotEmpty) {
        await openConversation(_conversations.first.id);
      } else {
        await startNewChat();
      }
    } else {
      notifyListeners();
    }
  }

  Future<void> endChatSession() async {
    if (_activeConversationId.isEmpty) return;
    final updated = await _api.endChatSession(_activeConversationId);
    _upsertConversation(updated);
    showToast('Chat container stopped');
    notifyListeners();
  }

  Future<void> compactActiveConversation() async {
    if (_activeConversationId.isEmpty) return;
    final res = await _api.compactConversation(_activeConversationId);
    _upsertConversation(res.conversation);
    _contextUsage = res.usage;
    showToast('Context compacted');
    notifyListeners();
  }

  Future<void> regenerateMessage(ChatMessage assistantMsg) async {
    if (_activeConversationId.isEmpty) return;
    final idx = _messages.indexWhere((m) => m.id == assistantMsg.id);
    if (idx <= 0) return;
    ChatMessage? prevUser;
    for (var i = idx - 1; i >= 0; i--) {
      if (_messages[i].role == 'user') {
        prevUser = _messages[i];
        break;
      }
    }
    if (prevUser == null) return;
    _messages = await _api.truncateConversationMessages(
      _activeConversationId,
      assistantMsg.createdAt,
    );
    notifyListeners();
    _ws.send({
      'type': 'send_prompt',
      'conversationId': _activeConversationId,
      'content': prevUser.content,
      if (prevUser.attachments.isNotEmpty)
        'attachments': prevUser.attachments.map((a) => a.toJson()).toList(),
      'modelEntryId': _selectedModelId,
      'permissionPolicy': _permissionPolicy.wire,
      if (_thinkingLevel != null) 'thinkingLevel': _thinkingLevel!.wire,
      'deliveryMode': 'steer',
    });
  }

  Future<void> editUserMessage(ChatMessage userMsg, String newText) async {
    if (_activeConversationId.isEmpty) return;
    _messages = await _api.truncateConversationMessages(
      _activeConversationId,
      userMsg.createdAt,
    );
    notifyListeners();
    await sendPrompt(newText);
  }

  void openArtifact(ArtifactItem artifact) {
    _activeArtifactId = artifact.id;
    notifyListeners();
  }

  void closeArtifact() {
    _activeArtifactId = null;
    notifyListeners();
  }

  Future<void> refreshArtifact(String artifactId) async {
    if (_activeConversationId.isEmpty) return;
    final fresh =
        await _api.fetchArtifactDetail(_activeConversationId, artifactId);
    _upsertArtifact(fresh);
    notifyListeners();
  }

  String workspaceDownloadUrl(String conversationId, String path) =>
      _api.workspaceDownloadUrl(conversationId, path);

  Future<Uint8List> downloadAuthenticatedBytes(String url) =>
      _api.downloadAuthenticatedBytes(url);

  void showToast(String message) {
    _toastTimer?.cancel();
    _toastMessage = message;
    notifyListeners();
    _toastTimer = Timer(const Duration(seconds: 3), () {
      _toastMessage = null;
      notifyListeners();
    });
  }

  void _handleWsConnected(bool isReconnect) {
    if (_activeConversationId.isNotEmpty) {
      _ws.send({
        'type': 'subscribe',
        'conversationId': _activeConversationId,
      });
    }
    // Sync conversation list and active thread on connect/reconnect
    // so chats started or updated on web appear immediately.
    unawaited(syncFromBackground(quiet: true));
  }

  Future<void> _syncConversationQuietly(String convId) async {
    if (convId.isEmpty || _activeConversationId != convId) return;
    try {
      final detail = await _api.fetchConversationDetail(convId);
      if (_activeConversationId != convId) return;
      _messages = _mergeMessagesWithLive(_messages, detail.messages, convId);
      _artifacts = detail.artifacts;
      _runtimeState = detail.runtimeState;
      if (detail.contextUsage != null) _contextUsage = detail.contextUsage;
      _upsertConversation(detail.conversation);
      notifyListeners();
    } catch (_) {}
  }

  void _handleWsMessage(Map<String, dynamic> msg) {
    final type = msg['type']?.toString();
    switch (type) {
      case 'conversation_updated':
        final conv =
            Conversation.fromJson(msg['conversation'] as Map<String, dynamic>);
        if (conv.id == _activeConversationId) {
          _permissionPolicy = conv.permissionPolicy;
        }
        _upsertConversation(conv);
        notifyListeners();
        return;

      case 'conversation_running':
        final convId = msg['conversationId']?.toString() ?? '';
        final running = msg['running'] as bool? ?? false;
        final known = _conversations.any((c) => c.id == convId);
        if (!known && convId.isNotEmpty) {
          unawaited(syncFromBackground(quiet: true));
        } else {
          _conversations = _conversations
              .map((c) => c.id == convId ? c.copyWith(isRunning: running) : c)
              .toList();
          notifyListeners();
        }
        return;

      case 'message_snapshot':
        final incoming =
            ChatMessage.fromJson(msg['message'] as Map<String, dynamic>);
        if (incoming.conversationId != _activeConversationId) return;
        final replace = msg['replace'] as bool? ?? false;
        final idx = _messages.indexWhere((m) => m.id == incoming.id);
        if (idx < 0) {
          _messages = [..._messages, incoming];
        } else {
          final existing = _messages[idx];
          if (!replace &&
              existing.isStreaming &&
              incoming.isStreaming &&
              existing.completenessScore > incoming.completenessScore) {
            return;
          }
          final next = [..._messages];
          next[idx] = incoming;
          _messages = next;
        }
        notifyListeners();
        return;

      case 'container_progress':
        final convId = msg['conversationId']?.toString();
        if (convId != _activeConversationId) return;
        _progressClearTimer?.cancel();
        final progress =
            ContainerProgress.fromJson(msg['progress'] as Map<String, dynamic>);
        _containerProgress = progress;
        if (progress.step == 'ready') {
          _progressClearTimer = Timer(const Duration(milliseconds: 1100), () {
            if (_containerProgress?.step == 'ready') {
              _containerProgress = null;
              notifyListeners();
            }
          });
        }
        notifyListeners();
        return;

      case 'context_usage':
        if (msg['conversationId']?.toString() == _activeConversationId) {
          _contextUsage = ConversationContextUsage.fromJson(
              msg['usage'] as Map<String, dynamic>);
          notifyListeners();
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
          notifyListeners();
        }
        return;

      case 'session_state':
        final state =
            SessionRuntimeState.fromJson(msg['state'] as Map<String, dynamic>);
        if (state.conversationId != _activeConversationId) return;
        _runtimeState = state;
        if (state.permissionPolicy != null) {
          _permissionPolicy = state.permissionPolicy!;
        }
        if (state.progress != null &&
            state.progress!.step != 'ready' &&
            state.progress!.step != 'error') {
          _containerProgress = state.progress;
        } else if (state.status == 'ready' || state.status == 'streaming') {
          if (_containerProgress != null && _containerProgress!.step != 'ready') {
            _containerProgress = null;
          }
        }
        notifyListeners();
        return;

      case 'message_created':
        final incoming =
            ChatMessage.fromJson(msg['message'] as Map<String, dynamic>);
        if (incoming.conversationId != _activeConversationId) return;
        if (!_messages.any((m) => m.id == incoming.id)) {
          _messages = [..._messages, incoming];
        }
        notifyListeners();
        return;

      case 'artifact_updated':
        if (msg['conversationId']?.toString() != _activeConversationId) return;
        final art =
            ArtifactItem.fromJson(msg['artifact'] as Map<String, dynamic>);
        _upsertArtifact(art);
        final msgId = msg['messageId']?.toString();
        if (msgId != null && msgId.isNotEmpty) {
          _messages = _messages.map((m) {
            if (m.id != msgId) return m;
            final blocks = [...m.blocks];
            if (!blocks.any((b) => b.type == 'artifact' && b.artifactId == art.id)) {
              blocks.add(MessageBlock(
                id: 'blk_art_${art.id}',
                type: 'artifact',
                artifactId: art.id,
              ));
            }
            return m.copyWith(blocks: blocks);
          }).toList();
        }
        if (msg['focus'] == true) {
          _activeArtifactId = art.id;
        }
        notifyListeners();
        return;

      case 'turn_delta':
        if (msg['conversationId']?.toString() != _activeConversationId) return;
        final messageId = msg['messageId']?.toString() ?? '';
        final deltaType = msg['deltaType']?.toString() ?? 'text';
        final delta = msg['delta']?.toString() ?? '';
        _messages = _messages.map((m) {
          if (m.id != messageId) return m;
          final blocks = [...m.blocks];
          final blockType = deltaType == 'thought' ? 'thought' : 'text';
          if (blocks.isNotEmpty && blocks.last.type == blockType) {
            blocks[blocks.length - 1] =
                blocks.last.copyWith(text: blocks.last.text + delta);
          } else {
            blocks.add(MessageBlock(
              id: 'blk_${DateTime.now().microsecondsSinceEpoch}',
              type: blockType,
              text: delta,
            ));
          }
          if (deltaType == 'thought') {
            return m.copyWith(
              thought: (m.thought ?? '') + delta,
              blocks: blocks,
            );
          }
          return m.copyWith(content: m.content + delta, blocks: blocks);
        }).toList();
        notifyListeners();
        return;

      case 'tool_call_update':
        if (msg['conversationId']?.toString() != _activeConversationId) return;
        final messageId = msg['messageId']?.toString() ?? '';
        final toolCall =
            ToolCallItem.fromJson(msg['toolCall'] as Map<String, dynamic>);
        _messages = _messages.map((m) {
          if (m.id != messageId) return m;
          final list = [...m.toolCalls];
          final idx =
              list.indexWhere((t) => t.toolCallId == toolCall.toolCallId);
          if (idx >= 0) {
            list[idx] = toolCall;
          } else {
            list.add(toolCall);
          }
          final blocks = [...m.blocks];
          if (!blocks.any(
              (b) => b.type == 'tool_call' && b.toolCallId == toolCall.toolCallId)) {
            blocks.add(MessageBlock(
              id: 'blk_tc_${toolCall.toolCallId}',
              type: 'tool_call',
              toolCallId: toolCall.toolCallId,
            ));
          }
          return m.copyWith(toolCalls: list, blocks: blocks);
        }).toList();
        notifyListeners();
        return;

      case 'plan_update':
        if (msg['conversationId']?.toString() != _activeConversationId) return;
        final messageId = msg['messageId']?.toString() ?? '';
        final rawPlan = msg['plan'] as List? ?? const [];
        final plan = rawPlan
            .whereType<Map<String, dynamic>>()
            .map(PlanEntryItem.fromJson)
            .toList();
        _messages = _messages
            .map((m) => m.id == messageId ? m.copyWith(plan: plan) : m)
            .toList();
        notifyListeners();
        return;

      case 'permission_request':
        if (msg['conversationId']?.toString() != _activeConversationId) return;
        final messageId = msg['messageId']?.toString() ?? '';
        final perm = PermissionRequestItem.fromJson(
            msg['permission'] as Map<String, dynamic>);
        _messages = _messages
            .map((m) => m.id == messageId
                ? m.copyWith(permissions: [...m.permissions, perm])
                : m)
            .toList();
        notifyListeners();
        return;

      case 'permission_resolved':
        if (msg['conversationId']?.toString() != _activeConversationId) return;
        final messageId = msg['messageId']?.toString() ?? '';
        final requestId = msg['requestId']?.toString() ?? '';
        final status = msg['status']?.toString() ?? 'resolved';
        final selectedOptionId = msg['selectedOptionId']?.toString();
        _messages = _messages.map((m) {
          if (m.id != messageId) return m;
          return m.copyWith(
            permissions: m.permissions
                .map((p) => p.requestId == requestId
                    ? p.copyWith(
                        status: status, selectedOptionId: selectedOptionId)
                    : p)
                .toList(),
          );
        }).toList();
        notifyListeners();
        return;

      case 'acp_trace':
        if (msg['conversationId']?.toString() != _activeConversationId) return;
        final messageId = msg['messageId']?.toString() ?? '';
        final entry =
            AcpTraceEntry.fromJson(msg['entry'] as Map<String, dynamic>);
        _messages = _messages
            .map((m) =>
                m.id == messageId ? m.copyWith(trace: [...m.trace, entry]) : m)
            .toList();
        notifyListeners();
        return;

      case 'turn_complete':
        if (msg['conversationId']?.toString() != _activeConversationId) return;
        final messageId = msg['messageId']?.toString() ?? '';
        _messages = _messages.map((m) {
          if (m.id != messageId) return m;
          return m.copyWith(
            isStreaming: false,
            stopReason: msg['stopReason']?.toString(),
            error: msg['error']?.toString() ?? m.error,
          );
        }).toList();
        notifyListeners();
        return;
    }
  }

  void _upsertConversation(Conversation conv) {
    final idx = _conversations.indexWhere((c) => c.id == conv.id);
    final next = [..._conversations];
    if (idx >= 0) {
      next[idx] = conv.copyWith(isRunning: conv.isRunning || next[idx].isRunning);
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

  List<ChatMessage> _mergeMessagesWithLive(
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
      if (existing != null &&
          existing.isStreaming &&
          m.isStreaming &&
          existing.completenessScore > m.completenessScore) {
        return existing;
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
    _progressClearTimer?.cancel();
    _toastTimer?.cancel();
    _syncTimer?.cancel();
    _dictationRecorder.dispose();
    unawaited(stopLiveVoiceCall());
    _ws.dispose();
    _api.close();
    darkModeNotifier.dispose();
    super.dispose();
  }
}
