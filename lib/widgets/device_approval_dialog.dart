import 'dart:async';
import 'dart:convert';
import 'dart:math';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../state/device_control_controller.dart';
import '../theme/ensemble_theme.dart';
import 'smooth_scroll.dart';

/// Modal approval prompt for a pending remote device tool call.
class DeviceApprovalDialog extends StatefulWidget {
  const DeviceApprovalDialog({
    super.key,
    required this.approval,
    required this.onResolve,
    this.fallbackConversationTitle,
    this.queueLength = 1,
  });

  final PendingDeviceApproval approval;
  final ValueChanged<ApprovalDecision> onResolve;
  final String? fallbackConversationTitle;
  final int queueLength;

  @override
  State<DeviceApprovalDialog> createState() => _DeviceApprovalDialogState();
}

class _DeviceApprovalDialogState extends State<DeviceApprovalDialog> {
  Timer? _timer;
  late int _remainingSeconds;
  final SmoothScrollController _codeScrollCtrl = SmoothScrollController();
  final FocusNode _focusNode = FocusNode(debugLabel: 'device-approval-dialog');

  @override
  void initState() {
    super.initState();
    _remainingSeconds = _computeRemainingSeconds();
    if (widget.approval.expiresAt != null) {
      _startTimer();
    }
  }

  void _startTimer() {
    _timer?.cancel();
    _timer = Timer.periodic(const Duration(seconds: 1), (_) {
      if (!mounted) return;
      final next = _computeRemainingSeconds();
      if (next != _remainingSeconds) {
        setState(() => _remainingSeconds = next);
      }
    });
  }

  @override
  void didUpdateWidget(covariant DeviceApprovalDialog oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.approval.id != widget.approval.id ||
        oldWidget.approval.expiresAt != widget.approval.expiresAt) {
      _remainingSeconds = _computeRemainingSeconds();
      if (widget.approval.expiresAt != null) {
        _startTimer();
      } else {
        _timer?.cancel();
        _timer = null;
      }
    }
  }

  @override
  void dispose() {
    _timer?.cancel();
    _codeScrollCtrl.dispose();
    _focusNode.dispose();
    super.dispose();
  }

  int _computeRemainingSeconds() {
    final expiresAt = widget.approval.expiresAt;
    if (expiresAt == null) return 0;
    final diff = expiresAt.difference(DateTime.now());
    if (diff.isNegative) return 0;
    return (diff.inMilliseconds / 1000).ceil().clamp(0, 9999);
  }

  String _formatCommandOrArgs() {
    final args = widget.approval.args;
    if (args.isEmpty) {
      return widget.approval.summary;
    }
    if (widget.approval.tool == 'shell_exec' && args['command'] is String) {
      final cmd = args['command'] as String;
      final extras = <String, dynamic>{
        for (final entry in args.entries)
          if (entry.key != 'command' && entry.key != 'cwd')
            entry.key: entry.value,
      };
      if (extras.isEmpty) return cmd;
      return '$cmd\n\n${const JsonEncoder.withIndent('  ').convert(extras)}';
    }
    return const JsonEncoder.withIndent('  ').convert(args);
  }

  @override
  Widget build(BuildContext context) {
    final t = context.tokens;
    final screen = MediaQuery.sizeOf(context);
    final maxDialogW = min(520.0, max(280.0, screen.width - 24.0));
    final chatTitle = (widget.approval.conversationTitle?.trim().isNotEmpty ==
            true)
        ? widget.approval.conversationTitle!.trim()
        : (widget.fallbackConversationTitle?.trim().isNotEmpty == true)
            ? widget.fallbackConversationTitle!.trim()
            : widget.approval.conversationId;

    final isPaused = widget.approval.expiresAt == null;
    final urgent = !isPaused && _remainingSeconds <= 15;
    final countdownColor = isPaused
        ? const Color(0xFFF59E0B)
        : urgent
            ? const Color(0xFFF43F5E)
            : _remainingSeconds <= 45
                ? const Color(0xFFF59E0B)
                : t.textSecondary;

    final commandText = _formatCommandOrArgs();
    final showSummarySubtitle = widget.approval.summary.isNotEmpty &&
        widget.approval.summary != commandText;

    return CallbackShortcuts(
      bindings: {
        const SingleActivator(LogicalKeyboardKey.escape): () =>
            widget.onResolve(ApprovalDecision.deny),
      },
      child: Focus(
        focusNode: _focusNode,
        autofocus: true,
        child: Material(
          color: Colors.transparent,
          child: ConstrainedBox(
            constraints: BoxConstraints(
              maxWidth: maxDialogW,
              maxHeight: max(300.0, screen.height - 48.0),
            ),
            child: Container(
              padding: const EdgeInsets.all(20),
              decoration: BoxDecoration(
                color: t.popover,
                borderRadius: BorderRadius.circular(20),
                border: Border.all(color: t.border),
                boxShadow: const [
                  BoxShadow(
                    color: Color(0x55000000),
                    blurRadius: 36,
                    offset: Offset(0, 14),
                  ),
                ],
              ),
              child: SingleChildScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Container(
                          width: 34,
                          height: 34,
                          decoration: BoxDecoration(
                            color: const Color(0x1AF59E0B),
                            borderRadius: BorderRadius.circular(10),
                            border: Border.all(color: const Color(0x4DF59E0B)),
                          ),
                          child: const Icon(
                            LucideIcons.shieldAlert,
                            size: 17,
                            color: Color(0xFFF59E0B),
                          ),
                        ),
                        const SizedBox(width: 10),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                'Approve device action',
                                style: TextStyle(
                                  fontSize: 16,
                                  fontWeight: FontWeight.w600,
                                  letterSpacing: -0.2,
                                  color: t.text,
                                ),
                              ),
                              if (widget.queueLength > 1)
                                Text(
                                  '1 of ${widget.queueLength} pending requests',
                                  style: TextStyle(
                                    fontSize: 11.5,
                                    color: t.textMuted,
                                  ),
                                ),
                            ],
                          ),
                        ),
                        const SizedBox(width: 8),
                        Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 9,
                            vertical: 4,
                          ),
                          decoration: BoxDecoration(
                            color: isPaused
                                ? const Color(0x1AF59E0B)
                                : urgent
                                    ? const Color(0x1AF43F5E)
                                    : t.surface,
                            borderRadius: BorderRadius.circular(8),
                            border: Border.all(
                              color: isPaused
                                  ? const Color(0x4DF59E0B)
                                  : urgent
                                      ? const Color(0x4DF43F5E)
                                      : t.border,
                            ),
                          ),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Icon(
                                isPaused ? LucideIcons.pause : LucideIcons.timer,
                                size: 12.5,
                                color: countdownColor,
                              ),
                              const SizedBox(width: 4),
                              Text(
                                isPaused ? 'Paused' : '${_remainingSeconds}s',
                                style: TextStyle(
                                  fontFamily: isPaused ? null : 'JetBrainsMono',
                                  fontSize: 11.5,
                                  fontWeight: FontWeight.w600,
                                  color: countdownColor,
                                  fontFeatures: isPaused
                                      ? null
                                      : const [
                                          FontFeature.tabularFigures(),
                                        ],
                                ),
                              ),
                            ],
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 14),
                    Wrap(
                      spacing: 8,
                      runSpacing: 6,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: [
                        Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 8,
                            vertical: 3,
                          ),
                          decoration: BoxDecoration(
                            color: t.surface,
                            borderRadius: BorderRadius.circular(8),
                            border: Border.all(color: t.border),
                          ),
                          child: Text(
                            widget.approval.tool,
                            style: TextStyle(
                              fontFamily: 'JetBrainsMono',
                              fontSize: 12,
                              fontWeight: FontWeight.w600,
                              color: t.text,
                            ),
                          ),
                        ),
                        if (chatTitle.isNotEmpty)
                          Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Icon(
                                LucideIcons.messageSquare,
                                size: 13,
                                color: t.textMuted,
                              ),
                              const SizedBox(width: 5),
                              ConstrainedBox(
                                constraints: BoxConstraints(
                                  maxWidth: maxDialogW - 150,
                                ),
                                child: Text(
                                  chatTitle,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    fontSize: 12.5,
                                    color: t.textSecondary,
                                  ),
                                ),
                              ),
                            ],
                          ),
                      ],
                    ),
                    if (showSummarySubtitle) ...[
                      const SizedBox(height: 8),
                      Text(
                        widget.approval.summary,
                        style: TextStyle(
                          fontSize: 12.5,
                          color: t.textSecondary,
                        ),
                      ),
                    ],
                    const SizedBox(height: 12),
                    Container(
                      width: double.infinity,
                      constraints: const BoxConstraints(maxHeight: 180),
                      padding: const EdgeInsets.all(12),
                      decoration: BoxDecoration(
                        color: t.codeBg,
                        borderRadius: BorderRadius.circular(12),
                        border: Border.all(color: t.border),
                      ),
                      child: SingleChildScrollView(
                        controller: _codeScrollCtrl,
                        child: SelectableText(
                          commandText,
                          style: TextStyle(
                            fontFamily: 'JetBrainsMono',
                            fontSize: 12.5,
                            height: 1.45,
                            color: t.text,
                          ),
                        ),
                      ),
                    ),
                    if (widget.approval.cwd != null &&
                        widget.approval.cwd!.isNotEmpty) ...[
                      const SizedBox(height: 10),
                      Container(
                        width: double.infinity,
                        padding: const EdgeInsets.symmetric(
                          horizontal: 10,
                          vertical: 7,
                        ),
                        decoration: BoxDecoration(
                          color: t.surface,
                          borderRadius: BorderRadius.circular(10),
                          border: Border.all(color: t.border),
                        ),
                        child: Row(
                          children: [
                            Icon(
                              LucideIcons.folder,
                              size: 13.5,
                              color: t.textMuted,
                            ),
                            const SizedBox(width: 7),
                            Expanded(
                              child: Text(
                                widget.approval.cwd!,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  fontFamily: 'JetBrainsMono',
                                  fontSize: 11.5,
                                  color: t.textSecondary,
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ],
                    const SizedBox(height: 18),
                    LayoutBuilder(
                      builder: (_, constraints) {
                        final compact = constraints.maxWidth < 430;
                        final denyBtn = OutlinedButton(
                          onPressed: () =>
                              widget.onResolve(ApprovalDecision.deny),
                          style: OutlinedButton.styleFrom(
                            foregroundColor: t.isDark
                                ? const Color(0xFFFB7185)
                                : const Color(0xFFE11D48),
                            side: const BorderSide(color: Color(0x4DF43F5E)),
                            padding: const EdgeInsets.symmetric(
                              horizontal: 14,
                              vertical: 11,
                            ),
                            shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(8),
                            ),
                          ),
                          child: const Text(
                            'Deny',
                            style: TextStyle(
                              fontSize: 13,
                              fontWeight: FontWeight.w500,
                            ),
                          ),
                        );

                        final allowChatBtn = OutlinedButton(
                          onPressed: () =>
                              widget.onResolve(ApprovalDecision.allowForChat),
                          style: OutlinedButton.styleFrom(
                            foregroundColor: t.text,
                            side: BorderSide(color: t.border),
                            padding: const EdgeInsets.symmetric(
                              horizontal: 14,
                              vertical: 11,
                            ),
                            shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(8),
                            ),
                          ),
                          child: const Text(
                            'Allow for this chat',
                            style: TextStyle(
                              fontSize: 13,
                              fontWeight: FontWeight.w500,
                            ),
                          ),
                        );

                        final allowOnceBtn = FilledButton(
                          onPressed: () =>
                              widget.onResolve(ApprovalDecision.allowOnce),
                          style: FilledButton.styleFrom(
                            backgroundColor: t.text,
                            foregroundColor: t.bg,
                            padding: const EdgeInsets.symmetric(
                              horizontal: 16,
                              vertical: 11,
                            ),
                            shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(8),
                            ),
                          ),
                          child: const Text(
                            'Allow once',
                            style: TextStyle(
                              fontSize: 13,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        );

                        if (compact) {
                          return Column(
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: [
                              allowOnceBtn,
                              const SizedBox(height: 8),
                              allowChatBtn,
                              const SizedBox(height: 8),
                              denyBtn,
                            ],
                          );
                        }

                        return Row(
                          crossAxisAlignment: CrossAxisAlignment.center,
                          children: [
                            denyBtn,
                            const SizedBox(width: 8),
                            Expanded(
                              child: Wrap(
                                alignment: WrapAlignment.end,
                                spacing: 8,
                                runSpacing: 8,
                                children: [
                                  allowChatBtn,
                                  allowOnceBtn,
                                ],
                              ),
                            ),
                          ],
                        );
                      },
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
