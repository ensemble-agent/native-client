import 'package:flutter/material.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:url_launcher/url_launcher.dart';
import '../models/ensemble_types.dart';
import '../services/ensemble_api_client.dart';
import '../state/app_controller.dart';
import '../theme/ensemble_theme.dart';
import 'brand_icons.dart';
import 'message_item.dart';
import 'smooth_scroll.dart';
import 'spring_animations.dart';

Future<void> openSharedChatPreview(
  BuildContext context, {
  required AppController controller,
  required String token,
}) {
  return Navigator.of(context).push(
    MaterialPageRoute<void>(
      builder: (_) => SharedChatView(controller: controller, token: token),
    ),
  );
}

class SharedChatView extends StatefulWidget {
  const SharedChatView({
    super.key,
    required this.controller,
    required this.token,
  });

  final AppController controller;
  final String token;

  @override
  State<SharedChatView> createState() => _SharedChatViewState();
}

class _SharedChatViewState extends State<SharedChatView> {
  SharedChatPayload? _payload;
  String? _error;
  bool _requiresAuth = false;
  bool _loading = true;
  final SmoothScrollController _scrollCtrl = SmoothScrollController();

  @override
  void dispose() {
    _scrollCtrl.dispose();
    super.dispose();
  }

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
      _requiresAuth = false;
    });
    try {
      final res = await widget.controller.fetchSharedChat(widget.token);
      if (!mounted) return;
      setState(() {
        _payload = res;
        _loading = false;
      });
    } on SharedChatApiException catch (e) {
      if (!mounted) return;
      setState(() {
        _error = e.message;
        _requiresAuth = e.requiresAuth;
        _loading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = e.toString();
        _loading = false;
      });
    }
  }

  String _formatDate(int ts) {
    final d = DateTime.fromMillisecondsSinceEpoch(ts).toLocal();
    String two(int v) => v.toString().padLeft(2, '0');
    return '${d.year}-${two(d.month)}-${two(d.day)} ${two(d.hour)}:${two(d.minute)}';
  }

  @override
  Widget build(BuildContext context) {
    final t = context.tokens;
    final url = widget.controller.shareUrlForToken(widget.token);
    final payload = _payload;

    return Scaffold(
      backgroundColor: t.bg,
      appBar: AppBar(
        backgroundColor: t.bg,
        surfaceTintColor: Colors.transparent,
        elevation: 0,
        leading: IconButton(
          onPressed: () => Navigator.of(context).pop(),
          icon: Icon(LucideIcons.arrowLeft, size: 19, color: t.text),
        ),
        titleSpacing: 0,
        title: Row(
          children: [
            const ModelIcon(iconKey: ModelIconKey.ensemble, size: 20),
            const SizedBox(width: 8),
            Text(
              'Shared chat',
              style: TextStyle(
                fontSize: 15,
                fontWeight: FontWeight.w600,
                color: t.text,
              ),
            ),
            if (payload != null) ...[
              const SizedBox(width: 8),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                decoration: BoxDecoration(
                  color: t.surface,
                  borderRadius: BorderRadius.circular(999),
                  border: Border.all(color: t.border),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(
                      payload.mode == ChatShareMode.public
                          ? LucideIcons.globe
                          : LucideIcons.lock,
                      size: 11,
                      color: t.textSecondary,
                    ),
                    const SizedBox(width: 4),
                    Text(
                      payload.mode == ChatShareMode.public
                          ? 'Anyone with link'
                          : 'Registered users',
                      style: TextStyle(fontSize: 11, color: t.textSecondary),
                    ),
                  ],
                ),
              ),
            ],
          ],
        ),
        actions: [
          IconButton(
            tooltip: 'Open in browser',
            onPressed: () {
              final uri = Uri.tryParse(url);
              if (uri != null) {
                launchUrl(uri, mode: LaunchMode.externalApplication);
              }
            },
            icon: Icon(LucideIcons.externalLink, size: 18, color: t.textSecondary),
          ),
        ],
        bottom: PreferredSize(
          preferredSize: const Size.fromHeight(1),
          child: Container(height: 1, color: t.border),
        ),
      ),
      body: _loading
          ? Center(
              child: CircularProgressIndicator(
                strokeWidth: 2,
                color: t.textMuted,
              ),
            )
          : _error != null
              ? Center(
                  child: Padding(
                    padding: const EdgeInsets.all(24),
                    child: SpringEntrance(
                      offsetY: 10,
                      child: Container(
                        constraints: const BoxConstraints(maxWidth: 400),
                        padding: const EdgeInsets.all(24),
                        decoration: BoxDecoration(
                          color: t.surface,
                          borderRadius: BorderRadius.circular(20),
                          border: Border.all(color: t.border),
                        ),
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Container(
                              width: 48,
                              height: 48,
                              decoration: BoxDecoration(
                                color: t.bg,
                                borderRadius: BorderRadius.circular(14),
                                border: Border.all(color: t.border),
                              ),
                              child: Icon(
                                _requiresAuth
                                    ? LucideIcons.lock
                                    : LucideIcons.triangleAlert,
                                size: 22,
                                color: _requiresAuth
                                    ? t.text
                                    : const Color(0xFFF59E0B),
                              ),
                            ),
                            const SizedBox(height: 14),
                            Text(
                              _requiresAuth
                                  ? 'This shared chat is for registered users'
                                  : 'Shared chat unavailable',
                              textAlign: TextAlign.center,
                              style: TextStyle(
                                fontSize: 16,
                                fontWeight: FontWeight.w600,
                                color: t.text,
                              ),
                            ),
                            const SizedBox(height: 6),
                            Text(
                              _error!,
                              textAlign: TextAlign.center,
                              style: TextStyle(
                                fontSize: 13,
                                color: t.textSecondary,
                              ),
                            ),
                            const SizedBox(height: 16),
                            OutlinedButton(
                              onPressed: () => Navigator.of(context).pop(),
                              style: OutlinedButton.styleFrom(
                                foregroundColor: t.text,
                                side: BorderSide(color: t.border),
                                shape: RoundedRectangleBorder(
                                  borderRadius: BorderRadius.circular(8),
                                ),
                              ),
                              child: const Text('Back'),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                )
              : payload == null
                  ? const SizedBox.shrink()
                  : ListView(
                      controller: _scrollCtrl,
                      padding: const EdgeInsets.fromLTRB(16, 20, 16, 36),
                      children: [
                        Center(
                          child: ConstrainedBox(
                            constraints: const BoxConstraints(maxWidth: 768),
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  payload.title,
                                  style: TextStyle(
                                    fontSize: 22,
                                    fontWeight: FontWeight.w600,
                                    letterSpacing: -0.35,
                                    color: t.text,
                                  ),
                                ),
                                const SizedBox(height: 6),
                                Text(
                                  'Shared by ${payload.ownerUsername} · ${_formatDate(payload.updatedAt)} · ${payload.messages.length} ${payload.messages.length == 1 ? 'message' : 'messages'}',
                                  style: TextStyle(
                                    fontSize: 12.5,
                                    color: t.textSecondary,
                                  ),
                                ),
                                const SizedBox(height: 16),
                                Divider(color: t.border),
                                const SizedBox(height: 16),
                                if (payload.messages.isEmpty)
                                  Container(
                                    width: double.infinity,
                                    padding: const EdgeInsets.symmetric(
                                      vertical: 36,
                                    ),
                                    decoration: BoxDecoration(
                                      borderRadius: BorderRadius.circular(16),
                                      border: Border.all(color: t.border),
                                    ),
                                    child: Center(
                                      child: Text(
                                        'This conversation has no messages yet.',
                                        style: TextStyle(color: t.textMuted),
                                      ),
                                    ),
                                  )
                                else
                                  for (final msg in payload.messages) ...[
                                    MessageItemView(
                                      message: msg,
                                      modelIcon: ModelIconKey.spark,
                                      artifacts: const [],
                                      activeArtifactId: null,
                                      tasksEnabled: true,
                                      resolveDownloadUrl: (_, p) => p,
                                      fetchBytes:
                                          widget.controller.downloadAuthenticatedBytes,
                                      onOpenArtifact: (_) {},
                                      onResolvePermission: (_,
                                          {optionId, cancelled = false}) {},
                                    ),
                                    const SizedBox(height: 22),
                                  ],
                                const SizedBox(height: 12),
                                Center(
                                  child: Text(
                                    'Read-only shared chat. Files and attachments are excluded.',
                                    textAlign: TextAlign.center,
                                    style: TextStyle(
                                      fontSize: 11.5,
                                      color: t.textMuted,
                                    ),
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                      ],
                    ),
    );
  }
}
