import 'package:ensemble_client/models/device_protocol.dart';
import 'package:ensemble_client/models/ensemble_types.dart';
import 'package:ensemble_client/services/ensemble_api_client.dart';
import 'package:ensemble_client/services/storage_service.dart';
import 'package:ensemble_client/state/app_controller.dart';
import 'package:ensemble_client/state/device_control_controller.dart';
import 'package:ensemble_client/theme/ensemble_theme.dart';
import 'package:ensemble_client/widgets/settings_extensions_tabs.dart';
import 'package:ensemble_client/widgets/settings_modal.dart';
import 'package:ensemble_client/widgets/spring_animations.dart';
import 'package:flutter/material.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _FakeExtensionsApiClient extends EnsembleApiClient {
  _FakeExtensionsApiClient({
    this.customPromptsEnabled = true,
    this.customSkillsEnabled = true,
    this.customMcpEnabled = true,
    this.mcpMarketplaceEnabled = true,
    this.userCustomMcpEnabled = true,
    List<CustomPrompt>? prompts,
    List<CustomSkill>? skills,
    List<UserMcpServerView>? mcpServers,
    List<McpMarketplaceItem>? marketplace,
  })  : prompts = prompts ?? [],
        skills = skills ?? [],
        mcpServers = mcpServers ?? [],
        marketplace = marketplace ?? [],
        super(baseUrl: 'https://example.test');

  bool customPromptsEnabled;
  bool customSkillsEnabled;
  bool customMcpEnabled;
  bool mcpMarketplaceEnabled;
  bool userCustomMcpEnabled;
  List<CustomPrompt> prompts;
  List<CustomSkill> skills;
  List<UserMcpServerView> mcpServers;
  List<McpMarketplaceItem> marketplace;

  String? lastSavedPromptName;
  String? lastSavedPromptSlug;
  String? lastToggledSkillId;
  bool? lastToggledSkillEnabled;
  String? lastInstalledMarketplaceId;
  String? lastSavedMcpTransport;
  String? lastSavedMcpUrl;
  String? lastToggledMcpId;
  bool? lastToggledMcpEnabled;
  Map<String, String>? lastSavedCredValues;

  @override
  Future<List<UserModelOption>> fetchModels({bool includeHidden = false}) async =>
      const [];

  @override
  Future<List<Conversation>> fetchUserSharedLinks() async => const [];

  @override
  Future<({List<CustomPrompt> prompts, bool customPromptsEnabled})>
      fetchUserPrompts() async {
    return (
      prompts: List<CustomPrompt>.from(prompts),
      customPromptsEnabled: customPromptsEnabled,
    );
  }

  @override
  Future<CustomPrompt> saveUserPrompt({
    String? id,
    required String name,
    String? slug,
    String? description,
    required String content,
    bool enabled = true,
  }) async {
    lastSavedPromptName = name;
    lastSavedPromptSlug = slug;
    final item = CustomPrompt(
      id: id ?? 'prompt-new-${prompts.length + 1}',
      ownerUserId: 'u1',
      isGlobal: false,
      name: name,
      slug: slug ?? 'slug',
      description: description ?? '',
      content: content,
      enabled: enabled,
    );
    prompts = [item, ...prompts.where((p) => p.id != item.id)];
    return item;
  }

  @override
  Future<void> deleteUserPrompt(String id) async {
    prompts = prompts.where((p) => p.id != id).toList();
  }

  @override
  Future<({List<CustomSkill> skills, bool customSkillsEnabled})>
      fetchUserSkills() async {
    return (
      skills: List<CustomSkill>.from(skills),
      customSkillsEnabled: customSkillsEnabled,
    );
  }

  @override
  Future<CustomSkill> saveUserSkill({
    String? id,
    required String name,
    String? slug,
    String? description,
    required String instructions,
    bool enabled = true,
  }) async {
    final item = CustomSkill(
      id: id ?? 'skill-new-${skills.length + 1}',
      ownerUserId: 'u1',
      isGlobal: false,
      name: name,
      slug: slug ?? '',
      description: description ?? '',
      instructions: instructions,
      enabled: enabled,
    );
    skills = [item, ...skills.where((s) => s.id != item.id)];
    return item;
  }

  @override
  Future<List<CustomSkill>> toggleUserSkill(String id, bool enabled) async {
    lastToggledSkillId = id;
    lastToggledSkillEnabled = enabled;
    skills = [
      for (final s in skills)
        if (s.id == id)
          CustomSkill(
            id: s.id,
            ownerUserId: s.ownerUserId,
            isGlobal: s.isGlobal,
            accessScope: s.accessScope,
            name: s.name,
            slug: s.slug,
            description: s.description,
            instructions: s.instructions,
            enabled: s.enabled,
            userDisabled: !enabled,
            createdAt: s.createdAt,
            updatedAt: s.updatedAt,
          )
        else
          s,
    ];
    return List<CustomSkill>.from(skills);
  }

  @override
  Future<void> deleteUserSkill(String id) async {
    skills = skills.where((s) => s.id != id).toList();
  }

  @override
  Future<
      ({
        List<UserMcpServerView> servers,
        List<McpMarketplaceItem> marketplace,
        bool customMcpEnabled,
        bool mcpMarketplaceEnabled,
        bool userCustomMcpEnabled,
      })> fetchUserMcpCatalog() async {
    return (
      servers: List<UserMcpServerView>.from(mcpServers),
      marketplace: List<McpMarketplaceItem>.from(marketplace),
      customMcpEnabled: customMcpEnabled,
      mcpMarketplaceEnabled: mcpMarketplaceEnabled,
      userCustomMcpEnabled: userCustomMcpEnabled,
    );
  }

  @override
  Future<
      ({
        List<UserMcpServerView> servers,
        List<McpMarketplaceItem> marketplace,
      })> installMarketplaceMcpServer(String serverId) async {
    lastInstalledMarketplaceId = serverId;
    final found = marketplace.firstWhere((m) => m.id == serverId);
    marketplace = [
      for (final m in marketplace)
        if (m.id == serverId)
          McpMarketplaceItem(
            id: m.id,
            name: m.name,
            description: m.description,
            transport: m.transport,
            authMode: m.authMode,
            credentialFields: m.credentialFields,
            tools: m.tools,
            installed: true,
            accessScope: m.accessScope,
          )
        else
          m,
    ];
    mcpServers = [
      ...mcpServers,
      UserMcpServerView(
        id: found.id,
        name: found.name,
        description: found.description,
        transport: found.transport,
        authMode: found.authMode,
        credentialFields: found.credentialFields,
        tools: found.tools,
        toolCount: found.tools.length,
        userStatus: 'ready_shared',
      ),
    ];
    return (
      servers: List<UserMcpServerView>.from(mcpServers),
      marketplace: List<McpMarketplaceItem>.from(marketplace),
    );
  }

  @override
  Future<
      ({
        List<UserMcpServerView> servers,
        List<McpMarketplaceItem> marketplace,
      })> uninstallMarketplaceMcpServer(String serverId) async {
    marketplace = [
      for (final m in marketplace)
        if (m.id == serverId)
          McpMarketplaceItem(
            id: m.id,
            name: m.name,
            description: m.description,
            transport: m.transport,
            authMode: m.authMode,
            credentialFields: m.credentialFields,
            tools: m.tools,
            installed: false,
            accessScope: m.accessScope,
          )
        else
          m,
    ];
    mcpServers = mcpServers.where((s) => s.id != serverId).toList();
    return (
      servers: List<UserMcpServerView>.from(mcpServers),
      marketplace: List<McpMarketplaceItem>.from(marketplace),
    );
  }

  @override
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
    lastSavedMcpTransport = transport;
    lastSavedMcpUrl = url;
    final server = UserMcpServerView(
      id: id ?? 'mcp-personal-${mcpServers.length + 1}',
      ownerUserId: 'u1',
      isPersonal: true,
      name: name,
      description: description ?? '',
      transport: transport,
      url: url,
      userStatus: 'connected',
      connected: true,
    );
    mcpServers = [server, ...mcpServers.where((s) => s.id != server.id)];
    return List<UserMcpServerView>.from(mcpServers);
  }

  @override
  Future<
      ({
        bool ok,
        List<McpToolSummary> tools,
        String? error,
        List<UserMcpServerView> servers,
      })> testUserPersonalMcpServer(String serverId) async {
    return (
      ok: true,
      tools: const [
        McpToolSummary(name: 'search_docs', description: 'Search docs'),
        McpToolSummary(name: 'read_page', description: 'Read page'),
      ],
      error: null,
      servers: List<UserMcpServerView>.from(mcpServers),
    );
  }

  @override
  Future<List<UserMcpServerView>> deleteUserPersonalMcpServer(
    String serverId,
  ) async {
    mcpServers = mcpServers.where((s) => s.id != serverId).toList();
    return List<UserMcpServerView>.from(mcpServers);
  }

  @override
  Future<List<UserMcpServerView>> toggleUserMcpServer(
    String serverId,
    bool enabled,
  ) async {
    lastToggledMcpId = serverId;
    lastToggledMcpEnabled = enabled;
    mcpServers = [
      for (final s in mcpServers)
        if (s.id == serverId)
          UserMcpServerView(
            id: s.id,
            ownerUserId: s.ownerUserId,
            isPersonal: s.isPersonal,
            installed: s.installed,
            url: s.url,
            name: s.name,
            description: s.description,
            transport: s.transport,
            authMode: s.authMode,
            credentialFields: s.credentialFields,
            defaultEnabled: s.defaultEnabled,
            userStatus: s.userStatus,
            accountLabel: s.accountLabel,
            userDisabled: !enabled,
            connected: s.connected,
            toolCount: s.toolCount,
            tools: s.tools,
            lastError: s.lastError,
          )
        else
          s,
    ];
    return List<UserMcpServerView>.from(mcpServers);
  }

  @override
  Future<List<UserMcpServerView>> saveUserMcpCredentials(
    String serverId,
    Map<String, String> values, {
    String? accountLabel,
  }) async {
    lastSavedCredValues = values;
    return List<UserMcpServerView>.from(mcpServers);
  }
}

void main() {
  group('Model JSON parsing', () {
    test('CustomPrompt.fromJson parses full payload', () {
      final prompt = CustomPrompt.fromJson({
        'id': 'p1',
        'ownerUserId': 'u1',
        'isGlobal': true,
        'accessScope': 'all',
        'name': 'Review PR',
        'slug': 'review-pr',
        'description': 'Checks bugs and style',
        'content': 'Please review this PR thoroughly.',
        'enabled': true,
        'createdAt': 1700000000000,
        'updatedAt': 1700000005000,
      });

      expect(prompt.id, 'p1');
      expect(prompt.ownerUserId, 'u1');
      expect(prompt.isGlobal, isTrue);
      expect(prompt.accessScope, 'all');
      expect(prompt.name, 'Review PR');
      expect(prompt.slug, 'review-pr');
      expect(prompt.description, 'Checks bugs and style');
      expect(prompt.content, 'Please review this PR thoroughly.');
      expect(prompt.enabled, isTrue);
      expect(prompt.createdAt, 1700000000000);
      expect(prompt.updatedAt, 1700000005000);
    });

    test('CustomSkill.fromJson parses userDisabled and effective enabled', () {
      final skill = CustomSkill.fromJson({
        'id': 's1',
        'ownerUserId': 'admin',
        'isGlobal': true,
        'accessScope': 'all',
        'name': 'Concise Mode',
        'slug': 'concise',
        'description': 'Keep answers short',
        'instructions': 'Be concise and direct.',
        'enabled': true,
        'userDisabled': true,
        'createdAt': 100,
        'updatedAt': 200,
      });

      expect(skill.id, 's1');
      expect(skill.isGlobal, isTrue);
      expect(skill.enabled, isTrue);
      expect(skill.userDisabled, isTrue);
      expect(skill.isEffectiveEnabled, isFalse);
      expect(skill.instructions, 'Be concise and direct.');
    });

    test('McpMarketplaceItem.fromJson parses tools and credentialFields', () {
      final item = McpMarketplaceItem.fromJson({
        'id': 'm1',
        'name': 'GitHub MCP',
        'description': 'Inspect issues and PRs',
        'transport': 'http',
        'authMode': 'user_credentials',
        'credentialFields': [
          {
            'key': 'token',
            'label': 'Personal Access Token',
            'target': 'bearer',
            'secret': true,
            'required': true,
            'placeholder': 'ghp_...',
          },
        ],
        'tools': [
          {'name': 'list_prs', 'description': 'List open PRs'},
          {'name': 'get_issue'},
        ],
        'installed': false,
        'accessScope': 'all',
        'lastStatus': 'connected',
        'lastError': null,
      });

      expect(item.id, 'm1');
      expect(item.transport, 'http');
      expect(item.authMode, 'user_credentials');
      expect(item.credentialFields, hasLength(1));
      expect(item.credentialFields.first.key, 'token');
      expect(item.credentialFields.first.secret, isTrue);
      expect(item.credentialFields.first.required, isTrue);
      expect(item.credentialFields.first.placeholder, 'ghp_...');
      expect(item.tools, hasLength(2));
      expect(item.tools.first.name, 'list_prs');
      expect(item.tools.last.description, isNull);
      expect(item.installed, isFalse);
      expect(item.lastStatus, 'connected');
    });

    test('UserMcpServerView.fromJson remains compatible with legacy fields', () {
      final legacy = UserMcpServerView.fromJson({
        'id': 'srv-1',
        'name': 'Legacy Server',
        'transport': 'sse',
        'lastTools': [
          {'name': 'ping'},
        ],
      });

      expect(legacy.id, 'srv-1');
      expect(legacy.connected, isTrue);
      expect(legacy.toolCount, 1);
      expect(legacy.isPersonal, isFalse);
      expect(legacy.tools, hasLength(1));
    });
  });

  group('Settings extension tabs (390×844 mobile)', () {
    void setMobileViewport(WidgetTester tester) {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
    }

    Widget wrap(Widget child) {
      return MaterialApp(
        theme: buildEnsembleTheme(dark: true),
        home: Scaffold(body: child),
      );
    }

    testWidgets('Prompts tab lists global/personal prompts and creates a prompt',
        (tester) async {
      setMobileViewport(tester);
      final api = _FakeExtensionsApiClient(
        prompts: [
          const CustomPrompt(
            id: 'p-global',
            ownerUserId: 'admin',
            isGlobal: true,
            name: 'Global Explain',
            slug: 'explain',
            description: 'Explains code clearly',
            content: 'Explain this step by step.',
          ),
          const CustomPrompt(
            id: 'p-personal',
            ownerUserId: 'u1',
            isGlobal: false,
            name: 'My Review',
            slug: 'my-review',
            description: 'Reviews diffs',
            content: 'Check for edge cases.',
          ),
        ],
      );
      final scroll = ScrollController();
      addTearDown(scroll.dispose);

      await tester.pumpWidget(
        wrap(SettingsPromptsTab(apiClient: api, scrollController: scroll)),
      );
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);

      expect(find.text('Global Explain'), findsOneWidget);
      expect(find.text('My Review'), findsOneWidget);
      expect(find.byKey(const ValueKey('prompt-edit-p-global')), findsNothing);
      expect(find.byKey(const ValueKey('prompt-edit-p-personal')), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('prompts-new-button')));
      await tester.pumpAndSettle();

      await tester.enterText(
        find.byKey(const ValueKey('prompt-name-input')),
        'Debug Helper',
      );
      await tester.enterText(
        find.byKey(const ValueKey('prompt-slug-input')),
        'debug-helper',
      );
      await tester.enterText(
        find.byKey(const ValueKey('prompt-content-input')),
        'Help isolate the root cause.',
      );
      await tester.tap(find.byKey(const ValueKey('prompt-save-button')));
      await tester.pumpAndSettle();

      expect(api.lastSavedPromptName, 'Debug Helper');
      expect(api.lastSavedPromptSlug, 'debug-helper');
      expect(find.text('Debug Helper'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('Prompts tab shows disabled banner when disabled',
        (tester) async {
      setMobileViewport(tester);
      final api = _FakeExtensionsApiClient(customPromptsEnabled: false);
      final scroll = ScrollController();
      addTearDown(scroll.dispose);

      await tester.pumpWidget(
        wrap(SettingsPromptsTab(apiClient: api, scrollController: scroll)),
      );
      await tester.pumpAndSettle();

      expect(
        find.text('Custom prompts are disabled by your administrator.'),
        findsOneWidget,
      );
      expect(find.byKey(const ValueKey('prompts-new-button')), findsNothing);
      expect(tester.takeException(), isNull);
    });

    testWidgets('Skills tab renders and toggles skill with SpringSwitch',
        (tester) async {
      setMobileViewport(tester);
      final api = _FakeExtensionsApiClient(
        skills: [
          const CustomSkill(
            id: 's1',
            ownerUserId: 'admin',
            isGlobal: true,
            name: 'Strict TypeScript',
            slug: 'strict-ts',
            description: 'Always use strict types',
            instructions: 'Avoid any.',
            enabled: true,
            userDisabled: false,
          ),
        ],
      );
      final scroll = ScrollController();
      addTearDown(scroll.dispose);

      await tester.pumpWidget(
        wrap(SettingsSkillsTab(apiClient: api, scrollController: scroll)),
      );
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);

      expect(find.text('Strict TypeScript'), findsOneWidget);
      expect(find.byType(SpringSwitch), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('skill-toggle-s1')));
      await tester.pumpAndSettle();

      expect(api.lastToggledSkillId, 's1');
      expect(api.lastToggledSkillEnabled, isFalse);
      expect(tester.takeException(), isNull);
    });

    testWidgets('MCP tab installs marketplace server and adds personal server',
        (tester) async {
      setMobileViewport(tester);
      final api = _FakeExtensionsApiClient(
        mcpServers: [
          const UserMcpServerView(
            id: 'srv-personal',
            ownerUserId: 'u1',
            isPersonal: true,
            name: 'Docs Server',
            description: 'Internal docs',
            transport: 'http',
            url: 'https://docs.example.com/mcp',
            userStatus: 'connected',
            toolCount: 2,
          ),
        ],
        marketplace: [
          const McpMarketplaceItem(
            id: 'mkt-github',
            name: 'GitHub',
            description: 'Browse repos and pull requests',
            transport: 'http',
            authMode: 'user_credentials',
            credentialFields: [
              McpCredentialField(
                key: 'token',
                label: 'Token',
                secret: true,
                required: true,
              ),
            ],
            tools: [McpToolSummary(name: 'list_issues')],
            installed: false,
          ),
        ],
      );
      final scroll = ScrollController();
      addTearDown(scroll.dispose);

      await tester.pumpWidget(
        wrap(SettingsMcpTab(apiClient: api, scrollController: scroll)),
      );
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);

      expect(find.text('Docs Server'), findsOneWidget);
      expect(find.text('MARKETPLACE'), findsOneWidget);
      expect(find.text('GitHub'), findsOneWidget);

      // Test personal server
      await tester.tap(find.byKey(const ValueKey('mcp-test-srv-personal')));
      await tester.pumpAndSettle();
      expect(find.text('Connected (2 tools)'), findsOneWidget);

      // Toggle personal server off
      await tester.tap(find.byKey(const ValueKey('mcp-toggle-srv-personal')));
      await tester.pumpAndSettle();
      expect(api.lastToggledMcpId, 'srv-personal');
      expect(api.lastToggledMcpEnabled, isFalse);

      // Install marketplace server
      await tester.ensureVisible(
        find.byKey(const ValueKey('mcp-install-mkt-github')),
      );
      await tester.tap(find.byKey(const ValueKey('mcp-install-mkt-github')));
      await tester.pumpAndSettle();
      expect(api.lastInstalledMarketplaceId, 'mkt-github');
      expect(find.text('Installed'), findsOneWidget);

      // Add personal server via dialog with SSE transport
      await tester.ensureVisible(
        find.byKey(const ValueKey('mcp-add-personal-button')),
      );
      await tester.tap(find.byKey(const ValueKey('mcp-add-personal-button')));
      await tester.pumpAndSettle();

      await tester.enterText(
        find.byKey(const ValueKey('mcp-name-input')),
        'Weather SSE',
      );
      await tester.tap(find.text('SSE'));
      await tester.pumpAndSettle();
      await tester.enterText(
        find.byKey(const ValueKey('mcp-url-input')),
        'https://weather.example.com/sse',
      );
      await tester.tap(find.byKey(const ValueKey('mcp-save-button')));
      await tester.pumpAndSettle();

      expect(api.lastSavedMcpTransport, 'sse');
      expect(api.lastSavedMcpUrl, 'https://weather.example.com/sse');
      expect(find.text('Weather SSE'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('Skills tab shows disabled banner when disabled',
        (tester) async {
      setMobileViewport(tester);
      final api = _FakeExtensionsApiClient(customSkillsEnabled: false);
      final scroll = ScrollController();
      addTearDown(scroll.dispose);

      await tester.pumpWidget(
        wrap(SettingsSkillsTab(apiClient: api, scrollController: scroll)),
      );
      await tester.pumpAndSettle();

      expect(
        find.text('Custom skills are disabled by your administrator.'),
        findsOneWidget,
      );
      expect(find.byKey(const ValueKey('skills-new-button')), findsNothing);
      expect(tester.takeException(), isNull);
    });

    testWidgets('MCP tab shows disabled banner and respects feature flags',
        (tester) async {
      setMobileViewport(tester);
      final api = _FakeExtensionsApiClient(
        customMcpEnabled: false,
        mcpMarketplaceEnabled: false,
        userCustomMcpEnabled: false,
      );
      final scroll = ScrollController();
      addTearDown(scroll.dispose);

      await tester.pumpWidget(
        wrap(SettingsMcpTab(apiClient: api, scrollController: scroll)),
      );
      await tester.pumpAndSettle();

      expect(
        find.text('MCP servers are disabled by your administrator.'),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('mcp-add-personal-button')),
        findsNothing,
      );
      expect(tester.takeException(), isNull);
    });

    testWidgets('MCP tab saves per-user credentials via dialog',
        (tester) async {
      setMobileViewport(tester);
      final api = _FakeExtensionsApiClient(
        mcpServers: [
          const UserMcpServerView(
            id: 'srv-cred',
            name: 'Jira MCP',
            transport: 'http',
            authMode: 'user_credentials',
            userStatus: 'needs_setup',
            connected: false,
            credentialFields: [
              McpCredentialField(
                key: 'api_token',
                label: 'API Token',
                secret: true,
                required: true,
                placeholder: 'jira_...',
              ),
            ],
          ),
        ],
      );
      final scroll = ScrollController();
      addTearDown(scroll.dispose);

      await tester.pumpWidget(
        wrap(SettingsMcpTab(apiClient: api, scrollController: scroll)),
      );
      await tester.pumpAndSettle();

      expect(find.text('Needs setup'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('mcp-creds-srv-cred')));
      await tester.pumpAndSettle();

      await tester.enterText(
        find.byKey(const ValueKey('mcp-cred-api_token')),
        'secret-123',
      );
      await tester.tap(find.byKey(const ValueKey('mcp-creds-save-button')));
      await tester.pumpAndSettle();

      expect(api.lastSavedCredValues, {'api_token': 'secret-123'});
      expect(tester.takeException(), isNull);
    });

    testWidgets('SettingsModal exposes Prompts, Skills, and MCP tabs cleanly',
        (tester) async {
      setMobileViewport(tester);
      SharedPreferences.setMockInitialValues({});
      FlutterSecureStorage.setMockInitialValues({});
      final storage = await StorageService.create();
      final dc = NoopDeviceControlController(
        supported: true,
        platform: DevicePlatform.android,
      );
      final api = _FakeExtensionsApiClient();
      final ctrl = AppController(
        storage: storage,
        deviceControl: dc,
        apiClient: api,
      );
      ctrl.setSessionForTest(
        user: const UserPublic(
          id: 'u1',
          username: 'tester',
          email: 'tester@example.com',
          role: 'user',
          createdAt: 1700000000000,
        ),
        activeConversationId: 'c1',
      );
      addTearDown(ctrl.dispose);

      await tester.pumpWidget(
        MaterialApp(
          theme: buildEnsembleTheme(dark: true),
          home: SettingsModal(controller: ctrl),
        ),
      );
      await tester.pumpAndSettle();

      for (final tab in ['Prompts', 'Skills', 'MCP']) {
        final finder = find.text(tab);
        expect(finder, findsOneWidget);
        await tester.ensureVisible(finder);
        await tester.pumpAndSettle();
        await tester.tap(finder);
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
      }

      expect(find.text('MCP Servers'), findsOneWidget);
    });
  });
}
