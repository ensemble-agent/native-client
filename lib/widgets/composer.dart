import 'dart:io';
import 'dart:math';
import 'package:desktop_drop/desktop_drop.dart';
import 'package:file_selector/file_selector.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:image_picker/image_picker.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import '../models/ensemble_types.dart';
import '../theme/ensemble_theme.dart';
import 'spring_animations.dart';
import 'themed_select.dart';

class ComposerBox extends StatefulWidget {
  const ComposerBox({
    super.key,
    required this.input,
    this.inputRevision = 0,
    required this.isStreaming,
    required this.fileUploadsEnabled,
    required this.voiceInputEnabled,
    required this.liveVoiceEnabled,
    required this.isRecordingVoice,
    required this.transcribingVoice,
    required this.isLiveCallActive,
    required this.pendingAttachments,
    required this.permissionPolicy,
    required this.maxPermissionPolicy,
    required this.runtimeState,
    required this.contextUsage,
    required this.autoCompactEnabled,
    required this.hasConversation,
    required this.onInputChanged,
    required this.onSend,
    required this.onCancelTurn,
    required this.onChangePermissionPolicy,
    required this.onChangeMode,
    required this.onAttachBytes,
    required this.onRemoveAttachment,
    required this.onCompactContext,
    required this.onToggleVoiceInput,
    required this.onToggleLiveCall,
    this.canShareDevice = false,
    this.isDeviceShared = false,
    this.onToggleShareDevice,
  });

  final String input;
  final int inputRevision;
  final bool isStreaming;
  final bool fileUploadsEnabled;
  final bool voiceInputEnabled;
  final bool liveVoiceEnabled;
  final bool isRecordingVoice;
  final bool transcribingVoice;
  final bool isLiveCallActive;
  final List<PendingComposerAttachment> pendingAttachments;
  final PermissionPolicy permissionPolicy;
  final PermissionPolicy maxPermissionPolicy;
  final SessionRuntimeState? runtimeState;
  final ConversationContextUsage? contextUsage;
  final bool autoCompactEnabled;
  final bool hasConversation;

  final ValueChanged<String> onInputChanged;
  final void Function(String text, {String deliveryMode}) onSend;
  final VoidCallback onCancelTurn;
  final ValueChanged<PermissionPolicy> onChangePermissionPolicy;
  final ValueChanged<String> onChangeMode;
  final Future<void> Function({
    required String name,
    required Uint8List bytes,
    String? mimeType,
    String? filePath,
  }) onAttachBytes;
  final ValueChanged<String> onRemoveAttachment;
  final Future<void> Function() onCompactContext;
  final VoidCallback onToggleVoiceInput;
  final VoidCallback onToggleLiveCall;
  final bool canShareDevice;
  final bool isDeviceShared;
  final VoidCallback? onToggleShareDevice;

  @override
  State<ComposerBox> createState() => _ComposerBoxState();
}

enum _AttachChoice { photoGallery, takePhoto, pickFile }

class _ComposerBoxState extends State<ComposerBox> {
  late final TextEditingController _textCtrl;
  final FocusNode _focusNode = FocusNode();
  final FocusNode _keyboardListenerFocusNode = FocusNode(skipTraversal: true);
  final ImagePicker _imagePicker = ImagePicker();
  bool _dragOver = false;
  bool _ctrlHeld = false;

  @override
  void initState() {
    super.initState();
    _textCtrl = TextEditingController(text: widget.input);
  }

  @override
  void didUpdateWidget(covariant ComposerBox oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.inputRevision != oldWidget.inputRevision &&
        widget.input != _textCtrl.text) {
      _textCtrl.value = TextEditingValue(
        text: widget.input,
        selection: TextSelection.collapsed(offset: widget.input.length),
      );
    }
  }

  @override
  void dispose() {
    _textCtrl.dispose();
    _focusNode.dispose();
    _keyboardListenerFocusNode.dispose();
    super.dispose();
  }

  Future<void> _handleAttachChoice(_AttachChoice choice) async {
    switch (choice) {
      case _AttachChoice.photoGallery:
        final picked = await _imagePicker.pickMultiImage();
        for (final x in picked) {
          final bytes = await x.readAsBytes();
          await widget.onAttachBytes(
            name: x.name,
            bytes: bytes,
            mimeType: x.mimeType ?? detectMimeType(x.name),
            filePath: x.path,
          );
        }
        return;
      case _AttachChoice.takePhoto:
        final x = await _imagePicker.pickImage(source: ImageSource.camera);
        if (x != null) {
          final bytes = await x.readAsBytes();
          await widget.onAttachBytes(
            name: x.name.isNotEmpty
                ? x.name
                : 'photo-${DateTime.now().millisecondsSinceEpoch}.jpg',
            bytes: bytes,
            mimeType: x.mimeType ?? 'image/jpeg',
            filePath: x.path,
          );
        }
        return;
      case _AttachChoice.pickFile:
        final files = await openFiles();
        for (final f in files) {
          final bytes = await f.readAsBytes();
          await widget.onAttachBytes(
            name: f.name,
            bytes: bytes,
            mimeType: f.mimeType,
            filePath: f.path,
          );
        }
        return;
    }
  }

  @override
  Widget build(BuildContext context) {
    final t = context.tokens;
    final hasAnyPendingReady = widget.pendingAttachments.any(
      (p) => p.status == 'ready' || p.status == 'staged',
    );
    final hasUploading =
        widget.pendingAttachments.any((p) => p.status == 'uploading');

    final modesState = widget.runtimeState?.modes;
    final modes = modesState?.availableModes;
    final clampedPermissionPolicy = clampPermissionPolicy(
      widget.permissionPolicy,
      widget.maxPermissionPolicy,
    );
    final showPermissionPolicyControl = shouldShowPermissionPolicyControl(
      modes,
      modesState?.currentModeId,
      clampedPermissionPolicy,
    );
    final usesAgentPermModes =
        isAgentPermissionModeList(modes) && !showPermissionPolicyControl;
    final allowedModes = modes
        ?.where(
          (m) => isPermissionPolicyAllowed(
            derivePermissionPolicyForMode(m.id, PermissionPolicy.ask),
            widget.maxPermissionPolicy,
          ),
        )
        .toList();

    bool computeCanSend(String text) {
      final hasContent = text.trim().isNotEmpty || hasAnyPendingReady;
      return !hasUploading && hasContent;
    }

    final box = Container(
      padding: const EdgeInsets.fromLTRB(12, 8, 12, 10),
      decoration: BoxDecoration(
        color: t.surface,
        borderRadius: BorderRadius.circular(28),
        border: Border.all(
          color: _dragOver ? const Color(0xFF0EA5E9) : t.border,
          width: _dragOver ? 1.5 : 1.0,
        ),
        boxShadow: const [
          BoxShadow(
            color: Color(0x14000000),
            blurRadius: 12,
            offset: Offset(0, 3),
          ),
        ],
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          SpringCollapse(
            visible: widget.pendingAttachments.isNotEmpty,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(4, 2, 4, 8),
              child: Align(
                alignment: Alignment.centerLeft,
                child: Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    for (final att in widget.pendingAttachments)
                      _PendingAttachmentChip(
                        item: att,
                        onRemove: () => widget.onRemoveAttachment(att.localId),
                      ),
                  ],
                ),
              ),
            ),
          ),
          CallbackShortcuts(
            bindings: {
              const SingleActivator(LogicalKeyboardKey.enter): () {
                if (!Platform.isAndroid && computeCanSend(_textCtrl.text)) {
                  widget.onSend(_textCtrl.text, deliveryMode: 'steer');
                }
              },
              const SingleActivator(LogicalKeyboardKey.enter, control: true):
                  () {
                if (computeCanSend(_textCtrl.text)) {
                  widget.onSend(
                    _textCtrl.text,
                    deliveryMode: widget.isStreaming ? 'queue' : 'steer',
                  );
                }
              },
            },
            child: KeyboardListener(
              focusNode: _keyboardListenerFocusNode,
              onKeyEvent: (evt) {
                final held = HardwareKeyboard.instance.isControlPressed;
                if (held != _ctrlHeld) {
                  setState(() => _ctrlHeld = held);
                }
              },
              child: TextField(
                controller: _textCtrl,
                focusNode: _focusNode,
                minLines: 1,
                maxLines: 6,
                textInputAction: Platform.isAndroid
                    ? TextInputAction.newline
                    : TextInputAction.send,
                onChanged: widget.onInputChanged,
                style: TextStyle(
                  fontSize: 15.5,
                  height: 1.5,
                  color: t.text,
                ),
                decoration: InputDecoration(
                  hintText: widget.isStreaming
                      ? 'Steer active response (Enter) · Hold Ctrl to queue'
                      : widget.isRecordingVoice
                          ? 'Recording voice...'
                          : 'Ask anything',
                  hintStyle: TextStyle(
                    color: widget.isRecordingVoice
                        ? const Color(0xFFF43F5E)
                        : t.textMuted,
                  ),
                  border: InputBorder.none,
                  isDense: true,
                  contentPadding: const EdgeInsets.symmetric(
                    horizontal: 8,
                    vertical: 8,
                  ),
                ),
              ),
            ),
          ),
          const SizedBox(height: 4),
          LayoutBuilder(
            builder: (context, constraints) {
              final isCompact = constraints.maxWidth < 460;
              final gap = isCompact ? 4.0 : 6.0;
              final leftControls = <Widget>[
                if (widget.fileUploadsEnabled)
                  EnsembleThemedDropdown<_AttachChoice>(
                    minWidth: 220,
                    maxWidth: 260,
                    onSelected: _handleAttachChoice,
                    options: [
                      if (Platform.isAndroid || Platform.isMacOS) ...[
                        const ThemedSelectOption(
                          value: _AttachChoice.photoGallery,
                          label: 'Choose Photo',
                          description: 'Pick an image from your library',
                          icon: LucideIcons.image,
                        ),
                        if (Platform.isAndroid)
                          const ThemedSelectOption(
                            value: _AttachChoice.takePhoto,
                            label: 'Take Photo',
                            description: 'Capture with camera',
                            icon: LucideIcons.camera,
                          ),
                      ],
                      const ThemedSelectOption(
                        value: _AttachChoice.pickFile,
                        label: 'Choose File',
                        description: 'Attach code, documents, or PDFs',
                        icon: LucideIcons.filePlus,
                      ),
                    ],
                    triggerBuilder: (_, toggle, isOpen) => Tooltip(
                      message: 'Attach photo or file',
                      child: InkWell(
                        mouseCursor: SystemMouseCursors.click,
                        onTap: toggle,
                        borderRadius: BorderRadius.circular(999),
                        child: Container(
                          width: 32,
                          height: 32,
                          decoration: BoxDecoration(
                            color: isOpen ? t.surfaceHover : Colors.transparent,
                            shape: BoxShape.circle,
                          ),
                          child: Icon(
                            LucideIcons.paperclip,
                            size: 16.5,
                            color: t.textSecondary,
                          ),
                        ),
                      ),
                    ),
                  ),
                if (showPermissionPolicyControl) ...[
                  if (widget.fileUploadsEnabled) SizedBox(width: isCompact ? 4 : 4),
                  _PermissionPillMenu(
                    value: clampedPermissionPolicy,
                    maxAllowed: widget.maxPermissionPolicy,
                    compact: isCompact,
                    onSelected: widget.onChangePermissionPolicy,
                  ),
                ],
                if (allowedModes != null && allowedModes.isNotEmpty) ...[
                  if (widget.fileUploadsEnabled || showPermissionPolicyControl)
                    SizedBox(width: gap),
                  _ModePillMenu(
                    modes: allowedModes,
                    currentModeId: modesState!.currentModeId,
                    usesPermIcons: usesAgentPermModes,
                    compact: isCompact,
                    onSelected: widget.onChangeMode,
                  ),
                ],
                if (widget.canShareDevice) ...[
                  if (widget.fileUploadsEnabled ||
                      showPermissionPolicyControl ||
                      (allowedModes != null && allowedModes.isNotEmpty))
                    SizedBox(width: gap),
                  _ShareDevicePill(
                    attached: widget.isDeviceShared,
                    compact: isCompact,
                    onTap: widget.onToggleShareDevice,
                  ),
                ],
              ];

              return Row(
                crossAxisAlignment: CrossAxisAlignment.center,
                children: [
                  Expanded(
                    child: Align(
                      alignment: Alignment.centerLeft,
                      child: isCompact
                          ? FittedBox(
                              fit: BoxFit.scaleDown,
                              alignment: Alignment.centerLeft,
                              child: Row(
                                mainAxisSize: MainAxisSize.min,
                                crossAxisAlignment: CrossAxisAlignment.center,
                                children: leftControls,
                              ),
                            )
                          : SingleChildScrollView(
                              scrollDirection: Axis.horizontal,
                              child: Row(
                                mainAxisSize: MainAxisSize.min,
                                crossAxisAlignment: CrossAxisAlignment.center,
                                children: leftControls,
                              ),
                            ),
                    ),
                  ),
                  const SizedBox(width: 6),
                  ValueListenableBuilder<TextEditingValue>(
                    valueListenable: _textCtrl,
                    builder: (context, textVal, _) {
                      final text = textVal.text;
                      final hasContent =
                          text.trim().isNotEmpty || hasAnyPendingReady;
                      final canSend = !hasUploading && hasContent;
                      return Row(
                        mainAxisSize: MainAxisSize.min,
                        crossAxisAlignment: CrossAxisAlignment.center,
                        children: [
                          if (widget.contextUsage != null)
                            _ContextRingButton(
                              usage: widget.contextUsage!,
                              draftText: text,
                              autoCompactEnabled: widget.autoCompactEnabled,
                              isStreaming: widget.isStreaming,
                              hasConversation: widget.hasConversation,
                              onCompact: widget.onCompactContext,
                            ),
                          if (widget.voiceInputEnabled &&
                              !widget.isStreaming) ...[
                            const SizedBox(width: 4),
                            _MicButton(
                              isRecording: widget.isRecordingVoice,
                              isTranscribing: widget.transcribingVoice,
                              onTap: widget.onToggleVoiceInput,
                            ),
                          ],
                          if (widget.liveVoiceEnabled &&
                              !widget.isStreaming &&
                              (!hasContent || widget.isLiveCallActive)) ...[
                            SizedBox(width: gap),
                            SpringTapScale(
                              onTap: widget.onToggleLiveCall,
                              child: AnimatedContainer(
                                duration: const Duration(milliseconds: 200),
                                width: 34,
                                height: 34,
                                decoration: BoxDecoration(
                                  color: widget.isLiveCallActive
                                      ? const Color(0xFFE11D48)
                                      : t.text,
                                  shape: BoxShape.circle,
                                ),
                                child: Icon(
                                  widget.isLiveCallActive
                                      ? LucideIcons.phoneOff
                                      : LucideIcons.phone,
                                  size: 16,
                                  color: widget.isLiveCallActive
                                      ? Colors.white
                                      : t.bg,
                                ),
                              ),
                            ),
                          ],
                          if (widget.isStreaming && hasContent) ...[
                            SizedBox(width: gap),
                            SpringTapScale(
                              onTap: () => widget.onSend(
                                text,
                                deliveryMode: _ctrlHeld ? 'queue' : 'steer',
                              ),
                              child: Container(
                                height: 32,
                                padding: EdgeInsets.symmetric(
                                  horizontal: isCompact ? 9 : 12,
                                ),
                                decoration: BoxDecoration(
                                  color: _ctrlHeld
                                      ? const Color(0xFF059669)
                                      : t.bg,
                                  borderRadius: BorderRadius.circular(999),
                                  border: _ctrlHeld
                                      ? null
                                      : Border.all(color: t.border),
                                ),
                                child: Row(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    Icon(
                                      _ctrlHeld
                                          ? LucideIcons.listPlus
                                          : LucideIcons.cornerDownRight,
                                      size: 14,
                                      color: _ctrlHeld ? Colors.white : t.text,
                                    ),
                                    const SizedBox(width: 5),
                                    Text(
                                      _ctrlHeld ? 'Queue' : 'Steer',
                                      style: TextStyle(
                                        fontSize: 12,
                                        fontWeight: FontWeight.w600,
                                        color: _ctrlHeld ? Colors.white : t.text,
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            ),
                          ],
                          if (widget.isStreaming) ...[
                            SizedBox(width: gap),
                            SpringTapScale(
                              onTap: widget.onCancelTurn,
                              child: Container(
                                width: 36,
                                height: 36,
                                decoration: BoxDecoration(
                                  color: t.text,
                                  shape: BoxShape.circle,
                                ),
                                child: Icon(
                                  LucideIcons.square,
                                  size: 14,
                                  color: t.bg,
                                ),
                              ),
                            ),
                          ] else if (!widget.liveVoiceEnabled ||
                              hasContent) ...[
                            SizedBox(width: gap),
                            SpringTapScale(
                              onTap: canSend
                                  ? () =>
                                      widget.onSend(text, deliveryMode: 'steer')
                                  : null,
                              child: AnimatedOpacity(
                                duration: const Duration(milliseconds: 140),
                                opacity: canSend ? 1.0 : 0.3,
                                child: Container(
                                  width: 36,
                                  height: 36,
                                  decoration: BoxDecoration(
                                    color: t.text,
                                    shape: BoxShape.circle,
                                  ),
                                  child: Icon(
                                    LucideIcons.arrowUp,
                                    size: 18,
                                    color: t.bg,
                                  ),
                                ),
                              ),
                            ),
                          ],
                        ],
                      );
                    },
                  ),
                ],
              );
            },
          ),
        ],
      ),
    );

    if (Platform.isLinux || Platform.isWindows || Platform.isMacOS) {
      return DropTarget(
        onDragEntered: (_) => setState(() => _dragOver = true),
        onDragExited: (_) => setState(() => _dragOver = false),
        onDragDone: (details) async {
          setState(() => _dragOver = false);
          if (!widget.fileUploadsEnabled) return;
          for (final f in details.files) {
            final bytes = await f.readAsBytes();
            await widget.onAttachBytes(
              name: f.name,
              bytes: bytes,
              mimeType: f.mimeType,
              filePath: f.path,
            );
          }
        },
        child: box,
      );
    }
    return box;
  }
}

class _MicButton extends StatelessWidget {
  const _MicButton({
    required this.isRecording,
    required this.isTranscribing,
    required this.onTap,
  });

  final bool isRecording;
  final bool isTranscribing;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final t = context.tokens;
    return SpringTapScale(
      onTap: isTranscribing ? null : onTap,
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 180),
        width: 34,
        height: 34,
        decoration: BoxDecoration(
          color: isRecording
              ? const Color(0x26F43F5E)
              : Colors.transparent,
          shape: BoxShape.circle,
          border: isRecording
              ? Border.all(color: const Color(0xFFF43F5E))
              : null,
        ),
        child: Center(
          child: isTranscribing
              ? SizedBox(
                  width: 15,
                  height: 15,
                  child: CircularProgressIndicator(
                    strokeWidth: 1.8,
                    color: t.textSecondary,
                  ),
                )
              : Icon(
                  isRecording ? LucideIcons.square : LucideIcons.mic,
                  size: isRecording ? 13 : 17,
                  color: isRecording
                      ? const Color(0xFFF43F5E)
                      : t.textSecondary,
                ),
        ),
      ),
    );
  }
}

class _PendingAttachmentChip extends StatelessWidget {
  const _PendingAttachmentChip({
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
      padding: const EdgeInsets.fromLTRB(8, 6, 4, 6),
      decoration: BoxDecoration(
        color: isErr ? const Color(0x1AF43F5E) : t.bg,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(
          color: isErr ? const Color(0x66F43F5E) : t.border,
        ),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (isImg)
            ClipRRect(
              borderRadius: BorderRadius.circular(10),
              child: Image.memory(
                item.bytes!,
                width: 34,
                height: 34,
                fit: BoxFit.cover,
              ),
            )
          else
            Container(
              width: 32,
              height: 32,
              decoration: BoxDecoration(
                color: t.surface,
                borderRadius: BorderRadius.circular(10),
              ),
              child: Icon(
                LucideIcons.fileText,
                size: 15,
                color: t.textSecondary,
              ),
            ),
          const SizedBox(width: 8),
          ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 140),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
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
                      : item.status == 'error'
                          ? (item.error ?? 'Error')
                          : item.attachment != null
                              ? (item.attachment!.attachedToContext
                                  ? 'Context + uploads'
                                  : '/workspace/uploads')
                              : 'Ready to upload',
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(fontSize: 10, color: t.textMuted),
                ),
              ],
            ),
          ),
          const SizedBox(width: 4),
          if (item.status == 'uploading')
            Padding(
              padding: const EdgeInsets.all(8),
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
            MouseRegion(
              cursor: SystemMouseCursors.click,
              child: GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTap: onRemove,
                child: SizedBox(
                  width: 32,
                  height: 32,
                  child: Center(
                    child: Container(
                      width: 22,
                      height: 22,
                      decoration: BoxDecoration(
                        color: t.surfaceHover,
                        shape: BoxShape.circle,
                      ),
                      child: Icon(LucideIcons.x, size: 12.5, color: t.text),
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

class _ShareDevicePill extends StatelessWidget {
  const _ShareDevicePill({
    required this.attached,
    required this.onTap,
    this.compact = false,
  });

  final bool attached;
  final VoidCallback? onTap;
  final bool compact;

  @override
  Widget build(BuildContext context) {
    final t = context.tokens;
    final accentFg =
        t.isDark ? EnsembleTokens.mint : const Color(0xFF047857);
    final fg = attached ? accentFg : t.textSecondary;
    final iconData =
        Platform.isAndroid ? LucideIcons.smartphone : LucideIcons.monitor;

    return Semantics(
      button: true,
      toggled: attached,
      label: 'Share this device',
      child: Tooltip(
        message: attached
            ? 'Sharing this device with the active chat — click to detach'
            : 'Share this device so the assistant can run local tools in this chat',
        child: InkWell(
          key: const ValueKey('share-device-toggle'),
          mouseCursor: SystemMouseCursors.click,
          onTap: onTap,
          borderRadius: BorderRadius.circular(999),
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 160),
            width: compact ? 32 : null,
            height: 32,
            padding: compact
                ? EdgeInsets.zero
                : const EdgeInsets.symmetric(horizontal: 10),
            decoration: BoxDecoration(
              color: attached
                  ? EnsembleTokens.mint.withValues(alpha: 0.14)
                  : Colors.transparent,
              borderRadius: BorderRadius.circular(999),
              border: Border.all(
                color: attached
                    ? EnsembleTokens.mint.withValues(alpha: 0.55)
                    : t.border,
              ),
            ),
            child: compact
                ? Center(
                    child: Icon(
                      iconData,
                      size: 15,
                      color: fg,
                    ),
                  )
                : Row(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.center,
                    children: [
                      Icon(
                        iconData,
                        size: 13.5,
                        color: fg,
                      ),
                      const SizedBox(width: 5),
                      Text(
                        'Share this device',
                        style: TextStyle(
                          fontSize: 12,
                          fontWeight:
                              attached ? FontWeight.w600 : FontWeight.w500,
                          height: 1.0,
                          color: fg,
                        ),
                      ),
                    ],
                  ),
          ),
        ),
      ),
    );
  }
}

class _PermissionPillMenu extends StatelessWidget {
  const _PermissionPillMenu({
    required this.value,
    required this.maxAllowed,
    required this.onSelected,
    this.compact = false,
  });

  final PermissionPolicy value;
  final PermissionPolicy maxAllowed;
  final ValueChanged<PermissionPolicy> onSelected;
  final bool compact;

  String _description(PermissionPolicy p) {
    switch (p) {
      case PermissionPolicy.ask:
        return 'Confirm file edits and shell commands';
      case PermissionPolicy.autoRead:
        return 'Auto-allow reads; ask before writes or commands';
      case PermissionPolicy.autoAll:
        return 'Run tools automatically without prompting';
    }
  }

  IconData _iconFor(PermissionPolicy p) {
    switch (p) {
      case PermissionPolicy.ask:
        return LucideIcons.shield;
      case PermissionPolicy.autoRead:
        return LucideIcons.eye;
      case PermissionPolicy.autoAll:
        return LucideIcons.zap;
    }
  }

  @override
  Widget build(BuildContext context) {
    final t = context.tokens;
    final allowed = PermissionPolicy.values
        .where((p) => isPermissionPolicyAllowed(p, maxAllowed))
        .toList();

    return EnsembleThemedDropdown<PermissionPolicy>(
      selectedValue: value,
      minWidth: 245,
      maxWidth: 295,
      options: [
        for (final p in allowed)
          ThemedSelectOption(
            value: p,
            label: p.label,
            description: _description(p),
            icon: _iconFor(p),
          ),
      ],
      onSelected: onSelected,
      triggerBuilder: (_, toggle, isOpen) => Semantics(
        button: true,
        label: 'Permissions: ${value.label}',
        child: Tooltip(
          message: 'Permissions: ${value.label}',
          child: InkWell(
            key: const ValueKey('permission-policy-toggle'),
            mouseCursor: SystemMouseCursors.click,
            onTap: toggle,
            borderRadius: BorderRadius.circular(999),
            child: Container(
              height: 32,
              padding: EdgeInsets.symmetric(horizontal: compact ? 8 : 10),
              decoration: BoxDecoration(
                color: isOpen ? t.surfaceHover : Colors.transparent,
                borderRadius: BorderRadius.circular(999),
                border: Border.all(color: t.border),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.center,
                children: [
                  Icon(
                    compact ? _iconFor(value) : LucideIcons.shield,
                    size: 13.5,
                    color: t.textSecondary,
                  ),
                  if (!compact) ...[
                    const SizedBox(width: 5),
                    Text(
                      value == PermissionPolicy.ask
                          ? 'Ask'
                          : value == PermissionPolicy.autoRead
                              ? 'Auto-read'
                              : 'Auto-all',
                      style: TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w500,
                        height: 1.0,
                        color: t.textSecondary,
                      ),
                    ),
                  ],
                  SizedBox(width: compact ? 2 : 3),
                  Icon(
                    LucideIcons.chevronDown,
                    size: compact ? 11 : 12,
                    color: t.textMuted,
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

class _ModePillMenu extends StatelessWidget {
  const _ModePillMenu({
    required this.modes,
    required this.currentModeId,
    required this.usesPermIcons,
    required this.onSelected,
    this.compact = false,
  });

  final List<AcpModeOption> modes;
  final String currentModeId;
  final bool usesPermIcons;
  final ValueChanged<String> onSelected;
  final bool compact;

  @override
  Widget build(BuildContext context) {
    final t = context.tokens;
    final current =
        modes.where((m) => m.id == currentModeId).firstOrNull ?? modes.first;

    return EnsembleThemedDropdown<String>(
      selectedValue: current.id,
      minWidth: 230,
      maxWidth: 285,
      options: [
        for (final m in modes)
          ThemedSelectOption(
            value: m.id,
            label: m.name,
            description: m.description,
            icon: usesPermIcons
                ? LucideIcons.shield
                : LucideIcons.slidersHorizontal,
          ),
      ],
      onSelected: onSelected,
      triggerBuilder: (_, toggle, isOpen) => Semantics(
        button: true,
        label: '${usesPermIcons ? 'Permissions' : 'Mode'}: ${current.name}',
        child: Tooltip(
          message: '${usesPermIcons ? 'Permissions' : 'Mode'}: ${current.name}',
          child: InkWell(
            key: const ValueKey('composer-mode-toggle'),
            mouseCursor: SystemMouseCursors.click,
            onTap: toggle,
            borderRadius: BorderRadius.circular(999),
            child: Container(
              height: 32,
              padding: EdgeInsets.symmetric(horizontal: compact ? 8 : 10),
              decoration: BoxDecoration(
                color: isOpen ? t.surfaceHover : Colors.transparent,
                borderRadius: BorderRadius.circular(999),
                border: Border.all(color: t.border),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.center,
                children: [
                  Icon(
                    usesPermIcons
                        ? LucideIcons.shield
                        : LucideIcons.slidersHorizontal,
                    size: 13.5,
                    color: t.textSecondary,
                  ),
                  if (!compact) ...[
                    const SizedBox(width: 6),
                    Text(
                      current.name,
                      style: TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w500,
                        height: 1.0,
                        color: t.textSecondary,
                      ),
                    ),
                  ],
                  SizedBox(width: compact ? 2 : 3),
                  Icon(
                    LucideIcons.chevronDown,
                    size: compact ? 11 : 12,
                    color: t.textMuted,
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

class _ContextRingButton extends StatelessWidget {
  const _ContextRingButton({
    required this.usage,
    required this.draftText,
    required this.autoCompactEnabled,
    required this.isStreaming,
    required this.hasConversation,
    required this.onCompact,
  });

  final ConversationContextUsage usage;
  final String draftText;
  final bool autoCompactEnabled;
  final bool isStreaming;
  final bool hasConversation;
  final Future<void> Function() onCompact;

  String _formatTokens(int n) {
    if (n >= 1000000) return '${(n / 1000000).toStringAsFixed(1)}M';
    if (n >= 1000) {
      return '${(n / 1000).toStringAsFixed(n >= 10000 ? 0 : 1)}k';
    }
    return '$n';
  }

  Color _segmentColor(String id) {
    switch (id) {
      case 'system':
      case 'prompt':
        return const Color(0xFF0EA5E9);
      case 'history':
      case 'messages':
        return const Color(0xFF8B5CF6);
      case 'files':
      case 'attachments':
        return const Color(0xFF10B981);
      case 'tools':
        return const Color(0xFF3B82F6);
      case 'thinking':
      case 'reasoning':
        return const Color(0xFFF59E0B);
      default:
        return const Color(0xFFA1A1AA);
    }
  }

  @override
  Widget build(BuildContext context) {
    final t = context.tokens;
    final draftTokens = draftText.isEmpty ? 0 : (draftText.length / 4).ceil();
    final totalUsed = usage.usedTokens + draftTokens;
    final win = max(1, usage.contextWindowTokens);
    final pct = ((totalUsed / win) * 100).clamp(0.0, 100.0);

    final ringColor = pct >= usage.thresholdPercent
        ? const Color(0xFFF43F5E)
        : pct >= max(50.0, usage.thresholdPercent - 20)
            ? const Color(0xFFF59E0B)
            : t.text;

    final popRingColor = pct >= usage.thresholdPercent
        ? const Color(0xFFF43F5E)
        : pct >= max(50.0, usage.thresholdPercent - 20)
            ? const Color(0xFFF59E0B)
            : EnsembleTokens.mint;

    return AnchoredPopoverButton(
      popoverWidth: min(310.0, MediaQuery.sizeOf(context).width - 24.0),
      targetAnchor: Alignment.topRight,
      followerAnchor: Alignment.bottomRight,
      offset: const Offset(0, -10),
      popoverBuilder: (ctx, close) {
        final popT = ctx.tokens;
        final popW = min(310.0, MediaQuery.sizeOf(ctx).width - 24.0);
        return Container(
          width: popW,
          padding: const EdgeInsets.all(14),
          decoration: BoxDecoration(
            color: popT.popover,
            borderRadius: BorderRadius.circular(18),
            border: Border.all(color: popT.border),
            boxShadow: const [
              BoxShadow(
                color: Color(0x4D000000),
                blurRadius: 28,
                offset: Offset(0, 10),
              ),
            ],
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  Text(
                    'Context Window',
                    style: TextStyle(
                      fontSize: 13.5,
                      fontWeight: FontWeight.w600,
                      color: popT.text,
                    ),
                  ),
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 7,
                      vertical: 2,
                    ),
                    decoration: BoxDecoration(
                      color: popRingColor.withValues(alpha: 0.14),
                      borderRadius: BorderRadius.circular(999),
                    ),
                    child: Text(
                      '${pct.toStringAsFixed(1)}%',
                      style: TextStyle(
                        fontFamily: 'JetBrainsMono',
                        fontSize: 11,
                        fontWeight: FontWeight.w600,
                        color: popRingColor,
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 3),
              Text(
                '${_formatTokens(totalUsed)} / ${_formatTokens(win)} tokens${autoCompactEnabled ? ' · Auto-compact at ${usage.thresholdPercent}%' : ''}',
                style: TextStyle(fontSize: 11.5, color: popT.textMuted),
              ),
              const SizedBox(height: 10),
              // Stacked multi-color progress bar with threshold marker
              LayoutBuilder(
                builder: (_, barConstraints) {
                  final barW = barConstraints.maxWidth;
                  final thrX =
                      (usage.thresholdPercent / 100.0).clamp(0.05, 0.98) * barW;
                  final nonEmptySegs =
                      usage.segments.where((s) => s.tokens > 0 || s.percent > 0).toList();
                  final rawSegWidths = [
                    for (final s in nonEmptySegs)
                      (max(0.8, s.percent) / 100.0) * barW,
                  ];
                  final totalSegW = rawSegWidths.fold<double>(0.0, (a, b) => a + b);
                  final scale = totalSegW > barW && totalSegW > 0
                      ? barW / totalSegW
                      : 1.0;

                  return SizedBox(
                    height: 14,
                    child: Stack(
                      clipBehavior: Clip.none,
                      alignment: Alignment.centerLeft,
                      children: [
                        Container(
                          height: 10,
                          width: barW,
                          decoration: BoxDecoration(
                            color: popT.bg,
                            borderRadius: BorderRadius.circular(999),
                            border: Border.all(color: popT.border),
                          ),
                          child: ClipRRect(
                            borderRadius: BorderRadius.circular(999),
                            child: Row(
                              crossAxisAlignment: CrossAxisAlignment.stretch,
                              children: [
                                if (nonEmptySegs.isNotEmpty)
                                  for (var i = 0; i < nonEmptySegs.length; i++)
                                    SizedBox(
                                      width: rawSegWidths[i] * scale,
                                      height: 10,
                                      child: ColoredBox(
                                        color: _segmentColor(nonEmptySegs[i].key),
                                      ),
                                    )
                                else if (totalUsed > 0)
                                  SizedBox(
                                    width: ((pct / 100.0) * barW).clamp(3.0, barW),
                                    height: 10,
                                    child: ColoredBox(color: popRingColor),
                                  ),
                              ],
                            ),
                          ),
                        ),
                        if (autoCompactEnabled)
                          Positioned(
                            left: thrX,
                            top: 0,
                            child: Container(
                              width: 2,
                              height: 14,
                              decoration: BoxDecoration(
                                color: popT.text.withValues(alpha: 0.72),
                                borderRadius: BorderRadius.circular(2),
                              ),
                            ),
                          ),
                      ],
                    ),
                  );
                },
              ),
              const SizedBox(height: 12),
              for (final seg in usage.segments)
                Padding(
                  padding: const EdgeInsets.only(bottom: 5),
                  child: Row(
                    children: [
                      Container(
                        width: 8,
                        height: 8,
                        decoration: BoxDecoration(
                          color: _segmentColor(seg.key),
                          shape: BoxShape.circle,
                        ),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          seg.label,
                          style: TextStyle(
                            fontSize: 12,
                            color: popT.textSecondary,
                          ),
                        ),
                      ),
                      Text(
                        '${_formatTokens(seg.tokens)} (${seg.percent}%)',
                        style: TextStyle(
                          fontFamily: 'JetBrainsMono',
                          fontSize: 11,
                          color: popT.text,
                        ),
                      ),
                    ],
                  ),
                ),
              if (hasConversation && usage.canCompact && !isStreaming) ...[
                const SizedBox(height: 8),
                SizedBox(
                  width: double.infinity,
                  child: OutlinedButton.icon(
                    onPressed: () {
                      close();
                      onCompact();
                    },
                    style: OutlinedButton.styleFrom(
                      foregroundColor: popT.text,
                      side: BorderSide(color: popT.border),
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(10),
                      ),
                      padding: const EdgeInsets.symmetric(vertical: 9),
                    ),
                    icon: Icon(
                      LucideIcons.minimize2,
                      size: 13.5,
                      color: popT.text,
                    ),
                    label: const Text(
                      'Compact Context',
                      style: TextStyle(fontSize: 12),
                    ),
                  ),
                ),
              ],
            ],
          ),
        );
      },
      builder: (_, toggle, isOpen) => Tooltip(
        message:
            'Context: ${_formatTokens(totalUsed)} / ${_formatTokens(win)} (${pct.toStringAsFixed(1)}%)',
        child: InkWell(
          mouseCursor: SystemMouseCursors.click,
          onTap: toggle,
          borderRadius: BorderRadius.circular(999),
          child: Container(
            width: 32,
            height: 32,
            decoration: BoxDecoration(
              color: isOpen ? t.surfaceHover : Colors.transparent,
              shape: BoxShape.circle,
            ),
            child: Center(
              child: SizedBox(
                width: 24,
                height: 24,
                child: CustomPaint(
                  painter: _ContextRingPainter(
                    progress: pct / 100.0,
                    trackColor: ringColor.withValues(alpha: 0.22),
                    fillColor: ringColor,
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _ContextRingPainter extends CustomPainter {
  const _ContextRingPainter({
    required this.progress,
    required this.trackColor,
    required this.fillColor,
  });

  final double progress;
  final Color trackColor;
  final Color fillColor;

  @override
  void paint(Canvas canvas, Size size) {
    final c = Offset(size.width / 2, size.height / 2);
    final r = (min(size.width, size.height) - 4) / 2;
    canvas.drawCircle(
      c,
      r,
      Paint()
        ..color = trackColor
        ..style = PaintingStyle.stroke
        ..strokeWidth = 3.2,
    );
    canvas.drawArc(
      Rect.fromCircle(center: c, radius: r),
      -pi / 2,
      2 * pi * progress.clamp(0.0, 1.0),
      false,
      Paint()
        ..color = fillColor
        ..style = PaintingStyle.stroke
        ..strokeCap = StrokeCap.round
        ..strokeWidth = 3.2,
    );
  }

  @override
  bool shouldRepaint(_ContextRingPainter oldDelegate) =>
      oldDelegate.progress != progress || oldDelegate.fillColor != fillColor;
}
