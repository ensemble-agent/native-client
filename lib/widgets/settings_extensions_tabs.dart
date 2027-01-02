import 'package:flutter/material.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import '../models/ensemble_types.dart';
import '../services/ensemble_api_client.dart';
import '../theme/ensemble_theme.dart';
import 'smooth_scroll.dart';
import 'spring_animations.dart';

const Color _kRoseBg = Color(0x1AF43F5E);
const Color _kRoseBorder = Color(0x4DF43F5E);
const Color _kRoseFg = Color(0xFFFB7185);
const Color _kRoseSolid = Color(0xFFE11D48);
const Color _kAmber = Color(0xFFF59E0B);
const Color _kSky = Color(0xFF38BDF8);

// ---------------------------------------------------------------------------
// Shared building blocks (strictly Ensemble tokens + rounded-square geometry)
// ---------------------------------------------------------------------------

class _ExtCard extends StatelessWidget {
  const _ExtCard({required this.child});
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final t = context.tokens;
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: t.surface,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: t.border),
      ),
      child: child,
    );
  }
}

class _ExtBadge extends StatelessWidget {
  const _ExtBadge({
    required this.label,
    this.icon,
    this.tint,
    this.mono = false,
  });

  final String label;
  final IconData? icon;
  final Color? tint;
  final bool mono;

  @override
  Widget build(BuildContext context) {
    final t = context.tokens;
    final fg = tint ?? t.textSecondary;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
      decoration: BoxDecoration(
        color: tint != null ? tint!.withValues(alpha: 0.12) : t.popover,
        borderRadius: BorderRadius.circular(6),
        border: Border.all(
          color: tint != null ? tint!.withValues(alpha: 0.35) : t.border,
        ),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (icon != null) ...[
            Icon(icon, size: 11, color: fg),
            const SizedBox(width: 4),
          ],
          Flexible(
            child: Text(
              label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontFamily: mono ? 'JetBrainsMono' : null,
                fontSize: 10.5,
                height: 1.1,
                fontWeight: FontWeight.w500,
                color: fg,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _ExtSquareIconButton extends StatelessWidget {
  const _ExtSquareIconButton({
    super.key,
    required this.icon,
    required this.tooltip,
    required this.onTap,
    this.destructive = false,
    this.busy = false,
  });

  final IconData icon;
  final String tooltip;
  final VoidCallback? onTap;
  final bool destructive;
  final bool busy;

  @override
  Widget build(BuildContext context) {
    final t = context.tokens;
    final enabled = onTap != null && !busy;
    final fg = destructive
        ? _kRoseFg
        : (enabled ? t.textSecondary : t.textMuted);
    return Tooltip(
      message: tooltip,
      child: Semantics(
        button: true,
        label: tooltip,
        enabled: enabled,
        child: Material(
          color: destructive ? _kRoseBg : t.popover,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(8),
            side: BorderSide(
              color: destructive ? _kRoseBorder : t.border,
            ),
          ),
          clipBehavior: Clip.antiAlias,
          child: InkWell(
            mouseCursor: enabled
                ? SystemMouseCursors.click
                : SystemMouseCursors.basic,
            hoverColor: destructive ? const Color(0x28F43F5E) : t.surfaceHover,
            borderRadius: BorderRadius.circular(8),
            onTap: enabled ? onTap : null,
            child: SizedBox(
              width: 32,
              height: 32,
              child: Center(
                child: busy
                    ? SizedBox(
                        width: 14,
                        height: 14,
                        child: CircularProgressIndicator(
                          strokeWidth: 1.8,
                          color: fg,
                        ),
                      )
                    : Icon(icon, size: 14.5, color: fg),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _ExtButton extends StatelessWidget {
  const _ExtButton({
    super.key,
    required this.label,
    this.icon,
    required this.onTap,
    this.primary = false,
    this.destructive = false,
    this.busy = false,
  });

  final String label;
  final IconData? icon;
  final VoidCallback? onTap;
  final bool primary;
  final bool destructive;
  final bool busy;

  @override
  Widget build(BuildContext context) {
    final t = context.tokens;
    final enabled = onTap != null && !busy;
    final Color bg;
    final Color border;
    final Color fg;
    if (destructive) {
      bg = primary ? _kRoseSolid : _kRoseBg;
      border = primary ? _kRoseSolid : _kRoseBorder;
      fg = primary ? Colors.white : _kRoseFg;
    } else if (primary) {
      bg = t.text;
      border = t.text;
      fg = t.bg;
    } else {
      bg = t.popover;
      border = t.border;
      fg = enabled ? t.text : t.textMuted;
    }

    return Semantics(
      button: true,
      label: label,
      enabled: enabled,
      child: Opacity(
        opacity: enabled ? 1.0 : 0.55,
        child: Material(
          color: bg,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(8),
            side: BorderSide(color: border),
          ),
          clipBehavior: Clip.antiAlias,
          child: InkWell(
            mouseCursor: enabled
                ? SystemMouseCursors.click
                : SystemMouseCursors.basic,
            borderRadius: BorderRadius.circular(8),
            onTap: enabled ? onTap : null,
            child: Container(
              height: 32,
              padding: const EdgeInsets.symmetric(horizontal: 11),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (busy) ...[
                    SizedBox(
                      width: 13,
                      height: 13,
                      child: CircularProgressIndicator(
                        strokeWidth: 1.8,
                        color: fg,
                      ),
                    ),
                    const SizedBox(width: 6),
                  ] else if (icon != null) ...[
                    Icon(icon, size: 13.5, color: fg),
                    const SizedBox(width: 5),
                  ],
                  Text(
                    label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 12,
                      height: 1.0,
                      fontWeight: FontWeight.w500,
                      color: fg,
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _ExtSectionHeader extends StatelessWidget {
  const _ExtSectionHeader({
    required this.title,
    required this.subtitle,
    this.count,
    this.trailing,
  });

  final String title;
  final String subtitle;
  final int? count;
  final Widget? trailing;

  @override
  Widget build(BuildContext context) {
    final t = context.tokens;
    return _ExtCard(
      child: Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Flexible(
                      child: Text(
                        title,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 14,
                          fontWeight: FontWeight.w600,
                          color: t.text,
                        ),
                      ),
                    ),
                    if (count != null) ...[
                      const SizedBox(width: 8),
                      _ExtBadge(label: '$count', mono: true),
                    ],
                  ],
                ),
                const SizedBox(height: 2),
                Text(
                  subtitle,
                  style: TextStyle(fontSize: 12, color: t.textMuted),
                ),
              ],
            ),
          ),
          if (trailing != null) ...[
            const SizedBox(width: 8),
            trailing!,
          ],
        ],
      ),
    );
  }
}

class _ExtStatusBanner extends StatelessWidget {
  const _ExtStatusBanner({
    required this.icon,
    required this.message,
    this.tint,
    this.action,
  });

  final IconData icon;
  final String message;
  final Color? tint;
  final Widget? action;

  @override
  Widget build(BuildContext context) {
    final t = context.tokens;
    final fg = tint ?? t.textSecondary;
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: tint != null ? tint!.withValues(alpha: 0.1) : t.surface,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(
          color: tint != null ? tint!.withValues(alpha: 0.3) : t.border,
        ),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.center,
        children: [
          Icon(icon, size: 16, color: fg),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              message,
              style: TextStyle(fontSize: 12.5, color: t.textSecondary),
            ),
          ),
          if (action != null) ...[
            const SizedBox(width: 8),
            action!,
          ],
        ],
      ),
    );
  }
}

class _ExtEmptyBox extends StatelessWidget {
  const _ExtEmptyBox({required this.message, this.icon});
  final String message;
  final IconData? icon;

  @override
  Widget build(BuildContext context) {
    final t = context.tokens;
    return Container(
      padding: const EdgeInsets.symmetric(vertical: 34, horizontal: 16),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: t.border),
      ),
      child: Column(
        children: [
          if (icon != null) ...[
            Icon(icon, size: 22, color: t.textMuted),
            const SizedBox(height: 8),
          ],
          Text(
            message,
            textAlign: TextAlign.center,
            style: TextStyle(fontSize: 12.5, color: t.textMuted),
          ),
        ],
      ),
    );
  }
}

InputDecoration _extInputDecoration(
  EnsembleTokens t, {
  String? hintText,
  bool mono = false,
}) {
  return InputDecoration(
    hintText: hintText,
    hintStyle: TextStyle(
      fontFamily: mono ? 'JetBrainsMono' : null,
      fontSize: mono ? 12 : 13,
      color: t.textMuted,
    ),
    filled: true,
    fillColor: t.bg,
    isDense: true,
    contentPadding: const EdgeInsets.symmetric(horizontal: 11, vertical: 10),
    border: OutlineInputBorder(
      borderRadius: BorderRadius.circular(8),
      borderSide: BorderSide(color: t.border),
    ),
    enabledBorder: OutlineInputBorder(
      borderRadius: BorderRadius.circular(8),
      borderSide: BorderSide(color: t.border),
    ),
    focusedBorder: OutlineInputBorder(
      borderRadius: BorderRadius.circular(8),
      borderSide: BorderSide(color: t.textSecondary),
    ),
  );
}

class _ExtFieldLabel extends StatelessWidget {
  const _ExtFieldLabel(this.text, {this.optional = false, this.requiredMark = false});
  final String text;
  final bool optional;
  final bool requiredMark;

  @override
  Widget build(BuildContext context) {
    final t = context.tokens;
    return Padding(
      padding: const EdgeInsets.only(bottom: 5),
      child: Row(
        children: [
          Flexible(
            child: Text(
              text,
              style: TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.w500,
                color: t.textSecondary,
              ),
            ),
          ),
          if (requiredMark)
            const Text(
              ' *',
              style: TextStyle(fontSize: 12, color: _kRoseFg),
            ),
          if (optional)
            Text(
              ' (optional)',
              style: TextStyle(fontSize: 11, color: t.textMuted),
            ),
        ],
      ),
    );
  }
}

class _ExtDialogShell extends StatelessWidget {
  const _ExtDialogShell({
    required this.title,
    required this.body,
    required this.actions,
  });

  final String title;
  final Widget body;
  final List<Widget> actions;

  @override
  Widget build(BuildContext context) {
    final t = context.tokens;
    final screen = MediaQuery.sizeOf(context);
    final isDesktop = screen.width >= 640;
    final maxW = isDesktop
        ? (screen.width - 48).clamp(480.0, 680.0)
        : (screen.width - 32).clamp(280.0, 480.0);
    final maxH = isDesktop
        ? (screen.height * 0.86).clamp(320.0, 760.0)
        : (screen.height * 0.8).clamp(240.0, 620.0);

    return Dialog(
      backgroundColor: t.popover,
      insetPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 24),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(14),
        side: BorderSide(color: t.border),
      ),
      child: ConstrainedBox(
        constraints: BoxConstraints(maxWidth: maxW, maxHeight: maxH),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 12, 10, 10),
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 15,
                        fontWeight: FontWeight.w600,
                        color: t.text,
                      ),
                    ),
                  ),
                  _ExtSquareIconButton(
                    icon: LucideIcons.x,
                    tooltip: 'Close',
                    onTap: () => Navigator.of(context).pop(),
                  ),
                ],
              ),
            ),
            Container(height: 1, color: t.border),
            Flexible(
              child: SingleChildScrollView(
                physics: const FluidClampingScrollPhysics(),
                padding: const EdgeInsets.all(16),
                child: body,
              ),
            ),
            Container(height: 1, color: t.border),
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 10, 16, 12),
              child: Wrap(
                alignment: WrapAlignment.end,
                spacing: 8,
                runSpacing: 8,
                children: actions,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

Future<bool> _showExtConfirmDeleteDialog(
  BuildContext context, {
  required String title,
  required String message,
  String confirmLabel = 'Delete',
}) async {
  final t = context.tokens;
  final result = await showDialog<bool>(
    context: context,
    builder: (ctx) => _ExtDialogShell(
      title: title,
      body: Text(
        message,
        style: TextStyle(fontSize: 13, color: t.textSecondary),
      ),
      actions: [
        _ExtButton(
          label: 'Cancel',
          onTap: () => Navigator.of(ctx).pop(false),
        ),
        _ExtButton(
          label: confirmLabel,
          primary: true,
          destructive: true,
          onTap: () => Navigator.of(ctx).pop(true),
        ),
      ],
    ),
  );
  return result == true;
}

class _ExtTransportSwitcher extends StatelessWidget {
  const _ExtTransportSwitcher({
    required this.value,
    required this.onChanged,
  });

  final String value; // 'http' | 'sse'
  final ValueChanged<String> onChanged;

  @override
  Widget build(BuildContext context) {
    final t = context.tokens;
    const options = [('http', 'HTTP'), ('sse', 'SSE')];
    final activeIdx = value == 'sse' ? 1 : 0;

    return Container(
      height: 32,
      padding: const EdgeInsets.all(2),
      decoration: BoxDecoration(
        color: t.bg,
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: t.border),
      ),
      child: LayoutBuilder(
        builder: (_, constraints) {
          final slotW = constraints.maxWidth / options.length;
          return Stack(
            children: [
              SpringSegmentedIndicator(
                activeIndex: activeIdx,
                slotWidth: slotW,
                child: Container(
                  decoration: BoxDecoration(
                    color: t.surface,
                    borderRadius: BorderRadius.circular(6),
                    border: Border.all(color: t.border),
                    boxShadow: const [
                      BoxShadow(
                        color: Color(0x14000000),
                        blurRadius: 3,
                        offset: Offset(0, 1),
                      ),
                    ],
                  ),
                ),
              ),
              Row(
                children: [
                  for (var i = 0; i < options.length; i++)
                    Expanded(
                      child: MouseRegion(
                        cursor: SystemMouseCursors.click,
                        child: GestureDetector(
                          behavior: HitTestBehavior.opaque,
                          onTap: () => onChanged(options[i].$1),
                          child: Center(
                            child: Text(
                              options[i].$2,
                              style: TextStyle(
                                fontFamily: 'JetBrainsMono',
                                fontSize: 11.5,
                                height: 1.0,
                                fontWeight: activeIdx == i
                                    ? FontWeight.w600
                                    : FontWeight.w500,
                                color: activeIdx == i
                                    ? t.text
                                    : t.textSecondary,
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                ],
              ),
            ],
          );
        },
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// 1. Prompts Tab
// ---------------------------------------------------------------------------

class SettingsPromptsTab extends StatefulWidget {
  const SettingsPromptsTab({
    super.key,
    required this.apiClient,
    required this.scrollController,
    this.onNotify,
  });

  final EnsembleApiClient apiClient;
  final ScrollController scrollController;
  final ValueChanged<String>? onNotify;

  @override
  State<SettingsPromptsTab> createState() => _SettingsPromptsTabState();
}

class _SettingsPromptsTabState extends State<SettingsPromptsTab> {
  List<CustomPrompt> _prompts = const [];
  bool _customPromptsEnabled = true;
  bool _loading = true;
  String? _error;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final res = await widget.apiClient.fetchUserPrompts();
      if (!mounted) return;
      setState(() {
        _prompts = res.prompts;
        _customPromptsEnabled = res.customPromptsEnabled;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() => _error = e.toString());
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _openEditor({CustomPrompt? existing}) async {
    final saved = await showDialog<CustomPrompt>(
      context: context,
      builder: (_) => _PromptEditorDialog(
        apiClient: widget.apiClient,
        existing: existing,
      ),
    );
    if (saved == null || !mounted) return;
    setState(() {
      final idx = _prompts.indexWhere((p) => p.id == saved.id);
      if (idx >= 0) {
        final next = List<CustomPrompt>.from(_prompts);
        next[idx] = saved;
        _prompts = next;
      } else {
        _prompts = [saved, ..._prompts];
      }
    });
    widget.onNotify?.call(
      existing == null ? 'Prompt created.' : 'Prompt updated.',
    );
  }

  Future<void> _confirmDelete(CustomPrompt prompt) async {
    final confirmed = await _showExtConfirmDeleteDialog(
      context,
      title: 'Delete prompt?',
      message: 'Remove "${prompt.name}" permanently from your prompts?',
    );
    if (!confirmed || !mounted) return;
    try {
      await widget.apiClient.deleteUserPrompt(prompt.id);
      if (!mounted) return;
      setState(() {
        _prompts = _prompts.where((p) => p.id != prompt.id).toList();
      });
      widget.onNotify?.call('Prompt deleted.');
    } catch (e) {
      widget.onNotify?.call('Failed to delete prompt: $e');
    }
  }

  @override
  Widget build(BuildContext context) {
    final t = context.tokens;
    if (_loading) {
      return Center(
        key: const ValueKey('settings-prompts-loading'),
        child: CircularProgressIndicator(strokeWidth: 2, color: t.textMuted),
      );
    }

    return ListView(
      key: const ValueKey('settings-prompts'),
      controller: widget.scrollController,
      physics: const FluidClampingScrollPhysics(),
      padding: const EdgeInsets.all(20),
      children: [
        _ExtSectionHeader(
          title: 'Prompts',
          subtitle: 'Reusable slash prompts for your conversations.',
          count: _prompts.length,
          trailing: _customPromptsEnabled
              ? _ExtButton(
                  key: const ValueKey('prompts-new-button'),
                  label: 'New',
                  icon: LucideIcons.plus,
                  primary: true,
                  onTap: () => _openEditor(),
                )
              : null,
        ),
        const SizedBox(height: 12),
        if (_error != null) ...[
          _ExtStatusBanner(
            icon: LucideIcons.circleAlert,
            message: _error!,
            tint: _kRoseFg,
            action: _ExtButton(label: 'Retry', onTap: _load),
          ),
          const SizedBox(height: 12),
        ],
        if (!_customPromptsEnabled) ...[
          const _ExtStatusBanner(
            icon: LucideIcons.lock,
            message: 'Custom prompts are disabled by your administrator.',
            tint: _kAmber,
          ),
          const SizedBox(height: 12),
        ],
        if (_prompts.isEmpty && _error == null)
          _ExtEmptyBox(
            icon: LucideIcons.fileText,
            message: _customPromptsEnabled
                ? 'No prompts yet. Create one to reuse instructions with /.'
                : 'No prompts available.',
          )
        else
          for (final prompt in _prompts) ...[
            _ExtCard(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Wrap(
                              spacing: 6,
                              runSpacing: 4,
                              crossAxisAlignment: WrapCrossAlignment.center,
                              children: [
                                Text(
                                  prompt.name,
                                  style: TextStyle(
                                    fontSize: 13.5,
                                    fontWeight: FontWeight.w600,
                                    color: t.text,
                                  ),
                                ),
                                _ExtBadge(
                                  icon: prompt.isGlobal
                                      ? LucideIcons.globe
                                      : LucideIcons.lock,
                                  label: prompt.isGlobal ? 'Global' : 'Personal',
                                  tint: prompt.isGlobal ? _kSky : null,
                                ),
                                if (prompt.slug.isNotEmpty)
                                  _ExtBadge(
                                    label: '/${prompt.slug}',
                                    mono: true,
                                  ),
                              ],
                            ),
                            if (prompt.description.isNotEmpty) ...[
                              const SizedBox(height: 5),
                              Text(
                                prompt.description,
                                maxLines: 2,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  fontSize: 12,
                                  color: t.textSecondary,
                                ),
                              ),
                            ],
                          ],
                        ),
                      ),
                      if (!prompt.isGlobal && _customPromptsEnabled) ...[
                        const SizedBox(width: 8),
                        Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            _ExtSquareIconButton(
                              key: ValueKey('prompt-edit-${prompt.id}'),
                              icon: LucideIcons.pencil,
                              tooltip: 'Edit prompt',
                              onTap: () => _openEditor(existing: prompt),
                            ),
                            const SizedBox(width: 6),
                            _ExtSquareIconButton(
                              key: ValueKey('prompt-delete-${prompt.id}'),
                              icon: LucideIcons.trash2,
                              tooltip: 'Delete prompt',
                              destructive: true,
                              onTap: () => _confirmDelete(prompt),
                            ),
                          ],
                        ),
                      ],
                    ],
                  ),
                  if (prompt.content.isNotEmpty) ...[
                    const SizedBox(height: 8),
                    Container(
                      width: double.infinity,
                      padding: const EdgeInsets.all(9),
                      decoration: BoxDecoration(
                        color: t.codeBg,
                        borderRadius: BorderRadius.circular(8),
                        border: Border.all(color: t.border),
                      ),
                      child: Text(
                        prompt.content,
                        maxLines: 3,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontFamily: 'JetBrainsMono',
                          fontSize: 11.5,
                          color: t.textSecondary,
                        ),
                      ),
                    ),
                  ],
                ],
              ),
            ),
            const SizedBox(height: 10),
          ],
      ],
    );
  }
}

class _PromptEditorDialog extends StatefulWidget {
  const _PromptEditorDialog({required this.apiClient, this.existing});
  final EnsembleApiClient apiClient;
  final CustomPrompt? existing;

  @override
  State<_PromptEditorDialog> createState() => _PromptEditorDialogState();
}

class _PromptEditorDialogState extends State<_PromptEditorDialog> {
  late final TextEditingController _nameCtrl;
  late final TextEditingController _slugCtrl;
  late final TextEditingController _descCtrl;
  late final TextEditingController _contentCtrl;
  bool _saving = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    _nameCtrl = TextEditingController(text: widget.existing?.name ?? '');
    _slugCtrl = TextEditingController(text: widget.existing?.slug ?? '');
    _descCtrl = TextEditingController(text: widget.existing?.description ?? '');
    _contentCtrl = TextEditingController(text: widget.existing?.content ?? '');
  }

  @override
  void dispose() {
    _nameCtrl.dispose();
    _slugCtrl.dispose();
    _descCtrl.dispose();
    _contentCtrl.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    final name = _nameCtrl.text.trim();
    final content = _contentCtrl.text.trim();
    if (name.isEmpty || content.isEmpty) {
      setState(() => _error = 'Name and content are required.');
      return;
    }
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      final saved = await widget.apiClient.saveUserPrompt(
        id: widget.existing?.id,
        name: name,
        slug: _slugCtrl.text.trim().isEmpty ? null : _slugCtrl.text.trim(),
        description: _descCtrl.text.trim(),
        content: _contentCtrl.text,
      );
      if (mounted) Navigator.of(context).pop(saved);
    } catch (e) {
      if (mounted) setState(() => _error = e.toString());
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final t = context.tokens;
    return _ExtDialogShell(
      title: widget.existing == null ? 'New Prompt' : 'Edit Prompt',
      body: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (_error != null) ...[
            _ExtStatusBanner(
              icon: LucideIcons.circleAlert,
              message: _error!,
              tint: _kRoseFg,
            ),
            const SizedBox(height: 12),
          ],
          const _ExtFieldLabel('Name', requiredMark: true),
          TextField(
            key: const ValueKey('prompt-name-input'),
            controller: _nameCtrl,
            textCapitalization: TextCapitalization.sentences,
            style: TextStyle(fontSize: 13, color: t.text),
            decoration: _extInputDecoration(t, hintText: 'Code Review'),
          ),
          const SizedBox(height: 12),
          const _ExtFieldLabel('Slug', optional: true),
          TextField(
            key: const ValueKey('prompt-slug-input'),
            controller: _slugCtrl,
            textCapitalization: TextCapitalization.none,
            autocorrect: false,
            style: TextStyle(
              fontFamily: 'JetBrainsMono',
              fontSize: 12.5,
              color: t.text,
            ),
            decoration: _extInputDecoration(
              t,
              hintText: 'code-review',
              mono: true,
            ),
          ),
          const SizedBox(height: 12),
          const _ExtFieldLabel('Description', optional: true),
          TextField(
            key: const ValueKey('prompt-description-input'),
            controller: _descCtrl,
            textCapitalization: TextCapitalization.sentences,
            style: TextStyle(fontSize: 13, color: t.text),
            decoration: _extInputDecoration(
              t,
              hintText: 'Short summary of when to use this prompt',
            ),
          ),
          const SizedBox(height: 12),
          const _ExtFieldLabel('Content', requiredMark: true),
          TextField(
            key: const ValueKey('prompt-content-input'),
            controller: _contentCtrl,
            textCapitalization: TextCapitalization.sentences,
            minLines: 4,
            maxLines: 8,
            style: TextStyle(
              fontFamily: 'JetBrainsMono',
              fontSize: 12,
              color: t.text,
            ),
            decoration: _extInputDecoration(
              t,
              hintText: 'Write the prompt text to insert…',
              mono: true,
            ),
          ),
        ],
      ),
      actions: [
        _ExtButton(
          label: 'Cancel',
          onTap: _saving ? null : () => Navigator.of(context).pop(),
        ),
        _ExtButton(
          key: const ValueKey('prompt-save-button'),
          label: widget.existing == null ? 'Create' : 'Save',
          primary: true,
          busy: _saving,
          onTap: _save,
        ),
      ],
    );
  }
}

// ---------------------------------------------------------------------------
// 2. Skills Tab
// ---------------------------------------------------------------------------

class SettingsSkillsTab extends StatefulWidget {
  const SettingsSkillsTab({
    super.key,
    required this.apiClient,
    required this.scrollController,
    this.onNotify,
  });

  final EnsembleApiClient apiClient;
  final ScrollController scrollController;
  final ValueChanged<String>? onNotify;

  @override
  State<SettingsSkillsTab> createState() => _SettingsSkillsTabState();
}

class _SettingsSkillsTabState extends State<SettingsSkillsTab> {
  List<CustomSkill> _skills = const [];
  bool _customSkillsEnabled = true;
  bool _loading = true;
  String? _error;
  final Set<String> _togglingIds = {};

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final res = await widget.apiClient.fetchUserSkills();
      if (!mounted) return;
      setState(() {
        _skills = res.skills;
        _customSkillsEnabled = res.customSkillsEnabled;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() => _error = e.toString());
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _toggleSkill(CustomSkill skill, bool enabled) async {
    if (_togglingIds.contains(skill.id)) return;
    setState(() => _togglingIds.add(skill.id));
    try {
      final updated = await widget.apiClient.toggleUserSkill(skill.id, enabled);
      if (!mounted) return;
      setState(() => _skills = updated);
    } catch (e) {
      widget.onNotify?.call('Failed to toggle skill: $e');
    } finally {
      if (mounted) setState(() => _togglingIds.remove(skill.id));
    }
  }

  Future<void> _openEditor({CustomSkill? existing}) async {
    final saved = await showDialog<CustomSkill>(
      context: context,
      builder: (_) => _SkillEditorDialog(
        apiClient: widget.apiClient,
        existing: existing,
      ),
    );
    if (saved == null || !mounted) return;
    setState(() {
      final idx = _skills.indexWhere((s) => s.id == saved.id);
      if (idx >= 0) {
        final next = List<CustomSkill>.from(_skills);
        next[idx] = saved;
        _skills = next;
      } else {
        _skills = [saved, ..._skills];
      }
    });
    widget.onNotify?.call(
      existing == null ? 'Skill created.' : 'Skill updated.',
    );
  }

  Future<void> _confirmDelete(CustomSkill skill) async {
    final confirmed = await _showExtConfirmDeleteDialog(
      context,
      title: 'Delete skill?',
      message: 'Remove "${skill.name}" permanently from your skills?',
    );
    if (!confirmed || !mounted) return;
    try {
      await widget.apiClient.deleteUserSkill(skill.id);
      if (!mounted) return;
      setState(() {
        _skills = _skills.where((s) => s.id != skill.id).toList();
      });
      widget.onNotify?.call('Skill deleted.');
    } catch (e) {
      widget.onNotify?.call('Failed to delete skill: $e');
    }
  }

  @override
  Widget build(BuildContext context) {
    final t = context.tokens;
    if (_loading) {
      return Center(
        key: const ValueKey('settings-skills-loading'),
        child: CircularProgressIndicator(strokeWidth: 2, color: t.textMuted),
      );
    }

    return ListView(
      key: const ValueKey('settings-skills'),
      controller: widget.scrollController,
      physics: const FluidClampingScrollPhysics(),
      padding: const EdgeInsets.all(20),
      children: [
        _ExtSectionHeader(
          title: 'Skills',
          subtitle: 'Persistent guidance applied across your chats.',
          count: _skills.length,
          trailing: _customSkillsEnabled
              ? _ExtButton(
                  key: const ValueKey('skills-new-button'),
                  label: 'New',
                  icon: LucideIcons.plus,
                  primary: true,
                  onTap: () => _openEditor(),
                )
              : null,
        ),
        const SizedBox(height: 12),
        if (_error != null) ...[
          _ExtStatusBanner(
            icon: LucideIcons.circleAlert,
            message: _error!,
            tint: _kRoseFg,
            action: _ExtButton(label: 'Retry', onTap: _load),
          ),
          const SizedBox(height: 12),
        ],
        if (!_customSkillsEnabled) ...[
          const _ExtStatusBanner(
            icon: LucideIcons.lock,
            message: 'Custom skills are disabled by your administrator.',
            tint: _kAmber,
          ),
          const SizedBox(height: 12),
        ],
        if (_skills.isEmpty && _error == null)
          _ExtEmptyBox(
            icon: LucideIcons.zap,
            message: _customSkillsEnabled
                ? 'No skills yet. Add instructions to shape assistant behavior.'
                : 'No skills available.',
          )
        else
          for (final skill in _skills) ...[
            _ExtCard(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Wrap(
                              spacing: 6,
                              runSpacing: 4,
                              crossAxisAlignment: WrapCrossAlignment.center,
                              children: [
                                Text(
                                  skill.name,
                                  style: TextStyle(
                                    fontSize: 13.5,
                                    fontWeight: FontWeight.w600,
                                    color: t.text,
                                  ),
                                ),
                                _ExtBadge(
                                  icon: skill.isGlobal
                                      ? LucideIcons.globe
                                      : LucideIcons.lock,
                                  label: skill.isGlobal ? 'Global' : 'Personal',
                                  tint: skill.isGlobal ? _kSky : null,
                                ),
                                if (skill.slug.isNotEmpty)
                                  _ExtBadge(
                                    label: skill.slug,
                                    mono: true,
                                  ),
                              ],
                            ),
                            if (skill.description.isNotEmpty) ...[
                              const SizedBox(height: 5),
                              Text(
                                skill.description,
                                maxLines: 2,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  fontSize: 12,
                                  color: t.textSecondary,
                                ),
                              ),
                            ],
                          ],
                        ),
                      ),
                      const SizedBox(width: 10),
                      SpringSwitch(
                        key: ValueKey('skill-toggle-${skill.id}'),
                        value: skill.isEffectiveEnabled,
                        onChanged: _togglingIds.contains(skill.id)
                            ? null
                            : (next) => _toggleSkill(skill, next),
                      ),
                    ],
                  ),
                  if (skill.instructions.isNotEmpty) ...[
                    const SizedBox(height: 8),
                    Container(
                      width: double.infinity,
                      padding: const EdgeInsets.all(9),
                      decoration: BoxDecoration(
                        color: t.codeBg,
                        borderRadius: BorderRadius.circular(8),
                        border: Border.all(color: t.border),
                      ),
                      child: Text(
                        skill.instructions,
                        maxLines: 3,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontFamily: 'JetBrainsMono',
                          fontSize: 11.5,
                          color: t.textSecondary,
                        ),
                      ),
                    ),
                  ],
                  if (!skill.isGlobal && _customSkillsEnabled) ...[
                    const SizedBox(height: 8),
                    Row(
                      mainAxisAlignment: MainAxisAlignment.end,
                      children: [
                        _ExtSquareIconButton(
                          key: ValueKey('skill-edit-${skill.id}'),
                          icon: LucideIcons.pencil,
                          tooltip: 'Edit skill',
                          onTap: () => _openEditor(existing: skill),
                        ),
                        const SizedBox(width: 6),
                        _ExtSquareIconButton(
                          key: ValueKey('skill-delete-${skill.id}'),
                          icon: LucideIcons.trash2,
                          tooltip: 'Delete skill',
                          destructive: true,
                          onTap: () => _confirmDelete(skill),
                        ),
                      ],
                    ),
                  ],
                ],
              ),
            ),
            const SizedBox(height: 10),
          ],
      ],
    );
  }
}

class _SkillEditorDialog extends StatefulWidget {
  const _SkillEditorDialog({required this.apiClient, this.existing});
  final EnsembleApiClient apiClient;
  final CustomSkill? existing;

  @override
  State<_SkillEditorDialog> createState() => _SkillEditorDialogState();
}

class _SkillEditorDialogState extends State<_SkillEditorDialog> {
  late final TextEditingController _nameCtrl;
  late final TextEditingController _slugCtrl;
  late final TextEditingController _descCtrl;
  late final TextEditingController _instructionsCtrl;
  bool _saving = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    _nameCtrl = TextEditingController(text: widget.existing?.name ?? '');
    _slugCtrl = TextEditingController(text: widget.existing?.slug ?? '');
    _descCtrl = TextEditingController(text: widget.existing?.description ?? '');
    _instructionsCtrl =
        TextEditingController(text: widget.existing?.instructions ?? '');
  }

  @override
  void dispose() {
    _nameCtrl.dispose();
    _slugCtrl.dispose();
    _descCtrl.dispose();
    _instructionsCtrl.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    final name = _nameCtrl.text.trim();
    final instructions = _instructionsCtrl.text.trim();
    if (name.isEmpty || instructions.isEmpty) {
      setState(() => _error = 'Name and instructions are required.');
      return;
    }
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      final saved = await widget.apiClient.saveUserSkill(
        id: widget.existing?.id,
        name: name,
        slug: _slugCtrl.text.trim().isEmpty ? null : _slugCtrl.text.trim(),
        description: _descCtrl.text.trim(),
        instructions: _instructionsCtrl.text,
      );
      if (mounted) Navigator.of(context).pop(saved);
    } catch (e) {
      if (mounted) setState(() => _error = e.toString());
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final t = context.tokens;
    return _ExtDialogShell(
      title: widget.existing == null ? 'New Skill' : 'Edit Skill',
      body: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (_error != null) ...[
            _ExtStatusBanner(
              icon: LucideIcons.circleAlert,
              message: _error!,
              tint: _kRoseFg,
            ),
            const SizedBox(height: 12),
          ],
          const _ExtFieldLabel('Name', requiredMark: true),
          TextField(
            key: const ValueKey('skill-name-input'),
            controller: _nameCtrl,
            textCapitalization: TextCapitalization.sentences,
            style: TextStyle(fontSize: 13, color: t.text),
            decoration: _extInputDecoration(t, hintText: 'Concise Answers'),
          ),
          const SizedBox(height: 12),
          const _ExtFieldLabel('Slug', optional: true),
          TextField(
            key: const ValueKey('skill-slug-input'),
            controller: _slugCtrl,
            textCapitalization: TextCapitalization.none,
            autocorrect: false,
            style: TextStyle(
              fontFamily: 'JetBrainsMono',
              fontSize: 12.5,
              color: t.text,
            ),
            decoration: _extInputDecoration(
              t,
              hintText: 'concise-answers',
              mono: true,
            ),
          ),
          const SizedBox(height: 12),
          const _ExtFieldLabel('Description', optional: true),
          TextField(
            key: const ValueKey('skill-description-input'),
            controller: _descCtrl,
            textCapitalization: TextCapitalization.sentences,
            style: TextStyle(fontSize: 13, color: t.text),
            decoration: _extInputDecoration(
              t,
              hintText: 'What this skill instructs the assistant to do',
            ),
          ),
          const SizedBox(height: 12),
          const _ExtFieldLabel('Instructions', requiredMark: true),
          TextField(
            key: const ValueKey('skill-instructions-input'),
            controller: _instructionsCtrl,
            textCapitalization: TextCapitalization.sentences,
            minLines: 4,
            maxLines: 8,
            style: TextStyle(
              fontFamily: 'JetBrainsMono',
              fontSize: 12,
              color: t.text,
            ),
            decoration: _extInputDecoration(
              t,
              hintText: 'System instructions for this skill…',
              mono: true,
            ),
          ),
        ],
      ),
      actions: [
        _ExtButton(
          label: 'Cancel',
          onTap: _saving ? null : () => Navigator.of(context).pop(),
        ),
        _ExtButton(
          key: const ValueKey('skill-save-button'),
          label: widget.existing == null ? 'Create' : 'Save',
          primary: true,
          busy: _saving,
          onTap: _save,
        ),
      ],
    );
  }
}

// ---------------------------------------------------------------------------
// 3. MCP Servers Tab (user-facing only; NO admin settings)
// ---------------------------------------------------------------------------

class SettingsMcpTab extends StatefulWidget {
  const SettingsMcpTab({
    super.key,
    required this.apiClient,
    required this.scrollController,
    this.onNotify,
  });

  final EnsembleApiClient apiClient;
  final ScrollController scrollController;
  final ValueChanged<String>? onNotify;

  @override
  State<SettingsMcpTab> createState() => _SettingsMcpTabState();
}

class _SettingsMcpTabState extends State<SettingsMcpTab> {
  List<UserMcpServerView> _servers = const [];
  List<McpMarketplaceItem> _marketplace = const [];
  bool _customMcpEnabled = true;
  bool _mcpMarketplaceEnabled = true;
  bool _userCustomMcpEnabled = true;
  bool _loading = true;
  String? _error;
  final Set<String> _busyServerIds = {};
  final Set<String> _testingServerIds = {};
  final Map<String, ({bool ok, String message})> _testResults = {};

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final res = await widget.apiClient.fetchUserMcpCatalog();
      if (!mounted) return;
      setState(() {
        _servers = res.servers;
        _marketplace = res.marketplace;
        _customMcpEnabled = res.customMcpEnabled;
        _mcpMarketplaceEnabled = res.mcpMarketplaceEnabled;
        _userCustomMcpEnabled = res.userCustomMcpEnabled;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() => _error = e.toString());
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _toggleServer(UserMcpServerView server, bool enabled) async {
    if (_busyServerIds.contains(server.id)) return;
    setState(() => _busyServerIds.add(server.id));
    try {
      final updated =
          await widget.apiClient.toggleUserMcpServer(server.id, enabled);
      if (!mounted) return;
      setState(() => _servers = updated);
    } catch (e) {
      widget.onNotify?.call('Failed to update server: $e');
    } finally {
      if (mounted) setState(() => _busyServerIds.remove(server.id));
    }
  }

  Future<void> _installMarketplace(McpMarketplaceItem item) async {
    if (_busyServerIds.contains(item.id)) return;
    setState(() => _busyServerIds.add(item.id));
    try {
      final res = await widget.apiClient.installMarketplaceMcpServer(item.id);
      if (!mounted) return;
      setState(() {
        _servers = res.servers;
        _marketplace = res.marketplace;
      });
      widget.onNotify?.call('Installed ${item.name}.');
    } catch (e) {
      widget.onNotify?.call('Install failed: $e');
    } finally {
      if (mounted) setState(() => _busyServerIds.remove(item.id));
    }
  }

  Future<void> _uninstallMarketplace(McpMarketplaceItem item) async {
    if (_busyServerIds.contains(item.id)) return;
    setState(() => _busyServerIds.add(item.id));
    try {
      final res = await widget.apiClient.uninstallMarketplaceMcpServer(item.id);
      if (!mounted) return;
      setState(() {
        _servers = res.servers;
        _marketplace = res.marketplace;
      });
      widget.onNotify?.call('Removed ${item.name}.');
    } catch (e) {
      widget.onNotify?.call('Uninstall failed: $e');
    } finally {
      if (mounted) setState(() => _busyServerIds.remove(item.id));
    }
  }

  Future<void> _testPersonal(UserMcpServerView server) async {
    if (_testingServerIds.contains(server.id)) return;
    setState(() => _testingServerIds.add(server.id));
    try {
      final res = await widget.apiClient.testUserPersonalMcpServer(server.id);
      if (!mounted) return;
      setState(() {
        _servers = res.servers;
        _testResults[server.id] = res.ok
            ? (
                ok: true,
                message:
                    'Connected (${res.tools.length} tool${res.tools.length == 1 ? '' : 's'})',
              )
            : (
                ok: false,
                message: res.error?.isNotEmpty == true
                    ? res.error!
                    : 'Connection failed',
              );
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _testResults[server.id] = (ok: false, message: e.toString());
      });
    } finally {
      if (mounted) setState(() => _testingServerIds.remove(server.id));
    }
  }

  Future<void> _openPersonalEditor({UserMcpServerView? existing}) async {
    final updated = await showDialog<List<UserMcpServerView>>(
      context: context,
      builder: (_) => _PersonalMcpEditorDialog(
        apiClient: widget.apiClient,
        existing: existing,
      ),
    );
    if (updated == null || !mounted) return;
    setState(() => _servers = updated);
    widget.onNotify?.call(
      existing == null ? 'MCP server added.' : 'MCP server updated.',
    );
  }

  Future<void> _openCredentialsDialog(UserMcpServerView server) async {
    final updated = await showDialog<List<UserMcpServerView>>(
      context: context,
      builder: (_) => _McpCredentialsDialog(
        apiClient: widget.apiClient,
        server: server,
      ),
    );
    if (updated == null || !mounted) return;
    setState(() => _servers = updated);
    widget.onNotify?.call('Credentials saved.');
  }

  Future<void> _confirmDeletePersonal(UserMcpServerView server) async {
    final confirmed = await _showExtConfirmDeleteDialog(
      context,
      title: 'Delete MCP server?',
      message: 'Remove "${server.name}" from your personal MCP servers?',
    );
    if (!confirmed || !mounted) return;
    setState(() => _busyServerIds.add(server.id));
    try {
      final updated =
          await widget.apiClient.deleteUserPersonalMcpServer(server.id);
      if (!mounted) return;
      setState(() {
        _servers = updated;
        _testResults.remove(server.id);
      });
      widget.onNotify?.call('MCP server deleted.');
    } catch (e) {
      widget.onNotify?.call('Delete failed: $e');
    } finally {
      if (mounted) setState(() => _busyServerIds.remove(server.id));
    }
  }

  ({String label, Color color}) _statusMeta(UserMcpServerView server) {
    switch (server.userStatus) {
      case 'connected':
        return (label: 'Connected', color: EnsembleTokens.mint);
      case 'ready_shared':
        return (label: 'Ready', color: EnsembleTokens.mint);
      case 'needs_setup':
        return (label: 'Needs setup', color: _kAmber);
      case 'expired':
        return (label: 'Expired', color: _kAmber);
      case 'error':
        return (label: 'Error', color: _kRoseFg);
      default:
        return server.connected
            ? (label: 'Ready', color: EnsembleTokens.mint)
            : (label: 'Needs setup', color: _kAmber);
    }
  }

  @override
  Widget build(BuildContext context) {
    final t = context.tokens;
    if (_loading) {
      return Center(
        key: const ValueKey('settings-mcp-loading'),
        child: CircularProgressIndicator(strokeWidth: 2, color: t.textMuted),
      );
    }

    return ListView(
      key: const ValueKey('settings-mcp'),
      controller: widget.scrollController,
      physics: const FluidClampingScrollPhysics(),
      padding: const EdgeInsets.all(20),
      children: [
        _ExtSectionHeader(
          title: 'MCP Servers',
          subtitle: 'Connect tools and integrations for your sessions.',
          count: _servers.length,
          trailing: (_customMcpEnabled && _userCustomMcpEnabled)
              ? _ExtButton(
                  key: const ValueKey('mcp-add-personal-button'),
                  label: 'Add',
                  icon: LucideIcons.plus,
                  primary: true,
                  onTap: () => _openPersonalEditor(),
                )
              : null,
        ),
        const SizedBox(height: 12),
        if (_error != null) ...[
          _ExtStatusBanner(
            icon: LucideIcons.circleAlert,
            message: _error!,
            tint: _kRoseFg,
            action: _ExtButton(label: 'Retry', onTap: _load),
          ),
          const SizedBox(height: 12),
        ],
        if (!_customMcpEnabled) ...[
          const _ExtStatusBanner(
            icon: LucideIcons.lock,
            message: 'MCP servers are disabled by your administrator.',
            tint: _kAmber,
          ),
        ] else ...[
          // Installed / active servers
          if (_servers.isEmpty && _error == null)
            const _ExtEmptyBox(
              icon: LucideIcons.plug,
              message: 'No MCP servers configured yet.',
            )
          else
            for (final server in _servers) ...[
              _buildServerCard(t, server),
              const SizedBox(height: 10),
            ],

          // Marketplace section
          if (_mcpMarketplaceEnabled && _marketplace.isNotEmpty) ...[
            const SizedBox(height: 10),
            Padding(
              padding: const EdgeInsets.only(bottom: 8, left: 2),
              child: Text(
                'MARKETPLACE',
                style: TextStyle(
                  fontSize: 11,
                  fontWeight: FontWeight.w600,
                  letterSpacing: 0.6,
                  color: t.textMuted,
                ),
              ),
            ),
            for (final item in _marketplace) ...[
              _buildMarketplaceCard(t, item),
              const SizedBox(height: 10),
            ],
          ],
        ],
      ],
    );
  }

  Widget _buildServerCard(EnsembleTokens t, UserMcpServerView server) {
    final busy = _busyServerIds.contains(server.id);
    final testing = _testingServerIds.contains(server.id);
    final status = _statusMeta(server);
    final testRes = _testResults[server.id];
    final hasCredFields = server.credentialFields.isNotEmpty &&
        server.authMode == 'user_credentials';

    return _ExtCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Wrap(
                      spacing: 6,
                      runSpacing: 4,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: [
                        Text(
                          server.name,
                          style: TextStyle(
                            fontSize: 13.5,
                            fontWeight: FontWeight.w600,
                            color: t.text,
                          ),
                        ),
                        _ExtBadge(
                          icon: server.isPersonal
                              ? LucideIcons.lock
                              : LucideIcons.globe,
                          label: server.isPersonal ? 'Personal' : 'Global',
                          tint: server.isPersonal ? null : _kSky,
                        ),
                        _ExtBadge(
                          label: server.transport.toUpperCase(),
                          mono: true,
                        ),
                        _ExtBadge(
                          label: status.label,
                          tint: status.color,
                        ),
                        if (server.toolCount > 0)
                          _ExtBadge(
                            label:
                                '${server.toolCount} tool${server.toolCount == 1 ? '' : 's'}',
                            mono: true,
                          ),
                      ],
                    ),
                    if (server.description.isNotEmpty) ...[
                      const SizedBox(height: 5),
                      Text(
                        server.description,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 12,
                          color: t.textSecondary,
                        ),
                      ),
                    ],
                    if (server.url != null && server.url!.isNotEmpty) ...[
                      const SizedBox(height: 4),
                      Text(
                        server.url!,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontFamily: 'JetBrainsMono',
                          fontSize: 11,
                          color: t.textMuted,
                        ),
                      ),
                    ],
                  ],
                ),
              ),
              const SizedBox(width: 10),
              SpringSwitch(
                key: ValueKey('mcp-toggle-${server.id}'),
                value: !server.userDisabled,
                onChanged: busy ? null : (next) => _toggleServer(server, next),
              ),
            ],
          ),
          if (server.lastError != null && server.lastError!.isNotEmpty) ...[
            const SizedBox(height: 8),
            _ExtStatusBanner(
              icon: LucideIcons.circleAlert,
              message: server.lastError!,
              tint: _kRoseFg,
            ),
          ],
          if (testRes != null) ...[
            const SizedBox(height: 8),
            _ExtStatusBanner(
              icon: testRes.ok
                  ? LucideIcons.circleCheck
                  : LucideIcons.circleAlert,
              message: testRes.message,
              tint: testRes.ok ? EnsembleTokens.mint : _kRoseFg,
            ),
          ],
          if (hasCredFields || server.isPersonal) ...[
            const SizedBox(height: 8),
            Row(
              mainAxisAlignment: MainAxisAlignment.end,
              children: [
                if (hasCredFields) ...[
                  _ExtSquareIconButton(
                    key: ValueKey('mcp-creds-${server.id}'),
                    icon: LucideIcons.lock,
                    tooltip: 'Configure credentials',
                    onTap: () => _openCredentialsDialog(server),
                  ),
                  if (server.isPersonal) const SizedBox(width: 6),
                ],
                if (server.isPersonal) ...[
                  _ExtSquareIconButton(
                    key: ValueKey('mcp-test-${server.id}'),
                    icon: LucideIcons.play,
                    tooltip: 'Test connection',
                    busy: testing,
                    onTap: () => _testPersonal(server),
                  ),
                  const SizedBox(width: 6),
                  _ExtSquareIconButton(
                    key: ValueKey('mcp-edit-${server.id}'),
                    icon: LucideIcons.pencil,
                    tooltip: 'Edit server',
                    onTap: () => _openPersonalEditor(existing: server),
                  ),
                  const SizedBox(width: 6),
                  _ExtSquareIconButton(
                    key: ValueKey('mcp-delete-${server.id}'),
                    icon: LucideIcons.trash2,
                    tooltip: 'Delete server',
                    destructive: true,
                    busy: busy,
                    onTap: () => _confirmDeletePersonal(server),
                  ),
                ],
              ],
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildMarketplaceCard(EnsembleTokens t, McpMarketplaceItem item) {
    final busy = _busyServerIds.contains(item.id);
    return _ExtCard(
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Wrap(
                  spacing: 6,
                  runSpacing: 4,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    Text(
                      item.name,
                      style: TextStyle(
                        fontSize: 13.5,
                        fontWeight: FontWeight.w600,
                        color: t.text,
                      ),
                    ),
                    _ExtBadge(
                      label: item.transport.toUpperCase(),
                      mono: true,
                    ),
                    if (item.tools.isNotEmpty)
                      _ExtBadge(
                        label:
                            '${item.tools.length} tool${item.tools.length == 1 ? '' : 's'}',
                        mono: true,
                      ),
                    if (item.installed)
                      const _ExtBadge(
                        icon: LucideIcons.check,
                        label: 'Installed',
                        tint: EnsembleTokens.mint,
                      ),
                  ],
                ),
                if (item.description.isNotEmpty) ...[
                  const SizedBox(height: 5),
                  Text(
                    item.description,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 12,
                      color: t.textSecondary,
                    ),
                  ),
                ],
              ],
            ),
          ),
          const SizedBox(width: 10),
          if (item.installed)
            _ExtButton(
              key: ValueKey('mcp-uninstall-${item.id}'),
              label: 'Remove',
              destructive: true,
              busy: busy,
              onTap: () => _uninstallMarketplace(item),
            )
          else
            _ExtButton(
              key: ValueKey('mcp-install-${item.id}'),
              label: 'Install',
              icon: LucideIcons.download,
              primary: true,
              busy: busy,
              onTap: () => _installMarketplace(item),
            ),
        ],
      ),
    );
  }
}

class _PersonalMcpEditorDialog extends StatefulWidget {
  const _PersonalMcpEditorDialog({required this.apiClient, this.existing});
  final EnsembleApiClient apiClient;
  final UserMcpServerView? existing;

  @override
  State<_PersonalMcpEditorDialog> createState() =>
      _PersonalMcpEditorDialogState();
}

class _PersonalMcpEditorDialogState extends State<_PersonalMcpEditorDialog> {
  late final TextEditingController _nameCtrl;
  late final TextEditingController _descCtrl;
  late final TextEditingController _urlCtrl;
  late final TextEditingController _tokenCtrl;
  late String _transport;
  bool _saving = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    _nameCtrl = TextEditingController(text: widget.existing?.name ?? '');
    _descCtrl = TextEditingController(text: widget.existing?.description ?? '');
    _urlCtrl = TextEditingController(text: widget.existing?.url ?? '');
    _tokenCtrl = TextEditingController();
    _transport = widget.existing?.transport == 'sse' ? 'sse' : 'http';
  }

  @override
  void dispose() {
    _nameCtrl.dispose();
    _descCtrl.dispose();
    _urlCtrl.dispose();
    _tokenCtrl.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    final name = _nameCtrl.text.trim();
    final url = _urlCtrl.text.trim();
    if (name.isEmpty || url.isEmpty) {
      setState(() => _error = 'Name and URL are required.');
      return;
    }
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      final token = _tokenCtrl.text.trim();
      final servers = await widget.apiClient.saveUserPersonalMcpServer(
        id: widget.existing?.id,
        name: name,
        description: _descCtrl.text.trim(),
        transport: _transport,
        url: url,
        bearerToken: token.isEmpty ? null : token,
      );
      if (mounted) Navigator.of(context).pop(servers);
    } catch (e) {
      if (mounted) setState(() => _error = e.toString());
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final t = context.tokens;
    return _ExtDialogShell(
      title: widget.existing == null
          ? 'Add Personal MCP Server'
          : 'Edit MCP Server',
      body: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (_error != null) ...[
            _ExtStatusBanner(
              icon: LucideIcons.circleAlert,
              message: _error!,
              tint: _kRoseFg,
            ),
            const SizedBox(height: 12),
          ],
          const _ExtFieldLabel('Name', requiredMark: true),
          TextField(
            key: const ValueKey('mcp-name-input'),
            controller: _nameCtrl,
            textCapitalization: TextCapitalization.sentences,
            style: TextStyle(fontSize: 13, color: t.text),
            decoration: _extInputDecoration(t, hintText: 'My MCP Server'),
          ),
          const SizedBox(height: 12),
          const _ExtFieldLabel('Description', optional: true),
          TextField(
            key: const ValueKey('mcp-description-input'),
            controller: _descCtrl,
            textCapitalization: TextCapitalization.sentences,
            style: TextStyle(fontSize: 13, color: t.text),
            decoration: _extInputDecoration(
              t,
              hintText: 'What tools this server provides',
            ),
          ),
          const SizedBox(height: 12),
          const _ExtFieldLabel('Transport'),
          _ExtTransportSwitcher(
            value: _transport,
            onChanged: (next) => setState(() => _transport = next),
          ),
          const SizedBox(height: 12),
          const _ExtFieldLabel('URL', requiredMark: true),
          TextField(
            key: const ValueKey('mcp-url-input'),
            controller: _urlCtrl,
            textCapitalization: TextCapitalization.none,
            keyboardType: TextInputType.url,
            autocorrect: false,
            style: TextStyle(
              fontFamily: 'JetBrainsMono',
              fontSize: 12.5,
              color: t.text,
            ),
            decoration: _extInputDecoration(
              t,
              hintText: 'https://mcp.example.com/mcp',
              mono: true,
            ),
          ),
          const SizedBox(height: 12),
          const _ExtFieldLabel('Bearer Token', optional: true),
          TextField(
            key: const ValueKey('mcp-token-input'),
            controller: _tokenCtrl,
            textCapitalization: TextCapitalization.none,
            obscureText: true,
            autocorrect: false,
            enableSuggestions: false,
            style: TextStyle(
              fontFamily: 'JetBrainsMono',
              fontSize: 12.5,
              color: t.text,
            ),
            decoration: _extInputDecoration(
              t,
              hintText: widget.existing == null
                  ? 'Optional auth token'
                  : 'Leave blank to keep existing token',
              mono: true,
            ),
          ),
        ],
      ),
      actions: [
        _ExtButton(
          label: 'Cancel',
          onTap: _saving ? null : () => Navigator.of(context).pop(),
        ),
        _ExtButton(
          key: const ValueKey('mcp-save-button'),
          label: widget.existing == null ? 'Add Server' : 'Save',
          primary: true,
          busy: _saving,
          onTap: _save,
        ),
      ],
    );
  }
}

class _McpCredentialsDialog extends StatefulWidget {
  const _McpCredentialsDialog({required this.apiClient, required this.server});
  final EnsembleApiClient apiClient;
  final UserMcpServerView server;

  @override
  State<_McpCredentialsDialog> createState() => _McpCredentialsDialogState();
}

class _McpCredentialsDialogState extends State<_McpCredentialsDialog> {
  final Map<String, TextEditingController> _controllers = {};
  late final TextEditingController _labelCtrl;
  bool _saving = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    _labelCtrl = TextEditingController(text: widget.server.accountLabel ?? '');
    for (final field in widget.server.credentialFields) {
      _controllers[field.key] = TextEditingController();
    }
  }

  @override
  void dispose() {
    _labelCtrl.dispose();
    for (final ctrl in _controllers.values) {
      ctrl.dispose();
    }
    super.dispose();
  }

  Future<void> _save() async {
    final values = <String, String>{};
    for (final field in widget.server.credentialFields) {
      final v = _controllers[field.key]?.text.trim() ?? '';
      if (field.required && v.isEmpty) {
        setState(() => _error = '${field.label} is required.');
        return;
      }
      if (v.isNotEmpty) {
        values[field.key] = v;
      }
    }
    if (values.isEmpty) {
      setState(() => _error = 'Enter at least one credential value.');
      return;
    }
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      final servers = await widget.apiClient.saveUserMcpCredentials(
        widget.server.id,
        values,
        accountLabel: _labelCtrl.text.trim().isEmpty
            ? null
            : _labelCtrl.text.trim(),
      );
      if (mounted) Navigator.of(context).pop(servers);
    } catch (e) {
      if (mounted) setState(() => _error = e.toString());
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final t = context.tokens;
    return _ExtDialogShell(
      title: 'Credentials: ${widget.server.name}',
      body: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (_error != null) ...[
            _ExtStatusBanner(
              icon: LucideIcons.circleAlert,
              message: _error!,
              tint: _kRoseFg,
            ),
            const SizedBox(height: 12),
          ],
          const _ExtFieldLabel('Account Label', optional: true),
          TextField(
            controller: _labelCtrl,
            textCapitalization: TextCapitalization.sentences,
            style: TextStyle(fontSize: 13, color: t.text),
            decoration: _extInputDecoration(t, hintText: 'Work account'),
          ),
          for (final field in widget.server.credentialFields) ...[
            const SizedBox(height: 12),
            _ExtFieldLabel(field.label, requiredMark: field.required),
            TextField(
              key: ValueKey('mcp-cred-${field.key}'),
              controller: _controllers[field.key],
              textCapitalization: TextCapitalization.none,
              obscureText: field.secret,
              autocorrect: false,
              enableSuggestions: !field.secret,
              style: TextStyle(
                fontFamily: 'JetBrainsMono',
                fontSize: 12.5,
                color: t.text,
              ),
              decoration: _extInputDecoration(
                t,
                hintText: field.placeholder ?? field.key,
                mono: true,
              ),
            ),
          ],
        ],
      ),
      actions: [
        _ExtButton(
          label: 'Cancel',
          onTap: _saving ? null : () => Navigator.of(context).pop(),
        ),
        _ExtButton(
          key: const ValueKey('mcp-creds-save-button'),
          label: 'Save',
          primary: true,
          busy: _saving,
          onTap: _save,
        ),
      ],
    );
  }
}
