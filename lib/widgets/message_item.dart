import 'dart:convert';
import 'dart:math' as math;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import '../models/ensemble_types.dart';
import '../theme/ensemble_theme.dart';
import 'brand_icons.dart';
import 'markdown_renderer.dart';
import 'smooth_scroll.dart';
import 'spring_animations.dart';

class MessageItemView extends StatefulWidget {
  const MessageItemView({
    super.key,
    required this.message,
    required this.modelIcon,
    required this.artifacts,
    required this.activeArtifactId,
    required this.tasksEnabled,
    required this.resolveDownloadUrl,
    required this.fetchBytes,
    required this.onOpenArtifact,
    required this.onResolvePermission,
    this.animateEntrance = false,
    this.onOpenWorkspaceFile,
    this.onRegenerate,
    this.onEditUserMessage,
  });

  final ChatMessage message;
  final ModelIconKey modelIcon;
  final List<ArtifactItem> artifacts;
  final String? activeArtifactId;
  final bool tasksEnabled;
  final String Function(String convId, String path) resolveDownloadUrl;
  final Future<Uint8List> Function(String url) fetchBytes;
  final ValueChanged<ArtifactItem> onOpenArtifact;
  final void Function(String requestId, {String? optionId, bool cancelled})
      onResolvePermission;
  final bool animateEntrance;
  final void Function(String path, {int? line})? onOpenWorkspaceFile;
  final VoidCallback? onRegenerate;
  final ValueChanged<String>? onEditUserMessage;

  @override
  State<MessageItemView> createState() => _MessageItemViewState();
}

class _MessageItemViewState extends State<MessageItemView> {
  bool _copied = false;
  bool _editing = false;
  bool _traceOpen = false;
  late TextEditingController _editCtrl;

  List<ChatTimelineSegment>? _cachedTimeline;
  Map<String, ToolCallItem>? _cachedToolById;
  Set<String> _referencedArtifactIds = const {};
  Map<String, ArtifactItem> _cachedArtById = const {};
  Widget? _cachedBody;
  EnsembleTokens? _builtTokens;
  double? _builtWidth;
  late final bool _playEntrance;

  @override
  void initState() {
    super.initState();
    _playEntrance = widget.animateEntrance;
    _editCtrl = TextEditingController(text: widget.message.content);
    _recomputeMessageMemo();
    _recomputeArtifactsMemo();
  }

  @override
  void didUpdateWidget(covariant MessageItemView oldWidget) {
    super.didUpdateWidget(oldWidget);
    var dirty = false;
    if (widget.message != oldWidget.message) {
      _recomputeMessageMemo();
      dirty = true;
    }
    if (widget.modelIcon != oldWidget.modelIcon ||
        widget.tasksEnabled != oldWidget.tasksEnabled) {
      dirty = true;
    }
    if (_referencedArtifactIds.isNotEmpty) {
      if (!identical(widget.artifacts, oldWidget.artifacts) &&
          _artifactsChangedForRefs(oldWidget.artifacts, widget.artifacts)) {
        _recomputeArtifactsMemo();
        dirty = true;
      } else if (widget.activeArtifactId != oldWidget.activeArtifactId &&
          (_referencedArtifactIds.contains(widget.activeArtifactId) ||
              _referencedArtifactIds.contains(oldWidget.activeArtifactId))) {
        dirty = true;
      }
    }
    if (dirty) {
      _cachedBody = null;
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final t = context.tokens;
    final w = MediaQuery.sizeOf(context).width;
    if (_builtTokens != t || _builtWidth != w) {
      _builtTokens = t;
      _builtWidth = w;
      _cachedBody = null;
    }
  }

  void _recomputeMessageMemo() {
    final msg = widget.message;
    _cachedTimeline =
        msg.role == 'assistant' ? buildChatTimeline(msg) : const [];
    _cachedToolById = msg.toolCalls.isEmpty
        ? const {}
        : {for (final tc in msg.toolCalls) tc.toolCallId: tc};
    final refs = <String>{};
    for (final seg in _cachedTimeline!) {
      if (seg is ArtifactTimelineSegment) refs.add(seg.artifactId);
    }
    for (final b in msg.blocks) {
      if (b.type == 'artifact' && b.artifactId != null) {
        refs.add(b.artifactId!);
      }
    }
    _referencedArtifactIds = refs;
    if (refs.isEmpty) {
      _cachedArtById = const {};
    } else {
      _recomputeArtifactsMemo();
    }
  }

  void _recomputeArtifactsMemo() {
    if (_referencedArtifactIds.isEmpty || widget.artifacts.isEmpty) {
      _cachedArtById = const {};
      return;
    }
    final map = <String, ArtifactItem>{};
    for (final a in widget.artifacts) {
      if (_referencedArtifactIds.contains(a.id)) {
        map[a.id] = a;
      }
    }
    _cachedArtById = map;
  }

  bool _artifactsChangedForRefs(
    List<ArtifactItem> prev,
    List<ArtifactItem> next,
  ) {
    final prevMap = <String, ArtifactItem>{};
    for (final a in prev) {
      if (_referencedArtifactIds.contains(a.id)) prevMap[a.id] = a;
    }
    final nextMap = <String, ArtifactItem>{};
    for (final a in next) {
      if (_referencedArtifactIds.contains(a.id)) nextMap[a.id] = a;
    }
    if (prevMap.length != nextMap.length) return true;
    for (final entry in nextMap.entries) {
      if (prevMap[entry.key] != entry.value) return true;
    }
    return false;
  }

  @override
  void dispose() {
    _editCtrl.dispose();
    super.dispose();
  }

  Future<void> _copyText(String text) async {
    await Clipboard.setData(ClipboardData(text: text));
    if (!mounted) return;
    setState(() {
      _copied = true;
      _cachedBody = null;
    });
    Future.delayed(const Duration(milliseconds: 1500), () {
      if (mounted) {
        setState(() {
          _copied = false;
          _cachedBody = null;
        });
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final cached = _cachedBody;
    if (cached != null) return cached;

    final msg = widget.message;
    final inner = msg.role == 'user'
        ? _buildUserMessage(context, msg)
        : _buildAssistantMessage(context, msg);
    final wrapped = RepaintBoundary(
      child: SelectionArea(child: inner),
    );
    _cachedBody = wrapped;
    return wrapped;
  }

  Widget _buildUserMessage(BuildContext context, ChatMessage msg) {
    final t = context.tokens;
    final screenW = MediaQuery.sizeOf(context).width;
    final maxWidth = screenW < 640 ? screenW * 0.88 : 540.0;

    final content = AnimatedSize(
      duration: const Duration(milliseconds: 220),
      curve: EnsembleSprings.appleEase,
      alignment: Alignment.topRight,
      child: _editing
          ? Container(
              key: const ValueKey('message-edit-box'),
              width: double.infinity,
              padding: const EdgeInsets.all(14),
              decoration: BoxDecoration(
                color: t.surface,
                borderRadius: BorderRadius.circular(24),
                border: Border.all(color: t.border),
              ),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  TextField(
                    key: const ValueKey('message-edit-field'),
                    controller: _editCtrl,
                    autofocus: true,
                    keyboardType: TextInputType.multiline,
                    maxLines: 12,
                    minLines: 1,
                    style: TextStyle(
                      fontSize: 15,
                      height: 1.5,
                      color: t.text,
                    ),
                    decoration: const InputDecoration(
                      border: InputBorder.none,
                      isDense: true,
                      contentPadding: EdgeInsets.symmetric(
                        horizontal: 4,
                        vertical: 4,
                      ),
                    ),
                  ),
                  const SizedBox(height: 10),
                  ValueListenableBuilder<TextEditingValue>(
                    valueListenable: _editCtrl,
                    builder: (context, val, _) {
                      final canSave = val.text.trim().isNotEmpty;
                      return Row(
                        mainAxisAlignment: MainAxisAlignment.end,
                        children: [
                          OutlinedButton(
                            key: const ValueKey('message-edit-cancel'),
                            onPressed: () {
                              setState(() {
                                _editing = false;
                                _editCtrl.text = msg.content;
                                _cachedBody = null;
                              });
                            },
                            style: OutlinedButton.styleFrom(
                              side: BorderSide(color: t.border),
                              shape: const StadiumBorder(),
                            ),
                            child: Text(
                              'Cancel',
                              style: TextStyle(fontSize: 12, color: t.text),
                            ),
                          ),
                          const SizedBox(width: 8),
                          FilledButton(
                            key: const ValueKey('message-edit-save'),
                            onPressed: canSave
                                ? () {
                                    final txt = _editCtrl.text.trim();
                                    setState(() {
                                      _editing = false;
                                      _cachedBody = null;
                                    });
                                    if (txt.isNotEmpty) {
                                      widget.onEditUserMessage?.call(txt);
                                    }
                                  }
                                : null,
                            style: FilledButton.styleFrom(
                              backgroundColor: t.text,
                              foregroundColor: t.bg,
                              shape: const StadiumBorder(),
                            ),
                            child: const Text(
                              'Send',
                              style: TextStyle(fontSize: 12),
                            ),
                          ),
                        ],
                      );
                    },
                  ),
                ],
              ),
            )
          : Align(
              alignment: Alignment.centerRight,
              child: ConstrainedBox(
                constraints: BoxConstraints(maxWidth: maxWidth),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.end,
                  children: [
                    if (msg.attachments.isNotEmpty)
                      Padding(
                        padding: const EdgeInsets.only(bottom: 8),
                        child: Wrap(
                          alignment: WrapAlignment.end,
                          spacing: 8,
                          runSpacing: 8,
                          children: [
                            for (final att in msg.attachments)
                              _AttachmentCard(
                                attachment: att,
                                url: widget.resolveDownloadUrl(
                                  msg.conversationId,
                                  att.workspacePath,
                                ),
                                fetchBytes: widget.fetchBytes,
                              ),
                          ],
                        ),
                      ),
                    if (msg.content.trim().isNotEmpty)
                      Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 18,
                          vertical: 11,
                        ),
                        decoration: BoxDecoration(
                          color: t.surface,
                          borderRadius: BorderRadius.circular(24),
                        ),
                        child: Text(
                          msg.content,
                          style: TextStyle(
                            fontSize: 15.5,
                            height: 1.55,
                            color: t.text,
                          ),
                        ),
                      ),
                    const SizedBox(height: 4),
                    Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        _MiniActionButton(
                          icon: _copied ? LucideIcons.check : LucideIcons.copy,
                          tooltip: 'Copy',
                          onTap: () => _copyText(msg.content),
                        ),
                        if (widget.onEditUserMessage != null)
                          _MiniActionButton(
                            icon: LucideIcons.pencil,
                            tooltip: 'Edit message',
                            onTap: () {
                              _editCtrl.value = TextEditingValue(
                                text: msg.content,
                                selection: TextSelection.collapsed(
                                  offset: msg.content.length,
                                ),
                              );
                              setState(() {
                                _editing = true;
                                _cachedBody = null;
                              });
                            },
                          ),
                      ],
                    ),
                  ],
                ),
              ),
            ),
    );
    if (_playEntrance) {
      return SpringEntrance(
        offsetY: 8,
        initialScale: 0.99,
        child: content,
      );
    }
    return content;
  }

  Widget _buildAssistantMessage(BuildContext context, ChatMessage msg) {
    final t = context.tokens;
    final isWide = MediaQuery.sizeOf(context).width >= 640;
    final toolById = _cachedToolById ?? const {};
    final artById = _cachedArtById;

    final copyable = msg.content.isNotEmpty
        ? msg.content
        : msg.blocks
            .where((b) => b.type == 'text')
            .map((b) => b.text)
            .join();

    final avatar = Container(
      width: isWide ? 28 : 24,
      height: isWide ? 28 : 24,
      decoration: BoxDecoration(
        color: t.bg,
        shape: BoxShape.circle,
        border: Border.all(color: t.border),
      ),
      child: Center(
        child: ModelIcon(iconKey: widget.modelIcon, size: 14),
      ),
    );

    final timeline = _cachedTimeline ?? const [];
    final shownArtifactIds = <String>{
      for (final seg in timeline)
        if (seg is ArtifactTimelineSegment) seg.artifactId,
    };
    final trailingArtifacts = msg.blocks.isNotEmpty
        ? msg.blocks
            .where((b) =>
                b.type == 'artifact' &&
                b.artifactId != null &&
                !shownArtifactIds.contains(b.artifactId) &&
                artById.containsKey(b.artifactId))
            .map((b) => artById[b.artifactId]!)
            .toList()
        : const <ArtifactItem>[];

    final bodyChildren = <Widget>[
      if (widget.tasksEnabled && msg.plan.isNotEmpty)
        _TaskProgressCard(entries: msg.plan, isStreaming: msg.isStreaming),

      for (var i = 0; i < timeline.length; i++)
        if (timeline[i] is WorkTimelineSegment)
          _buildWorkSegment(timeline[i] as WorkTimelineSegment, toolById)
        else if (timeline[i] is ArtifactTimelineSegment &&
            artById.containsKey((timeline[i] as ArtifactTimelineSegment).artifactId))
          _ArtifactCard(
            key: ValueKey(timeline[i].id),
            artifact: artById[(timeline[i] as ArtifactTimelineSegment).artifactId]!,
            isActive: widget.activeArtifactId ==
                (timeline[i] as ArtifactTimelineSegment).artifactId,
            onOpen: () => widget.onOpenArtifact(
              artById[(timeline[i] as ArtifactTimelineSegment).artifactId]!,
            ),
          )
        else if (timeline[i] is TextTimelineSegment &&
            (timeline[i] as TextTimelineSegment).text.isNotEmpty)
          MarkdownRenderer(
            key: ValueKey(timeline[i].id),
            content: (timeline[i] as TextTimelineSegment).text,
            isStreaming: msg.isStreaming && i == timeline.length - 1,
            conversationId: msg.conversationId,
            resolveDownloadUrl: widget.resolveDownloadUrl,
            fetchBytes: widget.fetchBytes,
            onOpenWorkspaceFile: widget.onOpenWorkspaceFile,
          ),

      for (final art in trailingArtifacts)
        _ArtifactCard(
          key: ValueKey('trailing_art_${art.id}'),
          artifact: art,
          isActive: widget.activeArtifactId == art.id,
          onOpen: () => widget.onOpenArtifact(art),
        ),

      if (msg.isStreaming &&
          msg.error == null &&
          timeline.every((s) => s is! TextTimelineSegment))
        const Padding(
          padding: EdgeInsets.symmetric(vertical: 4),
          child: StreamingPulseDot(),
        ),

      for (final perm in msg.permissions)
        _PermissionCard(
          perm: perm,
          animateEntrance: _playEntrance || perm.status == 'pending',
          onResolve: widget.onResolvePermission,
        ),

      if (msg.error != null && msg.error!.isNotEmpty)
        Container(
          padding: const EdgeInsets.all(12),
          decoration: BoxDecoration(
            color: const Color(0x1AF43F5E),
            borderRadius: BorderRadius.circular(12),
            border: Border.all(color: const Color(0x4DF43F5E)),
          ),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Icon(
                LucideIcons.circleAlert,
                size: 16,
                color: Color(0xFFF43F5E),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  msg.error!,
                  style: const TextStyle(fontSize: 12.5, color: Color(0xFFF43F5E)),
                ),
              ),
            ],
          ),
        ),

      if (!msg.isStreaming)
        Row(
          children: [
            if (copyable.isNotEmpty)
              _MiniActionButton(
                icon: _copied ? LucideIcons.check : LucideIcons.copy,
                tooltip: 'Copy',
                onTap: () => _copyText(copyable),
              ),
            if (widget.onRegenerate != null)
              _MiniActionButton(
                icon: LucideIcons.rotateCcw,
                tooltip: 'Regenerate',
                onTap: widget.onRegenerate!,
              ),
            if (msg.trace.isNotEmpty)
              InkWell(
                mouseCursor: SystemMouseCursors.click,
                onTap: () => setState(() {
                  _traceOpen = !_traceOpen;
                  _cachedBody = null;
                }),
                borderRadius: BorderRadius.circular(8),
                child: Container(
                  padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                  decoration: BoxDecoration(
                    color: _traceOpen ? t.surface : Colors.transparent,
                    borderRadius: BorderRadius.circular(8),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(LucideIcons.activity, size: 13.5, color: t.textMuted),
                      const SizedBox(width: 4),
                      Text(
                        'ACP (${msg.trace.length})',
                        style: TextStyle(fontSize: 11.5, color: t.textMuted),
                      ),
                    ],
                  ),
                ),
              ),
          ],
        ),

      SpringCollapse(
        visible: _traceOpen && msg.trace.isNotEmpty,
        child: Container(
          constraints: const BoxConstraints(maxHeight: 220),
          padding: const EdgeInsets.all(10),
          decoration: BoxDecoration(
            color: t.codeBg,
            borderRadius: BorderRadius.circular(12),
            border: Border.all(color: t.border),
          ),
          child: SmoothScrollBuilder(
            builder: (_, scrollCtrl) => ListView.builder(
              controller: scrollCtrl,
              shrinkWrap: true,
              itemCount: msg.trace.length,
              itemBuilder: (_, i) {
                final e = msg.trace[i];
                return Padding(
                  padding: const EdgeInsets.only(bottom: 4),
                  child: Text(
                    '${e.direction}  ${e.method}  ${e.summary}',
                    style: TextStyle(
                      fontFamily: 'JetBrainsMono',
                      fontSize: 11,
                      color: t.textSecondary,
                    ),
                  ),
                );
              },
            ),
          ),
        ),
      ),
    ];

    final content = isWide
        ? Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Padding(padding: const EdgeInsets.only(top: 2), child: avatar),
              const SizedBox(width: 16),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: _withSpacing(bodyChildren, 12),
                ),
              ),
            ],
          )
        : Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  avatar,
                  if (msg.modelDisplayName?.isNotEmpty == true) ...[
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        msg.modelDisplayName!,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 12,
                          fontWeight: FontWeight.w500,
                          color: t.textSecondary,
                        ),
                      ),
                    ),
                  ],
                ],
              ),
              const SizedBox(height: 8),
              ..._withSpacing(bodyChildren, 10),
            ],
          );
    if (_playEntrance) {
      return SpringEntrance(
        offsetY: 10,
        initialScale: 0.99,
        child: content,
      );
    }
    return content;
  }

  List<Widget> _withSpacing(List<Widget> items, double gap) {
    if (items.isEmpty) return items;
    final out = <Widget>[];
    for (var i = 0; i < items.length; i++) {
      if (i > 0) out.add(SizedBox(height: gap));
      out.add(items[i]);
    }
    return out;
  }

  Widget _buildWorkSegment(
    WorkTimelineSegment seg,
    Map<String, ToolCallItem> toolById,
  ) {
    final entries = <_WorkEntry>[];
    for (final item in seg.items) {
      if (item is ThoughtTimelineWorkItem) {
        entries.add(_WorkThoughtEntry(
          id: item.id,
          text: item.text,
          isStreaming: item.isStreaming,
        ));
      } else if (item is ToolCallTimelineWorkItem) {
        final tool = toolById[item.toolCallId];
        if (tool != null) {
          entries.add(_WorkToolEntry(id: item.id, tool: tool));
        }
      }
    }
    if (entries.isEmpty) return const SizedBox.shrink();
    return _WorkSectionCard(
      key: ValueKey(seg.id),
      entries: entries,
      isLive: seg.isLive,
      onOpenWorkspaceFile: widget.onOpenWorkspaceFile,
    );
  }
}

class _AttachmentCard extends StatelessWidget {
  const _AttachmentCard({
    required this.attachment,
    required this.url,
    required this.fetchBytes,
  });

  final ChatAttachment attachment;
  final String url;
  final Future<Uint8List> Function(String url) fetchBytes;

  @override
  Widget build(BuildContext context) {
    final t = context.tokens;
    final sizeLabel = attachment.size < 1024
        ? '${attachment.size} B'
        : attachment.size < 1024 * 1024
            ? '${(attachment.size / 1024).toStringAsFixed(1)} KB'
            : '${(attachment.size / (1024 * 1024)).toStringAsFixed(1)} MB';

    if (attachment.category == 'image') {
      return Container(
        constraints: const BoxConstraints(maxWidth: 260),
        decoration: BoxDecoration(
          color: t.surface,
          borderRadius: BorderRadius.circular(16),
          border: Border.all(color: t.border),
        ),
        clipBehavior: Clip.antiAlias,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            FutureBuilder<Uint8List>(
              future: fetchBytes(url),
              builder: (ctx, snap) {
                if (!snap.hasData) {
                  return SizedBox(
                    height: 120,
                    width: 220,
                    child: Center(
                      child: CircularProgressIndicator(
                        strokeWidth: 2,
                        color: t.textMuted,
                      ),
                    ),
                  );
                }
                return Image.memory(
                  snap.data!,
                  fit: BoxFit.cover,
                  height: 180,
                  width: 260,
                );
              },
            ),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
              child: Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  Expanded(
                    child: Text(
                      attachment.name,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 11,
                        fontWeight: FontWeight.w500,
                        color: t.text,
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Text(
                    sizeLabel,
                    style: TextStyle(fontSize: 10.5, color: t.textMuted),
                  ),
                ],
              ),
            ),
          ],
        ),
      );
    }

    return Container(
      constraints: const BoxConstraints(maxWidth: 260),
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
      decoration: BoxDecoration(
        color: t.surface,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: t.border),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            width: 32,
            height: 32,
            decoration: BoxDecoration(
              color: t.bg,
              borderRadius: BorderRadius.circular(10),
            ),
            child: Icon(LucideIcons.fileText, size: 16, color: t.textSecondary),
          ),
          const SizedBox(width: 10),
          Flexible(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  attachment.name,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w500,
                    color: t.text,
                  ),
                ),
                Text(
                  '$sizeLabel · ${attachment.attachedToContext ? 'In context' : 'In /workspace/uploads'}',
                  style: TextStyle(fontSize: 10.5, color: t.textMuted),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

sealed class _WorkEntry {
  const _WorkEntry({required this.id});
  final String id;
}

class _WorkThoughtEntry extends _WorkEntry {
  const _WorkThoughtEntry({
    required super.id,
    required this.text,
    required this.isStreaming,
  });

  final String text;
  final bool isStreaming;
}

class _WorkToolEntry extends _WorkEntry {
  const _WorkToolEntry({
    required super.id,
    required this.tool,
  });

  final ToolCallItem tool;
}

class _WorkSectionCard extends StatefulWidget {
  const _WorkSectionCard({
    super.key,
    required this.entries,
    required this.isLive,
    this.onOpenWorkspaceFile,
  });

  final List<_WorkEntry> entries;
  final bool isLive;
  final void Function(String path, {int? line})? onOpenWorkspaceFile;

  @override
  State<_WorkSectionCard> createState() => _WorkSectionCardState();
}

class _WorkSectionCardState extends State<_WorkSectionCard>
    with SingleTickerProviderStateMixin {
  bool _expanded = false;
  final ScrollController _scrollCtrl = ScrollController();
  bool _stickToBottom = true;
  late final AnimationController _expandCtrl;
  final GlobalKey _contentKey = GlobalKey();
  double _animCollapsedH = 152.0;
  double _animExpandedH = 152.0;
  double _animStartScroll = 0.0;

  @override
  void initState() {
    super.initState();
    _expandCtrl = AnimationController.unbounded(vsync: this, value: 0.0);
    _scrollCtrl.addListener(_onScroll);
    _scheduleScrollToBottom();
  }

  @override
  void didUpdateWidget(covariant _WorkSectionCard oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!_expanded &&
        !_expandCtrl.isAnimating &&
        (_stickToBottom || widget.entries.length != oldWidget.entries.length)) {
      _scheduleScrollToBottom();
    }
  }

  void _onScroll() {
    if (!_scrollCtrl.hasClients || _expandCtrl.isAnimating) return;
    final pos = _scrollCtrl.position;
    _stickToBottom = (pos.maxScrollExtent - pos.pixels) <= 12.0;
  }

  void _scheduleScrollToBottom() {
    if (_expanded || _expandCtrl.isAnimating) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || _expanded || _expandCtrl.isAnimating || !_scrollCtrl.hasClients) {
        return;
      }
      final max = _scrollCtrl.position.maxScrollExtent;
      if (max > 0) {
        _scrollCtrl.jumpTo(max);
      }
    });
  }

  @override
  void dispose() {
    _scrollCtrl.removeListener(_onScroll);
    _scrollCtrl.dispose();
    _expandCtrl.dispose();
    super.dispose();
  }

  void _toggleExpanded() {
    final box = _contentKey.currentContext?.findRenderObject() as RenderBox?;
    if (box != null && box.hasSize && !_expandCtrl.isAnimating) {
      final fullH = box.size.height;
      final collapsedH = math.min(152.0, fullH);
      _animExpandedH = fullH;
      _animCollapsedH = collapsedH;
      final maxScroll = math.max(0.0, fullH - collapsedH);
      if (!_expanded) {
        _animStartScroll = _scrollCtrl.hasClients
            ? _scrollCtrl.offset.clamp(0.0, maxScroll)
            : maxScroll;
      } else {
        _animStartScroll = maxScroll;
      }
    }

    setState(() {
      _expanded = !_expanded;
      if (!_expanded) {
        _stickToBottom = true;
      }
    });

    _expandCtrl
        .animateSpringTo(
          _expanded ? 1.0 : 0.0,
          spring: EnsembleSprings.ui,
        )
        .whenCompleteOrCancel(() {
      if (!mounted) return;
      setState(() {});
      if (!_expanded) {
        _scheduleScrollToBottom();
      }
    });
  }

  Widget _buildEntryWidget(_WorkEntry entry) {
    if (entry is _WorkThoughtEntry) {
      return _ThoughtWorkRow(
        key: ValueKey(entry.id),
        text: entry.text,
        isStreaming: entry.isStreaming,
      );
    }
    final toolEntry = entry as _WorkToolEntry;
    return _ToolCallRow(
      key: ValueKey(toolEntry.id),
      tool: toolEntry.tool,
      onOpenWorkspaceFile: widget.onOpenWorkspaceFile,
    );
  }

  @override
  Widget build(BuildContext context) {
    final t = context.tokens;
    final count = widget.entries.length;
    final isWide = MediaQuery.sizeOf(context).width >= 640;

    final contentColumn = Padding(
      key: _contentKey,
      padding: const EdgeInsets.all(6),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          for (var i = 0; i < count; i++) ...[
            if (i > 0) const SizedBox(height: 6),
            _buildEntryWidget(widget.entries[i]),
          ],
        ],
      ),
    );

    final Widget body;
    if (_expandCtrl.isAnimating) {
      body = AnimatedBuilder(
        animation: _expandCtrl,
        builder: (_, _) {
          final v = _expandCtrl.value.clamp(0.0, 1.0);
          final currentH =
              _animCollapsedH + (_animExpandedH - _animCollapsedH) * v;
          final currentScroll = _animStartScroll * (1.0 - v);
          return ClipRect(
            child: SizedBox(
              height: currentH,
              child: OverflowBox(
                alignment: Alignment.topCenter,
                minHeight: 0,
                maxHeight: double.infinity,
                child: Transform.translate(
                  offset: Offset(0, -currentScroll),
                  child: contentColumn,
                ),
              ),
            ),
          );
        },
      );
    } else if (_expanded) {
      body = contentColumn;
    } else {
      body = ConstrainedBox(
        constraints: const BoxConstraints(maxHeight: 152),
        child: SingleChildScrollView(
          controller: _scrollCtrl,
          child: contentColumn,
        ),
      );
    }

    return Container(
      decoration: BoxDecoration(
        color: t.surface.withValues(alpha: 0.25),
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: t.border),
      ),
      clipBehavior: Clip.antiAlias,
      child: Material(
        type: MaterialType.transparency,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            InkWell(
              mouseCursor: SystemMouseCursors.click,
              onTap: _toggleExpanded,
              child: Padding(
                padding:
                    const EdgeInsets.symmetric(horizontal: 13, vertical: 10),
                child: Row(
                  children: [
                    Icon(
                      LucideIcons.workflow,
                      size: 15.5,
                      color: t.textSecondary,
                    ),
                    const SizedBox(width: 8),
                    widget.isLive
                        ? ThinkingShimmerText(
                            text: 'Work',
                            style: TextStyle(
                              fontSize: 13,
                              fontWeight: FontWeight.w500,
                              color: t.text,
                            ),
                          )
                        : Text(
                            'Work',
                            style: TextStyle(
                              fontSize: 13,
                              fontWeight: FontWeight.w500,
                              color: t.text,
                            ),
                          ),
                    const SizedBox(width: 7),
                    Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 6,
                        vertical: 1.5,
                      ),
                      decoration: BoxDecoration(
                        color: t.bg,
                        borderRadius: BorderRadius.circular(999),
                        border: Border.all(color: t.border),
                      ),
                      child: Text(
                        '$count',
                        style: TextStyle(
                          fontFamily: 'JetBrainsMono',
                          fontSize: 10,
                          fontWeight: FontWeight.w500,
                          color: t.textSecondary,
                        ),
                      ),
                    ),
                    if (count > 3 && isWide) ...[
                      const SizedBox(width: 8),
                      Flexible(
                        child: Text(
                          _expanded
                              ? 'All $count steps'
                              : 'Latest 3 of $count',
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(fontSize: 11.5, color: t.textMuted),
                        ),
                      ),
                    ] else
                      const Spacer(),
                    if (count > 3 && isWide) const Spacer(),
                    if (widget.isLive) ...[
                      SizedBox(
                        width: 13,
                        height: 13,
                        child: CircularProgressIndicator(
                          strokeWidth: 1.8,
                          color: t.textSecondary,
                        ),
                      ),
                      const SizedBox(width: 8),
                    ],
                    if (isWide) ...[
                      Text(
                        _expanded ? 'Collapse' : 'Expand',
                        style: TextStyle(fontSize: 11.5, color: t.textMuted),
                      ),
                      const SizedBox(width: 4),
                    ],
                    SpringRotation(
                      turns: _expanded ? 0.25 : 0.0,
                      child: Icon(
                        LucideIcons.chevronRight,
                        size: 14,
                        color: t.textMuted,
                      ),
                    ),
                  ],
                ),
              ),
            ),
            Container(height: 1, color: t.border),
            body,
          ],
        ),
      ),
    );
  }
}

class _ThoughtWorkRow extends StatefulWidget {
  const _ThoughtWorkRow({
    super.key,
    required this.text,
    required this.isStreaming,
  });

  final String text;
  final bool isStreaming;

  @override
  State<_ThoughtWorkRow> createState() => _ThoughtWorkRowState();
}

class _ThoughtWorkRowState extends State<_ThoughtWorkRow> {
  bool _open = false;

  @override
  Widget build(BuildContext context) {
    final t = context.tokens;
    if (widget.text.trim().isEmpty) return const SizedBox.shrink();

    final label = widget.isStreaming ? 'Thinking' : 'Reasoning';
    final labelStyle = TextStyle(
      fontSize: 13,
      fontWeight: FontWeight.w500,
      color: t.text,
    );

    return Container(
      decoration: BoxDecoration(
        color: t.surface.withValues(alpha: 0.55),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: t.border),
      ),
      clipBehavior: Clip.antiAlias,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          InkWell(
            mouseCursor: SystemMouseCursors.click,
            onTap: () => setState(() => _open = !_open),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 13, vertical: 9),
              child: Row(
                children: [
                  Icon(LucideIcons.brain, size: 15.5, color: t.textSecondary),
                  const SizedBox(width: 10),
                  Expanded(
                    child: widget.isStreaming
                        ? ThinkingShimmerText(text: label, style: labelStyle)
                        : Text(label, style: labelStyle),
                  ),
                  if (widget.isStreaming) ...[
                    SizedBox(
                      width: 13,
                      height: 13,
                      child: CircularProgressIndicator(
                        strokeWidth: 1.8,
                        color: t.textSecondary,
                      ),
                    ),
                    const SizedBox(width: 8),
                  ],
                  SpringRotation(
                    turns: _open ? 0.25 : 0.0,
                    child: Icon(
                      LucideIcons.chevronRight,
                      size: 14,
                      color: t.textMuted,
                    ),
                  ),
                ],
              ),
            ),
          ),
          SpringCollapse(
            visible: _open,
            child: Container(
              padding: const EdgeInsets.all(12),
              constraints: const BoxConstraints(maxHeight: 240),
              decoration: BoxDecoration(
                border: Border(top: BorderSide(color: t.border)),
              ),
              child: SingleChildScrollView(
                child: SelectableText(
                  widget.text,
                  style: TextStyle(
                    fontSize: 12.5,
                    height: 1.5,
                    color: t.textMuted,
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _ToolCallRow extends StatefulWidget {
  const _ToolCallRow({
    super.key,
    required this.tool,
    this.onOpenWorkspaceFile,
  });

  final ToolCallItem tool;
  final void Function(String path, {int? line})? onOpenWorkspaceFile;

  @override
  State<_ToolCallRow> createState() => _ToolCallRowState();
}

class _ToolCallRowState extends State<_ToolCallRow> {
  bool _expanded = false;

  @override
  Widget build(BuildContext context) {
    final t = context.tokens;
    final tool = widget.tool;

    IconData kindIcon = LucideIcons.wrench;
    if (tool.kind == 'read') kindIcon = LucideIcons.fileText;
    if (tool.kind == 'execute') kindIcon = LucideIcons.terminal;

    return Container(
      decoration: BoxDecoration(
        color: t.surface.withValues(alpha: 0.55),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: t.border),
      ),
      clipBehavior: Clip.antiAlias,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          InkWell(
            mouseCursor: SystemMouseCursors.click,
            onTap: () => setState(() => _expanded = !_expanded),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 13, vertical: 9),
              child: Row(
                children: [
                  Icon(kindIcon, size: 15.5, color: t.textSecondary),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Text(
                      tool.title,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 13,
                        fontWeight: FontWeight.w500,
                        color: t.text,
                      ),
                    ),
                  ),
                  if (tool.status == 'completed')
                    const Icon(
                      LucideIcons.circleCheck,
                      size: 14,
                      color: EnsembleTokens.mint,
                    )
                  else if (tool.status == 'failed')
                    const Icon(
                      LucideIcons.circleX,
                      size: 14,
                      color: Color(0xFFF43F5E),
                    )
                  else
                    SizedBox(
                      width: 13,
                      height: 13,
                      child: CircularProgressIndicator(
                        strokeWidth: 1.8,
                        color: t.textSecondary,
                      ),
                    ),
                  const SizedBox(width: 8),
                  SpringRotation(
                    turns: _expanded ? 0.25 : 0.0,
                    child: Icon(
                      LucideIcons.chevronRight,
                      size: 14,
                      color: t.textMuted,
                    ),
                  ),
                ],
              ),
            ),
          ),
          SpringCollapse(
            visible: _expanded,
            child: Container(
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                border: Border(top: BorderSide(color: t.border)),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  if (tool.rawInput != null) ...[
                    Text(
                      'INPUT',
                      style: TextStyle(
                        fontSize: 10,
                        fontWeight: FontWeight.w600,
                        letterSpacing: 0.8,
                        color: t.textMuted,
                      ),
                    ),
                    const SizedBox(height: 4),
                    Container(
                      constraints: const BoxConstraints(maxHeight: 160),
                      padding: const EdgeInsets.all(10),
                      decoration: BoxDecoration(
                        color: t.codeBg,
                        borderRadius: BorderRadius.circular(8),
                      ),
                      child: SingleChildScrollView(
                        child: SelectableText(
                          tool.rawInput is String
                              ? tool.rawInput as String
                              : const JsonEncoder.withIndent('  ')
                                  .convert(tool.rawInput),
                          style: TextStyle(
                            fontFamily: 'JetBrainsMono',
                            fontSize: 11.5,
                            color: t.textSecondary,
                          ),
                        ),
                      ),
                    ),
                    const SizedBox(height: 8),
                  ],
                  for (final part in tool.content)
                    if (part.type == 'diff')
                      Container(
                        margin: const EdgeInsets.only(bottom: 6),
                        padding: const EdgeInsets.all(10),
                        decoration: BoxDecoration(
                          color: t.codeBg,
                          borderRadius: BorderRadius.circular(8),
                          border: Border.all(color: t.border),
                        ),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            if (part.path != null)
                              Text(
                                part.path!,
                                style: TextStyle(
                                  fontFamily: 'JetBrainsMono',
                                  fontSize: 10.5,
                                  color: t.textSecondary,
                                ),
                              ),
                            if (part.oldText != null)
                              Text(
                                part.oldText!
                                    .split('\n')
                                    .map((l) => '- $l')
                                    .join('\n'),
                                style: const TextStyle(
                                  fontFamily: 'JetBrainsMono',
                                  fontSize: 11,
                                  color: Color(0xFFFB7185),
                                ),
                              ),
                            if (part.newText != null)
                              Text(
                                part.newText!
                                    .split('\n')
                                    .map((l) => '+ $l')
                                    .join('\n'),
                                style: const TextStyle(
                                  fontFamily: 'JetBrainsMono',
                                  fontSize: 11,
                                  color: Color(0xFF34D399),
                                ),
                              ),
                          ],
                        ),
                      )
                    else if (part.text != null && part.text!.isNotEmpty)
                      Container(
                        margin: const EdgeInsets.only(bottom: 6),
                        constraints: const BoxConstraints(maxHeight: 200),
                        padding: const EdgeInsets.all(10),
                        decoration: BoxDecoration(
                          color: t.codeBg,
                          borderRadius: BorderRadius.circular(8),
                        ),
                        child: SingleChildScrollView(
                          child: SelectableText(
                            part.text!,
                            style: TextStyle(
                              fontFamily: 'JetBrainsMono',
                              fontSize: 11.5,
                              color: t.textSecondary,
                            ),
                          ),
                        ),
                      ),
                  if (tool.rawOutput != null && tool.content.isEmpty)
                    Container(
                      constraints: const BoxConstraints(maxHeight: 200),
                      padding: const EdgeInsets.all(10),
                      decoration: BoxDecoration(
                        color: t.codeBg,
                        borderRadius: BorderRadius.circular(8),
                      ),
                      child: SingleChildScrollView(
                        child: SelectableText(
                          tool.rawOutput is String
                              ? tool.rawOutput as String
                              : const JsonEncoder.withIndent('  ')
                                  .convert(tool.rawOutput),
                          style: TextStyle(
                            fontFamily: 'JetBrainsMono',
                            fontSize: 11.5,
                            color: t.textSecondary,
                          ),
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

class _TaskProgressCard extends StatefulWidget {
  const _TaskProgressCard({required this.entries, required this.isStreaming});
  final List<PlanEntryItem> entries;
  final bool isStreaming;

  @override
  State<_TaskProgressCard> createState() => _TaskProgressCardState();
}

class _TaskProgressCardState extends State<_TaskProgressCard> {
  bool _expanded = true;

  @override
  Widget build(BuildContext context) {
    final t = context.tokens;
    final total = widget.entries.length;
    final completed =
        widget.entries.where((e) => e.status == 'completed').length;
    final failed = widget.entries.where((e) => e.status == 'failed').length;
    final cancelled =
        widget.entries.where((e) => e.status == 'cancelled').length;
    final pct = total > 0 ? ((completed + cancelled) / total * 100).round() : 0;
    final allDone = completed == total && total > 0;

    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: t.surface.withValues(alpha: 0.45),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: t.border),
      ),
      child: Column(
        children: [
          InkWell(
            mouseCursor: SystemMouseCursors.click,
            onTap: () => setState(() => _expanded = !_expanded),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Row(
                  children: [
                    Icon(
                      LucideIcons.listChecks,
                      size: 16,
                      color: t.textSecondary,
                    ),
                    const SizedBox(width: 8),
                    Text(
                      'Tasks',
                      style: TextStyle(
                        fontSize: 12.5,
                        fontWeight: FontWeight.w600,
                        color: t.text,
                      ),
                    ),
                    const SizedBox(width: 8),
                    Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 6,
                        vertical: 2,
                      ),
                      decoration: BoxDecoration(
                        color: t.surface,
                        borderRadius: BorderRadius.circular(6),
                      ),
                      child: Text(
                        '$completed/$total',
                        style: TextStyle(
                          fontFamily: 'JetBrainsMono',
                          fontSize: 10.5,
                          fontWeight: FontWeight.w500,
                          color: t.textSecondary,
                        ),
                      ),
                    ),
                  ],
                ),
                Row(
                  children: [
                    Text(
                      '$pct%',
                      style: TextStyle(
                        fontFamily: 'JetBrainsMono',
                        fontSize: 11,
                        fontWeight: FontWeight.w500,
                        color: failed > 0
                            ? const Color(0xFFFB7185)
                            : allDone
                                ? EnsembleTokens.mint
                                : t.textMuted,
                      ),
                    ),
                    const SizedBox(width: 6),
                    AnimatedRotation(
                      turns: _expanded ? 0.5 : 0.0,
                      duration: const Duration(milliseconds: 200),
                      child: Icon(
                        LucideIcons.chevronDown,
                        size: 14,
                        color: t.textMuted,
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
          const SizedBox(height: 8),
          ClipRRect(
            borderRadius: BorderRadius.circular(999),
            child: Container(
              height: 6,
              width: double.infinity,
              color: t.border,
              child: TweenAnimationBuilder<double>(
                tween: Tween<double>(end: pct / 100.0),
                duration: const Duration(milliseconds: 300),
                curve: EnsembleSprings.appleEase,
                builder: (_, val, _) => FractionallySizedBox(
                  alignment: Alignment.centerLeft,
                  widthFactor: val.clamp(0.0, 1.0),
                  child: Container(
                    color: failed > 0
                        ? const Color(0xFFF43F5E)
                        : allDone
                            ? EnsembleTokens.mint
                            : t.text,
                  ),
                ),
              ),
            ),
          ),
          SpringCollapse(
            visible: _expanded,
            child: Padding(
              padding: const EdgeInsets.only(top: 10),
              child: Column(
                children: [
                  for (final step in widget.entries)
                    Padding(
                      padding: const EdgeInsets.only(bottom: 6),
                      child: Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Padding(
                            padding: const EdgeInsets.only(top: 2),
                            child: _stepIcon(t, step.status),
                          ),
                          const SizedBox(width: 8),
                          Expanded(
                            child: Text(
                              step.content,
                              style: TextStyle(
                                fontSize: 13,
                                decoration: step.status == 'completed' ||
                                        step.status == 'cancelled'
                                    ? TextDecoration.lineThrough
                                    : null,
                                color: step.status == 'completed' ||
                                        step.status == 'cancelled'
                                    ? t.textMuted
                                    : step.status == 'failed'
                                        ? const Color(0xFFFB7185)
                                        : t.text,
                              ),
                            ),
                          ),
                        ],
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

  Widget _stepIcon(EnsembleTokens t, String status) {
    if (status == 'completed') {
      return const Icon(
        LucideIcons.circleCheck,
        size: 14,
        color: EnsembleTokens.mint,
      );
    }
    if (status == 'failed') {
      return const Icon(
        LucideIcons.circleX,
        size: 14,
        color: Color(0xFFF43F5E),
      );
    }
    if (status == 'in_progress') {
      return SizedBox(
        width: 14,
        height: 14,
        child: CircularProgressIndicator(strokeWidth: 1.8, color: t.text),
      );
    }
    return Icon(LucideIcons.circle, size: 14, color: t.textMuted);
  }
}

class _PermissionCard extends StatelessWidget {
  const _PermissionCard({
    required this.perm,
    required this.onResolve,
    this.animateEntrance = false,
  });

  final PermissionRequestItem perm;
  final void Function(String requestId, {String? optionId, bool cancelled})
      onResolve;
  final bool animateEntrance;

  @override
  Widget build(BuildContext context) {
    final t = context.tokens;
    final isPending = perm.status == 'pending';
    final chosen = perm.options
        .where((o) => o.optionId == perm.selectedOptionId)
        .firstOrNull;

    final card = Container(
      padding: const EdgeInsets.all(16),
        decoration: BoxDecoration(
          color: t.surface,
          borderRadius: BorderRadius.circular(16),
          border: Border.all(color: t.border),
        ),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Icon(LucideIcons.shieldAlert, size: 18, color: t.text),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    perm.toolTitle ?? perm.toolName ?? 'Permission Request',
                    style: TextStyle(
                      fontSize: 13.5,
                      fontWeight: FontWeight.w600,
                      color: t.text,
                    ),
                  ),
                  const SizedBox(height: 3),
                  Text(
                    isPending
                        ? 'This ACP harness needs your approval before running this action.'
                        : perm.status == 'cancelled'
                            ? 'Permission request cancelled.'
                            : 'Approved: ${chosen?.name ?? perm.selectedOptionId}',
                    style: TextStyle(fontSize: 12.5, color: t.textSecondary),
                  ),
                  if (perm.toolRawInput != null) ...[
                    const SizedBox(height: 10),
                    Container(
                      constraints: const BoxConstraints(maxHeight: 112),
                      width: double.infinity,
                      padding: const EdgeInsets.all(10),
                      decoration: BoxDecoration(
                        color: t.codeBg,
                        borderRadius: BorderRadius.circular(12),
                      ),
                      child: SingleChildScrollView(
                        child: Text(
                          const JsonEncoder.withIndent('  ')
                              .convert(perm.toolRawInput),
                          style: TextStyle(
                            fontFamily: 'JetBrainsMono',
                            fontSize: 11.5,
                            color: t.textSecondary,
                          ),
                        ),
                      ),
                    ),
                  ],
                  if (isPending) ...[
                    const SizedBox(height: 12),
                    Wrap(
                      spacing: 8,
                      runSpacing: 8,
                      children: [
                        for (final opt in perm.options)
                          if (opt.kind.startsWith('reject'))
                            OutlinedButton(
                              onPressed: () =>
                                  onResolve(perm.requestId, optionId: opt.optionId),
                              style: OutlinedButton.styleFrom(
                                side: BorderSide(color: t.border),
                                shape: const StadiumBorder(),
                              ),
                              child: Text(
                                opt.name,
                                style: TextStyle(fontSize: 12.5, color: t.text),
                              ),
                            )
                          else
                            FilledButton(
                              onPressed: () =>
                                  onResolve(perm.requestId, optionId: opt.optionId),
                              style: FilledButton.styleFrom(
                                backgroundColor: t.text,
                                foregroundColor: t.bg,
                                shape: const StadiumBorder(),
                              ),
                              child: Text(
                                opt.name,
                                style: const TextStyle(fontSize: 12.5),
                              ),
                            ),
                        TextButton(
                          onPressed: () =>
                              onResolve(perm.requestId, cancelled: true),
                          child: Text(
                            'Cancel',
                            style: TextStyle(
                              fontSize: 12.5,
                              color: t.textMuted,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ],
                ],
              ),
            ),
          ],
        ),
      );
    if (animateEntrance) {
      return SpringEntrance(offsetY: 6, child: card);
    }
    return card;
  }
}

class _ArtifactCard extends StatelessWidget {
  const _ArtifactCard({
    super.key,
    required this.artifact,
    required this.isActive,
    required this.onOpen,
  });

  final ArtifactItem artifact;
  final bool isActive;
  final VoidCallback onOpen;

  @override
  Widget build(BuildContext context) {
    final t = context.tokens;
    return SpringTapScale(
      onTap: onOpen,
      scaleDown: 0.99,
      child: Container(
        constraints: const BoxConstraints(maxWidth: 440),
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
        decoration: BoxDecoration(
          color: isActive ? t.surface : t.surface.withValues(alpha: 0.55),
          borderRadius: BorderRadius.circular(16),
          border: Border.all(
            color: isActive ? t.text.withValues(alpha: 0.4) : t.border,
          ),
        ),
        child: Row(
          children: [
            Container(
              width: 36,
              height: 36,
              decoration: BoxDecoration(
                color: t.bg,
                borderRadius: BorderRadius.circular(10),
                border: Border.all(color: t.border),
              ),
              child: Icon(LucideIcons.fileCode2, size: 17, color: t.text),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Flexible(
                        child: Text(
                          artifact.title,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 13.5,
                            fontWeight: FontWeight.w600,
                            color: t.text,
                          ),
                        ),
                      ),
                      const SizedBox(width: 6),
                      Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 6,
                          vertical: 1,
                        ),
                        decoration: BoxDecoration(
                          color: t.bg,
                          borderRadius: BorderRadius.circular(999),
                          border: Border.all(color: t.border),
                        ),
                        child: Text(
                          'v${artifact.version}',
                          style: TextStyle(
                            fontFamily: 'JetBrainsMono',
                            fontSize: 10,
                            color: t.textSecondary,
                          ),
                        ),
                      ),
                    ],
                  ),
                  Text(
                    artifact.filePath,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontFamily: 'JetBrainsMono',
                      fontSize: 11,
                      color: t.textMuted,
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(width: 10),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
              decoration: BoxDecoration(
                color: t.bg,
                borderRadius: BorderRadius.circular(999),
                border: Border.all(color: t.border),
              ),
              child: Text(
                isActive ? 'Viewing' : 'Open',
                style: TextStyle(
                  fontSize: 11,
                  fontWeight: FontWeight.w500,
                  color: t.textSecondary,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _MiniActionButton extends StatelessWidget {
  const _MiniActionButton({
    required this.icon,
    required this.tooltip,
    required this.onTap,
  });

  final IconData icon;
  final String tooltip;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final t = context.tokens;
    return IconButton(
      onPressed: onTap,
      tooltip: tooltip,
      visualDensity: VisualDensity.compact,
      padding: const EdgeInsets.all(6),
      constraints: const BoxConstraints(minWidth: 30, minHeight: 30),
      icon: Icon(icon, size: 15, color: t.textMuted),
    );
  }
}
