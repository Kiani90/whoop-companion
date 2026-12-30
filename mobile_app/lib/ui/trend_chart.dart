import 'package:fl_chart/fl_chart.dart';
// ignore: deprecated_member_use
import 'package:flutter/material.dart';

class TrendChart extends StatelessWidget {
  const TrendChart({
    required this.title,
    required this.series,
    this.unit = '',
    this.height = 210,
    super.key,
  });

  final String title;
  final List<TrendSeries> series;
  final String unit;
  final double height;

  @override
  Widget build(BuildContext context) {
    final hasData = series.any((item) => item.points.length > 1);
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(title, style: Theme.of(context).textTheme.titleMedium),
            const SizedBox(height: 12),
            SizedBox(
              height: height,
              child: hasData
                  ? LineChart(
                      LineChartData(
                        gridData: const FlGridData(
                            show: true, drawVerticalLine: false),
                        borderData: FlBorderData(show: false),
                        titlesData: const FlTitlesData(
                          topTitles: AxisTitles(
                            sideTitles: SideTitles(showTitles: false),
                          ),
                          rightTitles: AxisTitles(
                            sideTitles: SideTitles(showTitles: false),
                          ),
                        ),
                        lineTouchData: LineTouchData(
                          handleBuiltInTouches: true,
                          touchTooltipData: LineTouchTooltipData(
                            getTooltipItems: (spots) => [
                              for (final spot in spots)
                                LineTooltipItem(
                                  '${spot.y.toStringAsFixed(1)} $unit',
                                  TextStyle(
                                    color: spot.bar.color ?? Colors.white,
                                    fontWeight: FontWeight.w600,
                                  ),
                                ),
                            ],
                          ),
                        ),
                        lineBarsData: [
                          for (var index = 0; index < series.length; index++)
                            LineChartBarData(
                              spots: series[index].points,
                              color: series[index].color,
                              isCurved: true,
                              barWidth: 2.5,
                              dotData: const FlDotData(show: false),
                              belowBarData: BarAreaData(show: false),
                            ),
                        ],
                      ),
                    )
                  : const Center(
                      child: Text('Not enough samples to chart yet')),
            ),
            if (series.length > 1)
              Wrap(
                spacing: 16,
                children: [
                  for (final item in series)
                    Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(Icons.circle, size: 9, color: item.color),
                        const SizedBox(width: 4),
                        Text(item.label,
                            style: Theme.of(context).textTheme.bodySmall),
                      ],
                    ),
                ],
              ),
            const SizedBox(height: 4),
            Text(
              'Touch the plot for sample values.',
              style: Theme.of(context).textTheme.bodySmall,
            ),
          ],
        ),
      ),
    );
  }
}

class TrendSeries {
  const TrendSeries({
    required this.label,
    required this.points,
    required this.color,
  });

  final String label;
  final List<FlSpot> points;
  final Color color;
}
