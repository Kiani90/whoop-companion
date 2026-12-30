import 'package:fl_chart/fl_chart.dart';
// ignore: deprecated_member_use
import 'package:flutter/material.dart';

import 'widgets/premium_components.dart';

class ProgressRing extends StatelessWidget {
  const ProgressRing({
    required this.label,
    required this.value,
    required this.detail,
    required this.color,
    this.maxValue = 100,
    this.glow = false,
    super.key,
  });

  final String label;
  final double? value;
  final double maxValue;
  final String detail;
  final Color color;
  final bool glow;

  @override
  Widget build(BuildContext context) {
    final center = value == null ? '—' : value!.round().toString();
    return GlassCard(
      glowColor: glow ? color : null,
      padding: const EdgeInsets.all(12),
      child: Column(
        children: [
          Text(label, style: Theme.of(context).textTheme.titleSmall),
          SizedBox(
            height: 96,
            width: 96,
            child: _RingChart(value: value, maxValue: maxValue, color: color),
          ),
          Transform.translate(
            offset: const Offset(0, -72),
            child: Text(center, style: Theme.of(context).textTheme.titleLarge),
          ),
          Transform.translate(
            offset: const Offset(0, -62),
            child: Text(
              detail,
              textAlign: TextAlign.center,
              style: Theme.of(context).textTheme.bodySmall,
            ),
          ),
        ],
      ),
    );
  }
}

class _RingChart extends StatelessWidget {
  const _RingChart({
    required this.value,
    required this.maxValue,
    required this.color,
  });

  final double? value;
  final double maxValue;
  final Color color;

  @override
  Widget build(BuildContext context) {
    final progress = value == null ? 0.0 : (value! / maxValue).clamp(0.0, 1.0);
    return PieChart(
      PieChartData(
        startDegreeOffset: -90,
        sectionsSpace: 0,
        centerSpaceRadius: 34,
        pieTouchData: PieTouchData(enabled: false),
        sections: [
          PieChartSectionData(
            value: progress == 0 ? 0.001 : progress,
            color: color,
            radius: 11,
            showTitle: false,
          ),
          PieChartSectionData(
            value: (1 - progress).clamp(0.001, 1.0),
            color: Theme.of(context).colorScheme.surfaceContainerHighest,
            radius: 11,
            showTitle: false,
          ),
        ],
      ),
    );
  }
}
