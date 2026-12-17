import 'dart:math';
import 'package:flutter/material.dart';
import '../models/ensemble_types.dart';
import '../theme/ensemble_theme.dart';
import 'spring_animations.dart';

class ContainerProgressBanner extends StatelessWidget {
  const ContainerProgressBanner({
    super.key,
    this.progress,
    this.notice,
  });

  final ContainerProgress? progress;
  final String? notice;

  @override
  Widget build(BuildContext context) {
    final visible = progress != null || (notice != null && notice!.isNotEmpty);
    final pct = (progress?.progress ?? 0).clamp(0, 100);
    final t = context.tokens;

    return SpringCollapse(
      visible: visible,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 6, 16, 10),
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 768),
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
              decoration: BoxDecoration(
                color: t.surface.withValues(alpha: 0.8),
                borderRadius: BorderRadius.circular(16),
                border: Border.all(color: t.border),
              ),
              child: Row(
                children: [
                  SizedBox(
                    width: 40,
                    height: 40,
                    child: TweenAnimationBuilder<double>(
                      tween: Tween<double>(end: pct / 100.0),
                      duration: const Duration(milliseconds: 350),
                      curve: EnsembleSprings.appleEase,
                      builder: (context, val, _) {
                        return CustomPaint(
                          painter: _RingPainter(
                            progress: val,
                            trackColor: t.border,
                            fillColor: t.text,
                          ),
                          child: Center(
                            child: Text(
                              '${(val * 100).round()}%',
                              style: TextStyle(
                                fontSize: 9,
                                fontWeight: FontWeight.w600,
                                color: t.text,
                                fontFeatures: const [FontFeature.tabularFigures()],
                              ),
                            ),
                          ),
                        );
                      },
                    ),
                  ),
                  const SizedBox(width: 14),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(
                          notice?.isNotEmpty == true
                              ? notice!
                              : (progress?.label ?? 'Preparing workspace...'),
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 13,
                            fontWeight: FontWeight.w500,
                            color: t.text,
                          ),
                        ),
                        const SizedBox(height: 8),
                        ClipRRect(
                          borderRadius: BorderRadius.circular(999),
                          child: Container(
                            height: 6,
                            width: double.infinity,
                            color: t.bg,
                            child: TweenAnimationBuilder<double>(
                              tween: Tween<double>(end: pct / 100.0),
                              duration: const Duration(milliseconds: 350),
                              curve: EnsembleSprings.appleEase,
                              builder: (context, val, _) {
                                return FractionallySizedBox(
                                  alignment: Alignment.centerLeft,
                                  widthFactor: val.clamp(0.0, 1.0),
                                  child: Container(
                                    decoration: BoxDecoration(
                                      color: t.text,
                                      borderRadius: BorderRadius.circular(999),
                                    ),
                                  ),
                                );
                              },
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
        ),
      ),
    );
  }
}

class _RingPainter extends CustomPainter {
  const _RingPainter({
    required this.progress,
    required this.trackColor,
    required this.fillColor,
  });

  final double progress;
  final Color trackColor;
  final Color fillColor;

  @override
  void paint(Canvas canvas, Size size) {
    final center = Offset(size.width / 2, size.height / 2);
    final radius = (min(size.width, size.height) - 4) / 2;
    final trackPaint = Paint()
      ..color = trackColor
      ..style = PaintingStyle.stroke
      ..strokeWidth = 2.5;
    final fillPaint = Paint()
      ..color = fillColor
      ..style = PaintingStyle.stroke
      ..strokeCap = StrokeCap.round
      ..strokeWidth = 2.5;

    canvas.drawCircle(center, radius, trackPaint);
    canvas.drawArc(
      Rect.fromCircle(center: center, radius: radius),
      -pi / 2,
      2 * pi * progress.clamp(0.0, 1.0),
      false,
      fillPaint,
    );
  }

  @override
  bool shouldRepaint(_RingPainter oldDelegate) =>
      oldDelegate.progress != progress ||
      oldDelegate.trackColor != trackColor ||
      oldDelegate.fillColor != fillColor;
}
