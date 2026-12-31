import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';
import '../models/ensemble_types.dart';
import 'app_logger.dart';

class EnsembleApiException implements Exception {
  EnsembleApiException(this.message, [this.statusCode]);
  final String message;
  final int? statusCode;

  @override
  String toString() => message;
}

class ConversationDetailResponse {
  const ConversationDetailResponse({
    required this.conversation,
    required this.messages,
    required this.runtimeState,
    required this.artifacts,
    this.contextUsage,
  });

  final Conversation conversation;
  final List<ChatMessage> messages;
  final SessionRuntimeState? runtimeState;
  final List<ArtifactItem> artifacts;
  final ConversationContextUsage? contextUsage;
}

class EnsembleApiClient {
  EnsembleApiClient({
    String baseUrl = '',
    String? sessionCookie,
    this.onCookieChanged,
  })  : _baseUrl = normalizeBaseUrl(baseUrl),
        _sessionCookie = sessionCookie {
    _http = HttpClient()..connectionTimeout = const Duration(seconds: 15);
  }

  late final HttpClient _http;
  String _baseUrl;
  String? _sessionCookie;
  final FutureOr<void> Function(String? cookie)? onCookieChanged;

  String get baseUrl => _baseUrl;
  String? get sessionCookie => _sessionCookie;

  void configure({String? baseUrl, String? sessionCookie}) {
    if (baseUrl != null) _baseUrl = normalizeBaseUrl(baseUrl);
    if (sessionCookie != null) {
      _sessionCookie = sessionCookie.isEmpty ? null : sessionCookie;
    }
  }

  void clearSession() {
    _sessionCookie = null;
  }

  static String normalizeBaseUrl(String raw) {
    var trimmed = raw.trim();
    if (trimmed.isEmpty) return '';
    if (!trimmed.startsWith('http://') && !trimmed.startsWith('https://')) {
      trimmed = 'https://$trimmed';
    }
    while (trimmed.endsWith('/')) {
      trimmed = trimmed.substring(0, trimmed.length - 1);
    }
    return trimmed;
  }

  Uri _uri(String path) {
    if (_baseUrl.isEmpty) {
      throw EnsembleApiException('Ensemble server URL is not configured.');
    }
    return Uri.parse('$_baseUrl$path');
  }

  static const int _isolateDecodeThresholdBytes = 16 * 1024;

  static Future<Uint8List> _readResponseBytes(HttpClientResponse res) async {
    final builder = BytesBuilder(copy: false);
    await for (final chunk in res) {
      builder.add(chunk);
    }
    return builder.takeBytes();
  }

  static Map<String, dynamic> _decodeJsonObjectSync(Uint8List bytes) {
    final text = utf8.decode(bytes, allowMalformed: true);
    if (text.trim().isEmpty) return const {};
    try {
      final raw = jsonDecode(text);
      if (raw is Map<String, dynamic>) return raw;
    } catch (_) {}
    return const {};
  }

  static Future<Map<String, dynamic>> _decodeJsonObject(Uint8List bytes) async {
    if (bytes.length >= _isolateDecodeThresholdBytes) {
      return Isolate.run(() => _decodeJsonObjectSync(bytes));
    }
    return _decodeJsonObjectSync(bytes);
  }

  Future<T> _logged<T>(
    String method,
    String path,
    Future<T> Function() run,
  ) async {
    try {
      return await run();
    } catch (e) {
      final status = switch (e) {
        EnsembleApiException(:final statusCode) => statusCode,
        SharedChatApiException(:final statusCode) => statusCode,
        _ => null,
      };
      // Server error bodies can echo user input, so only the status is kept.
      AppLogger.instance.log(
        status != null && status >= 500 ? LogLevel.error : LogLevel.warn,
        'API request failed: $method ${path.split('?').first} '
        '${status != null ? 'status $status' : AppLogger.describeError(e)}',
      );
      rethrow;
    }
  }

  /// Returns the status code. Deliberately unlogged, see `ClientLogReporter`.
  Future<int> postClientLogs(Map<String, dynamic> body) async {
    final req = await _http
        .openUrl('POST', _uri('/api/client-logs'))
        .timeout(const Duration(seconds: 15));
    req.headers.set(HttpHeaders.contentTypeHeader, 'application/json');
    if (_sessionCookie != null && _sessionCookie!.isNotEmpty) {
      req.headers.set(HttpHeaders.cookieHeader, _sessionCookie!);
    }
    final encoded = utf8.encode(jsonEncode(body));
    req.contentLength = encoded.length;
    req.add(encoded);
    final res = await req.close().timeout(const Duration(seconds: 15));
    await res.drain<void>();
    return res.statusCode;
  }

  Future<Uint8List> _requestRawBytes(
    String method,
    String path, {
    Object? body,
  }) =>
      _logged(method, path, () => _rawBytes(method, path, body: body));

  Future<Uint8List> _rawBytes(
    String method,
    String path, {
    Object? body,
  }) async {
    final req = await _http.openUrl(method, _uri(path));
    req.headers.set(HttpHeaders.contentTypeHeader, 'application/json');
    req.headers.set(HttpHeaders.acceptHeader, 'application/json');
    if (_sessionCookie != null && _sessionCookie!.isNotEmpty) {
      req.headers.set(HttpHeaders.cookieHeader, _sessionCookie!);
    }
    if (body != null) {
      final encoded = utf8.encode(jsonEncode(body));
      req.contentLength = encoded.length;
      req.add(encoded);
    }
    final res = await req.close().timeout(const Duration(seconds: 30));
    await _captureCookies(res);
    final bytes = await _readResponseBytes(res);
    if (res.statusCode < 200 || res.statusCode >= 300) {
      final decoded = await _decodeJsonObject(bytes);
      final err = decoded['error']?.toString();
      throw EnsembleApiException(
        err?.isNotEmpty == true ? err! : 'Request failed (${res.statusCode})',
        res.statusCode,
      );
    }
    return bytes;
  }

  Future<Map<String, dynamic>> _requestJson(
    String method,
    String path, {
    Object? body,
  }) async {
    final bytes = await _requestRawBytes(method, path, body: body);
    return _decodeJsonObject(bytes);
  }

  Future<void> _captureCookies(HttpClientResponse res) async {
    for (final cookie in res.cookies) {
      if (cookie.name == 'ensemble_session') {
        if (cookie.value.isEmpty || (cookie.maxAge != null && cookie.maxAge! <= 0)) {
          _sessionCookie = null;
          await onCookieChanged?.call(null);
        } else {
          _sessionCookie = 'ensemble_session=${cookie.value}';
          await onCookieChanged?.call(_sessionCookie);
        }
      }
    }
  }

  Future<bool> checkHealth() async {
    final data = await _requestJson('GET', '/api/health');
    return data['ok'] == true;
  }

  Future<AuthStatusResponse> fetchAuthStatus() async {
    final data = await _requestJson('GET', '/api/auth/status');
    return AuthStatusResponse.fromJson(data);
  }

  Future<UserPublic> login({
    required String identifier,
    required String password,
  }) async {
    final data = await _requestJson(
      'POST',
      '/api/auth/login',
      body: {'identifier': identifier, 'password': password},
    );
    return UserPublic.fromJson(data['user'] as Map<String, dynamic>);
  }

  Future<UserPublic> register({
    required String username,
    required String email,
    required String password,
  }) async {
    final data = await _requestJson(
      'POST',
      '/api/auth/register',
      body: {'username': username, 'email': email, 'password': password},
    );
    return UserPublic.fromJson(data['user'] as Map<String, dynamic>);
  }

  Future<void> logout() async {
    try {
      await _requestJson('POST', '/api/auth/logout');
    } finally {
      _sessionCookie = null;
      await onCookieChanged?.call(null);
    }
  }

  Future<List<UserModelOption>> fetchModels({bool includeHidden = false}) async {
    final qs = includeHidden ? '?includeHidden=1' : '';
    final data = await _requestJson('GET', '/api/models$qs');
    final raw = data['models'];
    if (raw is! List) return const [];
    return raw
        .whereType<Map<String, dynamic>>()
        .map(UserModelOption.fromJson)
        .toList();
  }

  Future<List<String>> toggleHiddenModel(String entryId, bool hidden) async {
    final data = await _requestJson(
      'POST',
      '/api/user/hidden-models/toggle',
      body: {'entryId': entryId, 'hidden': hidden},
    );
    final raw = data['hiddenIds'];
    return raw is List ? raw.map((e) => e.toString()).toList() : const [];
  }

  Future<List<Project>> fetchProjects() async {
    final data = await _requestJson('GET', '/api/projects');
    final raw = data['projects'];
    if (raw is! List) return const [];
    return raw.whereType<Map<String, dynamic>>().map(Project.fromJson).toList();
  }

  static List<Conversation> _parseConversationsSync(Uint8List bytes) {
    final data = _decodeJsonObjectSync(bytes);
    final raw = data['conversations'];
    if (raw is! List) return const [];
    return raw
        .whereType<Map<String, dynamic>>()
        .map(Conversation.fromJson)
        .toList();
  }

  Future<List<Conversation>> fetchConversations() async {
    final bytes = await _requestRawBytes('GET', '/api/conversations');
    if (bytes.length >= _isolateDecodeThresholdBytes) {
      return Isolate.run(() => _parseConversationsSync(bytes));
    }
    return _parseConversationsSync(bytes);
  }

  Future<Conversation> createConversation({
    String? modelEntryId,
    PermissionPolicy? permissionPolicy,
    ThinkingLevel? thinkingLevel,
    String? projectId,
    List<String>? mcpServerIds,
    bool reuseEmpty = false,
  }) async {
    final data = await _requestJson(
      'POST',
      '/api/conversations',
      body: {
        if (modelEntryId != null) 'modelEntryId': modelEntryId,
        if (permissionPolicy != null) 'permissionPolicy': permissionPolicy.wire,
        if (thinkingLevel != null) 'thinkingLevel': thinkingLevel.wire,
        if (projectId != null) 'projectId': projectId,
        if (mcpServerIds != null) 'mcpServerIds': mcpServerIds,
        'reuseEmpty': reuseEmpty,
      },
    );
    return Conversation.fromJson(data['conversation'] as Map<String, dynamic>);
  }

  static ConversationDetailResponse _parseConversationDetailSync(
    Uint8List bytes,
  ) {
    final data = _decodeJsonObjectSync(bytes);
    return ConversationDetailResponse(
      conversation:
          Conversation.fromJson(data['conversation'] as Map<String, dynamic>),
      messages: (data['messages'] as List?)
              ?.whereType<Map<String, dynamic>>()
              .map(ChatMessage.fromJson)
              .toList() ??
          const [],
      runtimeState: data['runtimeState'] is Map<String, dynamic>
          ? SessionRuntimeState.fromJson(
              data['runtimeState'] as Map<String, dynamic>)
          : null,
      artifacts: (data['artifacts'] as List?)
              ?.whereType<Map<String, dynamic>>()
              .map(ArtifactItem.fromJson)
              .toList() ??
          const [],
      contextUsage: data['contextUsage'] is Map<String, dynamic>
          ? ConversationContextUsage.fromJson(
              data['contextUsage'] as Map<String, dynamic>)
          : null,
    );
  }

  Future<ConversationDetailResponse> fetchConversationDetail(String id) async {
    final bytes = await _requestRawBytes(
      'GET',
      '/api/conversations/${Uri.encodeComponent(id)}',
    );
    if (bytes.length >= _isolateDecodeThresholdBytes) {
      return Isolate.run(() => _parseConversationDetailSync(bytes));
    }
    return _parseConversationDetailSync(bytes);
  }

  Future<Conversation> patchConversation(
    String id, {
    String? title,
    String? modelEntryId,
    PermissionPolicy? permissionPolicy,
    ThinkingLevel? thinkingLevel,
    List<String>? mcpServerIds,
    bool setMcpServerIds = false,
    bool? pinned,
  }) async {
    final data = await _requestJson(
      'PATCH',
      '/api/conversations/${Uri.encodeComponent(id)}',
      body: {
        if (title != null) 'title': title,
        if (modelEntryId != null) 'modelEntryId': modelEntryId,
        if (permissionPolicy != null) 'permissionPolicy': permissionPolicy.wire,
        if (thinkingLevel != null) 'thinkingLevel': thinkingLevel.wire,
        if (setMcpServerIds) 'mcpServerIds': mcpServerIds,
        if (pinned != null) 'pinned': pinned,
      },
    );
    return Conversation.fromJson(data['conversation'] as Map<String, dynamic>);
  }

  Future<({List<UserMcpServerView> servers, bool customMcpEnabled})>
      fetchUserMcpServers() async {
    final data = await _requestJson('GET', '/api/mcp/servers');
    final raw = data['servers'];
    final servers = raw is List
        ? raw
            .whereType<Map<String, dynamic>>()
            .map(UserMcpServerView.fromJson)
            .toList()
        : const <UserMcpServerView>[];
    return (
      servers: servers,
      customMcpEnabled: data['customMcpEnabled'] as bool? ?? true,
    );
  }

  Future<Conversation> endChatSession(String id) async {
    final data = await _requestJson(
      'POST',
      '/api/conversations/${Uri.encodeComponent(id)}/end',
    );
    return Conversation.fromJson(data['conversation'] as Map<String, dynamic>);
  }

  Future<void> deleteConversation(String id) async {
    await _requestJson(
      'DELETE',
      '/api/conversations/${Uri.encodeComponent(id)}',
    );
  }

  String shareUrlForToken(String token) {
    final cleanBase = _baseUrl.replaceFirst(RegExp(r'/+$'), '');
    return '$cleanBase/share/${Uri.encodeComponent(token)}';
  }

  Future<Conversation> updateConversationShare(
    String id, {
    required String mode, // 'public' | 'registered' | 'off'
    int? expiresAt,
    bool includeExpiresAt = false,
    bool? oneTime,
  }) async {
    final body = <String, dynamic>{'mode': mode};
    if (includeExpiresAt || expiresAt != null) {
      body['expiresAt'] = expiresAt;
    }
    if (oneTime != null) {
      body['oneTime'] = oneTime;
    }
    final data = await _requestJson(
      'PUT',
      '/api/conversations/${Uri.encodeComponent(id)}/share',
      body: body,
    );
    return Conversation.fromJson(data['conversation'] as Map<String, dynamic>);
  }

  Future<List<Conversation>> fetchUserSharedLinks() async {
    final data = await _requestJson('GET', '/api/user/shared-links');
    final raw = data['shares'];
    if (raw is! List) return const [];
    return raw
        .whereType<Map<String, dynamic>>()
        .map(Conversation.fromJson)
        .toList();
  }

  Future<SharedChatPayload> fetchSharedChat(String token) => _logged(
        'GET',
        '/api/shared/[redacted]',
        () => _fetchSharedChat(token),
      );

  Future<SharedChatPayload> _fetchSharedChat(String token) async {
    final req = await _http.openUrl(
      'GET',
      _uri('/api/shared/${Uri.encodeComponent(token)}'),
    );
    if (_sessionCookie != null && _sessionCookie!.isNotEmpty) {
      req.headers.set(HttpHeaders.cookieHeader, _sessionCookie!);
    }
    final res = await req.close().timeout(const Duration(seconds: 25));
    final bytes = await _readResponseBytes(res);
    final parsed = await _decodeJsonObject(bytes);
    if (res.statusCode < 200 || res.statusCode >= 300) {
      throw SharedChatApiException(
        parsed['error']?.toString() ?? 'Request failed (${res.statusCode})',
        res.statusCode,
        requiresAuth: parsed['requiresAuth'] == true,
      );
    }
    if (bytes.length >= _isolateDecodeThresholdBytes) {
      return Isolate.run(() => SharedChatPayload.fromJson(_decodeJsonObjectSync(bytes)));
    }
    return SharedChatPayload.fromJson(parsed);
  }

  Future<List<ChatMessage>> truncateConversationMessages(
    String id,
    int createdAt,
  ) async {
    final data = await _requestJson(
      'POST',
      '/api/conversations/${Uri.encodeComponent(id)}/truncate',
      body: {'createdAt': createdAt},
    );
    final raw = data['messages'];
    if (raw is! List) return const [];
    return raw
        .whereType<Map<String, dynamic>>()
        .map(ChatMessage.fromJson)
        .toList();
  }

  Future<({String? parentMessageId, List<ChatMessage> messages})> editMessage({
    required String conversationId,
    required String messageId,
    required String content,
    List<ChatAttachment>? attachments,
    String? modelEntryId,
    PermissionPolicy? permissionPolicy,
    ThinkingLevel? thinkingLevel,
    bool includeThinkingLevel = false,
  }) async {
    final body = <String, dynamic>{
      'content': content,
      if (attachments != null)
        'attachments': attachments.map((a) => a.toJson()).toList(),
      if (modelEntryId != null && modelEntryId.isNotEmpty)
        'modelEntryId': modelEntryId,
      if (permissionPolicy != null) 'permissionPolicy': permissionPolicy.wire,
      if (includeThinkingLevel || thinkingLevel != null)
        'thinkingLevel': thinkingLevel?.wire,
    };
    final data = await _requestJson(
      'POST',
      '/api/conversations/${Uri.encodeComponent(conversationId)}/messages/${Uri.encodeComponent(messageId)}/edit',
      body: body,
    );
    final raw = data['messages'];
    return (
      parentMessageId: data['parentMessageId']?.toString(),
      messages: raw is List
          ? raw
              .whereType<Map<String, dynamic>>()
              .map(ChatMessage.fromJson)
              .toList()
          : const <ChatMessage>[],
    );
  }

  Future<({List<ChatMessage> messages, ConversationContextUsage? usage})>
      switchMessageVersion({
    required String conversationId,
    required String messageId,
  }) async {
    final data = await _requestJson(
      'POST',
      '/api/conversations/${Uri.encodeComponent(conversationId)}/messages/${Uri.encodeComponent(messageId)}/switch',
    );
    final raw = data['messages'];
    final rawUsage = data['usage'];
    return (
      messages: raw is List
          ? raw
              .whereType<Map<String, dynamic>>()
              .map(ChatMessage.fromJson)
              .toList()
          : const <ChatMessage>[],
      usage: rawUsage is Map<String, dynamic>
          ? ConversationContextUsage.fromJson(rawUsage)
          : null,
    );
  }

  Future<ConversationContextUsage> fetchContextPreview({
    String? modelEntryId,
    String? projectId,
  }) async {
    final qs = <String, String>{};
    if (modelEntryId != null && modelEntryId.isNotEmpty) {
      qs['modelEntryId'] = modelEntryId;
    }
    if (projectId != null && projectId.isNotEmpty) {
      qs['projectId'] = projectId;
    }
    qs['mcpServerIds'] = '__default__';
    final query = Uri(queryParameters: qs).query;
    final data = await _requestJson('GET', '/api/context/preview?$query');
    return ConversationContextUsage.fromJson(
        data['usage'] as Map<String, dynamic>);
  }

  Future<({Conversation conversation, ConversationContextUsage usage})>
      compactConversation(String id) async {
    final data = await _requestJson(
      'POST',
      '/api/conversations/${Uri.encodeComponent(id)}/compact',
    );
    return (
      conversation:
          Conversation.fromJson(data['conversation'] as Map<String, dynamic>),
      usage: ConversationContextUsage.fromJson(
          data['usage'] as Map<String, dynamic>),
    );
  }

  Future<ChatAttachment> uploadAttachment({
    required String conversationId,
    required String filename,
    required String mimeType,
    required Uint8List bytes,
  }) =>
      _logged(
        'POST',
        '/api/conversations/$conversationId/attachments',
        () => _uploadAttachment(
          conversationId: conversationId,
          filename: filename,
          mimeType: mimeType,
          bytes: bytes,
        ),
      );

  Future<ChatAttachment> _uploadAttachment({
    required String conversationId,
    required String filename,
    required String mimeType,
    required Uint8List bytes,
  }) async {
    final path =
        '/api/conversations/${Uri.encodeComponent(conversationId)}/attachments'
        '?filename=${Uri.encodeQueryComponent(filename)}'
        '&mimeType=${Uri.encodeQueryComponent(mimeType)}';
    final req = await _http.openUrl('POST', _uri(path));
    req.headers.set(HttpHeaders.contentTypeHeader, 'application/octet-stream');
    if (_sessionCookie != null && _sessionCookie!.isNotEmpty) {
      req.headers.set(HttpHeaders.cookieHeader, _sessionCookie!);
    }
    req.contentLength = bytes.length;
    req.add(bytes);
    final res = await req.close().timeout(const Duration(seconds: 60));
    final bodyBytes = await _readResponseBytes(res);
    final decoded = await _decodeJsonObject(bodyBytes);
    if (res.statusCode < 200 || res.statusCode >= 300) {
      throw EnsembleApiException(
        decoded['error']?.toString() ?? 'Attachment upload failed (${res.statusCode})',
        res.statusCode,
      );
    }
    return ChatAttachment.fromJson(
        decoded['attachment'] as Map<String, dynamic>);
  }

  Uri wsUriFor(String path, [Map<String, String>? queryParameters]) {
    final parsed = Uri.parse(_baseUrl);
    final scheme = parsed.scheme == 'https' ? 'wss' : 'ws';
    return parsed.replace(
      scheme: scheme,
      path: path,
      queryParameters: queryParameters,
    );
  }

  Future<String> transcribeAudio({
    required Uint8List bytes,
    required String mimeType,
    required String filename,
  }) =>
      _logged(
        'POST',
        '/api/audio/transcribe',
        () => _transcribeAudio(
          bytes: bytes,
          mimeType: mimeType,
          filename: filename,
        ),
      );

  Future<String> _transcribeAudio({
    required Uint8List bytes,
    required String mimeType,
    required String filename,
  }) async {
    final path =
        '/api/audio/transcribe?mimeType=${Uri.encodeQueryComponent(mimeType)}'
        '&filename=${Uri.encodeQueryComponent(filename)}';
    final req = await _http.openUrl('POST', _uri(path));
    req.headers.set(HttpHeaders.contentTypeHeader, 'application/octet-stream');
    if (_sessionCookie != null && _sessionCookie!.isNotEmpty) {
      req.headers.set(HttpHeaders.cookieHeader, _sessionCookie!);
    }
    req.contentLength = bytes.length;
    req.add(bytes);
    final res = await req.close().timeout(const Duration(seconds: 45));
    final bodyBytes = await _readResponseBytes(res);
    final decoded = await _decodeJsonObject(bodyBytes);
    if (res.statusCode < 200 || res.statusCode >= 300) {
      throw EnsembleApiException(
        decoded['error']?.toString() ?? 'Transcription failed (${res.statusCode})',
        res.statusCode,
      );
    }
    return decoded['text']?.toString() ?? '';
  }

  Future<({String path, List<WorkspaceFileEntry> entries})> fetchWorkspaceFiles(
    String conversationId, {
    String path = '',
  }) async {
    final data = await _requestJson(
      'GET',
      '/api/conversations/${Uri.encodeComponent(conversationId)}/files?path=${Uri.encodeQueryComponent(path)}',
    );
    final raw = data['entries'] as List? ?? const [];
    return (
      path: data['path']?.toString() ?? path,
      entries: raw
          .whereType<Map<String, dynamic>>()
          .map(WorkspaceFileEntry.fromJson)
          .toList(),
    );
  }

  Future<WorkspaceFileContent> fetchWorkspaceFileContent(
    String conversationId,
    String filePath,
  ) async {
    final data = await _requestJson(
      'GET',
      '/api/conversations/${Uri.encodeComponent(conversationId)}/files/content?path=${Uri.encodeQueryComponent(filePath)}',
    );
    return WorkspaceFileContent.fromJson(data);
  }

  Future<WorkspaceFileEntry> saveWorkspaceFileContent(
    String conversationId,
    String filePath,
    String content,
  ) async {
    final data = await _requestJson(
      'PUT',
      '/api/conversations/${Uri.encodeComponent(conversationId)}/files/content',
      body: {'path': filePath, 'content': content},
    );
    return WorkspaceFileEntry.fromJson(data['entry'] as Map<String, dynamic>);
  }

  Future<WorkspaceFileEntry> createWorkspaceFolder(
    String conversationId,
    String dirPath,
  ) async {
    final data = await _requestJson(
      'POST',
      '/api/conversations/${Uri.encodeComponent(conversationId)}/files/mkdir',
      body: {'path': dirPath},
    );
    return WorkspaceFileEntry.fromJson(data['entry'] as Map<String, dynamic>);
  }

  Future<WorkspaceFileEntry> uploadWorkspaceFile({
    required String conversationId,
    required String dir,
    required String filename,
    required Uint8List bytes,
  }) =>
      _logged(
        'POST',
        '/api/conversations/$conversationId/files/upload',
        () => _uploadWorkspaceFile(
          conversationId: conversationId,
          dir: dir,
          filename: filename,
          bytes: bytes,
        ),
      );

  Future<WorkspaceFileEntry> _uploadWorkspaceFile({
    required String conversationId,
    required String dir,
    required String filename,
    required Uint8List bytes,
  }) async {
    final path =
        '/api/conversations/${Uri.encodeComponent(conversationId)}/files/upload'
        '?dir=${Uri.encodeQueryComponent(dir)}'
        '&filename=${Uri.encodeQueryComponent(filename)}';
    final req = await _http.openUrl('POST', _uri(path));
    req.headers.set(HttpHeaders.contentTypeHeader, 'application/octet-stream');
    if (_sessionCookie != null && _sessionCookie!.isNotEmpty) {
      req.headers.set(HttpHeaders.cookieHeader, _sessionCookie!);
    }
    req.contentLength = bytes.length;
    req.add(bytes);
    final res = await req.close().timeout(const Duration(seconds: 60));
    final bodyBytes = await _readResponseBytes(res);
    final decoded = await _decodeJsonObject(bodyBytes);
    if (res.statusCode < 200 || res.statusCode >= 300) {
      throw EnsembleApiException(
        decoded['error']?.toString() ?? 'Upload failed (${res.statusCode})',
        res.statusCode,
      );
    }
    return WorkspaceFileEntry.fromJson(decoded['entry'] as Map<String, dynamic>);
  }

  Future<void> deleteWorkspaceFile(String conversationId, String filePath) async {
    await _requestJson(
      'DELETE',
      '/api/conversations/${Uri.encodeComponent(conversationId)}/files?path=${Uri.encodeQueryComponent(filePath)}',
    );
  }

  Future<ArtifactItem> presentWorkspaceArtifact(
    String conversationId, {
    required String filePath,
    String? title,
  }) async {
    final data = await _requestJson(
      'POST',
      '/api/conversations/${Uri.encodeComponent(conversationId)}/artifacts',
      body: {
        'path': filePath,
        if (title != null) 'title': title,
      },
    );
    return ArtifactItem.fromJson(data['artifact'] as Map<String, dynamic>);
  }

  Future<ArtifactItem> fetchArtifactDetail(
    String conversationId,
    String artifactId,
  ) async {
    final data = await _requestJson(
      'GET',
      '/api/conversations/${Uri.encodeComponent(conversationId)}/artifacts/${Uri.encodeComponent(artifactId)}',
    );
    return ArtifactItem.fromJson(data['artifact'] as Map<String, dynamic>);
  }

  String workspaceDownloadUrl(
    String conversationId,
    String path, {
    bool inline = false,
  }) {
    final suffix = inline ? '&inline=1' : '';
    return '$_baseUrl/api/conversations/${Uri.encodeComponent(conversationId)}/files/download?path=${Uri.encodeQueryComponent(path)}$suffix';
  }

  Future<Uint8List> downloadAuthenticatedBytes(String fullOrRelativeUrl) =>
      _logged(
        'GET',
        Uri.tryParse(fullOrRelativeUrl)?.path ?? 'download',
        () => _downloadBytes(fullOrRelativeUrl),
      );

  /// Streams a workspace file to [target] without buffering it in memory.
  Future<void> downloadToFile(String fullOrRelativeUrl, File target) => _logged(
        'GET',
        Uri.tryParse(fullOrRelativeUrl)?.path ?? 'download',
        () async {
          final res = await _openDownload(fullOrRelativeUrl);
          final sink = target.openWrite();
          try {
            await sink.addStream(res.timeout(const Duration(seconds: 60)));
          } finally {
            await sink.close();
          }
        },
      );

  Future<HttpClientResponse> _openDownload(String fullOrRelativeUrl) async {
    final uri = fullOrRelativeUrl.startsWith('http')
        ? Uri.parse(fullOrRelativeUrl)
        : _uri(fullOrRelativeUrl);
    final req = await _http.openUrl('GET', uri);
    // Markdown images can point anywhere; the session stays with our server.
    final server = Uri.tryParse(_baseUrl);
    if (_sessionCookie != null &&
        _sessionCookie!.isNotEmpty &&
        server != null &&
        uri.scheme == server.scheme &&
        uri.host == server.host &&
        uri.port == server.port) {
      req.headers.set(HttpHeaders.cookieHeader, _sessionCookie!);
    }
    final res = await req.close().timeout(const Duration(seconds: 30));
    if (res.statusCode < 200 || res.statusCode >= 300) {
      await res.drain<void>();
      throw EnsembleApiException('Download failed (${res.statusCode})', res.statusCode);
    }
    return res;
  }

  Future<Uint8List> _downloadBytes(String fullOrRelativeUrl) async =>
      _readResponseBytes(await _openDownload(fullOrRelativeUrl));

  Future<({bool enabled, BrowserSessionState state})> fetchBrowserState(
    String conversationId,
  ) async {
    final data = await _requestJson(
      'GET',
      '/api/conversations/${Uri.encodeComponent(conversationId)}/browser',
    );
    final raw = data['state'];
    return (
      enabled: data['enabled'] as bool? ?? true,
      state: raw is Map<String, dynamic>
          ? BrowserSessionState.fromJson(raw)
          : BrowserSessionState.stopped(conversationId),
    );
  }

  Future<BrowserSessionState> startBrowserSession(
    String conversationId,
  ) async {
    final data = await _requestJson(
      'POST',
      '/api/conversations/${Uri.encodeComponent(conversationId)}/browser/start',
      body: const {},
    );
    final raw = data['state'];
    return raw is Map<String, dynamic>
        ? BrowserSessionState.fromJson(raw)
        : BrowserSessionState(
            conversationId: conversationId,
            status: 'starting',
          );
  }

  Future<BrowserSessionState> stopBrowserSession(
    String conversationId,
  ) async {
    final data = await _requestJson(
      'POST',
      '/api/conversations/${Uri.encodeComponent(conversationId)}/browser/stop',
      body: const {},
    );
    final raw = data['state'];
    return raw is Map<String, dynamic>
        ? BrowserSessionState.fromJson(raw)
        : BrowserSessionState.stopped(conversationId);
  }

  Future<List<PortForward>> fetchPortForwards(String conversationId) async {
    final data = await _requestJson(
      'GET',
      '/api/conversations/${Uri.encodeComponent(conversationId)}/forwards',
    );
    final raw = data['forwards'];
    if (raw is! List) return const [];
    return raw
        .whereType<Map<String, dynamic>>()
        .map(PortForward.fromJson)
        .toList();
  }

  Future<List<DetectedContainerPort>> scanConversationPorts(
    String conversationId,
  ) async {
    final data = await _requestJson(
      'GET',
      '/api/conversations/${Uri.encodeComponent(conversationId)}/ports/scan',
    );
    final raw = data['ports'];
    if (raw is! List) return const [];
    return raw
        .whereType<Map<String, dynamic>>()
        .map(DetectedContainerPort.fromJson)
        .toList();
  }

  Future<PortForward> createPortForward(
    String conversationId, {
    required int port,
    String? label,
    bool publicAccess = false,
  }) async {
    final data = await _requestJson(
      'POST',
      '/api/conversations/${Uri.encodeComponent(conversationId)}/forwards',
      body: {
        'port': port,
        if (label != null && label.trim().isNotEmpty) 'label': label.trim(),
        'publicAccess': publicAccess,
      },
    );
    final raw = data['forward'];
    if (raw is! Map<String, dynamic>) {
      throw EnsembleApiException('Invalid port forward response', 500);
    }
    return PortForward.fromJson(raw);
  }

  Future<PortForward> updatePortForward(
    String id, {
    bool? publicAccess,
    String? label,
    String? status,
  }) async {
    final data = await _requestJson(
      'PATCH',
      '/api/forwards/${Uri.encodeComponent(id)}',
      body: {
        'publicAccess': ?publicAccess,
        'label': ?label,
        'status': ?status,
      },
    );
    final raw = data['forward'];
    if (raw is! Map<String, dynamic>) {
      throw EnsembleApiException('Invalid port forward response', 500);
    }
    return PortForward.fromJson(raw);
  }

  Future<void> deletePortForward(String id) async {
    await _requestJson(
      'DELETE',
      '/api/forwards/${Uri.encodeComponent(id)}',
    );
  }

  String buildPortProxyUrl(PortForward forward) {
    final origin = baseUrl.endsWith('/')
        ? baseUrl.substring(0, baseUrl.length - 1)
        : baseUrl;
    final path = '$origin/p/${Uri.encodeComponent(forward.id)}/';
    return forward.publicAccess || forward.shareToken.isEmpty
        ? path
        : '$path?token=${Uri.encodeQueryComponent(forward.shareToken)}';
  }

  // ---- Custom Prompts (user) ----

  Future<({List<CustomPrompt> prompts, bool customPromptsEnabled})>
      fetchUserPrompts() async {
    final data = await _requestJson('GET', '/api/prompts');
    final raw = data['prompts'];
    final prompts = raw is List
        ? raw
            .whereType<Map<String, dynamic>>()
            .map(CustomPrompt.fromJson)
            .toList()
        : const <CustomPrompt>[];
    return (
      prompts: prompts,
      customPromptsEnabled: data['customPromptsEnabled'] as bool? ?? true,
    );
  }

  Future<CustomPrompt> saveUserPrompt({
    String? id,
    required String name,
    String? slug,
    String? description,
    required String content,
    bool enabled = true,
  }) async {
    final data = await _requestJson(
      'POST',
      '/api/prompts',
      body: {
        if (id != null && id.isNotEmpty) 'id': id,
        'name': name,
        if (slug != null && slug.trim().isNotEmpty) 'slug': slug.trim(),
        'description': description ?? '',
        'content': content,
        'enabled': enabled,
      },
    );
    final raw = data['prompt'];
    if (raw is! Map<String, dynamic>) {
      throw EnsembleApiException('Invalid prompt response', 500);
    }
    return CustomPrompt.fromJson(raw);
  }

  Future<void> deleteUserPrompt(String id) async {
    await _requestJson('DELETE', '/api/prompts/${Uri.encodeComponent(id)}');
  }

  // ---- Skills (user) ----

  Future<({List<CustomSkill> skills, bool customSkillsEnabled})>
      fetchUserSkills() async {
    final data = await _requestJson('GET', '/api/skills');
    final raw = data['skills'];
    final skills = raw is List
        ? raw
            .whereType<Map<String, dynamic>>()
            .map(CustomSkill.fromJson)
            .toList()
        : const <CustomSkill>[];
    return (
      skills: skills,
      customSkillsEnabled: data['customSkillsEnabled'] as bool? ?? true,
    );
  }

  Future<CustomSkill> saveUserSkill({
    String? id,
    required String name,
    String? slug,
    String? description,
    required String instructions,
    bool enabled = true,
  }) async {
    final data = await _requestJson(
      'POST',
      '/api/skills',
      body: {
        if (id != null && id.isNotEmpty) 'id': id,
        'name': name,
        if (slug != null && slug.trim().isNotEmpty) 'slug': slug.trim(),
        'description': description ?? '',
        'instructions': instructions,
        'enabled': enabled,
      },
    );
    final raw = data['skill'];
    if (raw is! Map<String, dynamic>) {
      throw EnsembleApiException('Invalid skill response', 500);
    }
    return CustomSkill.fromJson(raw);
  }

  Future<List<CustomSkill>> toggleUserSkill(String id, bool enabled) async {
    final data = await _requestJson(
      'PUT',
      '/api/skills/${Uri.encodeComponent(id)}/toggle',
      body: {'enabled': enabled},
    );
    final raw = data['skills'];
    if (raw is! List) return const [];
    return raw
        .whereType<Map<String, dynamic>>()
        .map(CustomSkill.fromJson)
        .toList();
  }

  Future<void> deleteUserSkill(String id) async {
    await _requestJson('DELETE', '/api/skills/${Uri.encodeComponent(id)}');
  }

  // ---- MCP Servers (user) ----

  static List<UserMcpServerView> _parseMcpServers(Object? raw) {
    if (raw is! List) return const [];
    return raw
        .whereType<Map<String, dynamic>>()
        .map(UserMcpServerView.fromJson)
        .toList();
  }

  static List<McpMarketplaceItem> _parseMcpMarketplace(Object? raw) {
    if (raw is! List) return const [];
    return raw
        .whereType<Map<String, dynamic>>()
        .map(McpMarketplaceItem.fromJson)
        .toList();
  }

  Future<
      ({
        List<UserMcpServerView> servers,
        List<McpMarketplaceItem> marketplace,
        bool customMcpEnabled,
        bool mcpMarketplaceEnabled,
        bool userCustomMcpEnabled,
      })> fetchUserMcpCatalog() async {
    final data = await _requestJson('GET', '/api/mcp/servers');
    return (
      servers: _parseMcpServers(data['servers']),
      marketplace: _parseMcpMarketplace(data['marketplace']),
      customMcpEnabled: data['customMcpEnabled'] as bool? ?? true,
      mcpMarketplaceEnabled: data['mcpMarketplaceEnabled'] as bool? ?? true,
      userCustomMcpEnabled: data['userCustomMcpEnabled'] as bool? ?? true,
    );
  }

  Future<
      ({
        List<UserMcpServerView> servers,
        List<McpMarketplaceItem> marketplace,
      })> installMarketplaceMcpServer(String serverId) async {
    final data = await _requestJson(
      'POST',
      '/api/mcp/marketplace/${Uri.encodeComponent(serverId)}/install',
    );
    return (
      servers: _parseMcpServers(data['servers']),
      marketplace: _parseMcpMarketplace(data['marketplace']),
    );
  }

  Future<
      ({
        List<UserMcpServerView> servers,
        List<McpMarketplaceItem> marketplace,
      })> uninstallMarketplaceMcpServer(String serverId) async {
    final data = await _requestJson(
      'DELETE',
      '/api/mcp/marketplace/${Uri.encodeComponent(serverId)}/install',
    );
    return (
      servers: _parseMcpServers(data['servers']),
      marketplace: _parseMcpMarketplace(data['marketplace']),
    );
  }

  Future<List<UserMcpServerView>> saveUserPersonalMcpServer({
    String? id,
    required String name,
    String? description,
    required String transport,
    required String url,
    String? bearerToken,
    bool clearSecret = false,
    bool enabled = true,
  }) async {
    final data = await _requestJson(
      'POST',
      '/api/mcp/personal',
      body: {
        if (id != null && id.isNotEmpty) 'id': id,
        'name': name,
        'description': description ?? '',
        'transport': transport,
        'url': url,
        if (bearerToken != null && bearerToken.trim().isNotEmpty)
          'bearerToken': bearerToken.trim(),
        if (clearSecret) 'clearSecret': true,
        'enabled': enabled,
      },
    );
    return _parseMcpServers(data['servers']);
  }

  Future<
      ({
        bool ok,
        List<McpToolSummary> tools,
        String? error,
        List<UserMcpServerView> servers,
      })> testUserPersonalMcpServer(String serverId) async {
    final data = await _requestJson(
      'POST',
      '/api/mcp/personal/${Uri.encodeComponent(serverId)}/test',
    );
    final rawTools = data['tools'];
    return (
      ok: data['ok'] as bool? ?? false,
      tools: rawTools is List
          ? rawTools
              .whereType<Map<String, dynamic>>()
              .map(McpToolSummary.fromJson)
              .toList()
          : const <McpToolSummary>[],
      error: data['error']?.toString(),
      servers: _parseMcpServers(data['servers']),
    );
  }

  Future<List<UserMcpServerView>> deleteUserPersonalMcpServer(
    String serverId,
  ) async {
    final data = await _requestJson(
      'DELETE',
      '/api/mcp/personal/${Uri.encodeComponent(serverId)}',
    );
    return _parseMcpServers(data['servers']);
  }

  Future<List<UserMcpServerView>> toggleUserMcpServer(
    String serverId,
    bool enabled,
  ) async {
    final data = await _requestJson(
      'PUT',
      '/api/mcp/servers/${Uri.encodeComponent(serverId)}/toggle',
      body: {'enabled': enabled},
    );
    return _parseMcpServers(data['servers']);
  }

  Future<List<UserMcpServerView>> saveUserMcpCredentials(
    String serverId,
    Map<String, String> values, {
    String? accountLabel,
  }) async {
    final data = await _requestJson(
      'POST',
      '/api/mcp/servers/${Uri.encodeComponent(serverId)}/credentials',
      body: {
        'values': values,
        if (accountLabel != null && accountLabel.trim().isNotEmpty)
          'accountLabel': accountLabel.trim(),
      },
    );
    return _parseMcpServers(data['servers']);
  }

  void close() {
    _http.close(force: true);
  }
}

class SharedChatApiException implements Exception {
  const SharedChatApiException(
    this.message,
    this.statusCode, {
    this.requiresAuth = false,
  });

  final String message;
  final int statusCode;
  final bool requiresAuth;

  @override
  String toString() => message;
}
