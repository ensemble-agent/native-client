import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'package:file_selector/file_selector.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:image_picker/image_picker.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import '../models/ensemble_types.dart';
import '../theme/ensemble_theme.dart';
import 'brand_icons.dart';
import 'download_actions.dart';
import 'image_lightbox.dart';
import 'markdown_renderer.dart';
import 'smooth_scroll.dart';
import 'spring_animations.dart';
import 'themed_select.dart';

enum _EditAttachChoice { photoGallery, takePhoto, chooseVideo, recordVideo, pickFile }

typedef EditAttachmentUploader = Future<ChatAttachment> Function({
  required String conversationId,
  required String filename,
  required String mimeType,
  required Uint8List bytes,
});

typedef EditUserMessageWithAttachmentsCallback = Future<bool> Function(
  String text,
  List<ChatAttachment> attachments,
);

String _safePrettyJson(Object? value) {
  if (value is String) return value;
  try {
    return const JsonEncoder.withIndent('  ').convert(value);
  } catch (_) {
    return value.toString();
  }
}

Uint8List? _tryDecodeBase64Image(String? raw) {
  if (raw == null || raw.isEmpty) return null;
  var cleaned = raw.trim();
  final commaIdx = cleaned.indexOf(',');
  if (cleaned.startsWith('data:') && commaIdx > 0) {
    cleaned = cleaned.substring(commaIdx + 1);
  }
  try {
    final bytes = base64Decode(cleaned);
    return bytes.isEmpty ? null : bytes;
  } catch (_) {
    return null;
  }
}

/// Intercepts `EditableText.showOnScreen` inside the `anchor: 1.0` chat
/// `CustomScrollView` so editing a user message never triggers Flutter's
/// reversed-sliver `getOffsetToReveal` bug (which can push the edit box under
/// the bottom prompt bar), and never scrolls when the caret is already visible.
class _SafeEditReveal extends StatefulWidget {
  const _SafeEditReveal({required this.child});
  final Widget child;

  @override
  State<_SafeEditReveal> createState() => _SafeEditRevealState();
}

class _SafeEditRevealState extends State<_SafeEditReveal> {
  static const double _edgeMargin = 16.0;
  bool _scheduled = false;
  RenderObject? _pendingDescendant;
  Rect? _pendingRect;

  void _handleShowOnScreen(RenderObject? descendant, Rect? rect) {
    _pendingDescendant = descendant;
    _pendingRect = rect;
    if (_scheduled) return;
    _scheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _scheduled = false;
      final target = _pendingDescendant;
      final localRect = _pendingRect;
      _pendingDescendant = null;
      _pendingRect = null;
      if (!mounted) return;

      final scrollable = Scrollable.maybeOf(context);
      if (scrollable == null) return;
      final viewportBox = scrollable.context.findRenderObject();
      if (viewportBox is! RenderBox || !viewportBox.hasSize) return;
      final position = scrollable.position;
      if (!position.hasPixels || !position.hasContentDimensions) return;

      final targetObj = target ?? context.findRenderObject();
      if (targetObj == null || !targetObj.attached) return;

      final Rect globalRect;
      if (localRect != null) {
        globalRect = MatrixUtils.transformRect(
          targetObj.getTransformTo(null),
          localRect,
        );
      } else if (targetObj is RenderBox && targetObj.hasSize) {
        globalRect = MatrixUtils.transformRect(
          targetObj.getTransformTo(null),
          Offset.zero & targetObj.size,
        );
      } else {
        return;
      }

      final viewportGlobal = MatrixUtils.transformRect(
        viewportBox.getTransformTo(null),
        Offset.zero & viewportBox.size,
      );
      final minVisibleY = viewportGlobal.top + _edgeMargin;
      final maxVisibleY = viewportGlobal.bottom - _edgeMargin;

      double delta = 0.0;
      if (globalRect.top < minVisibleY) {
        delta = globalRect.top - minVisibleY;
      } else if (globalRect.bottom > maxVisibleY) {
        delta = globalRect.bottom - maxVisibleY;
      }
      if (delta == 0.0) return;

      final nextPixels = (position.pixels + delta)
          .clamp(position.minScrollExtent, position.maxScrollExtent);
      if ((nextPixels - position.pixels).abs() > 0.5) {
        position.jumpTo(nextPixels);
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    return _ShowOnScreenInterceptor(
      onShowOnScreen: _handleShowOnScreen,
      child: widget.child,
    );
  }
}

class _ShowOnScreenInterceptor extends SingleChildRenderObjectWidget {
  const _ShowOnScreenInterceptor({
    required this.onShowOnScreen,
    required super.child,
  });

  final void Function(RenderObject? descendant, Rect? rect) onShowOnScreen;

  @override
  RenderObject createRenderObject(BuildContext context) =>
      _RenderShowOnScreenInterceptor(onShowOnScreen: onShowOnScreen);

  @override
  void updateRenderObject(
    BuildContext context,
    covariant _RenderShowOnScreenInterceptor renderObject,
  ) {
    renderObject.onShowOnScreen = onShowOnScreen;
  }
}

class _RenderShowOnScreenInterceptor extends RenderProxyBox {
  _RenderShowOnScreenInterceptor({required this.onShowOnScreen});

  void Function(RenderObject? descendant, Rect? rect) onShowOnScreen;

  @override
  void showOnScreen({
    RenderObject? descendant,
    Rect? rect,
    Duration duration = Duration.zero,
    Curve curve = Curves.ease,
  }) {
    // Deliberately stop forwarding to RenderViewport(anchor: 1.0) and reveal
    // in screen coordinates only when the caret actually leaves view.
    onShowOnScreen(descendant, rect);
  }
}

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
    this.downloadToFile,
    required this.onOpenArtifact,
    required this.onResolvePermission,
    this.animateEntrance = false,
    this.isStreaming = false,
    this.fileUploadsEnabled = true,
    this.onOpenWorkspaceFile,
    this.onRegenerate,
    this.onEditUserMessage,
    this.onEditUserMessageWithAttachments,
    this.onSwitchVersion,
    this.onUploadAttachment,
    this.editRequestNonce = 0,
  });

  final ChatMessage message;
  final ModelIconKey modelIcon;
  final List<ArtifactItem> artifacts;
  final String? activeArtifactId;
  final bool tasksEnabled;
  final String Function(String convId, String path) resolveDownloadUrl;
  final Future<Uint8List> Function(String url) fetchBytes;
  final Future<void> Function(String url, File target)? downloadToFile;
  final ValueChanged<ArtifactItem> onOpenArtifact;
  final void Function(String requestId, {String? optionId, bool cancelled})
      onResolvePermission;
  final bool animateEntrance;
  final bool isStreaming;
  final bool fileUploadsEnabled;
  final void Function(String path, {int? line})? onOpenWorkspaceFile;
  final VoidCallback? onRegenerate;
  final ValueChanged<String>? onEditUserMessage;
  final EditUserMessageWithAttachmentsCallback? onEditUserMessageWithAttachments;
  final ValueChanged<String>? onSwitchVersion;
  final EditAttachmentUploader? onUploadAttachment;
  final int editRequestNonce;

  @override
  State<MessageItemView> createState() => _MessageItemViewState();
}

class _MessageItemViewState extends State<MessageItemView> {
  bool _copied = false;
  bool _editing = false;
  bool _editSubmitting = false;
  bool _traceOpen = false;
  late TextEditingController _editCtrl;
  final FocusNode _editFocusNode = FocusNode();
  final ImagePicker _imagePicker = ImagePicker();
  List<ChatAttachment> _editAttachments = [];
  List<PendingComposerAttachment> _editPendingUploads = [];
  final Map<String, Uint8List> _uploadedBytesByAttachmentId = {};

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
        widget.tasksEnabled != oldWidget.tasksEnabled ||
        widget.isStreaming != oldWidget.isStreaming ||
        widget.fileUploadsEnabled != oldWidget.fileUploadsEnabled) {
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
    if (widget.editRequestNonce != oldWidget.editRequestNonce &&
        widget.editRequestNonce > 0 &&
        widget.message.role == 'user' &&
        !_editing &&
        (widget.onEditUserMessageWithAttachments != null ||
            widget.onEditUserMessage != null)) {
      _startEditing(widget.message);
      dirty = true;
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
    _editFocusNode.dispose();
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
    final wrapped = RepaintBoundary(child: inner);
    _cachedBody = wrapped;
    return wrapped;
  }

  void _startEditing(ChatMessage msg) {
    _editCtrl.value = TextEditingValue(
      text: msg.content,
      selection: TextSelection.collapsed(offset: msg.content.length),
    );
    setState(() {
      _editing = true;
      _editSubmitting = false;
      _editAttachments = List<ChatAttachment>.of(msg.attachments);
      _editPendingUploads = [];
      _uploadedBytesByAttachmentId.clear();
      _cachedBody = null;
    });
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && _editing) {
        _editFocusNode.requestFocus();
      }
    });
  }

  void _cancelEditing(ChatMessage msg) {
    setState(() {
      _editing = false;
      _editSubmitting = false;
      _editCtrl.text = msg.content;
      _editAttachments = [];
      _editPendingUploads = [];
      _uploadedBytesByAttachmentId.clear();
      _cachedBody = null;
    });
  }

  Future<void> _uploadEditAttachmentBytes({
    required String name,
    required Uint8List bytes,
    String? mimeType,
    String? filePath,
  }) async {
    final uploader = widget.onUploadAttachment;
    if (uploader == null || !_editing) return;
    final resolvedMime = (mimeType != null && mimeType.isNotEmpty)
        ? mimeType
        : detectMimeType(name);
    final localId =
        'edit_att_${DateTime.now().millisecondsSinceEpoch}_${math.Random().nextInt(9999)}';
    final pending = PendingComposerAttachment(
      localId: localId,
      name: name,
      size: bytes.length,
      mimeType: resolvedMime,
      status: 'uploading',
      bytes: bytes,
      filePath: filePath,
    );
    setState(() {
      _editPendingUploads = [..._editPendingUploads, pending];
      _cachedBody = null;
    });

    try {
      final uploaded = await uploader(
        conversationId: widget.message.conversationId,
        filename: name,
        mimeType: resolvedMime,
        bytes: bytes,
      );
      if (!mounted || !_editing) return;
      setState(() {
        _editPendingUploads =
            _editPendingUploads.where((p) => p.localId != localId).toList();
        _editAttachments = [..._editAttachments, uploaded];
        if (uploaded.category == 'image' ||
            uploaded.mimeType.startsWith('image/')) {
          _uploadedBytesByAttachmentId[uploaded.id] = bytes;
        }
        _cachedBody = null;
      });
    } catch (e) {
      if (!mounted || !_editing) return;
      final errored = pending.copyWith(status: 'error', error: e.toString());
      setState(() {
        _editPendingUploads = _editPendingUploads
            .map((p) => p.localId == localId ? errored : p)
            .toList();
        _cachedBody = null;
      });
    }
  }

  Future<void> _handleEditAttachChoice(_EditAttachChoice choice) async {
    switch (choice) {
      case _EditAttachChoice.photoGallery:
        final picked = await _imagePicker.pickMultiImage();
        for (final x in picked) {
          final bytes = await x.readAsBytes();
          await _uploadEditAttachmentBytes(
            name: x.name,
            bytes: bytes,
            mimeType: (x.mimeType != null && x.mimeType!.isNotEmpty)
                ? x.mimeType!
                : detectMimeType(x.name),
            filePath: x.path,
          );
        }
        return;
      case _EditAttachChoice.takePhoto:
        final x = await _imagePicker.pickImage(source: ImageSource.camera);
        if (x != null) {
          final bytes = await x.readAsBytes();
          await _uploadEditAttachmentBytes(
            name: x.name.isNotEmpty
                ? x.name
                : 'photo-${DateTime.now().millisecondsSinceEpoch}.jpg',
            bytes: bytes,
            mimeType: (x.mimeType != null && x.mimeType!.isNotEmpty)
                ? x.mimeType!
                : 'image/jpeg',
            filePath: x.path,
          );
        }
        return;
      case _EditAttachChoice.chooseVideo:
        final x = await _imagePicker.pickVideo(source: ImageSource.gallery);
        if (x != null) {
          final bytes = await x.readAsBytes();
          final detected = detectMimeType(x.name);
          await _uploadEditAttachmentBytes(
            name: x.name.isNotEmpty
                ? x.name
                : 'video-${DateTime.now().millisecondsSinceEpoch}.mp4',
            bytes: bytes,
            mimeType: (x.mimeType != null && x.mimeType!.isNotEmpty)
                ? x.mimeType!
                : (detected.startsWith('video/') ? detected : 'video/mp4'),
            filePath: x.path,
          );
        }
        return;
      case _EditAttachChoice.recordVideo:
        final x = await _imagePicker.pickVideo(source: ImageSource.camera);
        if (x != null) {
          final bytes = await x.readAsBytes();
          final detected = detectMimeType(x.name);
          await _uploadEditAttachmentBytes(
            name: x.name.isNotEmpty
                ? x.name
                : 'video-${DateTime.now().millisecondsSinceEpoch}.mp4',
            bytes: bytes,
            mimeType: (x.mimeType != null && x.mimeType!.isNotEmpty)
                ? x.mimeType!
                : (detected.startsWith('video/') ? detected : 'video/mp4'),
            filePath: x.path,
          );
        }
        return;
      case _EditAttachChoice.pickFile:
        final files = await openFiles();
        for (final f in files) {
          final bytes = await f.readAsBytes();
          await _uploadEditAttachmentBytes(
            name: f.name,
            bytes: bytes,
            mimeType: f.mimeType,
            filePath: f.path,
          );
        }
        return;
    }
  }

  Future<void> _submitEdit(ChatMessage msg) async {
    final txt = _editCtrl.text.trim();
    final hasUploading = _editPendingUploads.any((p) => p.status == 'uploading');
    if (hasUploading || _editSubmitting) return;
    if (txt.isEmpty && _editAttachments.isEmpty) return;

    final nextAttachments = List<ChatAttachment>.of(_editAttachments);
    final withAttCb = widget.onEditUserMessageWithAttachments;
    if (withAttCb != null) {
      setState(() {
        _editSubmitting = true;
        _cachedBody = null;
      });
      final ok = await withAttCb(txt, nextAttachments);
      if (!mounted) return;
      if (ok) {
        setState(() {
          _editing = false;
          _editSubmitting = false;
          _editAttachments = [];
          _editPendingUploads = [];
          _uploadedBytesByAttachmentId.clear();
          _cachedBody = null;
        });
      } else {
        setState(() {
          _editSubmitting = false;
          _cachedBody = null;
        });
      }
      return;
    }

    setState(() {
      _editing = false;
      _editSubmitting = false;
      _editAttachments = [];
      _editPendingUploads = [];
      _uploadedBytesByAttachmentId.clear();
      _cachedBody = null;
    });
    widget.onEditUserMessage?.call(txt);
  }

  Widget _buildUserMessage(BuildContext context, ChatMessage msg) {
    final t = context.tokens;
    final screenW = MediaQuery.sizeOf(context).width;
    final maxWidth = screenW < 640 ? screenW * 0.88 : 540.0;
    final canEdit = widget.onEditUserMessageWithAttachments != null ||
        widget.onEditUserMessage != null;
    final showVersionSwitcher =
        msg.versionCount > 1 && msg.siblingIds.length > 1;
    final idxFromSiblings = msg.siblingIds.indexOf(msg.id);
    final currentVersionIndex = showVersionSwitcher
        ? (idxFromSiblings >= 0
            ? idxFromSiblings
            : msg.versionIndex.clamp(0, msg.siblingIds.length - 1))
        : 0;
    final canPrevVersion = showVersionSwitcher &&
        !widget.isStreaming &&
        widget.onSwitchVersion != null &&
        currentVersionIndex > 0;
    final canNextVersion = showVersionSwitcher &&
        !widget.isStreaming &&
        widget.onSwitchVersion != null &&
        currentVersionIndex < msg.siblingIds.length - 1;

    final hasUploadingEditAttachment =
        _editPendingUploads.any((p) => p.status == 'uploading');
    final canAttachInEdit =
        widget.fileUploadsEnabled && widget.onUploadAttachment != null;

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
                  if (_editAttachments.isNotEmpty ||
                      _editPendingUploads.isNotEmpty) ...[
                    Wrap(
                      spacing: 8,
                      runSpacing: 8,
                      children: [
                        for (final att in _editAttachments)
                          _EditExistingAttachmentChip(
                            key: ValueKey('edit-attachment-chip-${att.id}'),
                            attachment: att,
                            url: widget.resolveDownloadUrl(
                              msg.conversationId,
                              att.workspacePath,
                            ),
                            cachedBytes: _uploadedBytesByAttachmentId[att.id],
                            fetchBytes: widget.fetchBytes,
                            onRemove: _editSubmitting
                                ? null
                                : () {
                                    setState(() {
                                      _editAttachments = _editAttachments
                                          .where((a) => a.id != att.id)
                                          .toList();
                                      _uploadedBytesByAttachmentId
                                          .remove(att.id);
                                      _cachedBody = null;
                                    });
                                  },
                          ),
                        for (final p in _editPendingUploads)
                          _EditPendingAttachmentChip(
                            key: ValueKey('edit-pending-chip-${p.localId}'),
                            item: p,
                            onRemove: () {
                              setState(() {
                                _editPendingUploads = _editPendingUploads
                                    .where((x) => x.localId != p.localId)
                                    .toList();
                                _cachedBody = null;
                              });
                            },
                          ),
                      ],
                    ),
                    const SizedBox(height: 10),
                  ],
                  CallbackShortcuts(
                    bindings: {
                      const SingleActivator(
                        LogicalKeyboardKey.escape,
                        includeRepeats: false,
                      ): () => _cancelEditing(msg),
                      const SingleActivator(
                        LogicalKeyboardKey.enter,
                        control: true,
                        includeRepeats: false,
                      ): () => _submitEdit(msg),
                      const SingleActivator(
                        LogicalKeyboardKey.enter,
                        meta: true,
                        includeRepeats: false,
                      ): () => _submitEdit(msg),
                    },
                    child: _SafeEditReveal(
                      child: TextField(
                        key: const ValueKey('message-edit-field'),
                        controller: _editCtrl,
                        focusNode: _editFocusNode,
                        autofocus: true,
                        keyboardType: TextInputType.multiline,
                        textCapitalization: TextCapitalization.sentences,
                        maxLines: 12,
                        minLines: 1,
                        scrollPadding: const EdgeInsets.symmetric(vertical: 8),
                        style: TextStyle(
                          fontSize: 15,
                          height: 1.5,
                          color: t.text,
                        ),
                        decoration: InputDecoration(
                          hintText: _editAttachments.isNotEmpty
                              ? 'Add a message (optional)...'
                              : null,
                          hintStyle: TextStyle(color: t.textMuted),
                          border: InputBorder.none,
                          isDense: true,
                          contentPadding: const EdgeInsets.symmetric(
                            horizontal: 4,
                            vertical: 4,
                          ),
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(height: 10),
                  ValueListenableBuilder<TextEditingValue>(
                    valueListenable: _editCtrl,
                    builder: (context, val, _) {
                      final canSave = !hasUploadingEditAttachment &&
                          !_editSubmitting &&
                          (val.text.trim().isNotEmpty ||
                              _editAttachments.isNotEmpty);
                      return Row(
                        children: [
                          if (canAttachInEdit)
                            EnsembleThemedDropdown<_EditAttachChoice>(
                              minWidth: 210,
                              maxWidth: 250,
                              onSelected: _handleEditAttachChoice,
                              options: [
                                if (Platform.isAndroid || Platform.isMacOS) ...[
                                  const ThemedSelectOption(
                                    value: _EditAttachChoice.photoGallery,
                                    label: 'Choose Photo',
                                    description: 'Pick an image from library',
                                    icon: LucideIcons.image,
                                  ),
                                  if (Platform.isAndroid)
                                    const ThemedSelectOption(
                                      value: _EditAttachChoice.takePhoto,
                                      label: 'Take Photo',
                                      description: 'Capture with camera',
                                      icon: LucideIcons.camera,
                                    ),
                                  const ThemedSelectOption(
                                    value: _EditAttachChoice.chooseVideo,
                                    label: 'Choose Video',
                                    description: 'Pick a video from library',
                                    icon: LucideIcons.film,
                                  ),
                                  if (Platform.isAndroid)
                                    const ThemedSelectOption(
                                      value: _EditAttachChoice.recordVideo,
                                      label: 'Record Video',
                                      description: 'Capture video with camera',
                                      icon: LucideIcons.video,
                                    ),
                                ],
                                const ThemedSelectOption(
                                  value: _EditAttachChoice.pickFile,
                                  label: 'Choose File',
                                  description: 'Attach videos, code, docs, or PDFs',
                                  icon: LucideIcons.filePlus,
                                ),
                              ],
                              triggerBuilder: (_, toggle, isOpen) => Tooltip(
                                message: 'Add attachment',
                                child: InkWell(
                                  key: const ValueKey('message-edit-attach'),
                                  mouseCursor: SystemMouseCursors.click,
                                  onTap: _editSubmitting ? null : toggle,
                                  borderRadius: BorderRadius.circular(8),
                                  child: Container(
                                    width: 32,
                                    height: 32,
                                    decoration: BoxDecoration(
                                      color: isOpen
                                          ? t.surfaceHover
                                          : Colors.transparent,
                                      borderRadius: BorderRadius.circular(8),
                                    ),
                                    child: Icon(
                                      LucideIcons.paperclip,
                                      size: 16,
                                      color: t.textSecondary,
                                    ),
                                  ),
                                ),
                              ),
                            ),
                          const Spacer(),
                          OutlinedButton(
                            key: const ValueKey('message-edit-cancel'),
                            onPressed: _editSubmitting
                                ? null
                                : () => _cancelEditing(msg),
                            style: OutlinedButton.styleFrom(
                              side: BorderSide(color: t.border),
                              shape: RoundedRectangleBorder(
                                borderRadius: BorderRadius.circular(8),
                              ),
                            ),
                            child: Text(
                              'Cancel',
                              style: TextStyle(fontSize: 12, color: t.text),
                            ),
                          ),
                          const SizedBox(width: 8),
                          FilledButton(
                            key: const ValueKey('message-edit-save'),
                            onPressed:
                                canSave ? () => _submitEdit(msg) : null,
                            style: FilledButton.styleFrom(
                              backgroundColor: t.text,
                              foregroundColor: t.bg,
                              shape: RoundedRectangleBorder(
                                borderRadius: BorderRadius.circular(8),
                              ),
                            ),
                            child: _editSubmitting
                                ? SizedBox(
                                    width: 14,
                                    height: 14,
                                    child: CircularProgressIndicator(
                                      strokeWidth: 1.8,
                                      color: t.bg,
                                    ),
                                  )
                                : const Text(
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
                                downloadToFile: widget.downloadToFile ??
                                    (url, file) async => file.writeAsBytes(
                                          await widget.fetchBytes(url),
                                        ),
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
                        if (showVersionSwitcher) ...[
                          _VersionSwitcher(
                            messageId: msg.id,
                            currentIndex: currentVersionIndex,
                            versionCount: msg.versionCount,
                            canPrev: canPrevVersion,
                            canNext: canNextVersion,
                            onPrev: canPrevVersion
                                ? () => widget.onSwitchVersion?.call(
                                      msg.siblingIds[currentVersionIndex - 1],
                                    )
                                : null,
                            onNext: canNextVersion
                                ? () => widget.onSwitchVersion?.call(
                                      msg.siblingIds[currentVersionIndex + 1],
                                    )
                                : null,
                          ),
                          const SizedBox(width: 2),
                        ],
                        _MiniActionButton(
                          icon: _copied ? LucideIcons.check : LucideIcons.copy,
                          tooltip: 'Copy',
                          onTap: () => _copyText(msg.content),
                        ),
                        if (canEdit)
                          _MiniActionButton(
                            icon: LucideIcons.pencil,
                            tooltip: 'Edit message',
                            onTap: () => _startEditing(msg),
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

    // Outcomes shown on tool rows; anything else falls back to its own line.
    final decisions = <String, String>{
      for (final p in msg.permissions)
        if (p.toolCallId != null && p.decisionLabel != null)
          p.toolCallId!: p.decisionLabel!,
    };
    final shownToolCallIds = <String>{
      for (final seg in timeline.whereType<WorkTimelineSegment>())
        for (final item in seg.items.whereType<ToolCallTimelineWorkItem>())
          if (toolById.containsKey(item.toolCallId)) item.toolCallId,
    };

    final bodyChildren = <Widget>[
      if (widget.tasksEnabled && msg.plan.isNotEmpty)
        _TaskProgressCard(entries: msg.plan, isStreaming: msg.isStreaming),

      for (var i = 0; i < timeline.length; i++)
        if (timeline[i] is WorkTimelineSegment)
          _buildWorkSegment(
              timeline[i] as WorkTimelineSegment, toolById, decisions)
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
        if (perm.status == 'pending')
          _PermissionCard(
            key: ValueKey('perm_${perm.requestId}'),
            perm: perm,
            animateEntrance: true,
            onResolve: widget.onResolvePermission,
          )
        else if (!shownToolCallIds.contains(perm.toolCallId))
          Text(
            '${perm.toolTitle ?? perm.toolName ?? 'Permission Request'}'
            ' · ${perm.decisionLabel}',
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(fontSize: 12, color: t.textMuted),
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
    Map<String, String> decisions,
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
      decisions: decisions,
      onOpenWorkspaceFile: widget.onOpenWorkspaceFile,
    );
  }
}

class _VersionSwitcher extends StatelessWidget {
  const _VersionSwitcher({
    required this.messageId,
    required this.currentIndex,
    required this.versionCount,
    required this.canPrev,
    required this.canNext,
    this.onPrev,
    this.onNext,
  });

  final String messageId;
  final int currentIndex;
  final int versionCount;
  final bool canPrev;
  final bool canNext;
  final VoidCallback? onPrev;
  final VoidCallback? onNext;

  @override
  Widget build(BuildContext context) {
    final t = context.tokens;
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        IconButton(
          key: ValueKey('version-prev-$messageId'),
          onPressed: canPrev ? onPrev : null,
          tooltip: 'Previous version',
          visualDensity: VisualDensity.compact,
          padding: const EdgeInsets.all(4),
          constraints: const BoxConstraints(minWidth: 26, minHeight: 26),
          icon: Icon(
            LucideIcons.chevronLeft,
            size: 14,
            color: canPrev ? t.textSecondary : t.textMuted.withValues(alpha: 0.4),
          ),
        ),
        Text(
          '${currentIndex + 1}/$versionCount',
          key: ValueKey('version-counter-$messageId'),
          style: TextStyle(
            fontFamily: 'JetBrainsMono',
            fontSize: 11.5,
            fontWeight: FontWeight.w500,
            color: t.textSecondary,
          ),
        ),
        IconButton(
          key: ValueKey('version-next-$messageId'),
          onPressed: canNext ? onNext : null,
          tooltip: 'Next version',
          visualDensity: VisualDensity.compact,
          padding: const EdgeInsets.all(4),
          constraints: const BoxConstraints(minWidth: 26, minHeight: 26),
          icon: Icon(
            LucideIcons.chevronRight,
            size: 14,
            color: canNext ? t.textSecondary : t.textMuted.withValues(alpha: 0.4),
          ),
        ),
      ],
    );
  }
}

class _EditExistingAttachmentChip extends StatefulWidget {
  const _EditExistingAttachmentChip({
    super.key,
    required this.attachment,
    required this.url,
    required this.fetchBytes,
    this.cachedBytes,
    this.onRemove,
  });

  final ChatAttachment attachment;
  final String url;
  final Uint8List? cachedBytes;
  final Future<Uint8List> Function(String url) fetchBytes;
  final VoidCallback? onRemove;

  @override
  State<_EditExistingAttachmentChip> createState() =>
      _EditExistingAttachmentChipState();
}

class _EditExistingAttachmentChipState
    extends State<_EditExistingAttachmentChip> {
  Future<Uint8List>? _bytesFuture;

  bool get _isImage =>
      widget.attachment.category == 'image' ||
      widget.attachment.mimeType.startsWith('image/');

  @override
  void initState() {
    super.initState();
    if (_isImage && widget.cachedBytes == null) {
      _bytesFuture = widget.fetchBytes(widget.url);
    }
  }

  @override
  void didUpdateWidget(covariant _EditExistingAttachmentChip oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (_isImage &&
        widget.cachedBytes == null &&
        (oldWidget.url != widget.url || _bytesFuture == null)) {
      _bytesFuture = widget.fetchBytes(widget.url);
    }
  }

  @override
  Widget build(BuildContext context) {
    final t = context.tokens;
    Widget leading;
    if (_isImage) {
      if (widget.cachedBytes != null) {
        final bytes = widget.cachedBytes!;
        leading = GestureDetector(
          onTap: () => showImageLightboxDialog(
            context,
            bytes: bytes,
            title: widget.attachment.name,
          ),
          child: ClipRRect(
            borderRadius: BorderRadius.circular(8),
            child: Image.memory(
              bytes,
              width: 34,
              height: 34,
              fit: BoxFit.cover,
              errorBuilder: (_, _, _) => Container(
                width: 34,
                height: 34,
                color: t.bg,
                child: Icon(LucideIcons.imageOff, size: 15, color: t.textMuted),
              ),
            ),
          ),
        );
      } else {
        leading = FutureBuilder<Uint8List>(
          future: _bytesFuture,
          builder: (ctx, snap) {
            if (snap.hasError) {
              return Container(
                width: 34,
                height: 34,
                decoration: BoxDecoration(
                  color: t.bg,
                  borderRadius: BorderRadius.circular(8),
                ),
                child: Icon(LucideIcons.imageOff, size: 15, color: t.textMuted),
              );
            }
            if (!snap.hasData) {
              return Container(
                width: 34,
                height: 34,
                decoration: BoxDecoration(
                  color: t.bg,
                  borderRadius: BorderRadius.circular(8),
                ),
                child: Center(
                  child: SizedBox(
                    width: 14,
                    height: 14,
                    child: CircularProgressIndicator(
                      strokeWidth: 1.6,
                      color: t.textMuted,
                    ),
                  ),
                ),
              );
            }
            final bytes = snap.data!;
            return GestureDetector(
              onTap: () => showImageLightboxDialog(
                ctx,
                bytes: bytes,
                title: widget.attachment.name,
              ),
              child: ClipRRect(
                borderRadius: BorderRadius.circular(8),
                child: Image.memory(
                  bytes,
                  width: 34,
                  height: 34,
                  fit: BoxFit.cover,
                  errorBuilder: (_, _, _) => Container(
                    width: 34,
                    height: 34,
                    color: t.bg,
                    child:
                        Icon(LucideIcons.imageOff, size: 15, color: t.textMuted),
                  ),
                ),
              ),
            );
          },
        );
      }
    } else {
      leading = Container(
        width: 32,
        height: 32,
        decoration: BoxDecoration(
          color: t.surface,
          borderRadius: BorderRadius.circular(8),
        ),
        child: Icon(LucideIcons.fileText, size: 15, color: t.textSecondary),
      );
    }

    return Container(
      padding: const EdgeInsets.fromLTRB(6, 5, 4, 5),
      decoration: BoxDecoration(
        color: t.bg,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: t.border),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          leading,
          const SizedBox(width: 8),
          ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 130),
            child: Text(
              widget.attachment.name,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.w500,
                color: t.text,
              ),
            ),
          ),
          const SizedBox(width: 4),
          if (widget.onRemove != null)
            IconButton(
              key: ValueKey('edit-attachment-remove-${widget.attachment.id}'),
              onPressed: widget.onRemove,
              tooltip: 'Remove attachment',
              visualDensity: VisualDensity.compact,
              padding: EdgeInsets.zero,
              constraints: const BoxConstraints(minWidth: 24, minHeight: 24),
              icon: Icon(LucideIcons.x, size: 13, color: t.textMuted),
            ),
        ],
      ),
    );
  }
}

class _EditPendingAttachmentChip extends StatelessWidget {
  const _EditPendingAttachmentChip({
    super.key,
    required this.item,
    required this.onRemove,
  });

  final PendingComposerAttachment item;
  final VoidCallback onRemove;

  @override
  Widget build(BuildContext context) {
    final t = context.tokens;
    final isImg = item.mimeType.startsWith('image/') && item.bytes != null;
    final isErr = item.status == 'error';

    return Container(
      padding: const EdgeInsets.fromLTRB(6, 5, 4, 5),
      decoration: BoxDecoration(
        color: isErr ? const Color(0x1AF43F5E) : t.bg,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(
          color: isErr ? const Color(0x66F43F5E) : t.border,
        ),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (isImg)
            MouseRegion(
              cursor: SystemMouseCursors.click,
              child: GestureDetector(
                onTap: () => showImageLightboxDialog(
                  context,
                  bytes: item.bytes!,
                  title: item.name,
                ),
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(8),
                  child: Image.memory(
                    item.bytes!,
                    width: 34,
                    height: 34,
                    fit: BoxFit.cover,
                    errorBuilder: (_, _, _) => Container(
                      width: 34,
                      height: 34,
                      color: t.surface,
                      child: Icon(
                        LucideIcons.imageOff,
                        size: 15,
                        color: t.textMuted,
                      ),
                    ),
                  ),
                ),
              ),
            )
          else
            Container(
              width: 32,
              height: 32,
              decoration: BoxDecoration(
                color: t.surface,
                borderRadius: BorderRadius.circular(8),
              ),
              child: Icon(
                LucideIcons.fileText,
                size: 15,
                color: t.textSecondary,
              ),
            ),
          const SizedBox(width: 8),
          ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 130),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  item.name,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w500,
                    color: isErr ? const Color(0xFFFB7185) : t.text,
                  ),
                ),
                Text(
                  item.status == 'uploading'
                      ? 'Uploading...'
                      : (item.error ?? 'Upload failed'),
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(fontSize: 10, color: t.textMuted),
                ),
              ],
            ),
          ),
          const SizedBox(width: 4),
          if (item.status == 'uploading')
            Padding(
              padding: const EdgeInsets.all(6),
              child: SizedBox(
                width: 14,
                height: 14,
                child: CircularProgressIndicator(
                  strokeWidth: 1.8,
                  color: t.textMuted,
                ),
              ),
            )
          else
            IconButton(
              key: ValueKey('edit-pending-remove-${item.localId}'),
              onPressed: onRemove,
              tooltip: 'Remove attachment',
              visualDensity: VisualDensity.compact,
              padding: EdgeInsets.zero,
              constraints: const BoxConstraints(minWidth: 24, minHeight: 24),
              icon: Icon(LucideIcons.x, size: 13, color: t.textMuted),
            ),
        ],
      ),
    );
  }
}

class _AttachmentCard extends StatefulWidget {
  const _AttachmentCard({
    required this.attachment,
    required this.url,
    required this.fetchBytes,
    required this.downloadToFile,
  });

  final ChatAttachment attachment;
  final String url;
  final Future<Uint8List> Function(String url) fetchBytes;
  final Future<void> Function(String url, File target) downloadToFile;

  @override
  State<_AttachmentCard> createState() => _AttachmentCardState();
}

class _AttachmentCardState extends State<_AttachmentCard> {
  Future<Uint8List>? _bytesFuture;

  bool get _isImage =>
      widget.attachment.category == 'image' ||
      widget.attachment.mimeType.startsWith('image/');

  @override
  void initState() {
    super.initState();
    if (_isImage) {
      _bytesFuture = widget.fetchBytes(widget.url);
    }
  }

  @override
  void didUpdateWidget(covariant _AttachmentCard oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (_isImage &&
        (oldWidget.url != widget.url ||
            oldWidget.fetchBytes != widget.fetchBytes ||
            _bytesFuture == null)) {
      _bytesFuture = widget.fetchBytes(widget.url);
    }
  }

  Widget _buildDownload(BuildContext context) {
    // Shared views only have workspace-relative paths they cannot fetch.
    if (!widget.url.startsWith('http')) return const SizedBox.shrink();
    return IconButton(
      tooltip: 'Download ${widget.attachment.name}',
      visualDensity: VisualDensity.compact,
      padding: const EdgeInsets.all(6),
      constraints: const BoxConstraints(minWidth: 30, minHeight: 30),
      icon: Icon(
        LucideIcons.download,
        size: 14,
        color: context.tokens.textSecondary,
      ),
      onPressed: () => downloadWithToast(
        context,
        filename: widget.attachment.name,
        write: (file) => widget.downloadToFile(widget.url, file),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final t = context.tokens;
    final attachment = widget.attachment;
    final sizeLabel = attachment.size < 1024
        ? '${attachment.size} B'
        : attachment.size < 1024 * 1024
            ? '${(attachment.size / 1024).toStringAsFixed(1)} KB'
            : '${(attachment.size / (1024 * 1024)).toStringAsFixed(1)} MB';

    if (_isImage) {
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
              future: _bytesFuture,
              builder: (ctx, snap) {
                if (snap.hasError) {
                  return SizedBox(
                    height: 120,
                    width: 220,
                    child: Center(
                      child: Icon(
                        LucideIcons.imageOff,
                        size: 24,
                        color: t.textMuted,
                      ),
                    ),
                  );
                }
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
                final bytes = snap.data!;
                return MouseRegion(
                  cursor: SystemMouseCursors.click,
                  child: GestureDetector(
                    onTap: () => showImageLightboxDialog(
                      ctx,
                      bytes: bytes,
                      title: attachment.name,
                    ),
                    child: Image.memory(
                      bytes,
                      fit: BoxFit.cover,
                      height: 180,
                      width: 260,
                      errorBuilder: (_, _, _) => SizedBox(
                        height: 120,
                        width: 220,
                        child: Center(
                          child: Icon(
                            LucideIcons.imageOff,
                            size: 24,
                            color: t.textMuted,
                          ),
                        ),
                      ),
                    ),
                  ),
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
                  _buildDownload(context),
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
            child: Icon(
              attachment.category == 'video' ||
                      attachment.mimeType.startsWith('video/')
                  ? LucideIcons.film
                  : LucideIcons.fileText,
              size: 16,
              color: t.textSecondary,
            ),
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
          _buildDownload(context),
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
    this.decisions = const {},
    this.onOpenWorkspaceFile,
  });

  final List<_WorkEntry> entries;
  final bool isLive;
  final Map<String, String> decisions;
  final void Function(String path, {int? line})? onOpenWorkspaceFile;

  @override
  State<_WorkSectionCard> createState() => _WorkSectionCardState();
}

class _WorkSectionCardState extends State<_WorkSectionCard>
    with SingleTickerProviderStateMixin {
  static const int _collapsedVisibleEntries = 3;
  static const double _entryGap = 6.0;
  static const double _contentPad = 6.0;
  static const double _fallbackCollapsedMaxH = 132.0;

  bool _expanded = false;
  final ScrollController _scrollCtrl = ScrollController();
  bool _stickToBottom = true;
  late final AnimationController _expandCtrl;
  final GlobalKey _contentKey = GlobalKey();
  final Map<String, GlobalKey> _entryKeys = {};
  double _collapsedMaxH = _fallbackCollapsedMaxH;
  double _animCollapsedH = _fallbackCollapsedMaxH;
  double _animExpandedH = _fallbackCollapsedMaxH;
  double _animStartScroll = 0.0;

  GlobalKey _keyForEntry(String id) =>
      _entryKeys.putIfAbsent(id, () => GlobalKey());

  void _pruneEntryKeys() {
    final ids = widget.entries.map((e) => e.id).toSet();
    _entryKeys.removeWhere((k, _) => !ids.contains(k));
  }

  void _measureCollapsedHeight() {
    final count = widget.entries.length;
    if (count == 0) return;
    final start = math.max(0, count - _collapsedVisibleEntries);
    final visibleCount = count - start;
    var sum = 0.0;
    for (var i = start; i < count; i++) {
      final ctx = _entryKeys[widget.entries[i].id]?.currentContext;
      final box = ctx?.findRenderObject() as RenderBox?;
      if (box == null || !box.hasSize) return;
      sum += box.size.height;
    }
    final nextH =
        sum + (_entryGap * (visibleCount - 1)) + (_contentPad * 2);
    if (nextH > 0 && (nextH - _collapsedMaxH).abs() > 0.5 && mounted) {
      setState(() => _collapsedMaxH = nextH);
    }
  }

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
    _pruneEntryKeys();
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
      if (!mounted || _expanded || _expandCtrl.isAnimating) return;
      _measureCollapsedHeight();
      if (!_scrollCtrl.hasClients) return;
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
      final collapsedH = math.min(_collapsedMaxH, fullH);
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
      decision: widget.decisions[toolEntry.tool.toolCallId],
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
      padding: const EdgeInsets.all(_contentPad),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          for (var i = 0; i < count; i++) ...[
            if (i > 0) const SizedBox(height: _entryGap),
            KeyedSubtree(
              key: _keyForEntry(widget.entries[i].id),
              child: _buildEntryWidget(widget.entries[i]),
            ),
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
        constraints: BoxConstraints(maxHeight: _collapsedMaxH),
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
                    Expanded(
                      child: count > 3 && isWide
                          ? Padding(
                              padding: const EdgeInsets.only(left: 8),
                              child: Text(
                                _expanded
                                    ? 'All $count steps'
                                    : 'Latest 3 of $count',
                                overflow: TextOverflow.ellipsis,
                                maxLines: 1,
                                style: TextStyle(
                                  fontSize: 11.5,
                                  color: t.textMuted,
                                ),
                              ),
                            )
                          : const SizedBox.shrink(),
                    ),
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
            ClipRect(
              child: Material(
                type: MaterialType.transparency,
                child: body,
              ),
            ),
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
                child: Text(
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
    this.decision,
    this.onOpenWorkspaceFile,
  });

  final ToolCallItem tool;
  final String? decision;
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
                  if (widget.decision != null) ...[
                    Text(
                      widget.decision!,
                      style: TextStyle(fontSize: 11.5, color: t.textMuted),
                    ),
                    const SizedBox(width: 8),
                  ],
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
                        child: Text(
                          _safePrettyJson(tool.rawInput),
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
                        decoration: BoxDecoration(
                          color: t.codeBg,
                          borderRadius: BorderRadius.circular(8),
                          border: Border.all(color: t.border),
                        ),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            if (part.path != null)
                              Container(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 10,
                                  vertical: 6,
                                ),
                                decoration: BoxDecoration(
                                  border: Border(
                                    bottom: BorderSide(color: t.border),
                                  ),
                                ),
                                child: Text(
                                  part.path!,
                                  style: TextStyle(
                                    fontFamily: 'JetBrainsMono',
                                    fontSize: 10.5,
                                    color: t.textSecondary,
                                  ),
                                ),
                              ),
                            ConstrainedBox(
                              constraints: const BoxConstraints(maxHeight: 208),
                              child: SingleChildScrollView(
                                padding: const EdgeInsets.all(10),
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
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
                              ),
                            ),
                          ],
                        ),
                      )
                    else if (part.type == 'image')
                      _ToolImagePreview(
                        base64Data: part.data,
                        mimeType: part.mimeType,
                        label: part.path ?? part.uri ?? tool.title,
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
                          child: Text(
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
                    if (tool.rawOutput is Map &&
                        (tool.rawOutput as Map)['kind'] == 'image')
                      _ToolImagePreview(
                        base64Data: (tool.rawOutput as Map)['data']?.toString(),
                        mimeType:
                            (tool.rawOutput as Map)['mimeType']?.toString(),
                        label: (tool.rawOutput as Map)['path']?.toString() ??
                            (tool.rawOutput as Map)['name']?.toString() ??
                            tool.title,
                      )
                    else
                      Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          Text(
                            'OUTPUT',
                            style: TextStyle(
                              fontSize: 10,
                              fontWeight: FontWeight.w600,
                              letterSpacing: 0.8,
                              color: t.textMuted,
                            ),
                          ),
                          const SizedBox(height: 4),
                          Container(
                            constraints: const BoxConstraints(maxHeight: 200),
                            padding: const EdgeInsets.all(10),
                            decoration: BoxDecoration(
                              color: t.codeBg,
                              borderRadius: BorderRadius.circular(8),
                            ),
                            child: SingleChildScrollView(
                              child: Text(
                                _safePrettyJson(tool.rawOutput),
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
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _ToolImagePreview extends StatelessWidget {
  const _ToolImagePreview({
    required this.label,
    this.base64Data,
    this.mimeType,
  });

  final String? base64Data;
  final String? mimeType;
  final String label;

  @override
  Widget build(BuildContext context) {
    final t = context.tokens;
    final bytes = _tryDecodeBase64Image(base64Data);
    return Container(
      margin: const EdgeInsets.only(bottom: 6),
      padding: const EdgeInsets.all(8),
      decoration: BoxDecoration(
        color: t.codeBg,
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: t.border),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          if (bytes != null)
            MouseRegion(
              cursor: SystemMouseCursors.click,
              child: GestureDetector(
                onTap: () => showImageLightboxDialog(
                  context,
                  bytes: bytes,
                  title: label,
                ),
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(6),
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(
                      maxWidth: 320,
                      maxHeight: 220,
                    ),
                    child: Image.memory(
                      bytes,
                      fit: BoxFit.contain,
                      errorBuilder: (_, _, _) => Padding(
                        padding: const EdgeInsets.all(16),
                        child: Icon(
                          LucideIcons.imageOff,
                          size: 24,
                          color: t.textMuted,
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          if (bytes != null) const SizedBox(height: 6),
          Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(LucideIcons.image, size: 13, color: t.textSecondary),
              const SizedBox(width: 6),
              Flexible(
                child: Text(
                  mimeType != null && mimeType!.isNotEmpty
                      ? '$label ($mimeType)'
                      : label,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontFamily: 'JetBrainsMono',
                    fontSize: 11,
                    color: t.textSecondary,
                  ),
                ),
              ),
            ],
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
                    if (widget.isStreaming && !allDone) ...[
                      const SizedBox(width: 8),
                      SizedBox(
                        width: 11,
                        height: 11,
                        child: CircularProgressIndicator(
                          strokeWidth: 1.6,
                          color: t.textMuted,
                        ),
                      ),
                    ],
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
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Row(
                                  children: [
                                    Expanded(
                                      child: Text(
                                        step.content,
                                        style: TextStyle(
                                          fontSize: 13,
                                          fontWeight: step.status == 'in_progress'
                                              ? FontWeight.w600
                                              : FontWeight.w400,
                                          decoration:
                                              step.status == 'completed' ||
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
                                    if (step.priority.toLowerCase() == 'high')
                                      Container(
                                        margin: const EdgeInsets.only(left: 6),
                                        padding: const EdgeInsets.symmetric(
                                          horizontal: 5,
                                          vertical: 1,
                                        ),
                                        decoration: BoxDecoration(
                                          color: const Color(0x1AF43F5E),
                                          borderRadius:
                                              BorderRadius.circular(4),
                                        ),
                                        child: const Text(
                                          'High',
                                          style: TextStyle(
                                            fontSize: 9.5,
                                            fontWeight: FontWeight.w600,
                                            color: Color(0xFFFB7185),
                                          ),
                                        ),
                                      ),
                                  ],
                                ),
                                if (step.status == 'in_progress' &&
                                    step.activeForm != null &&
                                    step.activeForm!.trim().isNotEmpty)
                                  Padding(
                                    padding: const EdgeInsets.only(top: 1),
                                    child: Text(
                                      step.activeForm!.trim(),
                                      style: TextStyle(
                                        fontSize: 11,
                                        color: t.textMuted,
                                      ),
                                    ),
                                  ),
                              ],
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
    if (status == 'cancelled') {
      return Icon(
        LucideIcons.circleMinus,
        size: 14,
        color: t.textMuted,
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
    super.key,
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
                    'This ACP harness needs your approval before running this action.',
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
                              shape: RoundedRectangleBorder(
                                borderRadius: BorderRadius.circular(8),
                              ),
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
                              shape: RoundedRectangleBorder(
                                borderRadius: BorderRadius.circular(8),
                              ),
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

  IconData _iconForArtifactType(String type) {
    switch (type.toLowerCase()) {
      case 'html':
        return LucideIcons.globe;
      case 'svg':
      case 'image':
        return LucideIcons.image;
      case 'mermaid':
        return LucideIcons.gitBranch;
      case 'markdown':
        return LucideIcons.fileText;
      case 'csv':
        return LucideIcons.table;
      case 'react':
      case 'code':
      default:
        return LucideIcons.code2;
    }
  }

  @override
  Widget build(BuildContext context) {
    final t = context.tokens;
    return SpringTapScale(
      onTap: onOpen,
      scaleDown: 0.99,
      child: Container(
        constraints: const BoxConstraints(maxWidth: 448),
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
              child: Icon(
                _iconForArtifactType(artifact.type),
                size: 17,
                color: t.text,
              ),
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
