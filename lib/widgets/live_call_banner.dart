import 'dart:math';
import 'package:flutter/material.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import '../models/ensemble_types.dart';
import '../services/audio_route_service.dart';
import '../theme/ensemble_theme.dart';
import 'spring_animations.dart';

class LiveCallBanner extends StatelessWidget {
  const LiveCallBanner({
    super.key,
    required this.state,
    required this.onToggleMute,
    required this.onInterrupt,
    required this.onEndCall,
    this.audioRoute,
    this.onToggleSpeaker,
    this.onSelectAudioRoute,
    this.animateEntrance = true,
  });

  final LiveVoiceState state;
  final VoidCallback onToggleMute;
  final VoidCallback onInterrupt;
  final VoidCallback onEndCall;
  final AudioRouteState? audioRoute;
  final VoidCallback? onToggleSpeaker;
  final ValueChanged<AudioRoute>? onSelectAudioRoute;
  final bool animateEntrance;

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

    final card = Container(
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
                      borderRadius: BorderRadius.circular(8),
                      child: Container(
                        width: 34,
                        height: 34,
                        decoration: BoxDecoration(
                          color: t.surface,
                          borderRadius: BorderRadius.circular(8),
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
                  if (audioRoute != null &&
                      audioRoute!.canSwitchRoute &&
                      (onToggleSpeaker != null || onSelectAudioRoute != null)) ...[
                    const SizedBox(width: 6),
                    _AudioRouteButton(
                      audioRoute: audioRoute!,
                      onToggleSpeaker: onToggleSpeaker,
                      onSelectAudioRoute: onSelectAudioRoute,
                    ),
                  ],
                  const SizedBox(width: 6),
                  InkWell(
                    mouseCursor: SystemMouseCursors.click,
                    onTap: onToggleMute,
                    borderRadius: BorderRadius.circular(8),
                    child: Container(
                      width: 34,
                      height: 34,
                      decoration: BoxDecoration(
                        color: state.muted
                            ? const Color(0x26F59E0B)
                            : t.surface,
                        borderRadius: BorderRadius.circular(8),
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
                    borderRadius: BorderRadius.circular(8),
                    child: Container(
                      width: 34,
                      height: 34,
                      decoration: BoxDecoration(
                        color: const Color(0xFFE11D48),
                        borderRadius: BorderRadius.circular(8),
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
        );

    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: animateEntrance
          ? SpringEntrance(
              offsetY: 12,
              initialScale: 0.96,
              duration: const Duration(milliseconds: 240),
              child: card,
            )
          : card,
    );
  }
}

/// Hosts [LiveCallBanner] with a critically damped spring enter & exit
/// animation (height, opacity, slide, and scale) so the prompt bar glides
/// smoothly upward on call start and smoothly back down on call end.
class AnimatedLiveCallBanner extends StatefulWidget {
  const AnimatedLiveCallBanner({
    super.key,
    required this.state,
    required this.onToggleMute,
    required this.onInterrupt,
    required this.onEndCall,
    this.audioRoute,
    this.onToggleSpeaker,
    this.onSelectAudioRoute,
  });

  final LiveVoiceState? state;
  final VoidCallback onToggleMute;
  final VoidCallback onInterrupt;
  final VoidCallback onEndCall;
  final AudioRouteState? audioRoute;
  final VoidCallback? onToggleSpeaker;
  final ValueChanged<AudioRoute>? onSelectAudioRoute;

  @override
  State<AnimatedLiveCallBanner> createState() => _AnimatedLiveCallBannerState();
}

class _AnimatedLiveCallBannerState extends State<AnimatedLiveCallBanner>
    with SingleTickerProviderStateMixin {
  late final AnimationController _ctrl;
  LiveVoiceState? _displayState;

  @override
  void initState() {
    super.initState();
    _displayState = widget.state;
    _ctrl = AnimationController.unbounded(
      vsync: this,
      value: widget.state != null ? 1.0 : 0.0,
    );
  }

  @override
  void didUpdateWidget(covariant AnimatedLiveCallBanner oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.state != null) {
      _displayState = widget.state;
      if (oldWidget.state == null) {
        _ctrl.animateSpringTo(1.0, spring: EnsembleSprings.drawer);
      }
    } else if (oldWidget.state != null) {
      _ctrl
          .animateSpringTo(0.0, spring: EnsembleSprings.drawer)
          .whenCompleteOrCancel(() {
        if (mounted && widget.state == null && _ctrl.value <= 0.001) {
          setState(() => _displayState = null);
        }
      });
    }
  }

  @override
  void dispose() {
    _ctrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final active = _displayState;
    if (active == null) return const SizedBox.shrink();

    return AnimatedBuilder(
      animation: _ctrl,
      builder: (context, child) {
        final factor = _ctrl.value.clamp(0.0, 1.0);
        if (factor <= 0.001 && widget.state == null) {
          return const SizedBox.shrink();
        }
        return IgnorePointer(
          ignoring: widget.state == null,
          child: ClipRect(
            child: Align(
              alignment: Alignment.bottomCenter,
              heightFactor: factor,
              child: Opacity(
                opacity: factor,
                child: Transform.translate(
                  offset: Offset(0, 10.0 * (1.0 - factor)),
                  child: Transform.scale(
                    scale: 0.96 + 0.04 * factor,
                    alignment: Alignment.bottomCenter,
                    child: child,
                  ),
                ),
              ),
            ),
          ),
        );
      },
      child: LiveCallBanner(
        state: active,
        audioRoute: widget.audioRoute,
        onToggleSpeaker: widget.onToggleSpeaker,
        onSelectAudioRoute: widget.onSelectAudioRoute,
        onToggleMute: widget.onToggleMute,
        onInterrupt: widget.onInterrupt,
        onEndCall: widget.onEndCall,
        animateEntrance: false,
      ),
    );
  }
}

class _AudioRouteButton extends StatelessWidget {
  const _AudioRouteButton({
    required this.audioRoute,
    this.onToggleSpeaker,
    this.onSelectAudioRoute,
  });

  final AudioRouteState audioRoute;
  final VoidCallback? onToggleSpeaker;
  final ValueChanged<AudioRoute>? onSelectAudioRoute;

  static IconData _iconForRoute(AudioRoute route) {
    switch (route) {
      case AudioRoute.speaker:
        return LucideIcons.volume2;
      case AudioRoute.earpiece:
        return LucideIcons.phone;
      case AudioRoute.headset:
        return LucideIcons.headphones;
      case AudioRoute.bluetooth:
        return LucideIcons.bluetooth;
    }
  }

  @override
  Widget build(BuildContext context) {
    final t = context.tokens;
    final active = audioRoute.activeRoute;
    final isSpeaker = active == AudioRoute.speaker;
    final isHeadset = audioRoute.isHeadset;
    final iconColor = isSpeaker || isHeadset ? EnsembleTokens.indigo : t.text;
    final bgColor =
        isSpeaker || isHeadset ? EnsembleTokens.indigo.withValues(alpha: 0.16) : t.surface;
    final borderColor =
        isSpeaker || isHeadset ? EnsembleTokens.indigo.withValues(alpha: 0.45) : t.border;

    final buttonVisual = Container(
      width: 34,
      height: 34,
      decoration: BoxDecoration(
        color: bgColor,
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: borderColor),
      ),
      child: Icon(
        _iconForRoute(active),
        size: 15,
        color: iconColor,
      ),
    );

    if (audioRoute.availableRoutes.length > 2 && onSelectAudioRoute != null) {
      return Tooltip(
        message: 'Audio output: ${active.label}',
        child: Semantics(
          button: true,
          label: 'Audio output: ${active.label}',
          child: PopupMenuButton<AudioRoute>(
            key: const Key('live-call-audio-route-menu'),
            tooltip: '',
            padding: EdgeInsets.zero,
            onSelected: onSelectAudioRoute,
            color: t.popover,
            itemBuilder: (_) => [
              for (final route in audioRoute.availableRoutes)
                PopupMenuItem<AudioRoute>(
                  value: route,
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(
                        _iconForRoute(route),
                        size: 15,
                        color: route == active ? EnsembleTokens.indigo : t.text,
                      ),
                      const SizedBox(width: 8),
                      Text(
                        route.label,
                        style: TextStyle(
                          fontSize: 13,
                          fontWeight:
                              route == active ? FontWeight.w600 : FontWeight.w400,
                          color: route == active ? EnsembleTokens.indigo : t.text,
                        ),
                      ),
                      if (route == active) ...[
                        const SizedBox(width: 8),
                        const Icon(
                          LucideIcons.check,
                          size: 14,
                          color: EnsembleTokens.indigo,
                        ),
                      ],
                    ],
                  ),
                ),
            ],
            child: buttonVisual,
          ),
        ),
      );
    }

    final targetLabel = isSpeaker ? 'Switch to earpiece' : 'Switch to speaker';
    final tooltip = audioRoute.headsetConnected
        ? 'Audio output: ${active.label}'
        : targetLabel;

    return Tooltip(
      message: tooltip,
      child: Semantics(
        button: true,
        label: 'Audio output: ${active.label}',
        child: InkWell(
          key: const Key('live-call-audio-route-toggle'),
          mouseCursor: SystemMouseCursors.click,
          onTap: onToggleSpeaker ??
              (onSelectAudioRoute != null
                  ? () {
                      final next = isSpeaker
                          ? audioRoute.availableRoutes.firstWhere(
                              (r) => r != AudioRoute.speaker,
                              orElse: () => active,
                            )
                          : AudioRoute.speaker;
                      onSelectAudioRoute!(next);
                    }
                  : null),
          borderRadius: BorderRadius.circular(8),
          child: buttonVisual,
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
