import 'dart:typed_data';

bool _listEquals<T>(List<T> a, List<T> b) {
  if (identical(a, b)) return true;
  if (a.length != b.length) return false;
  for (var i = 0; i < a.length; i++) {
    if (a[i] != b[i]) return false;
  }
  return true;
}

bool _jsonValueEquals(Object? a, Object? b) {
  if (identical(a, b)) return true;
  if (a == null || b == null) return a == b;
  if (a is List && b is List) {
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (!_jsonValueEquals(a[i], b[i])) return false;
    }
    return true;
  }
  if (a is Map && b is Map) {
    if (a.length != b.length) return false;
    for (final key in a.keys) {
      if (!b.containsKey(key) || !_jsonValueEquals(a[key], b[key])) {
        return false;
      }
    }
    return true;
  }
  return a == b;
}

enum PermissionPolicy {
  ask('ask', 'Ask before actions'),
  autoRead('auto-read', 'Auto-approve reads'),
  autoAll('auto-all', 'Auto-approve all');

  const PermissionPolicy(this.wire, this.label);
  final String wire;
  final String label;

  static PermissionPolicy? parse(Object? raw) {
    if (raw == 'ask') return PermissionPolicy.ask;
    if (raw == 'auto-read') return PermissionPolicy.autoRead;
    if (raw == 'auto-all') return PermissionPolicy.autoAll;
    return null;
  }
}

enum ThinkingLevel {
  off('off', 'Off'),
  minimal('minimal', 'Min'),
  low('low', 'Low'),
  medium('medium', 'Med'),
  high('high', 'High'),
  xhigh('xhigh', 'XHigh'),
  max('max', 'Max');

  const ThinkingLevel(this.wire, this.shortLabel);
  final String wire;
  final String shortLabel;

  static ThinkingLevel? parse(Object? raw) {
    for (final v in values) {
      if (v.wire == raw) return v;
    }
    return null;
  }
}

/// Canonical lowest-to-highest reasoning effort order matching the web client.
const List<ThinkingLevel> thinkingLevelOrder = [
  ThinkingLevel.off,
  ThinkingLevel.minimal,
  ThinkingLevel.low,
  ThinkingLevel.medium,
  ThinkingLevel.high,
  ThinkingLevel.xhigh,
  ThinkingLevel.max,
];

final Map<ThinkingLevel, int> _thinkingLevelRank = {
  for (var i = 0; i < thinkingLevelOrder.length; i++) thinkingLevelOrder[i]: i,
};

/// Deduplicates and sorts thinking levels into canonical effort order.
List<ThinkingLevel> sortThinkingLevels(Iterable<ThinkingLevel> levels) {
  final unique = levels.toSet().toList();
  unique.sort(
    (a, b) =>
        (_thinkingLevelRank[a] ?? 999).compareTo(_thinkingLevelRank[b] ?? 999),
  );
  return unique;
}

enum ModelIconKey {
  gemini('gemini'),
  claude('claude'),
  openai('openai'),
  codex('codex'),
  opencode('opencode'),
  deepseek('deepseek'),
  qwen('qwen'),
  glm('glm'),
  grok('grok'),
  kimi('kimi'),
  minimax('minimax'),
  hunyuan('hunyuan'),
  mimo('mimo'),
  llama('llama'),
  muse('muse'),
  mistral('mistral'),
  cohere('cohere'),
  perplexity('perplexity'),
  nvidia('nvidia'),
  phi('phi'),
  nova('nova'),
  ensemble('ensemble'),
  sandbox('sandbox'),
  agent('agent'),
  spark('spark');

  const ModelIconKey(this.wire);
  final String wire;

  static ModelIconKey parse(Object? raw) {
    for (final v in values) {
      if (v.wire == raw) return v;
    }
    return ModelIconKey.spark;
  }
}

class UserPublic {
  const UserPublic({
    required this.id,
    required this.username,
    required this.email,
    required this.role,
    required this.createdAt,
  });

  final String id;
  final String username;
  final String email;
  final String role;
  final int createdAt;

  factory UserPublic.fromJson(Map<String, dynamic> json) {
    return UserPublic(
      id: json['id']?.toString() ?? '',
      username: json['username']?.toString() ?? '',
      email: json['email']?.toString() ?? '',
      role: json['role']?.toString() ?? 'user',
      createdAt: (json['createdAt'] as num?)?.toInt() ?? 0,
    );
  }
}

class AuthStatusResponse {
  const AuthStatusResponse({
    required this.user,
    required this.hasUsers,
    required this.allowRegistration,
    required this.workspaceExplorerEnabled,
    required this.artifactsEnabled,
    required this.maxUploadSizeMb,
    required this.modelPickerSplitByProvider,
    required this.tasksEnabled,
    required this.projectsEnabled,
    required this.contextIndicatorEnabled,
    required this.autoCompactEnabled,
    required this.voiceInputEnabled,
    required this.ttsEnabled,
    required this.liveVoiceEnabled,
    required this.liveVoiceCameraEnabled,
    required this.draftsEnabled,
    required this.fileUploadsEnabled,
    this.chatSharingEnabled = true,
    this.allowPublicChatSharing = true,
    this.chatCollaborationEnabled = true,
    this.customMcpEnabled = true,
    this.notificationsEnabled = true,
    this.browserEnabled = true,
  });

  final UserPublic? user;
  final bool hasUsers;
  final bool allowRegistration;
  final bool workspaceExplorerEnabled;
  final bool artifactsEnabled;
  final int maxUploadSizeMb;
  final bool modelPickerSplitByProvider;
  final bool tasksEnabled;
  final bool projectsEnabled;
  final bool contextIndicatorEnabled;
  final bool autoCompactEnabled;
  final bool voiceInputEnabled;
  final bool ttsEnabled;
  final bool liveVoiceEnabled;
  final bool liveVoiceCameraEnabled;
  final bool draftsEnabled;
  final bool fileUploadsEnabled;
  final bool chatSharingEnabled;
  final bool allowPublicChatSharing;
  final bool chatCollaborationEnabled;
  final bool customMcpEnabled;
  final bool notificationsEnabled;
  final bool browserEnabled;

  factory AuthStatusResponse.fromJson(Map<String, dynamic> json) {
    final userJson = json['user'];
    return AuthStatusResponse(
      user: userJson is Map<String, dynamic> ? UserPublic.fromJson(userJson) : null,
      hasUsers: json['hasUsers'] as bool? ?? true,
      allowRegistration: json['allowRegistration'] as bool? ?? true,
      workspaceExplorerEnabled: json['workspaceExplorerEnabled'] as bool? ?? true,
      artifactsEnabled: json['artifactsEnabled'] as bool? ?? true,
      maxUploadSizeMb: (json['maxUploadSizeMb'] as num?)?.toInt() ?? 25,
      modelPickerSplitByProvider: json['modelPickerSplitByProvider'] as bool? ?? true,
      tasksEnabled: json['tasksEnabled'] as bool? ?? true,
      projectsEnabled: json['projectsEnabled'] as bool? ?? true,
      contextIndicatorEnabled: json['contextIndicatorEnabled'] as bool? ?? true,
      autoCompactEnabled: json['autoCompactEnabled'] as bool? ?? true,
      voiceInputEnabled: json['voiceInputEnabled'] as bool? ?? true,
      ttsEnabled: json['ttsEnabled'] as bool? ?? true,
      liveVoiceEnabled: json['liveVoiceEnabled'] as bool? ?? false,
      liveVoiceCameraEnabled: json['liveVoiceCameraEnabled'] as bool? ?? false,
      draftsEnabled: json['draftsEnabled'] as bool? ?? true,
      fileUploadsEnabled: json['fileUploadsEnabled'] as bool? ?? true,
      chatSharingEnabled: json['chatSharingEnabled'] as bool? ?? true,
      allowPublicChatSharing: json['allowPublicChatSharing'] as bool? ?? true,
      chatCollaborationEnabled: json['chatCollaborationEnabled'] as bool? ?? true,
      customMcpEnabled: json['customMcpEnabled'] as bool? ?? true,
      notificationsEnabled: json['notificationsEnabled'] as bool? ?? true,
      browserEnabled: json['browserEnabled'] as bool? ?? true,
    );
  }
}

class BrowserSessionState {
  const BrowserSessionState({
    required this.conversationId,
    required this.status,
    this.containerName,
    this.url = 'about:blank',
    this.title = '',
    this.agentActive = false,
    this.currentTool,
    this.startedAt,
    this.lastActiveAt,
    this.idleTimeoutMinutes = 15,
    this.error,
  });

  final String conversationId;
  final String status; // 'stopped' | 'starting' | 'running' | 'error'
  final String? containerName;
  final String url;
  final String title;
  final bool agentActive;
  final String? currentTool;
  final int? startedAt;
  final int? lastActiveAt;
  final int idleTimeoutMinutes;
  final String? error;

  bool get isRunning => status == 'running';
  bool get isStarting => status == 'starting';

  factory BrowserSessionState.stopped(String conversationId) =>
      BrowserSessionState(conversationId: conversationId, status: 'stopped');

  factory BrowserSessionState.fromJson(Map<String, dynamic> json) {
    return BrowserSessionState(
      conversationId: json['conversationId']?.toString() ?? '',
      status: json['status']?.toString() ?? 'stopped',
      containerName: json['containerName']?.toString(),
      url: json['url']?.toString() ?? 'about:blank',
      title: json['title']?.toString() ?? '',
      agentActive: json['agentActive'] as bool? ?? false,
      currentTool: json['currentTool']?.toString(),
      startedAt: (json['startedAt'] as num?)?.toInt(),
      lastActiveAt: (json['lastActiveAt'] as num?)?.toInt(),
      idleTimeoutMinutes: (json['idleTimeoutMinutes'] as num?)?.toInt() ?? 15,
      error: json['error']?.toString(),
    );
  }
}

class McpToolSummary {
  const McpToolSummary({
    required this.name,
    this.description,
  });

  final String name;
  final String? description;

  factory McpToolSummary.fromJson(Map<String, dynamic> json) {
    return McpToolSummary(
      name: json['name']?.toString() ?? '',
      description: json['description']?.toString(),
    );
  }
}

class McpCredentialField {
  const McpCredentialField({
    required this.key,
    required this.label,
    this.target = 'header',
    this.headerName,
    this.envName,
    this.secret = false,
    this.required = false,
    this.placeholder,
  });

  final String key;
  final String label;
  final String target;
  final String? headerName;
  final String? envName;
  final bool secret;
  final bool required;
  final String? placeholder;

  factory McpCredentialField.fromJson(Map<String, dynamic> json) {
    return McpCredentialField(
      key: json['key']?.toString() ?? '',
      label: json['label']?.toString() ?? '',
      target: json['target']?.toString() ?? 'header',
      headerName: json['headerName']?.toString(),
      envName: json['envName']?.toString(),
      secret: json['secret'] as bool? ?? false,
      required: json['required'] as bool? ?? false,
      placeholder: json['placeholder']?.toString(),
    );
  }
}

class McpMarketplaceItem {
  const McpMarketplaceItem({
    required this.id,
    required this.name,
    this.description = '',
    required this.transport,
    this.authMode = 'none',
    this.credentialFields = const [],
    this.tools = const [],
    this.installed = false,
    this.accessScope = 'all',
    this.lastStatus,
    this.lastError,
  });

  final String id;
  final String name;
  final String description;
  final String transport;
  final String authMode;
  final List<McpCredentialField> credentialFields;
  final List<McpToolSummary> tools;
  final bool installed;
  final String accessScope;
  final String? lastStatus;
  final String? lastError;

  factory McpMarketplaceItem.fromJson(Map<String, dynamic> json) {
    final rawFields = json['credentialFields'];
    final rawTools = json['tools'];
    return McpMarketplaceItem(
      id: json['id']?.toString() ?? '',
      name: json['name']?.toString() ?? 'MCP Server',
      description: json['description']?.toString() ?? '',
      transport: json['transport']?.toString() ?? 'http',
      authMode: json['authMode']?.toString() ?? 'none',
      credentialFields: rawFields is List
          ? rawFields
              .whereType<Map<String, dynamic>>()
              .map(McpCredentialField.fromJson)
              .toList()
          : const [],
      tools: rawTools is List
          ? rawTools
              .whereType<Map<String, dynamic>>()
              .map(McpToolSummary.fromJson)
              .toList()
          : const [],
      installed: json['installed'] as bool? ?? false,
      accessScope: json['accessScope']?.toString() ?? 'all',
      lastStatus: json['lastStatus']?.toString(),
      lastError: json['lastError']?.toString(),
    );
  }
}

class UserMcpServerView {
  const UserMcpServerView({
    required this.id,
    required this.name,
    this.description = '',
    required this.transport,
    this.userDisabled = false,
    this.connected = true,
    this.toolCount = 0,
    this.ownerUserId,
    this.isPersonal = false,
    this.installed = true,
    this.url,
    this.authMode = 'none',
    this.credentialFields = const [],
    this.defaultEnabled = true,
    this.userStatus = 'ready_shared',
    this.accountLabel,
    this.tools = const [],
    this.lastError,
  });

  final String id;
  final String name;
  final String description;
  final String transport;
  final bool userDisabled;
  final bool connected;
  final int toolCount;
  final String? ownerUserId;
  final bool isPersonal;
  final bool installed;
  final String? url;
  final String authMode;
  final List<McpCredentialField> credentialFields;
  final bool defaultEnabled;
  final String userStatus;
  final String? accountLabel;
  final List<McpToolSummary> tools;
  final String? lastError;

  factory UserMcpServerView.fromJson(Map<String, dynamic> json) {
    final lastTools = json['lastTools'];
    final rawTools = json['tools'];
    final parsedTools = rawTools is List
        ? rawTools
            .whereType<Map<String, dynamic>>()
            .map(McpToolSummary.fromJson)
            .toList()
        : lastTools is List
            ? lastTools
                .whereType<Map<String, dynamic>>()
                .map(McpToolSummary.fromJson)
                .toList()
            : const <McpToolSummary>[];
    final rawFields = json['credentialFields'];
    final status = json['userStatus']?.toString();
    final isConnected = json['connected'] as bool? ??
        (status != null
            ? (status == 'connected' || status == 'ready_shared')
            : (json['requiresAuth'] as bool? ?? false
                ? (json['isConnected'] as bool? ?? false)
                : true));
    return UserMcpServerView(
      id: json['id']?.toString() ?? '',
      name: json['name']?.toString() ?? 'MCP Server',
      description: json['description']?.toString() ?? '',
      transport: json['transport']?.toString() ?? 'http',
      userDisabled: json['userDisabled'] as bool? ?? false,
      connected: isConnected,
      toolCount: (json['toolCount'] as num?)?.toInt() ?? parsedTools.length,
      ownerUserId: json['ownerUserId']?.toString(),
      isPersonal: json['isPersonal'] as bool? ?? false,
      installed: json['installed'] as bool? ?? true,
      url: json['url']?.toString(),
      authMode: json['authMode']?.toString() ?? 'none',
      credentialFields: rawFields is List
          ? rawFields
              .whereType<Map<String, dynamic>>()
              .map(McpCredentialField.fromJson)
              .toList()
          : const [],
      defaultEnabled: json['defaultEnabled'] as bool? ?? true,
      userStatus: status ?? (isConnected ? 'ready_shared' : 'needs_setup'),
      accountLabel: json['accountLabel']?.toString(),
      tools: parsedTools,
      lastError: json['lastError']?.toString(),
    );
  }
}

enum ChatShareMode {
  public('public'),
  registered('registered');

  const ChatShareMode(this.wire);
  final String wire;

  static ChatShareMode? parse(Object? raw) {
    if (raw == 'public') return ChatShareMode.public;
    if (raw == 'registered') return ChatShareMode.registered;
    return null;
  }
}

class SharedChatPayload {
  const SharedChatPayload({
    required this.token,
    required this.mode,
    required this.title,
    required this.ownerUsername,
    required this.createdAt,
    required this.updatedAt,
    required this.messages,
  });

  final String token;
  final ChatShareMode mode;
  final String title;
  final String ownerUsername;
  final int createdAt;
  final int updatedAt;
  final List<ChatMessage> messages;

  factory SharedChatPayload.fromJson(Map<String, dynamic> json) {
    final owner = json['owner'];
    final rawMsgs = json['messages'] as List? ?? const [];
    return SharedChatPayload(
      token: json['token']?.toString() ?? '',
      mode: ChatShareMode.parse(json['mode']) ?? ChatShareMode.registered,
      title: json['title']?.toString() ?? 'Shared chat',
      ownerUsername: owner is Map<String, dynamic>
          ? (owner['username']?.toString() ?? 'Unknown')
          : 'Unknown',
      createdAt: (json['createdAt'] as num?)?.toInt() ?? 0,
      updatedAt: (json['updatedAt'] as num?)?.toInt() ?? 0,
      messages: rawMsgs
          .whereType<Map<String, dynamic>>()
          .map(ChatMessage.fromJson)
          .toList(),
    );
  }
}

class WorkspaceFileEntry {
  const WorkspaceFileEntry({
    required this.name,
    required this.path,
    required this.isDirectory,
    required this.size,
    required this.modifiedAt,
  });

  final String name;
  final String path;
  final bool isDirectory;
  final int size;
  final int modifiedAt;

  factory WorkspaceFileEntry.fromJson(Map<String, dynamic> json) {
    return WorkspaceFileEntry(
      name: json['name']?.toString() ?? '',
      path: json['path']?.toString() ?? '',
      isDirectory: json['isDirectory'] as bool? ?? false,
      size: (json['size'] as num?)?.toInt() ?? 0,
      modifiedAt: (json['modifiedAt'] as num?)?.toInt() ?? 0,
    );
  }
}

class WorkspaceFileContent {
  const WorkspaceFileContent({
    required this.path,
    required this.name,
    required this.size,
    required this.modifiedAt,
    required this.mimeType,
    required this.isBinary,
    required this.tooLarge,
    required this.content,
  });

  final String path;
  final String name;
  final int size;
  final int modifiedAt;
  final String mimeType;
  final bool isBinary;
  final bool tooLarge;
  final String content;

  factory WorkspaceFileContent.fromJson(Map<String, dynamic> json) {
    return WorkspaceFileContent(
      path: json['path']?.toString() ?? '',
      name: json['name']?.toString() ?? '',
      size: (json['size'] as num?)?.toInt() ?? 0,
      modifiedAt: (json['modifiedAt'] as num?)?.toInt() ?? 0,
      mimeType: json['mimeType']?.toString() ?? 'text/plain',
      isBinary: json['isBinary'] as bool? ?? false,
      tooLarge: json['tooLarge'] as bool? ?? false,
      content: json['content']?.toString() ?? '',
    );
  }
}

class LiveVoiceState {
  const LiveVoiceState({
    this.status = 'connecting', // connecting | listening | speaking | error | closed
    this.conversationId,
    this.model = '',
    this.liveModel = '',
    this.muted = false,
    this.delegating = false,
    this.delegatingPrompt = '',
    this.userTranscript = '',
    this.assistantTranscript = '',
    this.micLevel = 0.0,
    this.error,
  });

  final String status;
  final String? conversationId;
  final String model;
  final String liveModel;
  final bool muted;
  final bool delegating;
  final String delegatingPrompt;
  final String userTranscript;
  final String assistantTranscript;
  final double micLevel;
  final String? error;

  LiveVoiceState copyWith({
    String? status,
    String? conversationId,
    String? model,
    String? liveModel,
    bool? muted,
    bool? delegating,
    String? delegatingPrompt,
    String? userTranscript,
    String? assistantTranscript,
    double? micLevel,
    String? error,
  }) {
    return LiveVoiceState(
      status: status ?? this.status,
      conversationId: conversationId ?? this.conversationId,
      model: model ?? this.model,
      liveModel: liveModel ?? this.liveModel,
      muted: muted ?? this.muted,
      delegating: delegating ?? this.delegating,
      delegatingPrompt: delegatingPrompt ?? this.delegatingPrompt,
      userTranscript: userTranscript ?? this.userTranscript,
      assistantTranscript: assistantTranscript ?? this.assistantTranscript,
      micLevel: micLevel ?? this.micLevel,
      error: error,
    );
  }
}

class AcpCommandInfo {
  const AcpCommandInfo({
    required this.name,
    required this.description,
    this.inputHint,
  });

  final String name;
  final String description;
  final String? inputHint;

  factory AcpCommandInfo.fromJson(Map<String, dynamic> json) {
    return AcpCommandInfo(
      name: json['name']?.toString() ?? '',
      description: json['description']?.toString() ?? '',
      inputHint: json['inputHint']?.toString(),
    );
  }
}

class UserModelOption {
  const UserModelOption({
    required this.id,
    required this.displayName,
    required this.iconKey,
    this.providerGroup,
    this.description,
    this.thinkingLevels,
    this.defaultThinkingLevel,
    this.accessScope,
    this.kind,
    this.isHidden = false,
    this.contextWindowTokens,
    this.defaultPermissionPolicy,
    this.maxPermissionPolicy,
    this.userPermissionPolicy,
  });

  final String id;
  final String displayName;
  final ModelIconKey iconKey;
  final String? providerGroup;
  final String? description;
  final List<ThinkingLevel>? thinkingLevels;
  final ThinkingLevel? defaultThinkingLevel;
  final String? accessScope;
  final String? kind;
  final bool isHidden;
  final int? contextWindowTokens;
  final PermissionPolicy? defaultPermissionPolicy;
  final PermissionPolicy? maxPermissionPolicy;
  final PermissionPolicy? userPermissionPolicy;

  factory UserModelOption.fromJson(Map<String, dynamic> json) {
    final rawLevels = json['thinkingLevels'];
    final levels = rawLevels is List
        ? sortThinkingLevels(
            rawLevels.map(ThinkingLevel.parse).whereType<ThinkingLevel>(),
          )
        : null;
    return UserModelOption(
      id: json['id']?.toString() ?? '',
      displayName: json['displayName']?.toString() ?? 'Model',
      iconKey: ModelIconKey.parse(json['iconKey']),
      providerGroup: json['providerGroup']?.toString(),
      description: json['description']?.toString(),
      thinkingLevels: levels,
      defaultThinkingLevel: ThinkingLevel.parse(json['defaultThinkingLevel']),
      accessScope: json['accessScope']?.toString(),
      kind: json['kind']?.toString(),
      isHidden: json['isHidden'] as bool? ?? false,
      contextWindowTokens: (json['contextWindowTokens'] as num?)?.toInt(),
      defaultPermissionPolicy: PermissionPolicy.parse(json['defaultPermissionPolicy']),
      maxPermissionPolicy: PermissionPolicy.parse(json['maxPermissionPolicy']),
      userPermissionPolicy: PermissionPolicy.parse(json['userPermissionPolicy']),
    );
  }

  Map<String, dynamic> toCompactJson() => {
        'id': id,
        'displayName': displayName,
        'iconKey': iconKey.wire,
        if (providerGroup != null) 'providerGroup': providerGroup,
        if (description != null) 'description': description,
      };
}

class ModelProviderGroup {
  const ModelProviderGroup({
    required this.key,
    required this.label,
    required this.iconKey,
    required this.order,
    required this.models,
  });

  final String key;
  final String label;
  final ModelIconKey iconKey;
  final int order;
  final List<UserModelOption> models;
}

class ProviderGroupMeta {
  const ProviderGroupMeta(this.key, this.label, this.iconKey, this.order);
  final String key;
  final String label;
  final ModelIconKey iconKey;
  final int order;
}

const Map<ModelIconKey, ProviderGroupMeta> _iconToGroup = {
  ModelIconKey.agent: ProviderGroupMeta('your-agents', 'Your Agents', ModelIconKey.agent, 5),
  ModelIconKey.gemini: ProviderGroupMeta('gemini', 'Gemini', ModelIconKey.gemini, 10),
  ModelIconKey.openai: ProviderGroupMeta('openai', 'GPT / OpenAI', ModelIconKey.openai, 20),
  ModelIconKey.claude: ProviderGroupMeta('claude', 'Claude', ModelIconKey.claude, 30),
  ModelIconKey.deepseek: ProviderGroupMeta('deepseek', 'DeepSeek', ModelIconKey.deepseek, 40),
  ModelIconKey.qwen: ProviderGroupMeta('qwen', 'Qwen', ModelIconKey.qwen, 50),
  ModelIconKey.glm: ProviderGroupMeta('glm', 'GLM', ModelIconKey.glm, 55),
  ModelIconKey.codex: ProviderGroupMeta('codex', 'Codex', ModelIconKey.codex, 60),
  ModelIconKey.grok: ProviderGroupMeta('grok', 'Grok', ModelIconKey.grok, 65),
  ModelIconKey.kimi: ProviderGroupMeta('kimi', 'Kimi', ModelIconKey.kimi, 68),
  ModelIconKey.hunyuan: ProviderGroupMeta('hunyuan', 'HY', ModelIconKey.hunyuan, 69),
  ModelIconKey.llama: ProviderGroupMeta('meta', 'Meta', ModelIconKey.llama, 70),
  ModelIconKey.muse: ProviderGroupMeta('meta', 'Meta', ModelIconKey.llama, 70),
  ModelIconKey.mimo: ProviderGroupMeta('mimo', 'MiMo', ModelIconKey.mimo, 72),
  ModelIconKey.mistral: ProviderGroupMeta('mistral', 'Mistral', ModelIconKey.mistral, 80),
  ModelIconKey.opencode: ProviderGroupMeta('opencode', 'OpenCode', ModelIconKey.opencode, 90),
  ModelIconKey.minimax: ProviderGroupMeta('minimax', 'MiniMax', ModelIconKey.minimax, 92),
  ModelIconKey.nvidia: ProviderGroupMeta('nvidia', 'NVIDIA', ModelIconKey.nvidia, 94),
  ModelIconKey.phi: ProviderGroupMeta('phi', 'Phi', ModelIconKey.phi, 95),
  ModelIconKey.cohere: ProviderGroupMeta('cohere', 'Cohere', ModelIconKey.cohere, 96),
  ModelIconKey.perplexity: ProviderGroupMeta('perplexity', 'Perplexity', ModelIconKey.perplexity, 97),
  ModelIconKey.nova: ProviderGroupMeta('nova', 'Nova', ModelIconKey.nova, 98),
  ModelIconKey.ensemble: ProviderGroupMeta('ensemble', 'Ensemble', ModelIconKey.ensemble, 100),
  ModelIconKey.sandbox: ProviderGroupMeta('ensemble', 'Ensemble', ModelIconKey.ensemble, 100),
};

final RegExp _hyVersionRe = RegExp(r'(?:^|[\s/_:-])hy[-_\s]?\d');
final RegExp _openaiOSeriesRe = RegExp(r'\bo[134]\b');
final RegExp _glmWordRe = RegExp(r'\b(glm|chatglm|zhipu|zai)\b');
final RegExp _grokWordRe = RegExp(r'\b(grok|xai)\b');
final RegExp _kimiWordRe = RegExp(r'\b(kimi|moonshot)\b');
final RegExp _tencentWordRe = RegExp(r'\b(tencent|yuanbao)\b');
final RegExp _metaWordRe = RegExp(r'\bmeta\b');
final RegExp _cohereWordRe = RegExp(r'\b(command|cohere)\b');
final RegExp _perplexityWordRe = RegExp(r'\b(sonar|perplexity)\b');
final RegExp _phiRe = RegExp(r'\bphi[-\s]?\d');
final RegExp _novaRe = RegExp(r'\bnova[-\s]|\bamazon\.nova\b');

/// Infers a [ModelIconKey] from a model ID, display name, or provider hint.
ModelIconKey? inferModelIconKey(String text) {
  final s = text.toLowerCase();
  if (s.contains('gemini') ||
      s.contains('gemma') ||
      s.contains('antigravity') ||
      s.contains('agy') ||
      s.contains('hydrogen')) {
    return ModelIconKey.gemini;
  }
  if (s.contains('claude') ||
      s.contains('anthropic') ||
      s.contains('sonnet') ||
      s.contains('opus') ||
      s.contains('haiku')) {
    return ModelIconKey.claude;
  }
  if (s.contains('codex')) return ModelIconKey.codex;
  if (s.contains('gpt') ||
      s.contains('chatgpt') ||
      s.contains('openai') ||
      _openaiOSeriesRe.hasMatch(s)) {
    return ModelIconKey.openai;
  }
  if (s.contains('deepseek')) return ModelIconKey.deepseek;
  if (s.contains('qwen') || s.contains('qwq')) return ModelIconKey.qwen;
  if (_glmWordRe.hasMatch(s) || s.contains('glm-')) return ModelIconKey.glm;
  if (_grokWordRe.hasMatch(s) || s.contains('grok-')) return ModelIconKey.grok;
  if (_kimiWordRe.hasMatch(s) || s.contains('kimi-')) return ModelIconKey.kimi;
  if (s.contains('minimax') || s.contains('abab')) return ModelIconKey.minimax;
  if (s.contains('hunyuan') ||
      _tencentWordRe.hasMatch(s) ||
      _hyVersionRe.hasMatch(s)) {
    return ModelIconKey.hunyuan;
  }
  if (s.contains('mimo') || s.contains('xiaomi')) return ModelIconKey.mimo;
  if (s.contains('muse')) return ModelIconKey.muse;
  if (s.contains('llama') || _metaWordRe.hasMatch(s)) return ModelIconKey.llama;
  if (s.contains('mistral') ||
      s.contains('mixtral') ||
      s.contains('codestral') ||
      s.contains('pixtral')) {
    return ModelIconKey.mistral;
  }
  if (_cohereWordRe.hasMatch(s)) return ModelIconKey.cohere;
  if (_perplexityWordRe.hasMatch(s)) return ModelIconKey.perplexity;
  if (s.contains('nemotron') || s.contains('nvidia')) return ModelIconKey.nvidia;
  if (_phiRe.hasMatch(s)) return ModelIconKey.phi;
  if (_novaRe.hasMatch(s)) return ModelIconKey.nova;
  if (s.contains('opencode')) return ModelIconKey.opencode;
  if (s.contains('ensemble') || s.contains('sandbox')) {
    return ModelIconKey.ensemble;
  }
  return null;
}

ProviderGroupMeta resolveModelProviderGroup(UserModelOption model) {
  final customGroup = model.providerGroup?.trim();
  if (customGroup != null && customGroup.isNotEmpty) {
    final slug = customGroup
        .toLowerCase()
        .replaceAll(RegExp(r'[^a-z0-9]+'), '-')
        .replaceAll(RegExp(r'^-+|-+$'), '');
    final effectiveSlug = slug.isEmpty ? 'custom' : slug;
    if (effectiveSlug == 'opencode' || effectiveSlug == 'opencode-go') {
      // OpenCode Go gateways proxy models from many labs; unwrap detected lab
      // icons so models like DeepSeek, MiMo, or HY group under their own lab.
      final effectiveIcon =
          model.iconKey != ModelIconKey.spark &&
                  model.iconKey != ModelIconKey.opencode
              ? model.iconKey
              : (inferModelIconKey('${model.id} ${model.displayName}') ??
                  model.iconKey);
      if (effectiveIcon != ModelIconKey.spark &&
          effectiveIcon != ModelIconKey.opencode &&
          effectiveIcon != ModelIconKey.agent &&
          effectiveIcon != ModelIconKey.ensemble &&
          effectiveIcon != ModelIconKey.sandbox) {
        return _iconToGroup[effectiveIcon]!;
      }
      return _iconToGroup[ModelIconKey.opencode]!;
    }
    if (effectiveSlug == 'meta' ||
        effectiveSlug == 'llama' ||
        effectiveSlug == 'muse') {
      return _iconToGroup[ModelIconKey.llama]!;
    }
    final matchedIcon =
        effectiveSlug == 'your-agents' || effectiveSlug == 'shared-agents'
            ? ModelIconKey.agent
            : (inferModelIconKey(customGroup) ?? model.iconKey);
    final order = effectiveSlug == 'your-agents'
        ? 5
        : effectiveSlug == 'shared-agents'
            ? 7
            : effectiveSlug == 'opencode-zen'
                ? 88
                : 500;
    return ProviderGroupMeta(
      'custom:$effectiveSlug',
      customGroup,
      matchedIcon,
      order,
    );
  }
  if (model.kind == 'agent') {
    return _iconToGroup[ModelIconKey.agent]!;
  }
  final inferred = inferModelIconKey('${model.id} ${model.displayName}');
  // Generic gateway/fallback icons should not hide a recognized lab.
  if (inferred != null &&
      inferred != ModelIconKey.spark &&
      inferred != ModelIconKey.opencode &&
      inferred != ModelIconKey.sandbox &&
      inferred != ModelIconKey.ensemble &&
      (model.iconKey == ModelIconKey.spark ||
          model.iconKey == ModelIconKey.opencode ||
          model.iconKey == ModelIconKey.sandbox ||
          model.iconKey == ModelIconKey.ensemble)) {
    return _iconToGroup[inferred]!;
  }
  if (model.iconKey != ModelIconKey.spark) {
    final meta = _iconToGroup[model.iconKey];
    if (meta != null) return meta;
  }
  if (inferred != null && inferred != ModelIconKey.spark) {
    return _iconToGroup[inferred]!;
  }
  return const ProviderGroupMeta('other', 'Other', ModelIconKey.spark, 999);
}

List<ModelProviderGroup> groupModelsByProvider(List<UserModelOption> models) {
  final buckets = <String, ({ProviderGroupMeta meta, List<UserModelOption> models})>{};
  for (final model in models) {
    final meta = resolveModelProviderGroup(model);
    final existing = buckets[meta.key];
    if (existing == null) {
      buckets[meta.key] = (meta: meta, models: [model]);
    } else {
      existing.models.add(model);
    }
  }
  final list = buckets.values
      .map(
        (b) => ModelProviderGroup(
          key: b.meta.key,
          label: b.meta.label,
          iconKey: b.meta.iconKey,
          order: b.meta.order,
          models: b.models,
        ),
      )
      .toList();
  list.sort((a, b) {
    final cmp = a.order.compareTo(b.order);
    return cmp != 0 ? cmp : a.label.compareTo(b.label);
  });
  return list;
}

class Project {
  const Project({
    required this.id,
    required this.name,
    required this.description,
    required this.instructions,
    required this.createdAt,
    required this.updatedAt,
  });

  final String id;
  final String name;
  final String description;
  final String instructions;
  final int createdAt;
  final int updatedAt;

  factory Project.fromJson(Map<String, dynamic> json) {
    return Project(
      id: json['id']?.toString() ?? '',
      name: json['name']?.toString() ?? '',
      description: json['description']?.toString() ?? '',
      instructions: json['instructions']?.toString() ?? '',
      createdAt: (json['createdAt'] as num?)?.toInt() ?? 0,
      updatedAt: (json['updatedAt'] as num?)?.toInt() ?? 0,
    );
  }
}

class Conversation {
  const Conversation({
    required this.id,
    required this.userId,
    this.projectId,
    required this.title,
    required this.modelEntryId,
    required this.permissionPolicy,
    this.thinkingLevel,
    this.mcpServerIds,
    this.containerName,
    required this.containerStatus,
    this.pinned = false,
    this.messageCount,
    this.isRunning = false,
    this.shareMode,
    this.shareToken,
    this.sharedAt,
    this.shareExpiresAt,
    this.shareOneTime = false,
    required this.createdAt,
    required this.updatedAt,
  });

  final String id;
  final String userId;
  final String? projectId;
  final String title;
  final String modelEntryId;
  final PermissionPolicy permissionPolicy;
  final ThinkingLevel? thinkingLevel;
  final List<String>? mcpServerIds;
  final String? containerName;
  final String containerStatus;
  final bool pinned;
  final int? messageCount;
  final bool isRunning;
  final ChatShareMode? shareMode;
  final String? shareToken;
  final int? sharedAt;
  final int? shareExpiresAt;
  final bool shareOneTime;
  final int createdAt;
  final int updatedAt;

  Conversation copyWith({
    String? title,
    String? modelEntryId,
    PermissionPolicy? permissionPolicy,
    ThinkingLevel? thinkingLevel,
    List<String>? mcpServerIds,
    bool clearMcpServerIds = false,
    String? containerStatus,
    bool? pinned,
    int? messageCount,
    bool? isRunning,
    ChatShareMode? shareMode,
    bool clearShareMode = false,
    String? shareToken,
    bool clearShareToken = false,
    int? sharedAt,
    int? shareExpiresAt,
    bool clearShareExpiresAt = false,
    bool? shareOneTime,
    int? updatedAt,
  }) {
    return Conversation(
      id: id,
      userId: userId,
      projectId: projectId,
      title: title ?? this.title,
      modelEntryId: modelEntryId ?? this.modelEntryId,
      permissionPolicy: permissionPolicy ?? this.permissionPolicy,
      thinkingLevel: thinkingLevel ?? this.thinkingLevel,
      mcpServerIds:
          clearMcpServerIds ? null : (mcpServerIds ?? this.mcpServerIds),
      containerName: containerName,
      containerStatus: containerStatus ?? this.containerStatus,
      pinned: pinned ?? this.pinned,
      messageCount: messageCount ?? this.messageCount,
      isRunning: isRunning ?? this.isRunning,
      shareMode: clearShareMode ? null : (shareMode ?? this.shareMode),
      shareToken: clearShareToken ? null : (shareToken ?? this.shareToken),
      sharedAt: clearShareMode ? null : (sharedAt ?? this.sharedAt),
      shareExpiresAt:
          clearShareExpiresAt ? null : (shareExpiresAt ?? this.shareExpiresAt),
      shareOneTime: shareOneTime ?? this.shareOneTime,
      createdAt: createdAt,
      updatedAt: updatedAt ?? this.updatedAt,
    );
  }

  factory Conversation.fromJson(Map<String, dynamic> json) {
    return Conversation(
      id: json['id']?.toString() ?? '',
      userId: json['userId']?.toString() ?? '',
      projectId: json['projectId']?.toString(),
      title: json['title']?.toString() ?? 'New chat',
      modelEntryId: json['modelEntryId']?.toString() ?? '',
      permissionPolicy:
          PermissionPolicy.parse(json['permissionPolicy']) ?? PermissionPolicy.ask,
      thinkingLevel: ThinkingLevel.parse(json['thinkingLevel']),
      mcpServerIds: json['mcpServerIds'] is List
          ? (json['mcpServerIds'] as List)
              .map((e) => e.toString())
              .where((e) => e.trim().isNotEmpty)
              .toList()
          : null,
      containerName: json['containerName']?.toString(),
      containerStatus: json['containerStatus']?.toString() ?? 'none',
      pinned: json['pinned'] as bool? ?? false,
      messageCount: (json['messageCount'] as num?)?.toInt(),
      isRunning: json['isRunning'] as bool? ?? false,
      shareMode: ChatShareMode.parse(json['shareMode']),
      shareToken: json['shareToken']?.toString(),
      sharedAt: (json['sharedAt'] as num?)?.toInt(),
      shareExpiresAt: (json['shareExpiresAt'] as num?)?.toInt(),
      shareOneTime: json['shareOneTime'] as bool? ?? false,
      createdAt: (json['createdAt'] as num?)?.toInt() ?? 0,
      updatedAt: (json['updatedAt'] as num?)?.toInt() ?? 0,
    );
  }

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is Conversation &&
          other.id == id &&
          other.userId == userId &&
          other.projectId == projectId &&
          other.title == title &&
          other.modelEntryId == modelEntryId &&
          other.permissionPolicy == permissionPolicy &&
          other.thinkingLevel == thinkingLevel &&
          other.containerName == containerName &&
          other.containerStatus == containerStatus &&
          other.pinned == pinned &&
          other.messageCount == messageCount &&
          other.isRunning == isRunning &&
          other.shareMode == shareMode &&
          other.shareToken == shareToken &&
          other.sharedAt == sharedAt &&
          other.shareExpiresAt == shareExpiresAt &&
          other.shareOneTime == shareOneTime &&
          other.createdAt == createdAt &&
          other.updatedAt == updatedAt;

  @override
  int get hashCode => Object.hash(
        id,
        userId,
        projectId,
        title,
        modelEntryId,
        permissionPolicy,
        thinkingLevel,
        containerName,
        containerStatus,
        pinned,
        messageCount,
        isRunning,
        shareMode,
        shareToken,
        sharedAt,
        shareExpiresAt,
        shareOneTime,
        createdAt,
        updatedAt,
      );
}

class ChatAttachment {
  const ChatAttachment({
    required this.id,
    required this.name,
    required this.workspacePath,
    required this.mimeType,
    required this.size,
    required this.category,
    required this.attachedToContext,
  });

  final String id;
  final String name;
  final String workspacePath;
  final String mimeType;
  final int size;
  final String category;
  final bool attachedToContext;

  factory ChatAttachment.fromJson(Map<String, dynamic> json) {
    return ChatAttachment(
      id: json['id']?.toString() ?? '',
      name: json['name']?.toString() ?? '',
      workspacePath: json['workspacePath']?.toString() ?? '',
      mimeType: json['mimeType']?.toString() ?? 'application/octet-stream',
      size: (json['size'] as num?)?.toInt() ?? 0,
      category: json['category']?.toString() ?? 'binary',
      attachedToContext: json['attachedToContext'] as bool? ?? false,
    );
  }

  Map<String, dynamic> toJson() => {
        'id': id,
        'name': name,
        'workspacePath': workspacePath,
        'mimeType': mimeType,
        'size': size,
        'category': category,
        'attachedToContext': attachedToContext,
      };

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is ChatAttachment &&
          other.id == id &&
          other.name == name &&
          other.workspacePath == workspacePath &&
          other.mimeType == mimeType &&
          other.size == size &&
          other.category == category &&
          other.attachedToContext == attachedToContext;

  @override
  int get hashCode => Object.hash(
        id,
        name,
        workspacePath,
        mimeType,
        size,
        category,
        attachedToContext,
      );
}

class PendingComposerAttachment {
  const PendingComposerAttachment({
    required this.localId,
    required this.name,
    required this.size,
    required this.mimeType,
    required this.status,
    this.bytes,
    this.filePath,
    this.error,
    this.attachment,
  });

  final String localId;
  final String name;
  final int size;
  final String mimeType;
  final String status; // 'staged' | 'uploading' | 'ready' | 'error'
  final Uint8List? bytes;
  final String? filePath;
  final String? error;
  final ChatAttachment? attachment;

  PendingComposerAttachment copyWith({
    String? status,
    String? error,
    ChatAttachment? attachment,
  }) {
    return PendingComposerAttachment(
      localId: localId,
      name: name,
      size: size,
      mimeType: mimeType,
      status: status ?? this.status,
      bytes: bytes,
      filePath: filePath,
      error: error,
      attachment: attachment ?? this.attachment,
    );
  }
}

class PlanEntryItem {
  const PlanEntryItem({
    this.id,
    required this.content,
    required this.priority,
    required this.status,
    this.activeForm,
  });

  final String? id;
  final String content;
  final String priority;
  final String status; // 'pending' | 'in_progress' | 'completed' | 'cancelled' | 'failed'
  final String? activeForm;

  factory PlanEntryItem.fromJson(Map<String, dynamic> json) {
    return PlanEntryItem(
      id: json['id']?.toString(),
      content: json['content']?.toString() ?? '',
      priority: json['priority']?.toString() ?? 'medium',
      status: json['status']?.toString() ?? 'pending',
      activeForm: json['activeForm']?.toString(),
    );
  }

  Map<String, dynamic> toJson() => {
        if (id != null) 'id': id,
        'content': content,
        'priority': priority,
        'status': status,
        if (activeForm != null) 'activeForm': activeForm,
      };

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is PlanEntryItem &&
          other.id == id &&
          other.content == content &&
          other.priority == priority &&
          other.status == status &&
          other.activeForm == activeForm;

  @override
  int get hashCode => Object.hash(id, content, priority, status, activeForm);
}

class ToolCallContentPart {
  const ToolCallContentPart({
    required this.type,
    this.text,
    this.path,
    this.oldText,
    this.newText,
    this.mimeType,
    this.data,
    this.uri,
  });

  final String type;
  final String? text;
  final String? path;
  final String? oldText;
  final String? newText;
  final String? mimeType;
  final String? data;
  final String? uri;

  factory ToolCallContentPart.fromJson(Map<String, dynamic> json) {
    final outerType = json['type']?.toString() ?? 'text';
    final inner =
        outerType == 'content' && json['content'] is Map<String, dynamic>
            ? json['content'] as Map<String, dynamic>
            : null;
    if (inner != null) {
      return ToolCallContentPart(
        type: inner['type']?.toString() ?? outerType,
        text: inner['text']?.toString() ?? json['text']?.toString(),
        path: json['path']?.toString() ?? inner['path']?.toString(),
        oldText: json['oldText']?.toString(),
        newText: json['newText']?.toString(),
        mimeType: inner['mimeType']?.toString() ?? json['mimeType']?.toString(),
        data: inner['data']?.toString() ?? json['data']?.toString(),
        uri: inner['uri']?.toString() ?? json['uri']?.toString(),
      );
    }
    return ToolCallContentPart(
      type: outerType,
      text: json['text']?.toString(),
      path: json['path']?.toString(),
      oldText: json['oldText']?.toString(),
      newText: json['newText']?.toString(),
      mimeType: json['mimeType']?.toString(),
      data: json['data']?.toString(),
      uri: json['uri']?.toString(),
    );
  }

  Map<String, dynamic> toJson() => {
        'type': type,
        if (text != null) 'text': text,
        if (path != null) 'path': path,
        if (oldText != null) 'oldText': oldText,
        if (newText != null) 'newText': newText,
        if (mimeType != null) 'mimeType': mimeType,
        if (data != null) 'data': data,
        if (uri != null) 'uri': uri,
      };

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is ToolCallContentPart &&
          other.type == type &&
          other.text == text &&
          other.path == path &&
          other.oldText == oldText &&
          other.newText == newText &&
          other.mimeType == mimeType &&
          other.data == data &&
          other.uri == uri;

  @override
  int get hashCode =>
      Object.hash(type, text, path, oldText, newText, mimeType, data, uri);
}

class ToolCallItem {
  const ToolCallItem({
    required this.toolCallId,
    required this.title,
    this.name,
    this.kind,
    required this.status,
    this.rawInput,
    this.rawOutput,
    this.content = const [],
  });

  final String toolCallId;
  final String title;
  final String? name;
  final String? kind;
  final String status; // 'pending' | 'in_progress' | 'completed' | 'failed'
  final Object? rawInput;
  final Object? rawOutput;
  final List<ToolCallContentPart> content;

  factory ToolCallItem.fromJson(Map<String, dynamic> json) {
    final partsRaw = json['content'];
    return ToolCallItem(
      toolCallId: json['toolCallId']?.toString() ?? '',
      title: json['title']?.toString() ?? 'Tool',
      name: json['name']?.toString(),
      kind: json['kind']?.toString(),
      status: json['status']?.toString() ?? 'pending',
      rawInput: json['rawInput'],
      rawOutput: json['rawOutput'],
      content: partsRaw is List
          ? partsRaw
              .whereType<Map<String, dynamic>>()
              .map(ToolCallContentPart.fromJson)
              .toList()
          : const [],
    );
  }

  Map<String, dynamic> toJson() => {
        'toolCallId': toolCallId,
        'title': title,
        if (name != null) 'name': name,
        if (kind != null) 'kind': kind,
        'status': status,
        if (rawInput != null) 'rawInput': rawInput,
        if (rawOutput != null) 'rawOutput': rawOutput,
        if (content.isNotEmpty)
          'content': content.map((c) => c.toJson()).toList(),
      };

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is ToolCallItem &&
          other.toolCallId == toolCallId &&
          other.title == title &&
          other.name == name &&
          other.kind == kind &&
          other.status == status &&
          _jsonValueEquals(other.rawInput, rawInput) &&
          _jsonValueEquals(other.rawOutput, rawOutput) &&
          _listEquals(other.content, content);

  @override
  int get hashCode => Object.hash(
        toolCallId,
        title,
        name,
        kind,
        status,
        content.length,
      );
}

class PermissionOptionItem {
  const PermissionOptionItem({
    required this.optionId,
    required this.name,
    required this.kind,
  });

  final String optionId;
  final String name;
  final String kind;

  factory PermissionOptionItem.fromJson(Map<String, dynamic> json) {
    return PermissionOptionItem(
      optionId: json['optionId']?.toString() ?? '',
      name: json['name']?.toString() ?? '',
      kind: json['kind']?.toString() ?? 'allow_once',
    );
  }

  Map<String, dynamic> toJson() => {
        'optionId': optionId,
        'name': name,
        'kind': kind,
      };

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is PermissionOptionItem &&
          other.optionId == optionId &&
          other.name == name &&
          other.kind == kind;

  @override
  int get hashCode => Object.hash(optionId, name, kind);
}

class PermissionRequestItem {
  const PermissionRequestItem({
    required this.requestId,
    required this.sessionId,
    this.toolCallId,
    this.toolTitle,
    this.toolName,
    this.toolRawInput,
    required this.options,
    required this.status,
    this.selectedOptionId,
  });

  final String requestId;
  final String sessionId;
  final String? toolCallId;
  final String? toolTitle;
  final String? toolName;
  final Object? toolRawInput;
  final List<PermissionOptionItem> options;
  final String status; // 'pending' | 'resolved' | 'cancelled'
  final String? selectedOptionId;

  /// Outcome label once answered, null while pending.
  String? get decisionLabel {
    if (status == 'pending') return null;
    if (status == 'cancelled') return 'Cancelled';
    final rejected = options.any(
      (o) => o.optionId == selectedOptionId && o.kind.startsWith('reject'),
    );
    return rejected ? 'Declined' : 'Accepted';
  }

  PermissionRequestItem copyWith({String? status, String? selectedOptionId}) {
    return PermissionRequestItem(
      requestId: requestId,
      sessionId: sessionId,
      toolCallId: toolCallId,
      toolTitle: toolTitle,
      toolName: toolName,
      toolRawInput: toolRawInput,
      options: options,
      status: status ?? this.status,
      selectedOptionId: selectedOptionId ?? this.selectedOptionId,
    );
  }

  factory PermissionRequestItem.fromJson(Map<String, dynamic> json) {
    final tc = json['toolCall'] is Map<String, dynamic>
        ? json['toolCall'] as Map<String, dynamic>
        : const <String, dynamic>{};
    final opts = json['options'] is List
        ? (json['options'] as List)
            .whereType<Map<String, dynamic>>()
            .map(PermissionOptionItem.fromJson)
            .toList()
        : const <PermissionOptionItem>[];
    return PermissionRequestItem(
      requestId: json['requestId']?.toString() ?? '',
      sessionId: json['sessionId']?.toString() ?? '',
      toolCallId: tc['toolCallId']?.toString(),
      toolTitle: tc['title']?.toString(),
      toolName: tc['name']?.toString(),
      toolRawInput: tc['rawInput'],
      options: opts,
      status: json['status']?.toString() ?? 'pending',
      selectedOptionId: json['selectedOptionId']?.toString(),
    );
  }

  Map<String, dynamic> toJson() => {
        'requestId': requestId,
        'sessionId': sessionId,
        'toolCall': {
          if (toolCallId != null) 'toolCallId': toolCallId,
          if (toolTitle != null) 'title': toolTitle,
          if (toolName != null) 'name': toolName,
          if (toolRawInput != null) 'rawInput': toolRawInput,
        },
        'options': options.map((o) => o.toJson()).toList(),
        'status': status,
        if (selectedOptionId != null) 'selectedOptionId': selectedOptionId,
      };

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is PermissionRequestItem &&
          other.requestId == requestId &&
          other.sessionId == sessionId &&
          other.toolCallId == toolCallId &&
          other.toolTitle == toolTitle &&
          other.toolName == toolName &&
          _jsonValueEquals(other.toolRawInput, toolRawInput) &&
          _listEquals(other.options, options) &&
          other.status == status &&
          other.selectedOptionId == selectedOptionId;

  @override
  int get hashCode => Object.hash(
        requestId,
        sessionId,
        toolTitle,
        toolName,
        options.length,
        status,
        selectedOptionId,
      );
}

class AcpTraceEntry {
  const AcpTraceEntry({
    required this.timestamp,
    required this.direction,
    required this.method,
    required this.summary,
  });

  final int timestamp;
  final String direction;
  final String method;
  final String summary;

  factory AcpTraceEntry.fromJson(Map<String, dynamic> json) {
    return AcpTraceEntry(
      timestamp: (json['timestamp'] as num?)?.toInt() ?? 0,
      direction: json['direction']?.toString() ?? 'system',
      method: json['method']?.toString() ?? '',
      summary: json['summary']?.toString() ?? '',
    );
  }

  Map<String, dynamic> toJson() => {
        'timestamp': timestamp,
        'direction': direction,
        'method': method,
        'summary': summary,
      };

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is AcpTraceEntry &&
          other.timestamp == timestamp &&
          other.direction == direction &&
          other.method == method &&
          other.summary == summary;

  @override
  int get hashCode => Object.hash(timestamp, direction, method, summary);
}

class ArtifactItem {
  const ArtifactItem({
    required this.id,
    required this.conversationId,
    required this.userId,
    this.messageId,
    required this.title,
    required this.filePath,
    required this.type,
    this.language,
    required this.content,
    required this.version,
    required this.createdAt,
    required this.updatedAt,
  });

  final String id;
  final String conversationId;
  final String userId;
  final String? messageId;
  final String title;
  final String filePath;
  final String type; // 'html' | 'react' | 'svg' | 'mermaid' | 'markdown' | 'csv' | 'code'
  final String? language;
  final String content;
  final int version;
  final int createdAt;
  final int updatedAt;

  factory ArtifactItem.fromJson(Map<String, dynamic> json) {
    return ArtifactItem(
      id: json['id']?.toString() ?? '',
      conversationId: json['conversationId']?.toString() ?? '',
      userId: json['userId']?.toString() ?? '',
      messageId: json['messageId']?.toString(),
      title: json['title']?.toString() ?? 'Artifact',
      filePath: json['filePath']?.toString() ?? '',
      type: json['type']?.toString() ?? 'code',
      language: json['language']?.toString(),
      content: json['content']?.toString() ?? '',
      version: (json['version'] as num?)?.toInt() ?? 1,
      createdAt: (json['createdAt'] as num?)?.toInt() ?? 0,
      updatedAt: (json['updatedAt'] as num?)?.toInt() ?? 0,
    );
  }

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is ArtifactItem &&
          other.id == id &&
          other.conversationId == conversationId &&
          other.userId == userId &&
          other.messageId == messageId &&
          other.title == title &&
          other.filePath == filePath &&
          other.type == type &&
          other.language == language &&
          other.content == content &&
          other.version == version &&
          other.createdAt == createdAt &&
          other.updatedAt == updatedAt;

  @override
  int get hashCode => Object.hash(
        id,
        conversationId,
        userId,
        messageId,
        title,
        filePath,
        type,
        language,
        content,
        version,
        createdAt,
        updatedAt,
      );
}

class MessageBlock {
  const MessageBlock({
    required this.id,
    required this.type,
    this.text = '',
    this.toolCallId,
    this.artifactId,
  });

  final String id;
  final String type; // 'thought' | 'text' | 'tool_call' | 'artifact'
  final String text;
  final String? toolCallId;
  final String? artifactId;

  MessageBlock copyWith({String? text}) {
    return MessageBlock(
      id: id,
      type: type,
      text: text ?? this.text,
      toolCallId: toolCallId,
      artifactId: artifactId,
    );
  }

  factory MessageBlock.fromJson(Map<String, dynamic> json) {
    return MessageBlock(
      id: json['id']?.toString() ?? '',
      type: json['type']?.toString() ?? 'text',
      text: json['text']?.toString() ?? '',
      toolCallId: json['toolCallId']?.toString(),
      artifactId: json['artifactId']?.toString(),
    );
  }

  Map<String, dynamic> toJson() => {
        'id': id,
        'type': type,
        'text': text,
        if (toolCallId != null) 'toolCallId': toolCallId,
        if (artifactId != null) 'artifactId': artifactId,
      };

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is MessageBlock &&
          other.id == id &&
          other.type == type &&
          other.text == text &&
          other.toolCallId == toolCallId &&
          other.artifactId == artifactId;

  @override
  int get hashCode => Object.hash(id, type, text, toolCallId, artifactId);
}

class ChatMessage {
  const ChatMessage({
    required this.id,
    required this.conversationId,
    required this.userId,
    required this.role,
    required this.content,
    this.attachments = const [],
    this.thought,
    this.blocks = const [],
    this.toolCalls = const [],
    this.plan = const [],
    this.permissions = const [],
    this.trace = const [],
    this.modelEntryId,
    this.modelDisplayName,
    this.stopReason,
    this.error,
    this.isStreaming = false,
    required this.createdAt,
    this.parentId,
    this.selectedChildId,
    this.versionIndex = 0,
    this.versionCount = 1,
    this.siblingIds = const [],
  });

  final String id;
  final String conversationId;
  final String userId;
  final String role; // 'user' | 'assistant'
  final String content;
  final List<ChatAttachment> attachments;
  final String? thought;
  final List<MessageBlock> blocks;
  final List<ToolCallItem> toolCalls;
  final List<PlanEntryItem> plan;
  final List<PermissionRequestItem> permissions;
  final List<AcpTraceEntry> trace;
  final String? modelEntryId;
  final String? modelDisplayName;
  final String? stopReason;
  final String? error;
  final bool isStreaming;
  final int createdAt;
  final String? parentId;
  final String? selectedChildId;
  final int versionIndex;
  final int versionCount;
  final List<String> siblingIds;

  int get completenessScore =>
      content.length +
      (thought?.length ?? 0) +
      blocks.length * 16 +
      toolCalls.length * 32 +
      plan.length * 16 +
      permissions.length * 16;

  ChatMessage copyWith({
    String? content,
    List<ChatAttachment>? attachments,
    String? thought,
    List<MessageBlock>? blocks,
    List<ToolCallItem>? toolCalls,
    List<PlanEntryItem>? plan,
    List<PermissionRequestItem>? permissions,
    List<AcpTraceEntry>? trace,
    String? stopReason,
    String? error,
    bool? isStreaming,
    String? parentId,
    String? selectedChildId,
    int? versionIndex,
    int? versionCount,
    List<String>? siblingIds,
  }) {
    return ChatMessage(
      id: id,
      conversationId: conversationId,
      userId: userId,
      role: role,
      content: content ?? this.content,
      attachments: attachments ?? this.attachments,
      thought: thought ?? this.thought,
      blocks: blocks ?? this.blocks,
      toolCalls: toolCalls ?? this.toolCalls,
      plan: plan ?? this.plan,
      permissions: permissions ?? this.permissions,
      trace: trace ?? this.trace,
      modelEntryId: modelEntryId,
      modelDisplayName: modelDisplayName,
      stopReason: stopReason ?? this.stopReason,
      error: error ?? this.error,
      isStreaming: isStreaming ?? this.isStreaming,
      createdAt: createdAt,
      parentId: parentId ?? this.parentId,
      selectedChildId: selectedChildId ?? this.selectedChildId,
      versionIndex: versionIndex ?? this.versionIndex,
      versionCount: versionCount ?? this.versionCount,
      siblingIds: siblingIds ?? this.siblingIds,
    );
  }

  factory ChatMessage.fromJson(Map<String, dynamic> json) {
    final rawVersionIndex = (json['versionIndex'] as num?)?.toInt() ?? 0;
    final rawVersionCount = (json['versionCount'] as num?)?.toInt() ?? 1;
    return ChatMessage(
      id: json['id']?.toString() ?? '',
      conversationId: json['conversationId']?.toString() ?? '',
      userId: json['userId']?.toString() ?? '',
      role: json['role']?.toString() ?? 'assistant',
      content: json['content']?.toString() ?? '',
      attachments: (json['attachments'] as List?)
              ?.whereType<Map<String, dynamic>>()
              .map(ChatAttachment.fromJson)
              .toList() ??
          const [],
      thought: json['thought']?.toString(),
      blocks: (json['blocks'] as List?)
              ?.whereType<Map<String, dynamic>>()
              .map(MessageBlock.fromJson)
              .toList() ??
          const [],
      toolCalls: (json['toolCalls'] as List?)
              ?.whereType<Map<String, dynamic>>()
              .map(ToolCallItem.fromJson)
              .toList() ??
          const [],
      plan: (json['plan'] as List?)
              ?.whereType<Map<String, dynamic>>()
              .map(PlanEntryItem.fromJson)
              .toList() ??
          const [],
      permissions: (json['permissions'] as List?)
              ?.whereType<Map<String, dynamic>>()
              .map(PermissionRequestItem.fromJson)
              .toList() ??
          const [],
      trace: (json['trace'] as List?)
              ?.whereType<Map<String, dynamic>>()
              .map(AcpTraceEntry.fromJson)
              .toList() ??
          const [],
      modelEntryId: json['modelEntryId']?.toString(),
      modelDisplayName: json['modelDisplayName']?.toString(),
      stopReason: json['stopReason']?.toString(),
      error: json['error']?.toString(),
      isStreaming: json['isStreaming'] as bool? ?? false,
      createdAt: (json['createdAt'] as num?)?.toInt() ?? 0,
      parentId: json['parentId']?.toString(),
      selectedChildId: json['selectedChildId']?.toString(),
      versionIndex: rawVersionIndex < 0 ? 0 : rawVersionIndex,
      versionCount: rawVersionCount < 1 ? 1 : rawVersionCount,
      siblingIds: (json['siblingIds'] as List?)
              ?.map((e) => e.toString())
              .toList() ??
          const [],
    );
  }

  Map<String, dynamic> toJson() => {
        'id': id,
        'conversationId': conversationId,
        'userId': userId,
        'role': role,
        'content': content,
        'attachments': attachments.map((a) => a.toJson()).toList(),
        if (thought != null) 'thought': thought,
        'blocks': blocks.map((b) => b.toJson()).toList(),
        'toolCalls': toolCalls.map((t) => t.toJson()).toList(),
        'plan': plan.map((p) => p.toJson()).toList(),
        'permissions': permissions.map((p) => p.toJson()).toList(),
        'trace': trace.map((t) => t.toJson()).toList(),
        if (modelEntryId != null) 'modelEntryId': modelEntryId,
        if (modelDisplayName != null) 'modelDisplayName': modelDisplayName,
        if (stopReason != null) 'stopReason': stopReason,
        if (error != null) 'error': error,
        'isStreaming': isStreaming,
        'createdAt': createdAt,
        'parentId': parentId,
        'selectedChildId': selectedChildId,
        'versionIndex': versionIndex,
        'versionCount': versionCount,
        'siblingIds': siblingIds,
      };

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is ChatMessage &&
          other.id == id &&
          other.conversationId == conversationId &&
          other.userId == userId &&
          other.role == role &&
          other.content == content &&
          _listEquals(other.attachments, attachments) &&
          other.thought == thought &&
          _listEquals(other.blocks, blocks) &&
          _listEquals(other.toolCalls, toolCalls) &&
          _listEquals(other.plan, plan) &&
          _listEquals(other.permissions, permissions) &&
          _listEquals(other.trace, trace) &&
          other.modelEntryId == modelEntryId &&
          other.modelDisplayName == modelDisplayName &&
          other.stopReason == stopReason &&
          other.error == error &&
          other.isStreaming == isStreaming &&
          other.createdAt == createdAt &&
          other.parentId == parentId &&
          other.selectedChildId == selectedChildId &&
          other.versionIndex == versionIndex &&
          other.versionCount == versionCount &&
          _listEquals(other.siblingIds, siblingIds);

  @override
  int get hashCode => Object.hashAll([
        id,
        conversationId,
        userId,
        role,
        content,
        attachments.length,
        thought,
        blocks.length,
        toolCalls.length,
        plan.length,
        permissions.length,
        trace.length,
        modelEntryId,
        modelDisplayName,
        stopReason,
        error,
        isStreaming,
        createdAt,
        parentId,
        selectedChildId,
        versionIndex,
        versionCount,
        siblingIds.length,
      ]);
}

class ContainerProgress {
  const ContainerProgress({
    required this.step,
    required this.progress,
    required this.label,
  });

  final String step;
  final int progress;
  final String label;

  factory ContainerProgress.fromJson(Map<String, dynamic> json) {
    return ContainerProgress(
      step: json['step']?.toString() ?? 'container',
      progress: (json['progress'] as num?)?.toInt() ?? 0,
      label: json['label']?.toString() ?? 'Preparing workspace...',
    );
  }

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is ContainerProgress &&
          other.step == step &&
          other.progress == progress &&
          other.label == label;

  @override
  int get hashCode => Object.hash(step, progress, label);
}

class AcpModeOption {
  const AcpModeOption({
    required this.id,
    required this.name,
    this.description,
  });

  final String id;
  final String name;
  final String? description;

  factory AcpModeOption.fromJson(Map<String, dynamic> json) {
    return AcpModeOption(
      id: json['id']?.toString() ?? '',
      name: json['name']?.toString() ?? '',
      description: json['description']?.toString(),
    );
  }

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is AcpModeOption &&
          other.id == id &&
          other.name == name &&
          other.description == description;

  @override
  int get hashCode => Object.hash(id, name, description);
}

class AcpModeState {
  const AcpModeState({
    required this.currentModeId,
    required this.availableModes,
  });

  final String currentModeId;
  final List<AcpModeOption> availableModes;

  factory AcpModeState.fromJson(Map<String, dynamic> json) {
    return AcpModeState(
      currentModeId: json['currentModeId']?.toString() ?? '',
      availableModes: (json['availableModes'] as List?)
              ?.whereType<Map<String, dynamic>>()
              .map(AcpModeOption.fromJson)
              .toList() ??
          const [],
    );
  }

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is AcpModeState &&
          other.currentModeId == currentModeId &&
          _listEquals(other.availableModes, availableModes);

  @override
  int get hashCode => Object.hash(currentModeId, availableModes.length);
}

class ContextBreakdownSegment {
  const ContextBreakdownSegment({
    required this.key,
    required this.label,
    required this.tokens,
    required this.percent,
  });

  final String key;
  final String label;
  final int tokens;
  final double percent;

  factory ContextBreakdownSegment.fromJson(Map<String, dynamic> json) {
    return ContextBreakdownSegment(
      key: json['key']?.toString() ?? 'messages',
      label: json['label']?.toString() ?? 'Messages',
      tokens: (json['tokens'] as num?)?.toInt() ?? 0,
      percent: (json['percent'] as num?)?.toDouble() ?? 0,
    );
  }

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is ContextBreakdownSegment &&
          other.key == key &&
          other.label == label &&
          other.tokens == tokens &&
          other.percent == percent;

  @override
  int get hashCode => Object.hash(key, label, tokens, percent);
}

class ConversationContextUsage {
  const ConversationContextUsage({
    required this.usedTokens,
    required this.contextWindowTokens,
    required this.usedPercent,
    required this.thresholdPercent,
    required this.source,
    required this.compactedCount,
    this.canCompact = false,
    this.isCompacting = false,
    this.segments = const [],
  });

  final int usedTokens;
  final int contextWindowTokens;
  final double usedPercent;
  final double thresholdPercent;
  final String source;
  final int compactedCount;
  final bool canCompact;
  final bool isCompacting;
  final List<ContextBreakdownSegment> segments;

  factory ConversationContextUsage.fromJson(Map<String, dynamic> json) {
    return ConversationContextUsage(
      usedTokens: (json['usedTokens'] as num?)?.toInt() ?? 0,
      contextWindowTokens: (json['contextWindowTokens'] as num?)?.toInt() ?? 128000,
      usedPercent: (json['usedPercent'] as num?)?.toDouble() ?? 0,
      thresholdPercent: (json['thresholdPercent'] as num?)?.toDouble() ?? 85,
      source: json['source']?.toString() ?? 'estimated',
      compactedCount: (json['compactedCount'] as num?)?.toInt() ?? 0,
      canCompact: json['canCompact'] as bool? ?? false,
      isCompacting: json['isCompacting'] as bool? ?? false,
      segments: (json['segments'] as List?)
              ?.whereType<Map<String, dynamic>>()
              .map(ContextBreakdownSegment.fromJson)
              .toList() ??
          const [],
    );
  }

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is ConversationContextUsage &&
          other.usedTokens == usedTokens &&
          other.contextWindowTokens == contextWindowTokens &&
          other.usedPercent == usedPercent &&
          other.thresholdPercent == thresholdPercent &&
          other.source == source &&
          other.compactedCount == compactedCount &&
          other.canCompact == canCompact &&
          other.isCompacting == isCompacting &&
          _listEquals(other.segments, segments);

  @override
  int get hashCode => Object.hash(
        usedTokens,
        contextWindowTokens,
        usedPercent,
        thresholdPercent,
        source,
        compactedCount,
        canCompact,
        isCompacting,
        segments.length,
      );
}

class SessionRuntimeState {
  const SessionRuntimeState({
    required this.conversationId,
    required this.status,
    required this.containerStatus,
    this.progress,
    this.modes,
    this.permissionPolicy,
    this.thinkingLevel,
    this.contextUsage,
    this.notice,
    this.error,
  });

  final String conversationId;
  final String status;
  final String containerStatus;
  final ContainerProgress? progress;
  final AcpModeState? modes;
  final PermissionPolicy? permissionPolicy;
  final ThinkingLevel? thinkingLevel;
  final ConversationContextUsage? contextUsage;
  final String? notice;
  final String? error;

  factory SessionRuntimeState.fromJson(Map<String, dynamic> json) {
    return SessionRuntimeState(
      conversationId: json['conversationId']?.toString() ?? '',
      status: json['status']?.toString() ?? 'idle',
      containerStatus: json['containerStatus']?.toString() ?? 'none',
      progress: json['progress'] is Map<String, dynamic>
          ? ContainerProgress.fromJson(json['progress'] as Map<String, dynamic>)
          : null,
      modes: json['modes'] is Map<String, dynamic>
          ? AcpModeState.fromJson(json['modes'] as Map<String, dynamic>)
          : null,
      permissionPolicy: PermissionPolicy.parse(json['permissionPolicy']),
      thinkingLevel: ThinkingLevel.parse(json['thinkingLevel']),
      contextUsage: json['contextUsage'] is Map<String, dynamic>
          ? ConversationContextUsage.fromJson(json['contextUsage'] as Map<String, dynamic>)
          : null,
      notice: json['notice']?.toString(),
      error: json['error']?.toString(),
    );
  }

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is SessionRuntimeState &&
          other.conversationId == conversationId &&
          other.status == status &&
          other.containerStatus == containerStatus &&
          other.progress == progress &&
          other.modes == modes &&
          other.permissionPolicy == permissionPolicy &&
          other.thinkingLevel == thinkingLevel &&
          other.contextUsage == contextUsage &&
          other.notice == notice &&
          other.error == error;

  @override
  int get hashCode => Object.hash(
        conversationId,
        status,
        containerStatus,
        progress,
        modes,
        permissionPolicy,
        thinkingLevel,
        contextUsage,
        notice,
        error,
      );
}

class QueuedPromptItem {
  const QueuedPromptItem({
    required this.id,
    required this.conversationId,
    required this.content,
    required this.modelEntryId,
    required this.createdAt,
  });

  final String id;
  final String conversationId;
  final String content;
  final String modelEntryId;
  final int createdAt;

  factory QueuedPromptItem.fromJson(Map<String, dynamic> json) {
    return QueuedPromptItem(
      id: json['id']?.toString() ?? '',
      conversationId: json['conversationId']?.toString() ?? '',
      content: json['content']?.toString() ?? '',
      modelEntryId: json['modelEntryId']?.toString() ?? '',
      createdAt: (json['createdAt'] as num?)?.toInt() ?? 0,
    );
  }
}

const Map<PermissionPolicy, int> _policyRank = {
  PermissionPolicy.ask: 0,
  PermissionPolicy.autoRead: 1,
  PermissionPolicy.autoAll: 2,
};

PermissionPolicy clampPermissionPolicy(
  PermissionPolicy? policy,
  PermissionPolicy? maxPolicy,
) {
  final norm = policy ?? PermissionPolicy.ask;
  final maxNorm = maxPolicy ?? PermissionPolicy.autoAll;
  return (_policyRank[norm]! <= _policyRank[maxNorm]!) ? norm : maxNorm;
}

bool isPermissionPolicyAllowed(
  PermissionPolicy policy,
  PermissionPolicy? maxPolicy,
) {
  final maxNorm = maxPolicy ?? PermissionPolicy.autoAll;
  return _policyRank[policy]! <= _policyRank[maxNorm]!;
}

const Set<String> _fullAutoPermissionModes = {
  'bypasspermissions',
  'bypass-permissions',
  'bypass',
  'dontask',
  'dont-ask',
  'yolo',
  'agent-full-access',
  'full-access',
};

const Set<String> _knownPermissionModes = {
  ..._fullAutoPermissionModes,
  'accept-edits',
  'acceptedits',
  'auto',
  'autoedit',
  'auto-edit',
  'auto-approve',
  'read-only',
  'readonly',
  'suggest',
};

bool hasFullAutoPermissionMode(List<AcpModeOption>? modes) {
  if (modes == null || modes.isEmpty) return false;
  return modes.any(
    (m) => _fullAutoPermissionModes.contains(m.id.trim().toLowerCase()),
  );
}

bool isAgentPermissionModeList(List<AcpModeOption>? modes) {
  if (modes == null || modes.isEmpty) return false;
  final ids = modes.map((m) => m.id.trim().toLowerCase()).toList();
  if (ids.any(_knownPermissionModes.contains)) return true;
  return ids.contains('default') && ids.contains('plan');
}

PermissionPolicy derivePermissionPolicyForMode(
  String modeId,
  PermissionPolicy currentPolicy,
) {
  final lower = modeId.trim().toLowerCase();
  if (_fullAutoPermissionModes.contains(lower)) {
    return PermissionPolicy.autoAll;
  }
  if (lower == 'plan' || lower == 'read-only' || lower == 'readonly') {
    return PermissionPolicy.autoRead;
  }
  if (lower == 'default' ||
      lower == 'ask' ||
      lower == 'accept-edits' ||
      lower == 'acceptedits' ||
      lower == 'autoedit' ||
      lower == 'auto-edit' ||
      lower == 'auto' ||
      lower == 'auto-approve' ||
      lower == 'suggest') {
    return currentPolicy == PermissionPolicy.autoRead && lower == 'default'
        ? PermissionPolicy.autoRead
        : PermissionPolicy.ask;
  }
  return currentPolicy;
}

bool shouldShowPermissionPolicyControl(
  List<AcpModeOption>? modes,
  String? currentModeId,
  PermissionPolicy permissionPolicy,
) {
  if (!hasFullAutoPermissionMode(modes)) return true;
  if (currentModeId == null || currentModeId.isEmpty) return true;
  return derivePermissionPolicyForMode(currentModeId, permissionPolicy) !=
      permissionPolicy;
}

String detectMimeType(String filename) {
  final dot = filename.lastIndexOf('.');
  final ext = dot >= 0 ? filename.substring(dot + 1).toLowerCase() : '';
  switch (ext) {
    case 'png':
      return 'image/png';
    case 'jpg':
    case 'jpeg':
      return 'image/jpeg';
    case 'webp':
      return 'image/webp';
    case 'gif':
      return 'image/gif';
    case 'svg':
      return 'image/svg+xml';
    case 'ico':
      return 'image/x-icon';
    case 'avif':
      return 'image/avif';
    case 'bmp':
      return 'image/bmp';
    case 'mp4':
      return 'video/mp4';
    case 'webm':
      return 'video/webm';
    case 'mov':
      return 'video/quicktime';
    case 'm4v':
      return 'video/x-m4v';
    case 'mkv':
      return 'video/x-matroska';
    case 'avi':
      return 'video/x-msvideo';
    case 'pdf':
      return 'application/pdf';
    case 'json':
      return 'application/json';
    case 'md':
      return 'text/markdown';
    case 'txt':
    case 'log':
      return 'text/plain';
    case 'csv':
      return 'text/csv';
    case 'html':
      return 'text/html';
    case 'dart':
    case 'ts':
    case 'tsx':
    case 'js':
    case 'py':
    case 'rs':
    case 'go':
    case 'kt':
    case 'swift':
    case 'yaml':
    case 'yml':
      return 'text/plain';
    default:
      return 'application/octet-stream';
  }
}

/// Normalizes LaTeX delimiters (`\[...\]` and `\(...\)`) into `$$...$$` and `$...$`
/// outside fenced code blocks and inline code spans.
String normalizeLatexDelimiters(String markdown) {
  if (markdown.isEmpty ||
      (!markdown.contains(r'\[') && !markdown.contains(r'\('))) {
    return markdown;
  }
  final lines = markdown.split('\n');
  final out = <String>[];
  var inFence = false;
  var fenceChar = '';
  var fenceLen = 0;

  var i = 0;
  final fenceStartRe = RegExp(r'^ {0,3}(`{3,}|~{3,})(.*)$');
  while (i < lines.length) {
    final line = lines[i];
    final fenceMatch = fenceStartRe.firstMatch(line);

    if (!inFence && fenceMatch != null) {
      inFence = true;
      fenceChar = fenceMatch.group(1)![0];
      fenceLen = fenceMatch.group(1)!.length;
      out.add(line);
      i++;
      continue;
    }

    if (inFence) {
      out.add(line);
      final closeRe = RegExp('^ {0,3}${RegExp.escape(fenceChar)}{$fenceLen,}\\s*\$');
      if (closeRe.hasMatch(line)) {
        inFence = false;
        fenceChar = '';
        fenceLen = 0;
      }
      i++;
      continue;
    }

    final chunkLines = <String>[];
    while (i < lines.length && !fenceStartRe.hasMatch(lines[i])) {
      chunkLines.add(lines[i]);
      i++;
    }
    out.add(_transformOutsideInlineCode(chunkLines.join('\n')));
  }
  return out.join('\n');
}

String _transformOutsideInlineCode(String text) {
  final buf = StringBuffer();
  var pos = 0;
  final len = text.length;
  while (pos < len) {
    if (text[pos] == '`') {
      var tickLen = 1;
      while (pos + tickLen < len && text[pos + tickLen] == '`') {
        tickLen++;
      }
      final closeMarker = '`' * tickLen;
      final closeIdx = text.indexOf(closeMarker, pos + tickLen);
      if (closeIdx != -1) {
        buf.write(text.substring(pos, closeIdx + tickLen));
        pos = closeIdx + tickLen;
        continue;
      }
      buf.write(text.substring(pos, pos + tickLen));
      pos += tickLen;
      continue;
    }
    final nextTick = text.indexOf('`', pos);
    final segment = nextTick == -1 ? text.substring(pos) : text.substring(pos, nextTick);
    buf.write(_replaceMathDelimiters(segment));
    pos = nextTick == -1 ? len : nextTick;
  }
  return buf.toString();
}

bool _isEscaped(String str, int index) {
  var backslashes = 0;
  var k = index - 1;
  while (k >= 0 && str[k] == r'\') {
    backslashes++;
    k--;
  }
  return backslashes.isOdd;
}

String _replaceMathDelimiters(String segment) {
  final out = StringBuffer();
  var i = 0;
  final len = segment.length;
  while (i < len) {
    if (segment[i] == r'\' && !_isEscaped(segment, i) && i + 1 < len) {
      final next = segment[i + 1];
      if (next == '[' || next == '(') {
        final closeToken = next == '[' ? r'\]' : r'\)';
        var searchFrom = i + 2;
        var closeIdx = -1;
        while (searchFrom < len) {
          final candidate = segment.indexOf(closeToken, searchFrom);
          if (candidate == -1) break;
          if (!_isEscaped(segment, candidate)) {
            closeIdx = candidate;
            break;
          }
          searchFrom = candidate + 2;
        }
        if (closeIdx != -1) {
          final inner = segment.substring(i + 2, closeIdx).trim();
          if (next == '[') {
            final current = out.toString();
            if (current.isNotEmpty && !current.endsWith('\n')) {
              out.write('\n');
            }
            out.write('\$\$\n$inner\n\$\$');
            final after = segment.substring(closeIdx + 2);
            if (after.isNotEmpty && !after.startsWith('\n')) {
              out.write('\n');
            }
          } else {
            out.write('\$$inner\$');
          }
          i = closeIdx + 2;
          continue;
        }
      }
    }
    out.write(segment[i]);
    i++;
  }
  return out.toString();
}

sealed class ChatTimelineWorkItem {
  const ChatTimelineWorkItem({required this.id});
  final String id;
}

class ThoughtTimelineWorkItem extends ChatTimelineWorkItem {
  const ThoughtTimelineWorkItem({
    required super.id,
    required this.text,
    required this.isStreaming,
  });

  final String text;
  final bool isStreaming;
}

class ToolCallTimelineWorkItem extends ChatTimelineWorkItem {
  const ToolCallTimelineWorkItem({
    required super.id,
    required this.toolCallId,
  });

  final String toolCallId;
}

sealed class ChatTimelineSegment {
  const ChatTimelineSegment({required this.id});
  final String id;
}

class WorkTimelineSegment extends ChatTimelineSegment {
  const WorkTimelineSegment({
    required super.id,
    required this.items,
    required this.isLive,
  });

  final List<ChatTimelineWorkItem> items;
  final bool isLive;

  WorkTimelineSegment copyWith({bool? isLive}) => WorkTimelineSegment(
        id: id,
        items: items,
        isLive: isLive ?? this.isLive,
      );
}

class TextTimelineSegment extends ChatTimelineSegment {
  const TextTimelineSegment({
    required super.id,
    required this.text,
  });

  final String text;
}

class ArtifactTimelineSegment extends ChatTimelineSegment {
  const ArtifactTimelineSegment({
    required super.id,
    required this.artifactId,
  });

  final String artifactId;
}

/// Groups consecutive agent work (reasoning/thoughts + tool calls) into expandable
/// Work sections split cleanly by text/artifact blocks (`work > text > work > text`).
List<ChatTimelineSegment> buildChatTimeline(ChatMessage message) {
  final segments = <ChatTimelineSegment>[];
  var pendingWork = <ChatTimelineWorkItem>[];

  void flushWork() {
    if (pendingWork.isEmpty) return;
    segments.add(
      WorkTimelineSegment(
        id: 'work:${pendingWork.first.id}',
        items: List<ChatTimelineWorkItem>.unmodifiable(pendingWork),
        isLive: false,
      ),
    );
    pendingWork = [];
  }

  final blocks = message.blocks;
  if (blocks.isNotEmpty) {
    for (var idx = 0; idx < blocks.length; idx++) {
      final block = blocks[idx];
      final isLastBlock = idx == blocks.length - 1;
      if (block.type == 'thought') {
        if (block.text.trim().isEmpty) continue;
        pendingWork.add(
          ThoughtTimelineWorkItem(
            id: block.id,
            text: block.text,
            isStreaming: message.isStreaming && isLastBlock,
          ),
        );
        continue;
      }
      if (block.type == 'tool_call' && block.toolCallId != null) {
        pendingWork.add(
          ToolCallTimelineWorkItem(
            id: block.id,
            toolCallId: block.toolCallId!,
          ),
        );
        continue;
      }
      flushWork();
      if (block.type == 'artifact' && block.artifactId != null) {
        segments.add(
          ArtifactTimelineSegment(
            id: 'artifact:${block.id}',
            artifactId: block.artifactId!,
          ),
        );
      } else if (block.text.isNotEmpty) {
        segments.add(
          TextTimelineSegment(
            id: 'text:${block.id}',
            text: block.text,
          ),
        );
      }
    }
    flushWork();
  } else {
    if (message.thought != null && message.thought!.trim().isNotEmpty) {
      pendingWork.add(
        ThoughtTimelineWorkItem(
          id: 'thought',
          text: message.thought!,
          isStreaming: message.isStreaming,
        ),
      );
    }
    for (final tool in message.toolCalls) {
      pendingWork.add(
        ToolCallTimelineWorkItem(
          id: 'tool:${tool.toolCallId}',
          toolCallId: tool.toolCallId,
        ),
      );
    }
    flushWork();
    if (message.content.isNotEmpty) {
      segments.add(
        TextTimelineSegment(
          id: 'text:content',
          text: message.content,
        ),
      );
    }
  }

  if (segments.isNotEmpty && segments.last is WorkTimelineSegment && message.isStreaming) {
    final last = segments.last as WorkTimelineSegment;
    segments[segments.length - 1] = last.copyWith(isLive: true);
  }

  return segments;
}

class PortForward {
  const PortForward({
    required this.id,
    required this.userId,
    required this.conversationId,
    required this.containerName,
    required this.containerPort,
    required this.label,
    required this.publicAccess,
    required this.shareToken,
    required this.status,
    this.expiresAt,
    required this.createdAt,
  });

  final String id;
  final String userId;
  final String conversationId;
  final String containerName;
  final int containerPort;
  final String label;
  final bool publicAccess;
  final String shareToken;
  final String status; // 'active' | 'stopped'
  final int? expiresAt;
  final int createdAt;

  bool get isActive => status == 'active';

  factory PortForward.fromJson(Map<String, dynamic> json) {
    return PortForward(
      id: json['id']?.toString() ?? '',
      userId: json['userId']?.toString() ?? '',
      conversationId: json['conversationId']?.toString() ?? '',
      containerName: json['containerName']?.toString() ?? '',
      containerPort: (json['containerPort'] as num?)?.toInt() ?? 0,
      label: json['label']?.toString() ?? '',
      publicAccess: json['publicAccess'] as bool? ?? false,
      shareToken: json['shareToken']?.toString() ?? '',
      status: json['status']?.toString() ?? 'active',
      expiresAt: (json['expiresAt'] as num?)?.toInt(),
      createdAt: (json['createdAt'] as num?)?.toInt() ?? 0,
    );
  }
}

class DetectedContainerPort {
  const DetectedContainerPort({
    required this.port,
    required this.address,
    required this.processName,
    required this.isHttp,
    this.title,
    this.loopbackOnly = false,
    this.forwardId,
  });

  final int port;
  final String address;
  final String processName;
  final bool isHttp;
  final String? title;
  final bool loopbackOnly;
  final String? forwardId;

  factory DetectedContainerPort.fromJson(Map<String, dynamic> json) {
    return DetectedContainerPort(
      port: (json['port'] as num?)?.toInt() ?? 0,
      address: json['address']?.toString() ?? '',
      processName: json['processName']?.toString() ?? '',
      isHttp: json['isHttp'] as bool? ?? false,
      title: json['title']?.toString(),
      loopbackOnly: json['loopbackOnly'] as bool? ?? false,
      forwardId: json['forwardId']?.toString(),
    );
  }
}

class CustomPrompt {
  const CustomPrompt({
    required this.id,
    required this.ownerUserId,
    required this.isGlobal,
    this.accessScope = 'all',
    required this.name,
    this.slug = '',
    this.description = '',
    required this.content,
    this.enabled = true,
    this.createdAt = 0,
    this.updatedAt = 0,
  });

  final String id;
  final String ownerUserId;
  final bool isGlobal;
  final String accessScope;
  final String name;
  final String slug;
  final String description;
  final String content;
  final bool enabled;
  final int createdAt;
  final int updatedAt;

  factory CustomPrompt.fromJson(Map<String, dynamic> json) {
    return CustomPrompt(
      id: json['id']?.toString() ?? '',
      ownerUserId: json['ownerUserId']?.toString() ?? '',
      isGlobal: json['isGlobal'] as bool? ?? false,
      accessScope: json['accessScope']?.toString() ?? 'all',
      name: json['name']?.toString() ?? '',
      slug: json['slug']?.toString() ?? '',
      description: json['description']?.toString() ?? '',
      content: json['content']?.toString() ?? '',
      enabled: json['enabled'] as bool? ?? true,
      createdAt: (json['createdAt'] as num?)?.toInt() ?? 0,
      updatedAt: (json['updatedAt'] as num?)?.toInt() ?? 0,
    );
  }
}

class CustomSkill {
  const CustomSkill({
    required this.id,
    required this.ownerUserId,
    required this.isGlobal,
    this.accessScope = 'all',
    required this.name,
    this.slug = '',
    this.description = '',
    required this.instructions,
    this.enabled = true,
    this.userDisabled = false,
    this.createdAt = 0,
    this.updatedAt = 0,
  });

  final String id;
  final String ownerUserId;
  final bool isGlobal;
  final String accessScope;
  final String name;
  final String slug;
  final String description;
  final String instructions;
  final bool enabled;
  final bool userDisabled;
  final int createdAt;
  final int updatedAt;

  bool get isEffectiveEnabled => enabled && !userDisabled;

  factory CustomSkill.fromJson(Map<String, dynamic> json) {
    return CustomSkill(
      id: json['id']?.toString() ?? '',
      ownerUserId: json['ownerUserId']?.toString() ?? '',
      isGlobal: json['isGlobal'] as bool? ?? false,
      accessScope: json['accessScope']?.toString() ?? 'all',
      name: json['name']?.toString() ?? '',
      slug: json['slug']?.toString() ?? '',
      description: json['description']?.toString() ?? '',
      instructions: json['instructions']?.toString() ?? '',
      enabled: json['enabled'] as bool? ?? true,
      userDisabled: json['userDisabled'] as bool? ?? false,
      createdAt: (json['createdAt'] as num?)?.toInt() ?? 0,
      updatedAt: (json['updatedAt'] as num?)?.toInt() ?? 0,
    );
  }
}
