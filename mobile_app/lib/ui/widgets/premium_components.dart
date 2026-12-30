import 'dart:math' as math;

// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../theme/app_theme.dart';

class GlassCard extends StatelessWidget {
  const GlassCard({
    required this.child,
    this.padding = EdgeInsets.zero,
    this.onTap,
    this.glowColor,
    super.key,
  });

  final Widget child;
  final EdgeInsetsGeometry padding;
  final VoidCallback? onTap;
  final Color? glowColor;

  @override
  Widget build(BuildContext context) {
    final shape = RoundedRectangleBorder(
      borderRadius: BorderRadius.circular(20),
      side: const BorderSide(color: AppTheme.border),
    );
    return Container(
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(20),
        boxShadow: glowColor == null
            ? null
            : [
                BoxShadow(
                  color: glowColor!.withAlpha(42),
                  blurRadius: 28,
                  spreadRadius: 1,
                ),
              ],
      ),
      child: Material(
        color: AppTheme.surface,
        shape: shape,
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: onTap == null
              ? null
              : () {
                  HapticFeedback.lightImpact();
                  onTap!();
                },
          child: Padding(padding: padding, child: child),
        ),
      ),
    );
  }
}

class StrapStatusPill extends StatefulWidget {
  const StrapStatusPill({
    required this.connected,
    required this.onTap,
    this.heartRate,
    this.batteryPercent,
    super.key,
  });

  final bool connected;
  final int? heartRate;
  final int? batteryPercent;
  final VoidCallback onTap;

  @override
  State<StrapStatusPill> createState() => _StrapStatusPillState();
}

class _StrapStatusPillState extends State<StrapStatusPill>
    with SingleTickerProviderStateMixin {
  late final AnimationController _pulse = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 1100),
  )..repeat(reverse: true);

  @override
  void dispose() {
    _pulse.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final activeColor =
        widget.connected ? AppTheme.emerald : const Color(0xff778195);
    return Semantics(
      button: true,
      label: widget.connected
          ? 'Strap connected. Open controls.'
          : 'Connect strap',
      child: Material(
        color: AppTheme.surface,
        shape: StadiumBorder(
          side: BorderSide(color: AppTheme.border.withAlpha(220)),
        ),
        child: InkWell(
          customBorder: const StadiumBorder(),
          onTap: widget.onTap,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                AnimatedBuilder(
                  animation: _pulse,
                  builder: (context, child) => Container(
                    width: 8,
                    height: 8,
                    decoration: BoxDecoration(
                      color: activeColor,
                      shape: BoxShape.circle,
                      boxShadow: widget.connected
                          ? [
                              BoxShadow(
                                color: activeColor.withAlpha(
                                    90 + (_pulse.value * 80).round()),
                                blurRadius: 8,
                              ),
                            ]
                          : null,
                    ),
                  ),
                ),
                const SizedBox(width: 7),
                Text(
                  widget.heartRate == null
                      ? (widget.connected ? 'STRAP' : 'CONNECT')
                      : '${widget.heartRate} bpm',
                  style: Theme.of(context).textTheme.labelSmall?.copyWith(
                        color: const Color(0xffe6ebf4),
                        fontWeight: FontWeight.w700,
                      ),
                ),
                if (widget.connected && widget.batteryPercent != null) ...[
                  const SizedBox(width: 8),
                  const Icon(Icons.battery_5_bar,
                      size: 15, color: AppTheme.cyan),
                  Text(
                    '${widget.batteryPercent}%',
                    style: Theme.of(context).textTheme.labelSmall,
                  ),
                ],
                const SizedBox(width: 2),
                const Icon(Icons.expand_more, size: 16),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class SegmentOption<T> {
  const SegmentOption(this.value, this.label);

  final T value;
  final String label;
}

class SegmentPills<T> extends StatelessWidget {
  const SegmentPills({
    required this.options,
    required this.selected,
    required this.onSelected,
    super.key,
  });

  final List<SegmentOption<T>> options;
  final T selected;
  final ValueChanged<T> onSelected;

  @override
  Widget build(BuildContext context) => SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        child: Row(
          children: [
            for (var index = 0; index < options.length; index++) ...[
              if (index > 0) const SizedBox(width: 8),
              ChoiceChip(
                label: Text(options[index].label),
                selected: options[index].value == selected,
                showCheckmark: false,
                onSelected: (_) {
                  HapticFeedback.lightImpact();
                  onSelected(options[index].value);
                },
                labelStyle: TextStyle(
                  color: options[index].value == selected
                      ? AppTheme.cyan
                      : const Color(0xffaab4c4),
                  fontWeight: FontWeight.w600,
                ),
                backgroundColor: AppTheme.surface,
                selectedColor: AppTheme.cyan.withAlpha(28),
                side: BorderSide(
                  color: options[index].value == selected
                      ? AppTheme.cyan.withAlpha(150)
                      : AppTheme.border,
                ),
                shape: const StadiumBorder(),
              ),
            ],
          ],
        ),
      );
}

class HapticActionButton extends StatelessWidget {
  const HapticActionButton({
    required this.label,
    required this.icon,
    required this.onPressed,
    this.expanded = false,
    super.key,
  });

  final String label;
  final IconData icon;
  final VoidCallback? onPressed;
  final bool expanded;

  @override
  Widget build(BuildContext context) {
    final button = FilledButton.icon(
      onPressed: onPressed == null
          ? null
          : () {
              HapticFeedback.lightImpact();
              onPressed!();
            },
      icon: Icon(icon),
      label: Text(label),
    );
    return expanded ? SizedBox(width: double.infinity, child: button) : button;
  }
}

class MiniSparkline extends StatelessWidget {
  const MiniSparkline({
    required this.values,
    required this.color,
    super.key,
  });

  final List<double> values;
  final Color color;

  @override
  Widget build(BuildContext context) => SizedBox(
        height: 28,
        width: 72,
        child: CustomPaint(
          painter: _SparklinePainter(values: values, color: color),
        ),
      );
}

class _SparklinePainter extends CustomPainter {
  const _SparklinePainter({required this.values, required this.color});

  final List<double> values;
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    if (values.length < 2) return;
    final minValue = values.reduce(math.min);
    final maxValue = values.reduce(math.max);
    final range = maxValue - minValue;
    final path = Path();
    for (var index = 0; index < values.length; index++) {
      final x = size.width * index / (values.length - 1);
      final normalized = range == 0 ? 0.5 : (values[index] - minValue) / range;
      final y = size.height - normalized * (size.height - 4) - 2;
      if (index == 0) {
        path.moveTo(x, y);
      } else {
        path.lineTo(x, y);
      }
    }
    canvas.drawPath(
      path,
      Paint()
        ..color = color
        ..style = PaintingStyle.stroke
        ..strokeWidth = 2
        ..strokeCap = StrokeCap.round
        ..strokeJoin = StrokeJoin.round,
    );
  }

  @override
  bool shouldRepaint(covariant _SparklinePainter oldDelegate) =>
      oldDelegate.values != values || oldDelegate.color != color;
}
