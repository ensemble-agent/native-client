import 'package:flutter/material.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../state/device_control_controller.dart';
import '../theme/ensemble_theme.dart';
import 'spring_animations.dart';

/// Banner shown above the composer while at least one chat has device control attached.
class DeviceControlBanner extends StatelessWidget {
  const DeviceControlBanner({
    super.key,
    required this.attachedCount,
    this.currentActivity,
    this.deviceName,
    required this.onStop,
    this.onOpenLog,
  });

  final int attachedCount;
  final DeviceActivityEntry? currentActivity;
  final String? deviceName;
  final VoidCallback onStop;
  final VoidCallback? onOpenLog;

  String _truncate(String raw, int maxChars) {
    final compact = raw.replaceAll(RegExp(r'\s+'), ' ').trim();
    if (compact.length <= maxChars) return compact;
    return '${compact.substring(0, maxChars - 1)}…';
  }

  @override
  Widget build(BuildContext context) {
    final t = context.tokens;
    final activity = currentActivity;
    final isRunning = activity != null &&
        (activity.status == DeviceActivityStatus.running ||
            activity.status == DeviceActivityStatus.pending);
    final statusColor = isRunning ? EnsembleTokens.cyan : EnsembleTokens.mint;
    final countLabel =
        '$attachedCount ${attachedCount == 1 ? 'chat' : 'chats'}';

    final activitySummary = activity != null
        ? (activity.summary.trim().isEmpty
            ? activity.tool
            : '${activity.tool} · ${_truncate(activity.summary, 72)}')
        : (deviceName != null && deviceName!.trim().isNotEmpty
            ? 'Ready on ${deviceName!.trim()}'
            : 'Ready for device tool calls');

    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: SpringEntrance(
        offsetY: 12,
        initialScale: 0.96,
        duration: const Duration(milliseconds: 240),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
          decoration: BoxDecoration(
            color: t.popover,
            borderRadius: BorderRadius.circular(20),
            border: Border.all(color: statusColor.withValues(alpha: 0.35)),
            boxShadow: const [
              BoxShadow(
                color: Color(0x33000000),
                blurRadius: 18,
                offset: Offset(0, 6),
              ),
            ],
          ),
          child: Row(
            children: [
              _DevicePulseDot(color: statusColor),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Row(
                      children: [
                        Flexible(
                          child: Text(
                            'Remote control active',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 13,
                              fontWeight: FontWeight.w600,
                              color: t.text,
                            ),
                          ),
                        ),
                        const SizedBox(width: 8),
                        Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 7,
                            vertical: 2,
                          ),
                          decoration: BoxDecoration(
                            color: statusColor.withValues(alpha: 0.14),
                            borderRadius: BorderRadius.circular(999),
                            border: Border.all(
                              color: statusColor.withValues(alpha: 0.35),
                            ),
                          ),
                          child: Text(
                            countLabel,
                            style: TextStyle(
                              fontSize: 10.5,
                              fontWeight: FontWeight.w600,
                              color: t.isDark
                                  ? statusColor
                                  : const Color(0xFF047857),
                            ),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 2),
                    Text(
                      activitySummary,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontFamily: activity != null ? 'JetBrainsMono' : null,
                        fontSize: 11.5,
                        color: t.textSecondary,
                      ),
                    ),
                  ],
                ),
              ),
              if (onOpenLog != null) ...[
                const SizedBox(width: 6),
                Tooltip(
                  message: 'Activity log',
                  child: InkWell(
                    mouseCursor: SystemMouseCursors.click,
                    onTap: onOpenLog,
                    borderRadius: BorderRadius.circular(999),
                    child: Container(
                      width: 32,
                      height: 32,
                      decoration: BoxDecoration(
                        color: t.surface,
                        shape: BoxShape.circle,
                        border: Border.all(color: t.border),
                      ),
                      child: Icon(
                        LucideIcons.activity,
                        size: 14.5,
                        color: t.textSecondary,
                      ),
                    ),
                  ),
                ),
              ],
              const SizedBox(width: 6),
              SpringTapScale(
                onTap: onStop,
                child: Container(
                  height: 32,
                  padding: const EdgeInsets.symmetric(horizontal: 12),
                  decoration: BoxDecoration(
                    color: const Color(0xFFE11D48),
                    borderRadius: BorderRadius.circular(999),
                  ),
                  child: const Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(LucideIcons.square, size: 12, color: Colors.white),
                      SizedBox(width: 5),
                      Text(
                        'Stop',
                        style: TextStyle(
                          fontSize: 12,
                          fontWeight: FontWeight.w600,
                          color: Colors.white,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _DevicePulseDot extends StatefulWidget {
  const _DevicePulseDot({required this.color});

  final Color color;

  @override
  State<_DevicePulseDot> createState() => _DevicePulseDotState();
}

class _DevicePulseDotState extends State<_DevicePulseDot>
    with SingleTickerProviderStateMixin {
  AnimationController? _ctrl;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final disableAnimations = MediaQuery.disableAnimationsOf(context);
    if (disableAnimations) {
      _ctrl?.dispose();
      _ctrl = null;
    } else if (_ctrl == null) {
      _ctrl = AnimationController(
        vsync: this,
        duration: const Duration(milliseconds: 1100),
      )..repeat(reverse: true);
    }
  }

  @override
  void dispose() {
    _ctrl?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final core = Container(
      width: 28,
      height: 28,
      decoration: BoxDecoration(
        color: widget.color.withValues(alpha: 0.14),
        shape: BoxShape.circle,
        border: Border.all(color: widget.color.withValues(alpha: 0.4)),
      ),
      child: Center(
        child: Container(
          width: 9,
          height: 9,
          decoration: BoxDecoration(
            color: widget.color,
            shape: BoxShape.circle,
          ),
        ),
      ),
    );

    final ctrl = _ctrl;
    if (ctrl == null) return core;

    return RepaintBoundary(
      child: AnimatedBuilder(
        animation: ctrl,
        builder: (_, child) {
          final v = Curves.easeInOut.transform(ctrl.value);
          return Container(
            width: 28,
            height: 28,
            decoration: BoxDecoration(
              color: widget.color.withValues(alpha: 0.10 + 0.14 * v),
              shape: BoxShape.circle,
              border: Border.all(
                color: widget.color.withValues(alpha: 0.30 + 0.30 * v),
              ),
            ),
            child: Center(
              child: Transform.scale(
                scale: 0.9 + 0.22 * v,
                child: child,
              ),
            ),
          );
        },
        child: Container(
          width: 9,
          height: 9,
          decoration: BoxDecoration(
            color: widget.color,
            shape: BoxShape.circle,
          ),
        ),
      ),
    );
  }
}
