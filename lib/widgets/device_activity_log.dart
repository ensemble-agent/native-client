import 'package:flutter/material.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../models/ensemble_types.dart';
import '../state/device_control_controller.dart';
import '../theme/ensemble_theme.dart';
import 'smooth_scroll.dart';
import 'spring_animations.dart';
import 'themed_select.dart';

/// Opens the remote device control activity log dialog/sheet.
Future<void> showDeviceActivityLogDialog(
  BuildContext context, {
  required DeviceControlController controller,
  List<Conversation> conversations = const [],
}) {
  final isMobile = MediaQuery.sizeOf(context).width < 640;
  return showGeneralDialog<void>(
    context: context,
    barrierDismissible: true,
    barrierLabel: 'Device Activity Log',
    barrierColor: Colors.black54,
    transitionDuration: const Duration(milliseconds: 220),
    transitionBuilder: ensembleDialogTransitionBuilder(
      alignment: isMobile ? Alignment.bottomCenter : Alignment.center,
      initialScale: isMobile ? 0.98 : 0.96,
      offsetY: isMobile ? 24.0 : 8.0,
    ),
    pageBuilder: (_, _, _) => isMobile
        ? DeviceActivityLogDialog(
            controller: controller,
            conversations: conversations,
          )
        : Center(
            child: DeviceActivityLogDialog(
              controller: controller,
              conversations: conversations,
            ),
          ),
  );
}

/// Modal dialog/sheet showing local remote-control tool call history.
class DeviceActivityLogDialog extends StatefulWidget {
  const DeviceActivityLogDialog({
    super.key,
    required this.controller,
    this.conversations = const [],
  });

  final DeviceControlController controller;
  final List<Conversation> conversations;

  @override
  State<DeviceActivityLogDialog> createState() =>
      _DeviceActivityLogDialogState();
}

class _DeviceActivityLogDialogState extends State<DeviceActivityLogDialog> {
  static const String _allFilter = '__all__';
  String _selectedConversationId = _allFilter;
  final SmoothScrollController _scrollCtrl = SmoothScrollController();

  @override
  void dispose() {
    _scrollCtrl.dispose();
    super.dispose();
  }

  String _conversationLabel(String id, Map<String, String> titleById) {
    final title = titleById[id];
    if (title != null && title.trim().isNotEmpty) return title;
    return id.isEmpty ? 'Unknown chat' : id;
  }

  String _formatTime(DateTime at) {
    final local = at.toLocal();
    String two(int v) => v.toString().padLeft(2, '0');
    return '${local.year}-${two(local.month)}-${two(local.day)} '
        '${two(local.hour)}:${two(local.minute)}:${two(local.second)}';
  }

  String _formatDuration(Duration d) {
    if (d.inMilliseconds < 1000) return '${d.inMilliseconds}ms';
    if (d.inSeconds < 60) {
      return '${(d.inMilliseconds / 1000).toStringAsFixed(1)}s';
    }
    return '${d.inMinutes}m ${d.inSeconds % 60}s';
  }

  @override
  Widget build(BuildContext context) {
    final t = context.tokens;
    final screen = MediaQuery.sizeOf(context);
    final isMobile = screen.width < 640;

    final titleById = <String, String>{
      for (final c in widget.conversations) c.id: c.title,
    };

    return ListenableBuilder(
      listenable: widget.controller,
      builder: (context, _) {
        final rawEntries = widget.controller.activityLog;
        final convIds = <String>{};
        for (final entry in rawEntries) {
          if (entry.conversationId.isNotEmpty) {
            convIds.add(entry.conversationId);
          }
        }
        final activeFilter = convIds.contains(_selectedConversationId)
            ? _selectedConversationId
            : _allFilter;

        // Sort newest first while preserving reverse insertion order on ties.
        final indexed = rawEntries.asMap().entries.toList()
          ..sort((a, b) {
            final cmp = b.value.at.compareTo(a.value.at);
            if (cmp != 0) return cmp;
            return b.key.compareTo(a.key);
          });

        final filtered = indexed
            .map((e) => e.value)
            .where(
              (e) =>
                  activeFilter == _allFilter ||
                  e.conversationId == activeFilter,
            )
            .toList();

        final sheet = Container(
          width: isMobile ? screen.width : 620,
          height: isMobile ? screen.height * 0.85 : 560,
          decoration: BoxDecoration(
            color: t.popover,
            borderRadius: isMobile
                ? const BorderRadius.vertical(top: Radius.circular(24))
                : BorderRadius.circular(20),
            border: Border.all(color: t.border),
            boxShadow: const [
              BoxShadow(
                color: Color(0x55000000),
                blurRadius: 36,
                offset: Offset(0, 14),
              ),
            ],
          ),
          clipBehavior: Clip.antiAlias,
          child: Material(
            type: MaterialType.transparency,
            child: Column(
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(20, 16, 12, 12),
                  child: Row(
                    children: [
                      Icon(
                        LucideIcons.activity,
                        size: 18,
                        color: t.textSecondary,
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          'Activity Log',
                          style: TextStyle(
                            fontSize: 17,
                            fontWeight: FontWeight.w600,
                            letterSpacing: -0.3,
                            color: t.text,
                          ),
                        ),
                      ),
                      Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 8,
                          vertical: 3,
                        ),
                        decoration: BoxDecoration(
                          color: t.surface,
                          borderRadius: BorderRadius.circular(999),
                          border: Border.all(color: t.border),
                        ),
                        child: Text(
                          '${filtered.length}',
                          style: TextStyle(
                            fontSize: 11.5,
                            fontWeight: FontWeight.w600,
                            color: t.textSecondary,
                          ),
                        ),
                      ),
                      const SizedBox(width: 8),
                      InkWell(
                        mouseCursor: SystemMouseCursors.click,
                        onTap: () => Navigator.of(context).pop(),
                        borderRadius: BorderRadius.circular(999),
                        child: SizedBox(
                          width: 34,
                          height: 34,
                          child: Icon(
                            LucideIcons.x,
                            size: 18,
                            color: t.textSecondary,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.fromLTRB(20, 0, 20, 12),
                  child: Row(
                    children: [
                      Expanded(
                        child: EnsembleThemedDropdown<String>(
                          selectedValue: activeFilter,
                          minWidth: 220,
                          maxWidth: 320,
                          targetAnchor: Alignment.bottomLeft,
                          followerAnchor: Alignment.topLeft,
                          offset: const Offset(0, 6),
                          options: [
                            const ThemedSelectOption<String>(
                              value: _allFilter,
                              label: 'All conversations',
                              icon: LucideIcons.messagesSquare,
                            ),
                            for (final cid in convIds)
                              ThemedSelectOption<String>(
                                value: cid,
                                label: _conversationLabel(cid, titleById),
                                icon: LucideIcons.messageSquare,
                              ),
                          ],
                          onSelected: (val) =>
                              setState(() => _selectedConversationId = val),
                          triggerBuilder: (_, toggle, _) => InkWell(
                            mouseCursor: SystemMouseCursors.click,
                            onTap: toggle,
                            borderRadius: BorderRadius.circular(10),
                            child: Container(
                              height: 34,
                              padding: const EdgeInsets.symmetric(
                                horizontal: 10,
                              ),
                              decoration: BoxDecoration(
                                color: t.surface,
                                borderRadius: BorderRadius.circular(10),
                                border: Border.all(color: t.border),
                              ),
                              child: Row(
                                children: [
                                  Icon(
                                    LucideIcons.listFilter,
                                    size: 13.5,
                                    color: t.textSecondary,
                                  ),
                                  const SizedBox(width: 7),
                                  Expanded(
                                    child: Text(
                                      activeFilter == _allFilter
                                          ? 'All conversations'
                                          : _conversationLabel(
                                              activeFilter,
                                              titleById,
                                            ),
                                      overflow: TextOverflow.ellipsis,
                                      style: TextStyle(
                                        fontSize: 12.5,
                                        fontWeight: FontWeight.w500,
                                        color: t.text,
                                      ),
                                    ),
                                  ),
                                  Icon(
                                    LucideIcons.chevronDown,
                                    size: 13.5,
                                    color: t.textMuted,
                                  ),
                                ],
                              ),
                            ),
                          ),
                        ),
                      ),
                      const SizedBox(width: 10),
                      OutlinedButton.icon(
                        onPressed: rawEntries.isEmpty
                            ? null
                            : widget.controller.clearActivityLog,
                        style: OutlinedButton.styleFrom(
                          foregroundColor: t.textSecondary,
                          side: BorderSide(color: t.border),
                          padding: const EdgeInsets.symmetric(
                            horizontal: 12,
                            vertical: 8,
                          ),
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(10),
                          ),
                        ),
                        icon: const Icon(LucideIcons.trash2, size: 13.5),
                        label: const Text(
                          'Clear',
                          style: TextStyle(
                            fontSize: 12.5,
                            fontWeight: FontWeight.w500,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
                Container(height: 1, color: t.border),
                Expanded(
                  child: filtered.isEmpty
                      ? Center(
                          child: Padding(
                            padding: const EdgeInsets.all(24),
                            child: Column(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Icon(
                                  LucideIcons.activity,
                                  size: 28,
                                  color: t.textMuted,
                                ),
                                const SizedBox(height: 10),
                                Text(
                                  rawEntries.isEmpty
                                      ? 'No device activity yet'
                                      : 'No activity for this conversation',
                                  style: TextStyle(
                                    fontSize: 13.5,
                                    fontWeight: FontWeight.w500,
                                    color: t.textSecondary,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        )
                      : ListView.separated(
                          controller: _scrollCtrl,
                          padding: const EdgeInsets.all(16),
                          itemCount: filtered.length,
                          separatorBuilder: (_, _) =>
                              const SizedBox(height: 10),
                          itemBuilder: (_, idx) {
                            final entry = filtered[idx];
                            return _ActivityEntryCard(
                              entry: entry,
                              conversationLabel: _conversationLabel(
                                entry.conversationId,
                                titleById,
                              ),
                              timestampLabel: _formatTime(entry.at),
                              durationLabel: entry.duration != null
                                  ? _formatDuration(entry.duration!)
                                  : null,
                            );
                          },
                        ),
                ),
              ],
            ),
          ),
        );

        if (isMobile) {
          return Scaffold(
            backgroundColor: Colors.transparent,
            body: Align(alignment: Alignment.bottomCenter, child: sheet),
          );
        }
        return Material(color: Colors.transparent, child: sheet);
      },
    );
  }
}

class _ActivityEntryCard extends StatelessWidget {
  const _ActivityEntryCard({
    required this.entry,
    required this.conversationLabel,
    required this.timestampLabel,
    this.durationLabel,
  });

  final DeviceActivityEntry entry;
  final String conversationLabel;
  final String timestampLabel;
  final String? durationLabel;

  ({IconData icon, Color color, String label}) _statusMeta(EnsembleTokens t) {
    switch (entry.status) {
      case DeviceActivityStatus.pending:
        return (
          icon: LucideIcons.clock,
          color: const Color(0xFFF59E0B),
          label: 'Pending',
        );
      case DeviceActivityStatus.running:
        return (
          icon: LucideIcons.play,
          color: EnsembleTokens.cyan,
          label: 'Running',
        );
      case DeviceActivityStatus.succeeded:
        return (
          icon: LucideIcons.circleCheck,
          color: EnsembleTokens.mint,
          label: 'Succeeded',
        );
      case DeviceActivityStatus.failed:
        return (
          icon: LucideIcons.circleX,
          color: const Color(0xFFF43F5E),
          label: 'Failed',
        );
      case DeviceActivityStatus.denied:
        return (
          icon: LucideIcons.shieldOff,
          color: const Color(0xFFF59E0B),
          label: 'Denied',
        );
      case DeviceActivityStatus.cancelled:
        return (
          icon: LucideIcons.ban,
          color: t.textMuted,
          label: 'Cancelled',
        );
    }
  }

  @override
  Widget build(BuildContext context) {
    final t = context.tokens;
    final meta = _statusMeta(t);

    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: t.surface,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: t.border),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Padding(
                padding: const EdgeInsets.only(top: 2),
                child: Icon(meta.icon, size: 15, color: meta.color),
              ),
              const SizedBox(width: 7),
              Expanded(
                child: Wrap(
                  spacing: 8,
                  runSpacing: 4,
                  alignment: WrapAlignment.spaceBetween,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    Wrap(
                      spacing: 6,
                      runSpacing: 4,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: [
                        Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 7,
                            vertical: 2,
                          ),
                          decoration: BoxDecoration(
                            color: t.popover,
                            borderRadius: BorderRadius.circular(6),
                            border: Border.all(color: t.border),
                          ),
                          child: Text(
                            entry.tool,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontFamily: 'JetBrainsMono',
                              fontSize: 11.5,
                              fontWeight: FontWeight.w600,
                              color: t.text,
                            ),
                          ),
                        ),
                        Text(
                          meta.label,
                          style: TextStyle(
                            fontSize: 11.5,
                            fontWeight: FontWeight.w500,
                            color: meta.color,
                          ),
                        ),
                      ],
                    ),
                    Wrap(
                      spacing: 8,
                      runSpacing: 2,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: [
                        if (durationLabel != null)
                          Text(
                            durationLabel!,
                            style: TextStyle(
                              fontFamily: 'JetBrainsMono',
                              fontSize: 11,
                              color: t.textSecondary,
                            ),
                          ),
                        Text(
                          timestampLabel,
                          style: TextStyle(fontSize: 11, color: t.textMuted),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            ],
          ),
          if (entry.summary.isNotEmpty) ...[
            const SizedBox(height: 8),
            Text(
              entry.summary,
              maxLines: 3,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontFamily: 'JetBrainsMono',
                fontSize: 12,
                height: 1.35,
                color: t.text,
              ),
            ),
          ],
          const SizedBox(height: 6),
          Text(
            conversationLabel,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(fontSize: 11, color: t.textMuted),
          ),
          if (entry.error != null && entry.error!.isNotEmpty) ...[
            const SizedBox(height: 8),
            Container(
              width: double.infinity,
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
              decoration: BoxDecoration(
                color: const Color(0x1AF43F5E),
                borderRadius: BorderRadius.circular(10),
                border: Border.all(color: const Color(0x4DF43F5E)),
              ),
              child: Text(
                entry.error!,
                style: TextStyle(
                  fontFamily: 'JetBrainsMono',
                  fontSize: 11.5,
                  color: t.isDark
                      ? const Color(0xFFFB7185)
                      : const Color(0xFFBE123C),
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }
}
