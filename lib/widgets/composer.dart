import 'dart:async';
import 'dart:io';
import 'dart:math';
import 'package:desktop_drop/desktop_drop.dart';
import 'package:file_selector/file_selector.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:image_picker/image_picker.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import '../models/ensemble_types.dart';
import '../services/clipboard_attachment_service.dart';
import '../theme/ensemble_theme.dart';
import 'image_lightbox.dart';
import 'live_markdown_prompt.dart';
import 'markdown_prompt_formatter.dart';
import 'spring_animations.dart';
import 'themed_select.dart';

enum ComposerSlashKind { prompt, skill }

class ComposerSlashSuggestion {
  const ComposerSlashSuggestion({
    required this.key,
    required this.slug,
    required this.name,
    required this.description,
    required this.badge,
    required this.kind,
    required this.composerText,
  });

  final String key;
  final String slug;
  final String name;
  final String description;
  final String badge;
  final ComposerSlashKind kind;
  final String composerText;
}

final RegExp _promptInputTokenRegex =
    RegExp(r'\{\{\s*input\s*\}\}', caseSensitive: false);

/// Formats a [CustomPrompt] for insertion into the composer, stripping any
/// `{{input}}` placeholder token so the user can type their input directly.
String formatPromptForComposer(CustomPrompt prompt) {
  return prompt.content.replaceAll(_promptInputTokenRegex, '').trim();
}

/// Formats a [CustomSkill] invocation prompt matching web's `src/App.tsx`.
String formatSkillForComposer(CustomSkill skill) {
  return 'Use the "${skill.name}" skill (.agents/skills/${skill.slug}/SKILL.md): ';
}

/// Builds matching `/` slash-command suggestions for enabled prompts and
/// effectively enabled skills.
List<ComposerSlashSuggestion> buildComposerSlashSuggestions({
  required String input,
  required List<CustomPrompt> prompts,
  required List<CustomSkill> skills,
}) {
  if (!input.startsWith('/') || RegExp(r'\s').hasMatch(input)) {
    return const [];
  }
  final term = input.substring(1).toLowerCase();
  final out = <ComposerSlashSuggestion>[];

  for (final p in prompts) {
    if (!p.enabled || p.slug.isEmpty) continue;
    if (term.isNotEmpty &&
        !p.slug.toLowerCase().startsWith(term) &&
        !p.name.toLowerCase().contains(term)) {
      continue;
    }
    out.add(
      ComposerSlashSuggestion(
        key: 'prompt:${p.id}',
        slug: p.slug,
        name: p.name,
        description: p.description.isNotEmpty ? p.description : p.name,
        badge: p.isGlobal ? 'Server Prompt' : 'My Prompt',
        kind: ComposerSlashKind.prompt,
        composerText: formatPromptForComposer(p),
      ),
    );
  }

  for (final s in skills) {
    if (!s.isEffectiveEnabled || s.slug.isEmpty) continue;
    if (term.isNotEmpty &&
        !s.slug.toLowerCase().startsWith(term) &&
        !s.name.toLowerCase().contains(term)) {
      continue;
    }
    out.add(
      ComposerSlashSuggestion(
        key: 'skill:${s.id}',
        slug: s.slug,
        name: s.name,
        description: s.description.isNotEmpty ? s.description : s.name,
        badge: s.isGlobal ? 'Server Skill' : 'My Skill',
        kind: ComposerSlashKind.skill,
        composerText: formatSkillForComposer(s),
      ),
    );
  }

  return out;
}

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
    this.isSending = false,
    this.canShareDevice = false,
    this.isDeviceShared = false,
    this.onToggleShareDevice,
    this.chatCollaborationEnabled = true,
    this.conversations = const [],
    this.activeConversationId = '',
    this.referencedChatIds = const [],
    this.onAddReferencedChat,
    this.onToggleReferencedChat,
    this.onRemoveReferencedChat,
    this.customMcpEnabled = false,
    this.userMcpServers = const [],
    this.chatMcpOverride,
    this.effectiveChatMcpSet = const {},
    this.onToggleChatMcpServer,
    this.onResetChatMcpServers,
    this.customPrompts = const [],
    this.customPromptsEnabled = true,
    this.customSkills = const [],
    this.customSkillsEnabled = true,
    this.onOpenPromptsSettings,
    this.onOpenSkillsSettings,
    this.focusNode,
    this.onEditLastUserMessage,
    this.markdownAutoFormatEnabled = true,
    this.contextIndicatorEnabled = true,
    this.maxUploadSizeMb,
    this.isMaximized,
    this.expandFill,
    this.onToggleMaximize,
  });

  final String input;
  final int inputRevision;
  final bool isStreaming;
  final bool isSending;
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
  final bool chatCollaborationEnabled;
  final List<Conversation> conversations;
  final String activeConversationId;
  final List<String> referencedChatIds;
  final ValueChanged<String>? onAddReferencedChat;
  final ValueChanged<String>? onToggleReferencedChat;
  final ValueChanged<String>? onRemoveReferencedChat;
  final bool customMcpEnabled;
  final List<UserMcpServerView> userMcpServers;
  final List<String>? chatMcpOverride;
  final Set<String> effectiveChatMcpSet;
  final ValueChanged<String>? onToggleChatMcpServer;
  final VoidCallback? onResetChatMcpServers;
  final List<CustomPrompt> customPrompts;
  final bool customPromptsEnabled;
  final List<CustomSkill> customSkills;
  final bool customSkillsEnabled;
  final VoidCallback? onOpenPromptsSettings;
  final VoidCallback? onOpenSkillsSettings;
  final FocusNode? focusNode;
  final VoidCallback? onEditLastUserMessage;
  final bool markdownAutoFormatEnabled;
  final bool contextIndicatorEnabled;
  final int? maxUploadSizeMb;
  final bool? isMaximized;
  final bool? expandFill;
  final VoidCallback? onToggleMaximize;

  @override
  State<ComposerBox> createState() => _ComposerBoxState();
}

enum _AttachChoice { photoGallery, takePhoto, chooseVideo, recordVideo, pickFile }

class _ComposerBoxState extends State<ComposerBox> {
  late final TextEditingController _textCtrl;
  FocusNode? _ownedFocusNode;
  FocusNode get _focusNode => widget.focusNode ?? (_ownedFocusNode ??= FocusNode());
  FocusOnKeyEventCallback? _prevOnKeyEvent;
  FocusNode? _hookedFocusNode;
  final FocusNode _keyboardListenerFocusNode = FocusNode(skipTraversal: true);
  final ImagePicker _imagePicker = ImagePicker();
  final LayerLink _composerLayerLink = LayerLink();
  final GlobalKey _composerCardKey = GlobalKey();
  OverlayEntry? _slashOverlayEntry;
  bool _slashOverlayScheduled = false;
  String? _slashDismissedForInput;
  int _slashSelectedIndex = 0;
  List<ComposerSlashSuggestion> _activeSlashSuggestions = const [];
  bool _dragOver = false;
  bool _ctrlHeld = false;
  bool _sendLocked = false;
  bool _pasting = false;
  bool _localMaximized = false;

  bool get _isMaximized => widget.isMaximized ?? _localMaximized;
  bool get _expandFill => widget.expandFill ?? _isMaximized;

  void _toggleMaximized() {
    if (widget.onToggleMaximize != null) {
      widget.onToggleMaximize!();
    } else {
      setState(() => _localMaximized = !_localMaximized);
    }
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _focusNode.requestFocus();
    });
  }

  @override
  void initState() {
    super.initState();
    _textCtrl = TextEditingController(text: widget.input);
    _textCtrl.addListener(_handleComposerTextChanged);
    _attachFocusKeyHandler();
    _scheduleSlashOverlaySync();
  }

  void _handleComposerTextChanged() {
    if (_slashDismissedForInput != null &&
        _slashDismissedForInput != _textCtrl.text) {
      _slashDismissedForInput = null;
    }
    _scheduleSlashOverlaySync();
  }

  List<ComposerSlashSuggestion> _computeSlashSuggestions() {
    final text = _textCtrl.text;
    if (_slashDismissedForInput != null && _slashDismissedForInput == text) {
      return const [];
    }
    return buildComposerSlashSuggestions(
      input: text,
      prompts: widget.customPrompts,
      skills: widget.customSkills,
    );
  }

  void _scheduleSlashOverlaySync() {
    if (_slashOverlayScheduled) return;
    _slashOverlayScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _slashOverlayScheduled = false;
      if (!mounted) return;
      _syncSlashOverlay();
    });
  }

  void _syncSlashOverlay() {
    final suggestions = _computeSlashSuggestions();
    _activeSlashSuggestions = suggestions;
    if (suggestions.isEmpty) {
      _slashSelectedIndex = 0;
      _removeSlashOverlay();
      return;
    }
    if (_slashSelectedIndex >= suggestions.length) {
      _slashSelectedIndex = 0;
    }
    final overlay = Overlay.maybeOf(context);
    if (overlay == null) {
      _removeSlashOverlay();
      return;
    }
    if (_slashOverlayEntry == null) {
      _slashOverlayEntry = OverlayEntry(builder: _buildSlashOverlay);
      overlay.insert(_slashOverlayEntry!);
    } else {
      _slashOverlayEntry!.markNeedsBuild();
    }
  }

  void _removeSlashOverlay() {
    _slashOverlayEntry?.remove();
    _slashOverlayEntry = null;
  }

  void _applySlashSuggestion(ComposerSlashSuggestion suggestion) {
    final nextVal = suggestion.composerText;
    _slashDismissedForInput = null;
    _slashSelectedIndex = 0;
    _activeSlashSuggestions = const [];
    _removeSlashOverlay();
    _textCtrl.value = TextEditingValue(
      text: nextVal,
      selection: TextSelection.collapsed(offset: nextVal.length),
    );
    widget.onInputChanged(nextVal);
    _focusNode.requestFocus();
  }

  void _insertSnippetFromPicker(String snippet) {
    final existing = _textCtrl.text.trim();
    final nextVal = existing.isEmpty ? snippet : '$existing\n\n$snippet';
    _slashDismissedForInput = null;
    _slashSelectedIndex = 0;
    _activeSlashSuggestions = const [];
    _removeSlashOverlay();
    _textCtrl.value = TextEditingValue(
      text: nextVal,
      selection: TextSelection.collapsed(offset: nextVal.length),
    );
    widget.onInputChanged(nextVal);
    _focusNode.requestFocus();
  }

  Widget _buildSlashOverlay(BuildContext ctx) {
    final suggestions = _activeSlashSuggestions;
    if (suggestions.isEmpty || !mounted) {
      return const SizedBox.shrink();
    }
    final t = context.tokens;
    final box =
        _composerCardKey.currentContext?.findRenderObject() as RenderBox?;
    final width = (box != null && box.hasSize)
        ? box.size.width
        : max(220.0, MediaQuery.sizeOf(ctx).width - 24.0);
    final availableAbove = (box != null && box.hasSize)
        ? max(
            80.0,
            box.localToGlobal(Offset.zero).dy -
                MediaQuery.paddingOf(ctx).top -
                12.0,
          )
        : 240.0;
    final maxHeight = min(240.0, availableAbove);

    return Positioned(
      width: width,
      child: CompositedTransformFollower(
        link: _composerLayerLink,
        showWhenUnlinked: false,
        targetAnchor: Alignment.topLeft,
        followerAnchor: Alignment.bottomLeft,
        offset: const Offset(0, -8),
        child: TextFieldTapRegion(
          child: Material(
            color: Colors.transparent,
            child: Container(
              key: const ValueKey('composer-slash-suggestions'),
              constraints: BoxConstraints(maxHeight: maxHeight),
              padding: const EdgeInsets.all(6),
              decoration: BoxDecoration(
                color: t.popover,
                borderRadius: BorderRadius.circular(12),
                border: Border.all(color: t.border),
                boxShadow: const [
                  BoxShadow(
                    color: Color(0x40000000),
                    blurRadius: 24,
                    offset: Offset(0, 8),
                  ),
                ],
              ),
              child: ListView.builder(
                shrinkWrap: true,
                padding: EdgeInsets.zero,
                itemCount: suggestions.length,
                itemBuilder: (_, idx) {
                  final item = suggestions[idx];
                  final selected = idx == _slashSelectedIndex;
                  final isSkill = item.kind == ComposerSlashKind.skill;
                  return InkWell(
                    key: ValueKey('slash-suggestion-${item.key}'),
                    mouseCursor: SystemMouseCursors.click,
                    borderRadius: BorderRadius.circular(8),
                    onTap: () => _applySlashSuggestion(item),
                    onHover: (hovering) {
                      if (hovering && _slashSelectedIndex != idx) {
                        _slashSelectedIndex = idx;
                        _slashOverlayEntry?.markNeedsBuild();
                      }
                    },
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 10,
                        vertical: 8,
                      ),
                      decoration: BoxDecoration(
                        color: selected ? t.surfaceHover : Colors.transparent,
                        borderRadius: BorderRadius.circular(8),
                      ),
                      child: Row(
                        children: [
                          Icon(
                            isSkill ? LucideIcons.zap : LucideIcons.fileText,
                            size: 14,
                            color: isSkill
                                ? EnsembleTokens.mint
                                : t.textSecondary,
                          ),
                          const SizedBox(width: 8),
                          Flexible(
                            flex: 0,
                            child: ConstrainedBox(
                              constraints: BoxConstraints(
                                maxWidth: width * 0.52,
                              ),
                              child: Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Flexible(
                                    child: Text(
                                      '/${item.slug}',
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: TextStyle(
                                        fontFamily: 'JetBrainsMono',
                                        fontSize: 12.5,
                                        fontWeight: FontWeight.w600,
                                        color: t.text,
                                      ),
                                    ),
                                  ),
                                  const SizedBox(width: 6),
                                  Container(
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 5,
                                      vertical: 2,
                                    ),
                                    decoration: BoxDecoration(
                                      color: t.surface,
                                      borderRadius: BorderRadius.circular(6),
                                      border: Border.all(color: t.border),
                                    ),
                                    child: Text(
                                      item.badge,
                                      style: TextStyle(
                                        fontSize: 9.5,
                                        fontWeight: FontWeight.w500,
                                        height: 1.0,
                                        color: t.textMuted,
                                      ),
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ),
                          const SizedBox(width: 10),
                          Expanded(
                            child: Text(
                              item.description,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              textAlign: TextAlign.right,
                              style: TextStyle(
                                fontSize: 12,
                                color: t.textSecondary,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  );
                },
              ),
            ),
          ),
        ),
      ),
    );
  }

  void _attachFocusKeyHandler() {
    final node = _focusNode;
    if (identical(_hookedFocusNode, node)) return;
    _detachFocusKeyHandler();
    _hookedFocusNode = node;
    _prevOnKeyEvent = node.onKeyEvent;
    node.onKeyEvent = _handleComposerKeyEvent;
    node.addListener(_handleFocusChanged);
  }

  void _detachFocusKeyHandler() {
    final node = _hookedFocusNode;
    if (node != null) {
      node.removeListener(_handleFocusChanged);
      node.onKeyEvent = _prevOnKeyEvent;
      _hookedFocusNode = null;
      _prevOnKeyEvent = null;
    }
  }

  void _handleFocusChanged() {
    if (!(_hookedFocusNode?.hasFocus ?? false) && _ctrlHeld && mounted) {
      setState(() => _ctrlHeld = false);
    }
  }

  KeyEventResult _handleComposerKeyEvent(FocusNode node, KeyEvent event) {
    if (event is KeyDownEvent) {
      if (_activeSlashSuggestions.isNotEmpty) {
        if (event.logicalKey == LogicalKeyboardKey.escape) {
          _slashDismissedForInput = _textCtrl.text;
          _activeSlashSuggestions = const [];
          _removeSlashOverlay();
          return KeyEventResult.handled;
        }
        if (event.logicalKey == LogicalKeyboardKey.arrowDown) {
          _slashSelectedIndex =
              (_slashSelectedIndex + 1) % _activeSlashSuggestions.length;
          _slashOverlayEntry?.markNeedsBuild();
          return KeyEventResult.handled;
        }
        if (event.logicalKey == LogicalKeyboardKey.arrowUp) {
          _slashSelectedIndex =
              (_slashSelectedIndex - 1 + _activeSlashSuggestions.length) %
                  _activeSlashSuggestions.length;
          _slashOverlayEntry?.markNeedsBuild();
          return KeyEventResult.handled;
        }
      }

      final hw = HardwareKeyboard.instance;
      final isMac = defaultTargetPlatform == TargetPlatform.macOS;
      final hasPrimaryModifier = isMac
          ? (hw.isMetaPressed && !hw.isControlPressed && !hw.isAltPressed)
          : (hw.isControlPressed && !hw.isMetaPressed && !hw.isAltPressed);

      // Ctrl+V / Cmd+V: attach clipboard files/images, or fall back to text paste.
      if (widget.fileUploadsEnabled &&
          hasPrimaryModifier &&
          !hw.isShiftPressed &&
          event.logicalKey == LogicalKeyboardKey.keyV) {
        unawaited(_handlePasteFromClipboard());
        return KeyEventResult.handled;
      }

      // Up arrow when composer is empty edits the last user prompt without
      // interfering with multiline navigation when text is present.
      if (event.logicalKey == LogicalKeyboardKey.arrowUp &&
          !hw.isControlPressed &&
          !hw.isMetaPressed &&
          !hw.isAltPressed &&
          !hw.isShiftPressed &&
          _textCtrl.text.isEmpty &&
          !widget.isStreaming &&
          widget.onEditLastUserMessage != null) {
        widget.onEditLastUserMessage!();
        return KeyEventResult.handled;
      }

      // Escape collapses the maximized prompt editor when slash menu is closed.
      if (event.logicalKey == LogicalKeyboardKey.escape && _isMaximized) {
        _toggleMaximized();
        return KeyEventResult.handled;
      }
    }

    return _prevOnKeyEvent?.call(node, event) ?? KeyEventResult.ignored;
  }

  Future<void> _handlePasteFromClipboard() async {
    if (_pasting) return;
    _pasting = true;
    try {
      final items = await ClipboardAttachmentService.readAttachments();
      if (!mounted) return;
      if (items.isNotEmpty) {
        for (final item in items) {
          await widget.onAttachBytes(
            name: item.name,
            bytes: item.bytes,
            mimeType: item.mimeType,
            filePath: item.filePath,
          );
        }
        return;
      }
      await _pastePlainTextFallback();
    } finally {
      _pasting = false;
    }
  }

  Future<void> _pastePlainTextFallback() async {
    if (!mounted) return;
    final ctx = _focusNode.context;
    EditableTextState? editable;
    if (ctx != null) {
      if (ctx is StatefulElement && ctx.state is EditableTextState) {
        editable = ctx.state as EditableTextState;
      } else {
        editable = ctx.findAncestorStateOfType<EditableTextState>();
      }
    }
    if (editable != null) {
      await editable.pasteText(SelectionChangedCause.keyboard);
      return;
    }

    final data = await Clipboard.getData(Clipboard.kTextPlain);
    final pasted = data?.text;
    if (!mounted || pasted == null || pasted.isEmpty) return;
    final val = _textCtrl.value;
    final sel = val.selection.isValid
        ? val.selection
        : TextSelection.collapsed(offset: val.text.length);
    final nextText = val.text.replaceRange(sel.start, sel.end, pasted);
    final nextOffset = sel.start + pasted.length;
    _textCtrl.value = TextEditingValue(
      text: nextText,
      selection: TextSelection.collapsed(offset: nextOffset),
    );
    widget.onInputChanged(nextText);
  }

  @override
  void didUpdateWidget(covariant ComposerBox oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(widget.focusNode, oldWidget.focusNode)) {
      _attachFocusKeyHandler();
    }
    if (widget.inputRevision != oldWidget.inputRevision) {
      _sendLocked = false;
      if (widget.input != _textCtrl.text) {
        _textCtrl.value = TextEditingValue(
          text: widget.input,
          selection: TextSelection.collapsed(offset: widget.input.length),
        );
      }
    } else if (oldWidget.isSending && !widget.isSending) {
      _sendLocked = false;
    }
    if (!identical(widget.customPrompts, oldWidget.customPrompts) ||
        !identical(widget.customSkills, oldWidget.customSkills) ||
        widget.inputRevision != oldWidget.inputRevision) {
      _scheduleSlashOverlaySync();
    }
  }

  bool _canSendText(String text) {
    final hasAnyPendingReady = widget.pendingAttachments.any(
      (p) => p.status == 'ready' || p.status == 'staged',
    );
    final hasUploading =
        widget.pendingAttachments.any((p) => p.status == 'uploading');
    final hasContent = text.trim().isNotEmpty || hasAnyPendingReady;
    return !widget.isSending && !_sendLocked && !hasUploading && hasContent;
  }

  void _submitText(String text, {String deliveryMode = 'steer'}) {
    if (!_canSendText(text)) return;
    if (widget.isRecordingVoice) {
      widget.onToggleVoiceInput();
    }
    setState(() {
      _sendLocked = true;
      _ctrlHeld = false;
      if (widget.isMaximized == null && _localMaximized) {
        _localMaximized = false;
      }
    });
    if (widget.isMaximized == true && widget.onToggleMaximize != null) {
      widget.onToggleMaximize!();
    }
    widget.onSend(text, deliveryMode: deliveryMode);
  }

  Widget _buildPromptEditorStack(
    EnsembleTokens t,
    bool Function(String text) computeCanSend,
  ) {
    final screenH = MediaQuery.sizeOf(context).height;
    final promptMaxHeight = (screenH * 0.42).clamp(180.0, 420.0);
    final maximized = _isMaximized;
    final expandFill = _expandFill;

    return Stack(
      fit: expandFill ? StackFit.expand : StackFit.loose,
      children: [
        Padding(
          padding: const EdgeInsets.only(right: 34),
          child: CallbackShortcuts(
            bindings: {
              const SingleActivator(
                LogicalKeyboardKey.enter,
                shift: true,
                includeRepeats: false,
              ): () {
                if (!Platform.isAndroid) {
                  insertPromptNewlineInController(
                    _textCtrl,
                    markdownAutoFormatEnabled: widget.markdownAutoFormatEnabled,
                    onChanged: widget.onInputChanged,
                  );
                }
              },
              const SingleActivator(
                LogicalKeyboardKey.numpadEnter,
                shift: true,
                includeRepeats: false,
              ): () {
                if (!Platform.isAndroid) {
                  insertPromptNewlineInController(
                    _textCtrl,
                    markdownAutoFormatEnabled: widget.markdownAutoFormatEnabled,
                    onChanged: widget.onInputChanged,
                  );
                }
              },
              const SingleActivator(
                LogicalKeyboardKey.enter,
                includeRepeats: false,
              ): () {
                if (!Platform.isAndroid) {
                  final sel = _textCtrl.selection;
                  if (widget.markdownAutoFormatEnabled &&
                      sel.isValid &&
                      sel.isCollapsed &&
                      isCursorInsideCodeFence(_textCtrl.text, sel.baseOffset)) {
                    final cont = applyMarkdownEnterContinuation(
                      _textCtrl.text,
                      sel.baseOffset,
                      sel.extentOffset,
                    );
                    final next = cont ??
                        TextEditingValue(
                          text: _textCtrl.text.replaceRange(
                            sel.start,
                            sel.end,
                            '\n',
                          ),
                          selection: TextSelection.collapsed(
                            offset: sel.start + 1,
                          ),
                        );
                    _textCtrl.value = next;
                    widget.onInputChanged(next.text);
                    return;
                  }
                  final composing = _textCtrl.value.composing;
                  if (composing.isValid && !composing.isCollapsed) {
                    return;
                  }
                  if (_activeSlashSuggestions.isNotEmpty) {
                    _applySlashSuggestion(
                      _activeSlashSuggestions[
                        _slashSelectedIndex.clamp(
                          0,
                          _activeSlashSuggestions.length - 1,
                        )
                      ],
                    );
                    return;
                  }
                  if (computeCanSend(_textCtrl.text)) {
                    _submitText(_textCtrl.text, deliveryMode: 'steer');
                  }
                }
              },
              const SingleActivator(
                LogicalKeyboardKey.enter,
                control: true,
                includeRepeats: false,
              ): () {
                if (computeCanSend(_textCtrl.text)) {
                  _submitText(
                    _textCtrl.text,
                    deliveryMode: widget.isStreaming ? 'queue' : 'steer',
                  );
                }
              },
              const SingleActivator(
                LogicalKeyboardKey.enter,
                meta: true,
                includeRepeats: false,
              ): () {
                if (computeCanSend(_textCtrl.text)) {
                  _submitText(_textCtrl.text, deliveryMode: 'steer');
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
              child: LiveMarkdownPrompt(
                controller: _textCtrl,
                focusNode: _focusNode,
                markdownAutoFormatEnabled: widget.markdownAutoFormatEnabled,
                maxHeight: promptMaxHeight,
                expanded: expandFill,
                placeholder: widget.isStreaming
                    ? 'Steer active response (Enter) · Hold Ctrl to queue'
                    : widget.isRecordingVoice
                        ? 'Recording voice...'
                        : 'Ask anything',
                hintColor: widget.isRecordingVoice
                    ? const Color(0xFFF43F5E)
                    : t.textMuted,
                onChanged: widget.onInputChanged,
                onSubmit: () {
                  if (computeCanSend(_textCtrl.text)) {
                    _submitText(_textCtrl.text, deliveryMode: 'steer');
                  }
                },
                contentInsertionConfiguration:
                    Platform.isAndroid && widget.fileUploadsEnabled
                        ? ContentInsertionConfiguration(
                            allowedMimeTypes: const [
                              'image/png',
                              'image/jpeg',
                              'image/gif',
                              'image/webp',
                              'image/*',
                            ],
                            onContentInserted: (content) {
                              final data = content.data;
                              if (data == null || data.isEmpty) return;
                              final mime = content.mimeType.isNotEmpty
                                  ? content.mimeType
                                  : ClipboardAttachmentService
                                          .detectImageFormatFromBytes(data)
                                      .mimeType;
                              final rawName = content.uri.split('/').last;
                              final ext = ClipboardAttachmentService
                                  .extensionFromMimeType(mime);
                              final name = rawName.contains('.') &&
                                      rawName.length <= 120
                                  ? rawName
                                  : 'pasted-image-${DateTime.now().millisecondsSinceEpoch}.$ext';
                              unawaited(
                                widget.onAttachBytes(
                                  name: name,
                                  bytes: data,
                                  mimeType: mime,
                                ),
                              );
                            },
                          )
                        : null,
              ),
            ),
          ),
        ),
        Positioned(
          top: 2,
          right: 0,
          child: Tooltip(
            message: maximized ? 'Restore prompt size (Esc)' : 'Maximize prompt',
            child: InkWell(
              key: const ValueKey('composer-maximize-button'),
              mouseCursor: SystemMouseCursors.click,
              onTap: _toggleMaximized,
              borderRadius: BorderRadius.circular(8),
              hoverColor: t.surfaceHover,
              child: SizedBox(
                width: 28,
                height: 28,
                child: AnimatedSwitcher(
                  duration: const Duration(milliseconds: 180),
                  switchInCurve: EnsembleSprings.appleEase,
                  switchOutCurve: EnsembleSprings.appleEase,
                  transitionBuilder: (child, anim) => FadeTransition(
                    opacity: anim,
                    child: ScaleTransition(
                      scale: Tween<double>(begin: 0.78, end: 1.0).animate(anim),
                      child: child,
                    ),
                  ),
                  child: Icon(
                    maximized ? LucideIcons.minimize2 : LucideIcons.maximize2,
                    key: ValueKey<bool>(maximized),
                    size: 14.5,
                    color: t.textMuted,
                  ),
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }

  @override
  void dispose() {
    _removeSlashOverlay();
    _textCtrl.removeListener(_handleComposerTextChanged);
    _detachFocusKeyHandler();
    _textCtrl.dispose();
    _ownedFocusNode?.dispose();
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
            mimeType: (x.mimeType != null && x.mimeType!.isNotEmpty)
                ? x.mimeType!
                : detectMimeType(x.name),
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
            mimeType: (x.mimeType != null && x.mimeType!.isNotEmpty)
                ? x.mimeType!
                : 'image/jpeg',
            filePath: x.path,
          );
        }
        return;
      case _AttachChoice.chooseVideo:
        final x = await _imagePicker.pickVideo(source: ImageSource.gallery);
        if (x != null) {
          final bytes = await x.readAsBytes();
          final detected = detectMimeType(x.name);
          await widget.onAttachBytes(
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
      case _AttachChoice.recordVideo:
        final x = await _imagePicker.pickVideo(source: ImageSource.camera);
        if (x != null) {
          final bytes = await x.readAsBytes();
          final detected = detectMimeType(x.name);
          await widget.onAttachBytes(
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
    final isPermModeList = isAgentPermissionModeList(modes);
    final usesAgentPermModes =
        isPermModeList && !showPermissionPolicyControl;
    final allowedModes = isPermModeList
        ? modes
            ?.where(
              (m) => isPermissionPolicyAllowed(
                derivePermissionPolicyForMode(m.id, PermissionPolicy.ask),
                widget.maxPermissionPolicy,
              ),
            )
            .toList()
        : modes;

    final hasModes = allowedModes != null && allowedModes.isNotEmpty;

    List<Widget> joinWithGap(List<Widget> items, double gap) {
      if (items.length <= 1) return items;
      return [
        for (var i = 0; i < items.length; i++) ...[
          if (i > 0) SizedBox(width: gap),
          items[i],
        ],
      ];
    }

    bool computeCanSend(String text) => _canSendText(text);

    final box = DragTarget<String>(
      onWillAcceptWithDetails: (details) =>
          widget.chatCollaborationEnabled &&
          details.data.isNotEmpty &&
          details.data != widget.activeConversationId,
      onAcceptWithDetails: (details) {
        widget.onAddReferencedChat?.call(details.data);
        _focusNode.requestFocus();
      },
      builder: (context, candidateData, _) {
        final chatDragOver = candidateData.isNotEmpty;
        return CompositedTransformTarget(
      link: _composerLayerLink,
      child: Container(
      key: _composerCardKey,
      padding: const EdgeInsets.fromLTRB(12, 8, 12, 10),
      decoration: BoxDecoration(
        color: t.surface,
        borderRadius: BorderRadius.circular(28),
        border: Border.all(
          color: chatDragOver
              ? EnsembleTokens.mint
              : _dragOver
                  ? const Color(0xFF0EA5E9)
                  : t.border,
          width: (chatDragOver || _dragOver) ? 1.5 : 1.0,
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
        mainAxisSize: _expandFill ? MainAxisSize.max : MainAxisSize.min,
        children: [
          SpringCollapse(
            visible: chatDragOver,
            child: Padding(
              padding: const EdgeInsets.only(bottom: 6),
              child: Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Icon(
                    LucideIcons.messageSquarePlus,
                    size: 14,
                    color: EnsembleTokens.mint,
                  ),
                  const SizedBox(width: 6),
                  Text(
                    'Drop chat here to reference it in this prompt',
                    style: TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w600,
                      color: EnsembleTokens.mint,
                    ),
                  ),
                ],
              ),
            ),
          ),
          SpringCollapse(
            visible: widget.chatCollaborationEnabled &&
                widget.referencedChatIds.isNotEmpty,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(4, 2, 4, 8),
              child: Align(
                alignment: Alignment.centerLeft,
                child: Wrap(
                  spacing: 6,
                  runSpacing: 6,
                  children: [
                    for (final refId in widget.referencedChatIds)
                      _ReferencedChatChip(
                        title: widget.conversations
                                .where((c) => c.id == refId)
                                .map((c) => c.title)
                                .firstOrNull ??
                            'Referenced chat',
                        onRemove: () =>
                            widget.onRemoveReferencedChat?.call(refId),
                      ),
                  ],
                ),
              ),
            ),
          ),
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
          if (_expandFill)
            Expanded(
              child: _buildPromptEditorStack(t, computeCanSend),
            )
          else
            _buildPromptEditorStack(t, computeCanSend),
          const SizedBox(height: 4),
          LayoutBuilder(
            builder: (context, constraints) {
              final isCompact = constraints.maxWidth < 460;
              final gap = isCompact ? 4.0 : 6.0;

              return ValueListenableBuilder<TextEditingValue>(
                valueListenable: _textCtrl,
                builder: (context, textVal, _) {
                  final text = textVal.text;
                  final hasContent =
                      text.trim().isNotEmpty || hasAnyPendingReady;
                  final canSend =
                      !widget.isSending && !_sendLocked && !hasUploading && hasContent;
                  final showContext =
                      widget.contextIndicatorEnabled && widget.contextUsage != null;
                  final showMic = widget.voiceInputEnabled &&
                      (!isCompact || !widget.isStreaming);
                  final showLiveCall = widget.liveVoiceEnabled &&
                      !widget.isStreaming &&
                      (!hasContent || widget.isLiveCallActive);
                  final showSteer = widget.isStreaming && hasContent;
                  final showStop = widget.isStreaming;
                  final showSend = !widget.isStreaming &&
                      (!widget.liveVoiceEnabled || hasContent);

                  final hasMcpControl =
                      widget.customMcpEnabled && widget.userMcpServers.isNotEmpty;
                  final enabledPrompts =
                      widget.customPrompts.where((p) => p.enabled).toList();
                  final enabledSkills = widget.customSkills
                      .where((s) => s.isEffectiveEnabled)
                      .toList();
                  final hasPromptsSkillsControl = enabledPrompts.isNotEmpty ||
                      enabledSkills.isNotEmpty ||
                      widget.onOpenPromptsSettings != null ||
                      widget.onOpenSkillsSettings != null;
                  final overflowMcp = isCompact && hasMcpControl;
                  const overflowDevice = false;

                  double estimateRowWidth({
                    required bool overflowMode,
                    required bool overflowContext,
                    required bool overflowPromptsSkills,
                  }) {
                    final showMore = overflowMode ||
                        overflowContext ||
                        overflowMcp ||
                        overflowPromptsSkills;
                    final leftWidths = <double>[
                      if (widget.fileUploadsEnabled) 32.0,
                      if (showPermissionPolicyControl)
                        isCompact ? 46.0 : 108.0,
                      if (hasModes && !overflowMode) isCompact ? 46.0 : 120.0,
                      if (widget.canShareDevice) isCompact ? 32.0 : 138.0,
                      if (hasPromptsSkillsControl && !overflowPromptsSkills)
                        isCompact ? 32.0 : 84.0,
                      if (hasMcpControl && !overflowMcp) 68.0,
                      if (showMore) 32.0,
                    ];
                    final rightWidths = <double>[
                      if (showContext && !overflowContext) 32.0,
                      if (showMic) 34.0,
                      if (showLiveCall) 34.0,
                      if (showSteer) isCompact ? 80.0 : 88.0,
                      if (showStop || showSend) 36.0,
                    ];
                    double sideWidth(List<double> ws) => ws.isEmpty
                        ? 0.0
                        : ws.fold<double>(0.0, (a, b) => a + b) +
                            gap * (ws.length - 1);
                    final lw = sideWidth(leftWidths);
                    final rw = sideWidth(rightWidths);
                    if (lw == 0.0) return rw;
                    if (rw == 0.0) return lw;
                    return lw + 6.0 + rw;
                  }

                  var overflowMode = false;
                  var overflowContext = false;
                  var overflowPromptsSkills = false;
                  final canOverflowMode =
                      hasModes && showPermissionPolicyControl;
                  if (isCompact &&
                      estimateRowWidth(
                            overflowMode: false,
                            overflowContext: false,
                            overflowPromptsSkills: false,
                          ) >
                          constraints.maxWidth) {
                    if (hasPromptsSkillsControl) {
                      overflowPromptsSkills = true;
                    }
                    if (canOverflowMode &&
                        estimateRowWidth(
                              overflowMode: false,
                              overflowContext: false,
                              overflowPromptsSkills: overflowPromptsSkills,
                            ) >
                            constraints.maxWidth) {
                      overflowMode = true;
                    }
                    if (showContext &&
                        estimateRowWidth(
                              overflowMode: overflowMode,
                              overflowContext: false,
                              overflowPromptsSkills: overflowPromptsSkills,
                            ) >
                            constraints.maxWidth) {
                      overflowContext = true;
                    }
                  }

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
                            const ThemedSelectOption(
                              value: _AttachChoice.chooseVideo,
                              label: 'Choose Video',
                              description: 'Pick a video from your library',
                              icon: LucideIcons.film,
                            ),
                            if (Platform.isAndroid)
                              const ThemedSelectOption(
                                value: _AttachChoice.recordVideo,
                                label: 'Record Video',
                                description: 'Capture video with camera',
                                icon: LucideIcons.video,
                              ),
                          ],
                          const ThemedSelectOption(
                            value: _AttachChoice.pickFile,
                            label: 'Choose File',
                            description: 'Attach videos, code, documents, or PDFs',
                            icon: LucideIcons.filePlus,
                          ),
                        ],
                        triggerBuilder: (_, toggle, isOpen) => Tooltip(
                          message: 'Attach photo, video, or file',
                          child: InkWell(
                            key: const ValueKey('composer-attach-toggle'),
                            mouseCursor: SystemMouseCursors.click,
                            onTap: toggle,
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
                                size: 16.5,
                                color: t.textSecondary,
                              ),
                            ),
                          ),
                        ),
                      ),
                    if (showPermissionPolicyControl)
                      _PermissionPillMenu(
                        value: clampedPermissionPolicy,
                        maxAllowed: widget.maxPermissionPolicy,
                        compact: isCompact,
                        onSelected: widget.onChangePermissionPolicy,
                      ),
                    if (hasModes && !overflowMode)
                      _ModePillMenu(
                        modes: allowedModes,
                        currentModeId: modesState!.currentModeId,
                        usesPermIcons: usesAgentPermModes,
                        compact: isCompact,
                        onSelected: widget.onChangeMode,
                      ),
                    if (widget.canShareDevice && !overflowDevice)
                      _ShareDevicePill(
                        attached: widget.isDeviceShared,
                        compact: isCompact,
                        onTap: widget.onToggleShareDevice,
                      ),
                    if (hasPromptsSkillsControl && !overflowPromptsSkills)
                      _PromptsSkillsButton(
                        prompts: enabledPrompts,
                        skills: enabledSkills,
                        compact: isCompact,
                        onInsertSnippet: _insertSnippetFromPicker,
                        onOpenPromptsSettings: widget.onOpenPromptsSettings,
                        onOpenSkillsSettings: widget.onOpenSkillsSettings,
                      ),
                    if (hasMcpControl && !overflowMcp)
                      _ChatMcpButton(
                        servers: widget.userMcpServers,
                        overrideIds: widget.chatMcpOverride,
                        effectiveSet: widget.effectiveChatMcpSet,
                        compact: isCompact,
                        onToggle: (id) =>
                            widget.onToggleChatMcpServer?.call(id),
                        onReset: () => widget.onResetChatMcpServers?.call(),
                      ),
                    if (overflowMode ||
                        overflowContext ||
                        overflowMcp ||
                        overflowPromptsSkills ||
                        overflowDevice)
                      _ComposerMoreMenu(
                        modes: overflowMode ? allowedModes : null,
                        currentModeId: modesState?.currentModeId ?? '',
                        onChangeMode: widget.onChangeMode,
                        contextUsage:
                            overflowContext ? widget.contextUsage : null,
                        draftText: text,
                        autoCompactEnabled: widget.autoCompactEnabled,
                        isStreaming: widget.isStreaming,
                        hasConversation: widget.hasConversation,
                        onCompactContext: widget.onCompactContext,
                        canShareDevice: overflowDevice,
                        isDeviceShared: widget.isDeviceShared,
                        onToggleShareDevice: widget.onToggleShareDevice,
                        mcpServers: overflowMcp ? widget.userMcpServers : null,
                        chatMcpOverride: widget.chatMcpOverride,
                        effectiveChatMcpSet: widget.effectiveChatMcpSet,
                        onToggleChatMcpServer: widget.onToggleChatMcpServer,
                        onResetChatMcpServers: widget.onResetChatMcpServers,
                        prompts: overflowPromptsSkills ? enabledPrompts : null,
                        skills: overflowPromptsSkills ? enabledSkills : null,
                        onInsertSnippet: _insertSnippetFromPicker,
                        onOpenPromptsSettings: widget.onOpenPromptsSettings,
                        onOpenSkillsSettings: widget.onOpenSkillsSettings,
                      ),
                  ];

                  final leftRow = Row(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.center,
                    children: joinWithGap(leftControls, gap),
                  );

                  final rightControls = <Widget>[
                    if (showContext && !overflowContext)
                      _ContextRingButton(
                        usage: widget.contextUsage!,
                        draftText: text,
                        autoCompactEnabled: widget.autoCompactEnabled,
                        isStreaming: widget.isStreaming,
                        hasConversation: widget.hasConversation,
                        onCompact: widget.onCompactContext,
                      ),
                    if (showMic) ...[
                      if (showContext && !overflowContext)
                        const SizedBox(width: 4),
                      _MicButton(
                        isRecording: widget.isRecordingVoice,
                        isTranscribing: widget.transcribingVoice,
                        onTap: widget.onToggleVoiceInput,
                      ),
                    ],
                    if (showLiveCall) ...[
                      if ((showContext && !overflowContext) || showMic)
                        SizedBox(width: gap),
                      SpringTapScale(
                        key: const ValueKey('composer-live-call-toggle'),
                        onTap: widget.onToggleLiveCall,
                        child: AnimatedContainer(
                          duration: const Duration(milliseconds: 200),
                          width: 34,
                          height: 34,
                          decoration: BoxDecoration(
                            color: widget.isLiveCallActive
                                ? const Color(0xFFE11D48)
                                : t.text,
                            borderRadius: BorderRadius.circular(8),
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
                    if (showSteer) ...[
                      if ((showContext && !overflowContext) ||
                          showMic ||
                          showLiveCall)
                        SizedBox(width: gap),
                      SpringTapScale(
                        key: const ValueKey('composer-steer-button'),
                        onTap: canSend
                            ? () => _submitText(
                                  text,
                                  deliveryMode: _ctrlHeld ? 'queue' : 'steer',
                                )
                            : null,
                        child: Container(
                          height: 32,
                          padding: EdgeInsets.symmetric(
                            horizontal: isCompact ? 9 : 12,
                          ),
                          decoration: BoxDecoration(
                            color: _ctrlHeld
                                ? const Color(0xFF059669)
                                : t.bg,
                            borderRadius: BorderRadius.circular(8),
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
                    if (showStop) ...[
                      if ((showContext && !overflowContext) ||
                          showMic ||
                          showLiveCall ||
                          showSteer)
                        SizedBox(width: gap),
                      SpringTapScale(
                        key: const ValueKey('composer-stop-button'),
                        onTap: widget.onCancelTurn,
                        child: Container(
                          width: 36,
                          height: 36,
                          decoration: BoxDecoration(
                            color: t.text,
                            borderRadius: BorderRadius.circular(8),
                          ),
                          child: Icon(
                            LucideIcons.square,
                            size: 14,
                            color: t.bg,
                          ),
                        ),
                      ),
                    ] else if (showSend) ...[
                      if ((showContext && !overflowContext) ||
                          showMic ||
                          showLiveCall ||
                          showSteer)
                        SizedBox(width: gap),
                      SpringTapScale(
                        key: const ValueKey('composer-send-button'),
                        onTap: canSend
                            ? () => _submitText(text, deliveryMode: 'steer')
                            : null,
                        child: AnimatedOpacity(
                          duration: const Duration(milliseconds: 140),
                          opacity: canSend ? 1.0 : 0.3,
                          child: Container(
                            width: 36,
                            height: 36,
                            decoration: BoxDecoration(
                              color: t.text,
                              borderRadius: BorderRadius.circular(8),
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
                  ];

                  return Row(
                    crossAxisAlignment: CrossAxisAlignment.center,
                    children: [
                      Expanded(
                        child: Align(
                          alignment: Alignment.centerLeft,
                          child: isCompact
                              ? leftRow
                              : SingleChildScrollView(
                                  scrollDirection: Axis.horizontal,
                                  child: leftRow,
                                ),
                        ),
                      ),
                      const SizedBox(width: 6),
                      Row(
                        mainAxisSize: MainAxisSize.min,
                        crossAxisAlignment: CrossAxisAlignment.center,
                        children: rightControls,
                      ),
                    ],
                  );
                },
              );
            },
          ),
        ],
      ),
    ),
    );
      },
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
      key: const ValueKey('composer-mic-toggle'),
      onTap: isTranscribing ? null : onTap,
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 180),
        width: 34,
        height: 34,
        decoration: BoxDecoration(
          color: isRecording
              ? const Color(0x26F43F5E)
              : Colors.transparent,
          borderRadius: BorderRadius.circular(8),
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
            MouseRegion(
              cursor: SystemMouseCursors.click,
              child: GestureDetector(
                onTap: () => showImageLightboxDialog(
                  context,
                  bytes: item.bytes!,
                  title: item.name,
                ),
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(10),
                  child: Image.memory(
                    item.bytes!,
                    width: 34,
                    height: 34,
                    fit: BoxFit.cover,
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
                borderRadius: BorderRadius.circular(10),
              ),
              child: Icon(
                item.mimeType.startsWith('video/') ||
                        item.attachment?.category == 'video'
                    ? LucideIcons.film
                    : LucideIcons.fileText,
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
                        borderRadius: BorderRadius.circular(6),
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
          borderRadius: BorderRadius.circular(8),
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
              borderRadius: BorderRadius.circular(8),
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
            borderRadius: BorderRadius.circular(8),
            child: Container(
              height: 32,
              padding: EdgeInsets.symmetric(horizontal: compact ? 8 : 10),
              decoration: BoxDecoration(
                color: isOpen ? t.surfaceHover : Colors.transparent,
                borderRadius: BorderRadius.circular(8),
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
            borderRadius: BorderRadius.circular(8),
            child: Container(
              height: 32,
              padding: EdgeInsets.symmetric(horizontal: compact ? 8 : 10),
              decoration: BoxDecoration(
                color: isOpen ? t.surfaceHover : Colors.transparent,
                borderRadius: BorderRadius.circular(8),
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

class _ComposerMoreMenu extends StatelessWidget {
  const _ComposerMoreMenu({
    required this.modes,
    required this.currentModeId,
    required this.onChangeMode,
    required this.contextUsage,
    required this.draftText,
    required this.autoCompactEnabled,
    required this.isStreaming,
    required this.hasConversation,
    required this.onCompactContext,
    this.canShareDevice = false,
    this.isDeviceShared = false,
    this.onToggleShareDevice,
    this.mcpServers,
    this.chatMcpOverride,
    this.effectiveChatMcpSet = const {},
    this.onToggleChatMcpServer,
    this.onResetChatMcpServers,
    this.prompts,
    this.skills,
    this.onInsertSnippet,
    this.onOpenPromptsSettings,
    this.onOpenSkillsSettings,
  });

  final List<AcpModeOption>? modes;
  final String currentModeId;
  final ValueChanged<String> onChangeMode;
  final ConversationContextUsage? contextUsage;
  final String draftText;
  final bool autoCompactEnabled;
  final bool isStreaming;
  final bool hasConversation;
  final Future<void> Function() onCompactContext;
  final bool canShareDevice;
  final bool isDeviceShared;
  final VoidCallback? onToggleShareDevice;
  final List<UserMcpServerView>? mcpServers;
  final List<String>? chatMcpOverride;
  final Set<String> effectiveChatMcpSet;
  final ValueChanged<String>? onToggleChatMcpServer;
  final VoidCallback? onResetChatMcpServers;
  final List<CustomPrompt>? prompts;
  final List<CustomSkill>? skills;
  final ValueChanged<String>? onInsertSnippet;
  final VoidCallback? onOpenPromptsSettings;
  final VoidCallback? onOpenSkillsSettings;

  @override
  Widget build(BuildContext context) {
    final t = context.tokens;
    final hasModes = modes != null && modes!.isNotEmpty;
    final hasContext = contextUsage != null;
    final hasMcp = mcpServers != null && mcpServers!.isNotEmpty;
    final hasPromptsSkills = prompts != null || skills != null;

    return AnchoredPopoverButton(
      popoverWidth: min(295.0, MediaQuery.sizeOf(context).width - 24.0),
      targetAnchor: Alignment.topLeft,
      followerAnchor: Alignment.bottomLeft,
      offset: const Offset(0, -10),
      popoverBuilder: (ctx, close) {
        final popT = ctx.tokens;
        final popW = min(295.0, MediaQuery.sizeOf(ctx).width - 24.0);
        final maxH = min(440.0, MediaQuery.sizeOf(ctx).height * 0.65);
        return Container(
          width: popW,
          constraints: BoxConstraints(maxHeight: maxH),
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
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (hasModes) ...[
                  Text(
                    'Mode',
                    style: TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w600,
                      color: popT.textMuted,
                    ),
                  ),
                  const SizedBox(height: 6),
                  for (final m in modes!) ...[
                    InkWell(
                      onTap: () {
                        close();
                        onChangeMode(m.id);
                      },
                      borderRadius: BorderRadius.circular(10),
                      child: Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 10,
                          vertical: 8,
                        ),
                        decoration: BoxDecoration(
                          color: m.id == currentModeId
                              ? popT.surfaceHover
                              : Colors.transparent,
                          borderRadius: BorderRadius.circular(10),
                        ),
                        child: Row(
                          children: [
                            Icon(
                              LucideIcons.slidersHorizontal,
                              size: 14,
                              color: m.id == currentModeId
                                  ? popT.text
                                  : popT.textSecondary,
                            ),
                            const SizedBox(width: 8),
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Text(
                                    m.name,
                                    style: TextStyle(
                                      fontSize: 13,
                                      fontWeight: m.id == currentModeId
                                          ? FontWeight.w600
                                          : FontWeight.w500,
                                      color: popT.text,
                                    ),
                                  ),
                                  if (m.description != null &&
                                      m.description!.isNotEmpty)
                                    Text(
                                      m.description!,
                                      style: TextStyle(
                                        fontSize: 11,
                                        color: popT.textMuted,
                                      ),
                                    ),
                                ],
                              ),
                            ),
                            if (m.id == currentModeId)
                              Icon(
                                LucideIcons.check,
                                size: 14,
                                color: popT.text,
                              ),
                          ],
                        ),
                      ),
                    ),
                  ],
                ],
                if (canShareDevice) ...[
                  if (hasModes) Divider(height: 18, color: popT.border),
                  InkWell(
                    onTap: () {
                      close();
                      onToggleShareDevice?.call();
                    },
                    borderRadius: BorderRadius.circular(10),
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 10,
                        vertical: 9,
                      ),
                      decoration: BoxDecoration(
                        color: isDeviceShared
                            ? EnsembleTokens.mint.withValues(alpha: 0.14)
                            : Colors.transparent,
                        borderRadius: BorderRadius.circular(10),
                        border: Border.all(
                          color: isDeviceShared
                              ? EnsembleTokens.mint.withValues(alpha: 0.5)
                              : popT.border,
                        ),
                      ),
                      child: Row(
                        children: [
                          Icon(
                            Platform.isAndroid
                                ? LucideIcons.smartphone
                                : LucideIcons.monitor,
                            size: 15,
                            color: isDeviceShared
                                ? EnsembleTokens.mint
                                : popT.textSecondary,
                          ),
                          const SizedBox(width: 8),
                          Expanded(
                            child: Text(
                              isDeviceShared
                                  ? 'Device shared with chat'
                                  : 'Share this device',
                              style: TextStyle(
                                fontSize: 13,
                                fontWeight: isDeviceShared
                                    ? FontWeight.w600
                                    : FontWeight.w500,
                                color: isDeviceShared
                                    ? EnsembleTokens.mint
                                    : popT.text,
                              ),
                            ),
                          ),
                          if (isDeviceShared)
                            const Icon(
                              LucideIcons.check,
                              size: 14,
                              color: EnsembleTokens.mint,
                            ),
                        ],
                      ),
                    ),
                  ),
                ],
                if (hasPromptsSkills) ...[
                  if (hasModes || canShareDevice)
                    Divider(height: 18, color: popT.border),
                  InkWell(
                    key: const ValueKey('composer-more-prompts-skills'),
                    onTap: () {
                      close();
                      unawaited(
                        _PromptsSkillsButton.openSheet(
                          context,
                          prompts: prompts ?? const [],
                          skills: skills ?? const [],
                          onInsertSnippet: (snippet) =>
                              onInsertSnippet?.call(snippet),
                          onOpenPromptsSettings: onOpenPromptsSettings,
                          onOpenSkillsSettings: onOpenSkillsSettings,
                        ),
                      );
                    },
                    borderRadius: BorderRadius.circular(8),
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 10,
                        vertical: 9,
                      ),
                      decoration: BoxDecoration(
                        color: Colors.transparent,
                        borderRadius: BorderRadius.circular(8),
                        border: Border.all(color: popT.border),
                      ),
                      child: Row(
                        children: [
                          Icon(
                            LucideIcons.wandSparkles,
                            size: 15,
                            color: popT.textSecondary,
                          ),
                          const SizedBox(width: 8),
                          Expanded(
                            child: Text(
                              'Prompts & Skills (${(prompts?.length ?? 0) + (skills?.length ?? 0)})',
                              style: TextStyle(
                                fontSize: 13,
                                fontWeight: FontWeight.w500,
                                color: popT.text,
                              ),
                            ),
                          ),
                          Icon(
                            LucideIcons.chevronRight,
                            size: 14,
                            color: popT.textMuted,
                          ),
                        ],
                      ),
                    ),
                  ),
                ],
                if (hasMcp) ...[
                  if (hasModes || canShareDevice || hasPromptsSkills)
                    Divider(height: 18, color: popT.border),
                  InkWell(
                    onTap: () {
                      close();
                      unawaited(
                        _ChatMcpButton.openSheet(
                          context,
                          servers: mcpServers!,
                          overrideIds: chatMcpOverride,
                          effectiveSet: effectiveChatMcpSet,
                          onToggle: (id) => onToggleChatMcpServer?.call(id),
                          onReset: () => onResetChatMcpServers?.call(),
                        ),
                      );
                    },
                    borderRadius: BorderRadius.circular(10),
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 10,
                        vertical: 9,
                      ),
                      decoration: BoxDecoration(
                        color: chatMcpOverride != null
                            ? const Color(0xFF0EA5E9).withValues(alpha: 0.14)
                            : Colors.transparent,
                        borderRadius: BorderRadius.circular(10),
                        border: Border.all(
                          color: chatMcpOverride != null
                              ? const Color(0xFF0EA5E9).withValues(alpha: 0.5)
                              : popT.border,
                        ),
                      ),
                      child: Row(
                        children: [
                          Icon(
                            LucideIcons.plug,
                            size: 15,
                            color: chatMcpOverride != null
                                ? const Color(0xFF38BDF8)
                                : popT.textSecondary,
                          ),
                          const SizedBox(width: 8),
                          Expanded(
                            child: Text(
                              'MCP servers (${effectiveChatMcpSet.length}/${mcpServers!.length})',
                              style: TextStyle(
                                fontSize: 13,
                                fontWeight: chatMcpOverride != null
                                    ? FontWeight.w600
                                    : FontWeight.w500,
                                color: chatMcpOverride != null
                                    ? const Color(0xFF38BDF8)
                                    : popT.text,
                              ),
                            ),
                          ),
                          Icon(
                            LucideIcons.chevronRight,
                            size: 14,
                            color: popT.textMuted,
                          ),
                        ],
                      ),
                    ),
                  ),
                ],
                if ((hasModes || canShareDevice || hasPromptsSkills || hasMcp) &&
                    hasContext) ...[
                  Divider(height: 20, color: popT.border),
                ],
                if (hasContext)
                  _ContextDetailsContent(
                    usage: contextUsage!,
                    draftText: draftText,
                    autoCompactEnabled: autoCompactEnabled,
                    isStreaming: isStreaming,
                    hasConversation: hasConversation,
                    onCompact: onCompactContext,
                    onClose: close,
                  ),
              ],
            ),
          ),
        );
      },
      builder: (_, toggle, isOpen) => Semantics(
        button: true,
        label: 'More composer options',
        child: Tooltip(
          message: 'More options',
          child: InkWell(
            key: const ValueKey('composer-more-toggle'),
            mouseCursor: SystemMouseCursors.click,
            onTap: toggle,
            borderRadius: BorderRadius.circular(8),
            child: Container(
              width: 32,
              height: 32,
              decoration: BoxDecoration(
                color: isOpen ? t.surfaceHover : Colors.transparent,
                borderRadius: BorderRadius.circular(8),
                border: Border.all(color: t.border),
              ),
              child: Center(
                child: Icon(
                  LucideIcons.ellipsis,
                  size: 15,
                  color: t.textSecondary,
                ),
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
          child: _ContextDetailsContent(
            usage: usage,
            draftText: draftText,
            autoCompactEnabled: autoCompactEnabled,
            isStreaming: isStreaming,
            hasConversation: hasConversation,
            onCompact: onCompact,
            onClose: close,
          ),
        );
      },
      builder: (_, toggle, isOpen) => Tooltip(
        message:
            'Context: ${_formatContextTokens(totalUsed)} / ${_formatContextTokens(win)} (${pct.toStringAsFixed(1)}%)',
        child: InkWell(
          key: const ValueKey('composer-context-toggle'),
          mouseCursor: SystemMouseCursors.click,
          onTap: toggle,
          borderRadius: BorderRadius.circular(8),
          child: Container(
            width: 32,
            height: 32,
            decoration: BoxDecoration(
              color: isOpen ? t.surfaceHover : Colors.transparent,
              borderRadius: BorderRadius.circular(8),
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

String _formatContextTokens(int n) {
  if (n >= 1000000) return '${(n / 1000000).toStringAsFixed(1)}M';
  if (n >= 1000) {
    return '${(n / 1000).toStringAsFixed(n >= 10000 ? 0 : 1)}k';
  }
  return '$n';
}

class _ContextDetailsContent extends StatelessWidget {
  const _ContextDetailsContent({
    required this.usage,
    required this.draftText,
    required this.autoCompactEnabled,
    required this.isStreaming,
    required this.hasConversation,
    required this.onCompact,
    required this.onClose,
  });

  final ConversationContextUsage usage;
  final String draftText;
  final bool autoCompactEnabled;
  final bool isStreaming;
  final bool hasConversation;
  final Future<void> Function() onCompact;
  final VoidCallback onClose;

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
    final popT = context.tokens;
    final draftTokens = draftText.isEmpty ? 0 : (draftText.length / 4).ceil();
    final totalUsed = usage.usedTokens + draftTokens;
    final win = max(1, usage.contextWindowTokens);
    final pct = ((totalUsed / win) * 100).clamp(0.0, 100.0);
    final popRingColor = pct >= usage.thresholdPercent
        ? const Color(0xFFF43F5E)
        : pct >= max(50.0, usage.thresholdPercent - 20)
            ? const Color(0xFFF59E0B)
            : EnsembleTokens.mint;

    final effectiveSegments = <ContextBreakdownSegment>[];
    var addedDraft = false;
    for (final s in usage.segments) {
      if (draftTokens > 0 && s.key == 'messages') {
        final nextTok = s.tokens + draftTokens;
        effectiveSegments.add(
          ContextBreakdownSegment(
            key: s.key,
            label: s.label,
            tokens: nextTok,
            percent: ((nextTok / win) * 100).clamp(0.0, 100.0),
          ),
        );
        addedDraft = true;
      } else {
        effectiveSegments.add(s);
      }
    }
    if (draftTokens > 0 && !addedDraft) {
      effectiveSegments.add(
        ContextBreakdownSegment(
          key: 'messages',
          label: 'Draft',
          tokens: draftTokens,
          percent: ((draftTokens / win) * 100).clamp(0.0, 100.0),
        ),
      );
    }
    final isHarness = usage.source.toLowerCase() == 'harness';

    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Expanded(
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Flexible(
                    child: Text(
                      'Context Window',
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 13.5,
                        fontWeight: FontWeight.w600,
                        color: popT.text,
                      ),
                    ),
                  ),
                  const SizedBox(width: 6),
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 5,
                      vertical: 1.5,
                    ),
                    decoration: BoxDecoration(
                      color: popT.bg,
                      borderRadius: BorderRadius.circular(5),
                      border: Border.all(color: popT.border),
                    ),
                    child: Text(
                      isHarness ? 'Harness' : 'Estimated',
                      style: TextStyle(
                        fontSize: 9.5,
                        fontWeight: FontWeight.w500,
                        color: popT.textMuted,
                      ),
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(width: 6),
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
          '${_formatContextTokens(totalUsed)} / ${_formatContextTokens(win)} tokens${autoCompactEnabled ? ' · Auto-compact at ${usage.thresholdPercent}%' : ' · Auto-compact disabled'}',
          style: TextStyle(fontSize: 11.5, color: popT.textMuted),
        ),
        if (usage.compactedCount > 0) ...[
          const SizedBox(height: 2),
          Text(
            'Compacted ${usage.compactedCount}×',
            style: TextStyle(
              fontSize: 10.5,
              color: popT.textSecondary,
              fontWeight: FontWeight.w500,
            ),
          ),
        ],
        const SizedBox(height: 10),
        // Stacked multi-color progress bar with threshold marker
        LayoutBuilder(
          builder: (_, barConstraints) {
            final barW = barConstraints.maxWidth;
            final thrX =
                (usage.thresholdPercent / 100.0).clamp(0.05, 0.98) * barW;
            final nonEmptySegs = effectiveSegments
                .where((s) => s.tokens > 0 || s.percent > 0)
                .toList();
            final rawSegWidths = [
              for (final s in nonEmptySegs)
                (max(0.8, s.percent) / 100.0) * barW,
            ];
            final totalSegW =
                rawSegWidths.fold<double>(0.0, (a, b) => a + b);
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
        if (effectiveSegments.isEmpty)
          Padding(
            padding: const EdgeInsets.only(bottom: 8),
            child: Text(
              'No context usage recorded yet.',
              style: TextStyle(fontSize: 11.5, color: popT.textMuted),
            ),
          )
        else
          for (final seg in effectiveSegments)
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
                    '${_formatContextTokens(seg.tokens)} (${seg.percent.toStringAsFixed(seg.percent % 1 == 0 ? 0 : 1)}%)',
                    style: TextStyle(
                      fontFamily: 'JetBrainsMono',
                      fontSize: 11,
                      color: popT.text,
                    ),
                  ),
                ],
              ),
            ),
        if (hasConversation) ...[
          const SizedBox(height: 8),
          SizedBox(
            width: double.infinity,
            child: OutlinedButton.icon(
              onPressed: (!usage.canCompact || isStreaming || usage.isCompacting)
                  ? null
                  : () {
                      onClose();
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
              icon: usage.isCompacting
                  ? SizedBox(
                      width: 13,
                      height: 13,
                      child: CircularProgressIndicator(
                        strokeWidth: 1.8,
                        color: popT.textSecondary,
                      ),
                    )
                  : Icon(
                      LucideIcons.minimize2,
                      size: 13.5,
                      color: (!usage.canCompact || isStreaming)
                          ? popT.textMuted
                          : popT.text,
                    ),
              label: Text(
                usage.isCompacting ? 'Compacting...' : 'Compact Context',
                style: const TextStyle(fontSize: 12),
              ),
            ),
          ),
        ],
      ],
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

class _ReferencedChatChip extends StatelessWidget {
  const _ReferencedChatChip({
    required this.title,
    required this.onRemove,
  });

  final String title;
  final VoidCallback onRemove;

  @override
  Widget build(BuildContext context) {
    final t = context.tokens;
    return Container(
      constraints: const BoxConstraints(maxWidth: 220),
      padding: const EdgeInsets.fromLTRB(8, 4, 4, 4),
      decoration: BoxDecoration(
        color: t.bg,
        borderRadius: BorderRadius.circular(999),
        border: Border.all(color: EnsembleTokens.mint.withValues(alpha: 0.45)),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(
            LucideIcons.messagesSquare,
            size: 12,
            color: EnsembleTokens.mint,
          ),
          const SizedBox(width: 5),
          Flexible(
            child: Text(
              title,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: 11.5,
                fontWeight: FontWeight.w500,
                color: t.text,
              ),
            ),
          ),
          const SizedBox(width: 4),
          Semantics(
            button: true,
            label: 'Remove referenced chat $title',
            child: Tooltip(
              message: 'Remove reference',
              child: Material(
                type: MaterialType.transparency,
                child: InkWell(
                  key: const ValueKey('referenced-chat-remove'),
                  mouseCursor: SystemMouseCursors.click,
                  onTap: onRemove,
                  borderRadius: BorderRadius.circular(6),
                  child: SizedBox(
                    width: 24,
                    height: 24,
                    child: Center(
                      child: Icon(
                        LucideIcons.x,
                        size: 12.5,
                        color: t.textMuted,
                      ),
                    ),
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

class _ChatMcpButton extends StatelessWidget {
  const _ChatMcpButton({
    required this.servers,
    required this.overrideIds,
    required this.effectiveSet,
    required this.compact,
    required this.onToggle,
    required this.onReset,
  });

  final List<UserMcpServerView> servers;
  final List<String>? overrideIds;
  final Set<String> effectiveSet;
  final bool compact;
  final ValueChanged<String> onToggle;
  final VoidCallback onReset;

  static Future<void> openSheet(
    BuildContext context, {
    required List<UserMcpServerView> servers,
    required List<String>? overrideIds,
    required Set<String> effectiveSet,
    required ValueChanged<String> onToggle,
    required VoidCallback onReset,
  }) async {
    final t = context.tokens;
    final screen = MediaQuery.sizeOf(context);
    final isMobile = screen.width < 640;

    if (!isMobile) {
      await showDialog<void>(
        context: context,
        barrierColor: Colors.black.withValues(alpha: 0.45),
        builder: (ctx) => Dialog(
          backgroundColor: t.popover,
          insetPadding: const EdgeInsets.all(24),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(16),
            side: BorderSide(color: t.border),
          ),
          child: ConstrainedBox(
            constraints: BoxConstraints(
              maxWidth: 420,
              maxHeight: (MediaQuery.sizeOf(ctx).height * 0.7).clamp(260.0, 560.0),
            ),
            child: _ChatMcpPanelContent(
              servers: servers,
              overrideIds: overrideIds,
              effectiveSet: effectiveSet,
              onToggle: onToggle,
              onReset: onReset,
              onClose: () => Navigator.of(ctx).pop(),
            ),
          ),
        ),
      );
      return;
    }

    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: t.popover,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (ctx) => SafeArea(
        child: ConstrainedBox(
          constraints: BoxConstraints(
            maxHeight: MediaQuery.sizeOf(ctx).height * 0.65,
          ),
          child: _ChatMcpPanelContent(
            servers: servers,
            overrideIds: overrideIds,
            effectiveSet: effectiveSet,
            onToggle: onToggle,
            onReset: onReset,
            onClose: () => Navigator.of(ctx).pop(),
          ),
        ),
      ),
    );
  }

  Widget _buildPill(BuildContext context, {VoidCallback? onTap}) {
    final t = context.tokens;
    final isCustom = overrideIds != null;
    final accentFg = t.isDark ? const Color(0xFF38BDF8) : const Color(0xFF0369A1);
    final fg = isCustom ? accentFg : t.textSecondary;

    return Semantics(
      button: true,
      toggled: isCustom,
      label: 'Chat MCP servers (${effectiveSet.length}/${servers.length})',
      child: Tooltip(
        message: 'Per-chat MCP servers (${effectiveSet.length}/${servers.length})',
        child: InkWell(
          key: const ValueKey('composer-mcp-toggle'),
          mouseCursor: SystemMouseCursors.click,
          onTap: onTap,
          borderRadius: BorderRadius.circular(8),
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 160),
            width: compact ? 32 : null,
            height: 32,
            padding: compact
                ? EdgeInsets.zero
                : const EdgeInsets.symmetric(horizontal: 10),
            decoration: BoxDecoration(
              color: isCustom
                  ? const Color(0xFF0EA5E9).withValues(alpha: 0.14)
                  : Colors.transparent,
              borderRadius: BorderRadius.circular(8),
              border: Border.all(
                color: isCustom
                    ? const Color(0xFF0EA5E9).withValues(alpha: 0.55)
                    : t.border,
              ),
            ),
            child: compact
                ? Center(
                    child: Icon(
                      LucideIcons.plug,
                      size: 15,
                      color: fg,
                    ),
                  )
                : Row(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.center,
                    children: [
                      Icon(
                        LucideIcons.plug,
                        size: 13.5,
                        color: fg,
                      ),
                      const SizedBox(width: 5),
                      Text(
                        'MCP ${effectiveSet.length}/${servers.length}',
                        style: TextStyle(
                          fontSize: 12,
                          fontWeight:
                              isCustom ? FontWeight.w600 : FontWeight.w500,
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

  @override
  Widget build(BuildContext context) {
    final screen = MediaQuery.sizeOf(context);
    final isMobile = screen.width < 640;

    if (isMobile) {
      return _buildPill(
        context,
        onTap: () => unawaited(
          openSheet(
            context,
            servers: servers,
            overrideIds: overrideIds,
            effectiveSet: effectiveSet,
            onToggle: onToggle,
            onReset: onReset,
          ),
        ),
      );
    }

    final popW = min(360.0, screen.width - 24.0);
    return AnchoredPopoverButton(
      popoverWidth: popW,
      targetAnchor: Alignment.topLeft,
      followerAnchor: Alignment.bottomLeft,
      offset: const Offset(0, -10),
      popoverBuilder: (ctx, close) {
        final popT = ctx.tokens;
        final maxH = min(460.0, MediaQuery.sizeOf(ctx).height * 0.6);
        return Container(
          width: popW,
          constraints: BoxConstraints(maxHeight: maxH),
          decoration: BoxDecoration(
            color: popT.popover,
            borderRadius: BorderRadius.circular(16),
            border: Border.all(color: popT.border),
            boxShadow: const [
              BoxShadow(
                color: Color(0x4D000000),
                blurRadius: 28,
                offset: Offset(0, 10),
              ),
            ],
          ),
          clipBehavior: Clip.antiAlias,
          child: Material(
            type: MaterialType.transparency,
            child: _ChatMcpPanelContent(
              servers: servers,
              overrideIds: overrideIds,
              effectiveSet: effectiveSet,
              onToggle: onToggle,
              onReset: onReset,
              onClose: close,
            ),
          ),
        );
      },
      builder: (ctx, toggle, _) => _buildPill(ctx, onTap: toggle),
    );
  }
}

class _ChatMcpPanelContent extends StatefulWidget {
  const _ChatMcpPanelContent({
    required this.servers,
    required this.overrideIds,
    required this.effectiveSet,
    required this.onToggle,
    required this.onReset,
    required this.onClose,
  });

  final List<UserMcpServerView> servers;
  final List<String>? overrideIds;
  final Set<String> effectiveSet;
  final ValueChanged<String> onToggle;
  final VoidCallback onReset;
  final VoidCallback onClose;

  @override
  State<_ChatMcpPanelContent> createState() => _ChatMcpPanelContentState();
}

class _ChatMcpPanelContentState extends State<_ChatMcpPanelContent> {
  late final Set<String> _localSet = Set<String>.of(widget.effectiveSet);
  late bool _localCustom = widget.overrideIds != null;

  @override
  Widget build(BuildContext context) {
    final t = context.tokens;
    final servers = widget.servers;

    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 12, 10, 6),
          child: Row(
            children: [
              Icon(LucideIcons.plug, size: 16, color: t.textSecondary),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  'Chat MCP Servers (${_localSet.length}/${servers.length})',
                  style: TextStyle(
                    fontSize: 14,
                    fontWeight: FontWeight.w600,
                    color: t.text,
                  ),
                ),
              ),
              if (_localCustom) ...[
                _McpActionButton(
                  label: 'Reset',
                  height: 32,
                  onTap: () {
                    widget.onReset();
                    widget.onClose();
                  },
                ),
                const SizedBox(width: 6),
              ],
              Tooltip(
                message: 'Close',
                child: InkWell(
                  onTap: widget.onClose,
                  borderRadius: BorderRadius.circular(8),
                  child: SizedBox(
                    width: 32,
                    height: 32,
                    child: Icon(
                      LucideIcons.x,
                      size: 16,
                      color: t.textSecondary,
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
          child: Row(
            children: [
              Expanded(
                child: Text(
                  _localCustom
                      ? 'Custom MCP servers for this chat'
                      : 'Using default MCP settings',
                  style: TextStyle(fontSize: 11.5, color: t.textMuted),
                ),
              ),
              _McpActionButton(
                label: 'Enable all',
                onTap: () {
                  for (final srv in servers) {
                    if (!_localSet.contains(srv.id)) {
                      _localSet.add(srv.id);
                      widget.onToggle(srv.id);
                    }
                  }
                  setState(() => _localCustom = true);
                },
              ),
              const SizedBox(width: 6),
              _McpActionButton(
                label: 'Disable all',
                onTap: () {
                  for (final srv in servers) {
                    if (_localSet.contains(srv.id)) {
                      _localSet.remove(srv.id);
                      widget.onToggle(srv.id);
                    }
                  }
                  setState(() => _localCustom = true);
                },
              ),
            ],
          ),
        ),
        Divider(height: 1, color: t.border),
        Flexible(
          child: ListView.builder(
            shrinkWrap: true,
            itemCount: servers.length,
            itemBuilder: (_, idx) {
              final srv = servers[idx];
              final enabled = _localSet.contains(srv.id);
              void toggleServer() {
                setState(() {
                  _localCustom = true;
                  if (_localSet.contains(srv.id)) {
                    _localSet.remove(srv.id);
                  } else {
                    _localSet.add(srv.id);
                  }
                });
                widget.onToggle(srv.id);
              }

              return ListTile(
                dense: true,
                onTap: toggleServer,
                trailing: SpringSwitch(
                  value: enabled,
                  onChanged: (_) => toggleServer(),
                ),
                title: Text(
                  srv.name,
                  style: TextStyle(
                    fontSize: 13.5,
                    fontWeight: FontWeight.w500,
                    color: t.text,
                  ),
                ),
                subtitle: srv.description.isNotEmpty
                    ? Text(
                        srv.description,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 11.5,
                          color: t.textMuted,
                        ),
                      )
                    : null,
              );
            },
          ),
        ),
      ],
    );
  }
}

class _McpActionButton extends StatelessWidget {
  const _McpActionButton({
    required this.label,
    required this.onTap,
    this.height = 28,
  });

  final String label;
  final VoidCallback onTap;
  final double height;

  @override
  Widget build(BuildContext context) {
    final t = context.tokens;
    return Material(
      color: t.surface,
      borderRadius: BorderRadius.circular(8),
      child: InkWell(
        mouseCursor: SystemMouseCursors.click,
        onTap: onTap,
        borderRadius: BorderRadius.circular(8),
        hoverColor: t.surfaceHover,
        child: Container(
          height: height,
          padding: const EdgeInsets.symmetric(horizontal: 10),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(8),
            border: Border.all(color: t.border),
          ),
          alignment: Alignment.center,
          child: Text(
            label,
            style: TextStyle(
              fontSize: 11.5,
              height: 1.0,
              fontWeight: FontWeight.w500,
              color: t.text,
            ),
          ),
        ),
      ),
    );
  }
}

class _PromptsSkillsButton extends StatelessWidget {
  const _PromptsSkillsButton({
    required this.prompts,
    required this.skills,
    required this.compact,
    required this.onInsertSnippet,
    this.onOpenPromptsSettings,
    this.onOpenSkillsSettings,
  });

  final List<CustomPrompt> prompts;
  final List<CustomSkill> skills;
  final bool compact;
  final ValueChanged<String> onInsertSnippet;
  final VoidCallback? onOpenPromptsSettings;
  final VoidCallback? onOpenSkillsSettings;

  static Future<void> openSheet(
    BuildContext context, {
    required List<CustomPrompt> prompts,
    required List<CustomSkill> skills,
    required ValueChanged<String> onInsertSnippet,
    VoidCallback? onOpenPromptsSettings,
    VoidCallback? onOpenSkillsSettings,
  }) async {
    final t = context.tokens;
    final screen = MediaQuery.sizeOf(context);
    final isMobile = screen.width < 640;

    if (!isMobile) {
      await showDialog<void>(
        context: context,
        barrierColor: Colors.black.withValues(alpha: 0.45),
        builder: (ctx) => Dialog(
          backgroundColor: t.popover,
          insetPadding: const EdgeInsets.all(24),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(16),
            side: BorderSide(color: t.border),
          ),
          child: ConstrainedBox(
            constraints: BoxConstraints(
              maxWidth: 460,
              maxHeight: (MediaQuery.sizeOf(ctx).height * 0.75).clamp(280.0, 620.0),
            ),
            child: _PromptsSkillsPanelContent(
              prompts: prompts,
              skills: skills,
              onInsertSnippet: onInsertSnippet,
              onOpenPromptsSettings: onOpenPromptsSettings,
              onOpenSkillsSettings: onOpenSkillsSettings,
              onClose: () => Navigator.of(ctx).pop(),
            ),
          ),
        ),
      );
      return;
    }

    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: t.popover,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (ctx) => SafeArea(
        child: Padding(
          padding: EdgeInsets.only(
            bottom: MediaQuery.viewInsetsOf(ctx).bottom,
          ),
          child: ConstrainedBox(
            constraints: BoxConstraints(
              maxHeight: MediaQuery.sizeOf(ctx).height * 0.72,
            ),
            child: _PromptsSkillsPanelContent(
              prompts: prompts,
              skills: skills,
              onInsertSnippet: onInsertSnippet,
              onOpenPromptsSettings: onOpenPromptsSettings,
              onOpenSkillsSettings: onOpenSkillsSettings,
              onClose: () => Navigator.of(ctx).pop(),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildPill(BuildContext context, {VoidCallback? onTap}) {
    final t = context.tokens;
    final total = prompts.length + skills.length;

    return Semantics(
      button: true,
      label: 'Insert prompt or skill',
      child: Tooltip(
        message: 'Insert prompt or skill (or type /slug)',
        child: InkWell(
          key: const ValueKey('composer-prompts-skills-toggle'),
          mouseCursor: SystemMouseCursors.click,
          onTap: onTap,
          borderRadius: BorderRadius.circular(8),
          child: Container(
            width: compact ? 32 : null,
            height: 32,
            padding: compact
                ? EdgeInsets.zero
                : const EdgeInsets.symmetric(horizontal: 10),
            decoration: BoxDecoration(
              color: Colors.transparent,
              borderRadius: BorderRadius.circular(8),
              border: Border.all(color: t.border),
            ),
            child: compact
                ? Center(
                    child: Icon(
                      LucideIcons.wandSparkles,
                      size: 15,
                      color: t.textSecondary,
                    ),
                  )
                : Row(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.center,
                    children: [
                      Icon(
                        LucideIcons.wandSparkles,
                        size: 13.5,
                        color: t.textSecondary,
                      ),
                      const SizedBox(width: 5),
                      Text(
                        total > 0 ? 'Prompts ($total)' : 'Prompts',
                        style: TextStyle(
                          fontSize: 12,
                          fontWeight: FontWeight.w500,
                          height: 1.0,
                          color: t.textSecondary,
                        ),
                      ),
                    ],
                  ),
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final screen = MediaQuery.sizeOf(context);
    final isMobile = screen.width < 640;

    if (isMobile) {
      return _buildPill(
        context,
        onTap: () => unawaited(
          openSheet(
            context,
            prompts: prompts,
            skills: skills,
            onInsertSnippet: onInsertSnippet,
            onOpenPromptsSettings: onOpenPromptsSettings,
            onOpenSkillsSettings: onOpenSkillsSettings,
          ),
        ),
      );
    }

    final popW = min(400.0, screen.width - 24.0);
    return AnchoredPopoverButton(
      popoverWidth: popW,
      targetAnchor: Alignment.topLeft,
      followerAnchor: Alignment.bottomLeft,
      offset: const Offset(0, -10),
      popoverBuilder: (ctx, close) {
        final popT = ctx.tokens;
        final maxH = min(500.0, MediaQuery.sizeOf(ctx).height * 0.65);
        return Container(
          width: popW,
          constraints: BoxConstraints(maxHeight: maxH),
          decoration: BoxDecoration(
            color: popT.popover,
            borderRadius: BorderRadius.circular(16),
            border: Border.all(color: popT.border),
            boxShadow: const [
              BoxShadow(
                color: Color(0x4D000000),
                blurRadius: 28,
                offset: Offset(0, 10),
              ),
            ],
          ),
          clipBehavior: Clip.antiAlias,
          child: Material(
            type: MaterialType.transparency,
            child: _PromptsSkillsPanelContent(
              prompts: prompts,
              skills: skills,
              onInsertSnippet: onInsertSnippet,
              onOpenPromptsSettings: onOpenPromptsSettings,
              onOpenSkillsSettings: onOpenSkillsSettings,
              onClose: close,
            ),
          ),
        );
      },
      builder: (ctx, toggle, _) => _buildPill(ctx, onTap: toggle),
    );
  }
}

class _PromptsSkillsPanelContent extends StatefulWidget {
  const _PromptsSkillsPanelContent({
    required this.prompts,
    required this.skills,
    required this.onInsertSnippet,
    required this.onClose,
    this.onOpenPromptsSettings,
    this.onOpenSkillsSettings,
  });

  final List<CustomPrompt> prompts;
  final List<CustomSkill> skills;
  final ValueChanged<String> onInsertSnippet;
  final VoidCallback onClose;
  final VoidCallback? onOpenPromptsSettings;
  final VoidCallback? onOpenSkillsSettings;

  @override
  State<_PromptsSkillsPanelContent> createState() =>
      _PromptsSkillsPanelContentState();
}

class _PromptsSkillsPanelContentState
    extends State<_PromptsSkillsPanelContent> {
  String _query = '';

  @override
  Widget build(BuildContext context) {
    final sheetT = context.tokens;
    final prompts = widget.prompts;
    final skills = widget.skills;
    final showSearch = (prompts.length + skills.length) > 4;
    final q = _query.trim().toLowerCase();
    final filteredPrompts = q.isEmpty
        ? prompts
        : prompts
            .where(
              (p) =>
                  p.name.toLowerCase().contains(q) ||
                  p.slug.toLowerCase().contains(q) ||
                  p.description.toLowerCase().contains(q),
            )
            .toList();
    final filteredSkills = q.isEmpty
        ? skills
        : skills
            .where(
              (s) =>
                  s.name.toLowerCase().contains(q) ||
                  s.slug.toLowerCase().contains(q) ||
                  s.description.toLowerCase().contains(q),
            )
            .toList();

    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 12, 12, 10),
          child: Row(
            children: [
              Icon(
                LucideIcons.wandSparkles,
                size: 16,
                color: sheetT.textSecondary,
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  'Prompts & Skills',
                  style: TextStyle(
                    fontSize: 14,
                    fontWeight: FontWeight.w600,
                    color: sheetT.text,
                  ),
                ),
              ),
              Tooltip(
                message: 'Close',
                child: InkWell(
                  onTap: widget.onClose,
                  borderRadius: BorderRadius.circular(8),
                  child: SizedBox(
                    width: 32,
                    height: 32,
                    child: Icon(
                      LucideIcons.x,
                      size: 16,
                      color: sheetT.textSecondary,
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
        if (showSearch)
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 10),
            child: SizedBox(
              height: 36,
              child: TextField(
                onChanged: (v) => setState(() => _query = v),
                style: TextStyle(fontSize: 13, color: sheetT.text),
                decoration: InputDecoration(
                  hintText: 'Search prompts and skills...',
                  hintStyle: TextStyle(
                    fontSize: 12.5,
                    color: sheetT.textMuted,
                  ),
                  prefixIcon: Icon(
                    LucideIcons.search,
                    size: 14,
                    color: sheetT.textMuted,
                  ),
                  filled: true,
                  fillColor: sheetT.bg,
                  contentPadding: const EdgeInsets.symmetric(
                    horizontal: 10,
                    vertical: 0,
                  ),
                  border: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(8),
                    borderSide: BorderSide(color: sheetT.border),
                  ),
                  enabledBorder: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(8),
                    borderSide: BorderSide(color: sheetT.border),
                  ),
                  focusedBorder: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(8),
                    borderSide: BorderSide(color: sheetT.textMuted),
                  ),
                ),
              ),
            ),
          ),
        Divider(height: 1, color: sheetT.border),
        Flexible(
          child: SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(12, 10, 12, 14),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                _PromptsSkillsSectionHeader(
                  label: 'Prompts',
                  count: filteredPrompts.length,
                  onManage: widget.onOpenPromptsSettings == null
                      ? null
                      : () {
                          widget.onClose();
                          widget.onOpenPromptsSettings!();
                        },
                ),
                const SizedBox(height: 6),
                if (filteredPrompts.isEmpty)
                  _PromptsSkillsEmptyRow(
                    message: prompts.isEmpty
                        ? 'No enabled prompts yet. Type /slug in the composer once added.'
                        : 'No prompts match "$_query".',
                  )
                else
                  for (final p in filteredPrompts) ...[
                    _PromptsSkillsItemRow(
                      key: ValueKey('picker-prompt-${p.id}'),
                      icon: LucideIcons.fileText,
                      iconColor: sheetT.textSecondary,
                      title: p.name,
                      slug: p.slug,
                      badge: p.isGlobal ? 'Server Prompt' : 'My Prompt',
                      description: p.description,
                      onTap: () {
                        widget.onClose();
                        widget.onInsertSnippet(formatPromptForComposer(p));
                      },
                    ),
                    const SizedBox(height: 4),
                  ],
                const SizedBox(height: 12),
                _PromptsSkillsSectionHeader(
                  label: 'Skills',
                  count: filteredSkills.length,
                  onManage: widget.onOpenSkillsSettings == null
                      ? null
                      : () {
                          widget.onClose();
                          widget.onOpenSkillsSettings!();
                        },
                ),
                const SizedBox(height: 6),
                if (filteredSkills.isEmpty)
                  _PromptsSkillsEmptyRow(
                    message: skills.isEmpty
                        ? 'No enabled skills yet. Add or enable skills in Settings.'
                        : 'No skills match "$_query".',
                  )
                else
                  for (final s in filteredSkills) ...[
                    _PromptsSkillsItemRow(
                      key: ValueKey('picker-skill-${s.id}'),
                      icon: LucideIcons.zap,
                      iconColor: EnsembleTokens.mint,
                      title: s.name,
                      slug: s.slug,
                      badge: s.isGlobal ? 'Server Skill' : 'My Skill',
                      description: s.description,
                      onTap: () {
                        widget.onClose();
                        widget.onInsertSnippet(formatSkillForComposer(s));
                      },
                    ),
                    const SizedBox(height: 4),
                  ],
              ],
            ),
          ),
        ),
      ],
    );
  }
}

class _PromptsSkillsSectionHeader extends StatelessWidget {
  const _PromptsSkillsSectionHeader({
    required this.label,
    required this.count,
    this.onManage,
  });

  final String label;
  final int count;
  final VoidCallback? onManage;

  @override
  Widget build(BuildContext context) {
    final t = context.tokens;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 4),
      child: Row(
        children: [
          Text(
            label,
            style: TextStyle(
              fontSize: 11.5,
              fontWeight: FontWeight.w600,
              color: t.textMuted,
            ),
          ),
          const SizedBox(width: 6),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1.5),
            decoration: BoxDecoration(
              color: t.surface,
              borderRadius: BorderRadius.circular(6),
              border: Border.all(color: t.border),
            ),
            child: Text(
              '$count',
              style: TextStyle(
                fontFamily: 'JetBrainsMono',
                fontSize: 10,
                fontWeight: FontWeight.w500,
                height: 1.0,
                color: t.textMuted,
              ),
            ),
          ),
          const Spacer(),
          if (onManage != null)
            InkWell(
              mouseCursor: SystemMouseCursors.click,
              onTap: onManage,
              borderRadius: BorderRadius.circular(8),
              child: Container(
                height: 28,
                padding: const EdgeInsets.symmetric(horizontal: 8),
                decoration: BoxDecoration(
                  color: t.surface,
                  borderRadius: BorderRadius.circular(8),
                  border: Border.all(color: t.border),
                ),
                alignment: Alignment.center,
                child: Text(
                  'Manage',
                  style: TextStyle(
                    fontSize: 11.5,
                    fontWeight: FontWeight.w500,
                    height: 1.0,
                    color: t.textSecondary,
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }
}

class _PromptsSkillsEmptyRow extends StatelessWidget {
  const _PromptsSkillsEmptyRow({required this.message});

  final String message;

  @override
  Widget build(BuildContext context) {
    final t = context.tokens;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 14),
      decoration: BoxDecoration(
        color: t.bg,
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: t.border),
      ),
      child: Text(
        message,
        style: TextStyle(fontSize: 12, color: t.textMuted),
      ),
    );
  }
}

class _PromptsSkillsItemRow extends StatelessWidget {
  const _PromptsSkillsItemRow({
    super.key,
    required this.icon,
    required this.iconColor,
    required this.title,
    required this.slug,
    required this.badge,
    required this.description,
    required this.onTap,
  });

  final IconData icon;
  final Color iconColor;
  final String title;
  final String slug;
  final String badge;
  final String description;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final t = context.tokens;
    return InkWell(
      mouseCursor: SystemMouseCursors.click,
      onTap: onTap,
      borderRadius: BorderRadius.circular(8),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 9),
        decoration: BoxDecoration(
          color: t.bg,
          borderRadius: BorderRadius.circular(8),
          border: Border.all(color: t.border),
        ),
        child: Row(
          children: [
            Icon(icon, size: 15, color: iconColor),
            const SizedBox(width: 9),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Row(
                    children: [
                      Flexible(
                        child: Text(
                          title,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 13,
                            fontWeight: FontWeight.w500,
                            color: t.text,
                          ),
                        ),
                      ),
                      if (slug.isNotEmpty) ...[
                        const SizedBox(width: 6),
                        Text(
                          '/$slug',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontFamily: 'JetBrainsMono',
                            fontSize: 11,
                            color: t.textMuted,
                          ),
                        ),
                      ],
                      const SizedBox(width: 6),
                      Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 5,
                          vertical: 2,
                        ),
                        decoration: BoxDecoration(
                          color: t.surface,
                          borderRadius: BorderRadius.circular(6),
                          border: Border.all(color: t.border),
                        ),
                        child: Text(
                          badge,
                          style: TextStyle(
                            fontSize: 9.5,
                            fontWeight: FontWeight.w500,
                            height: 1.0,
                            color: t.textMuted,
                          ),
                        ),
                      ),
                    ],
                  ),
                  if (description.isNotEmpty) ...[
                    const SizedBox(height: 3),
                    Text(
                      description,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 11.5,
                        color: t.textSecondary,
                      ),
                    ),
                  ],
                ],
              ),
            ),
            const SizedBox(width: 6),
            Icon(
              LucideIcons.chevronRight,
              size: 14,
              color: t.textMuted,
            ),
          ],
        ),
      ),
    );
  }
}
