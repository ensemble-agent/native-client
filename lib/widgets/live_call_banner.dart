import 'dart:math';
import 'package:flutter/material.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import '../models/ensemble_types.dart';
import '../theme/ensemble_theme.dart';
import 'spring_animations.dart';

class LiveCallBanner extends StatelessWidget {
  const LiveCallBanner({
    super.key,
    required this.state,
    required this.onToggleMute,
    required this.onInterrupt,
    required this.onEndCall,
  });

  final LiveVoiceState state;
  final VoidCallback onToggleMute;
  final VoidCallback onInterrupt;
  final VoidCallback onEndCall;

  @override
  Widget build(BuildContext context) {
    final t = context.tokens;
    final isError = state.status == 'error';
    final isSpeaking = state.status == 'speaking';
    final isConnecting = state.status == 'connecting';

    final statusColor = isError
        ? const Color(0xFFF43F5E)
        : isSpeaking
            ? EnsembleTokens.indigo
            : isConnecting
                ? const Color(0xFFF59E0B)
                : EnsembleTokens.mint;

    final statusLabel = isError
        ? (state.error ?? 'Voice call error')
        : isConnecting
            ? 'Connecting Live Voice...'
            : state.delegating
                ? 'Delegating to agent...'
                : isSpeaking
                    ? 'Ensemble is speaking'
                    : state.muted
                        ? 'Microphone muted'
                        : 'Listening...';

    final transcript = state.assistantTranscript.isNotEmpty
        ? state.assistantTranscript
        : state.userTranscript;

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
            border: Border.all(
              color: isError
                  ? const Color(0x66F43F5E)
                  : statusColor.withValues(alpha: 0.35),
            ),
            boxShadow: const [
              BoxShadow(
                color: Color(0x33000000),
                blurRadius: 18,
                offset: Offset(0, 6),
              ),
            ],
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  _VoiceOrbIndicator(
                    color: statusColor,
                    level: state.muted ? 0 : state.micLevel,
                    active: isSpeaking || (!isConnecting && !isError),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          statusLabel,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 13,
                            fontWeight: FontWeight.w600,
                            color: isError ? const Color(0xFFFB7185) : t.text,
                          ),
                        ),
                        if (state.liveModel.isNotEmpty)
                          Text(
                            state.liveModel,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(fontSize: 11, color: t.textMuted),
                          ),
                      ],
                    ),
                  ),
                  if (isSpeaking) ...[
                    const SizedBox(width: 6),
                    InkWell(
                      mouseCursor: SystemMouseCursors.click,
                      onTap: onInterrupt,
                      borderRadius: BorderRadius.circular(999),
                      child: Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 10,
                          vertical: 6,
                        ),
                        decoration: BoxDecoration(
                          color: t.surface,
                          borderRadius: BorderRadius.circular(999),
                          border: Border.all(color: t.border),
                        ),
                        child: Icon(
                          LucideIcons.hand,
                          size: 14,
                          color: t.text,
                        ),
                      ),
                    ),
                  ],
                  const SizedBox(width: 6),
                  InkWell(
                    mouseCursor: SystemMouseCursors.click,
                    onTap: onToggleMute,
                    borderRadius: BorderRadius.circular(999),
                    child: Container(
                      width: 34,
                      height: 34,
                      decoration: BoxDecoration(
                        color: state.muted
                            ? const Color(0x26F59E0B)
                            : t.surface,
                        shape: BoxShape.circle,
                        border: Border.all(color: t.border),
                      ),
                      child: Icon(
                        state.muted ? LucideIcons.micOff : LucideIcons.mic,
                        size: 15,
                        color: state.muted ? const Color(0xFFF59E0B) : t.text,
                      ),
                    ),
                  ),
                  const SizedBox(width: 6),
                  InkWell(
                    mouseCursor: SystemMouseCursors.click,
                    onTap: onEndCall,
                    borderRadius: BorderRadius.circular(999),
                    child: Container(
                      width: 34,
                      height: 34,
                      decoration: const BoxDecoration(
                        color: Color(0xFFE11D48),
                        shape: BoxShape.circle,
                      ),
                      child: const Icon(
                        LucideIcons.phoneOff,
                        size: 15,
                        color: Colors.white,
                      ),
                    ),
                  ),
                ],
              ),
              if (transcript.isNotEmpty) ...[
                const SizedBox(height: 8),
                Container(
                  width: double.infinity,
                  padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
                  decoration: BoxDecoration(
                    color: t.surface,
                    borderRadius: BorderRadius.circular(12),
                  ),
                  child: Text(
                    transcript,
                    maxLines: 3,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 12.5,
                      height: 1.35,
                      color: t.textSecondary,
                    ),
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

class _VoiceOrbIndicator extends StatelessWidget {
  const _VoiceOrbIndicator({
    required this.color,
    required this.level,
    required this.active,
  });

  final Color color;
  final double level;
  final bool active;

  @override
  Widget build(BuildContext context) {
    final barBase = active ? max(0.18, level) : 0.1;
    return Container(
      width: 30,
      height: 30,
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.16),
        shape: BoxShape.circle,
        border: Border.all(color: color.withValues(alpha: 0.45)),
      ),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          for (final mult in const [0.6, 1.0, 0.72])
            AnimatedContainer(
              duration: const Duration(milliseconds: 90),
              margin: const EdgeInsets.symmetric(horizontal: 1.2),
              width: 2.6,
              height: (5 + 11 * (barBase * mult)).clamp(4.0, 18.0),
              decoration: BoxDecoration(
                color: color,
                borderRadius: BorderRadius.circular(999),
              ),
            ),
        ],
      ),
    );
  }
}
