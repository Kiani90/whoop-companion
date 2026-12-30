import 'dart:math' as math;

import 'package:fl_chart/fl_chart.dart';
// ignore: deprecated_member_use
import 'package:flutter/material.dart';

import '../theme/app_theme.dart';
import '../widgets/premium_components.dart';

class SleepTelemetryEpoch {
  const SleepTelemetryEpoch({
    required this.at,
    required this.stage,
    this.heartRate,
    this.hrvMs,
    this.skinTemperatureC,
  });

  final DateTime at;
  final String stage;
  final double? heartRate;
  final double? hrvMs;
  final double? skinTemperatureC;
}

class SleepDetailScreen extends StatefulWidget {
  const SleepDetailScreen({
    required this.epochs,
    required this.baselineStageMinutes,
    required this.sleepDebtMinutes,
    required this.socialJetLagMinutes,
    required this.onsetLatencyMinutes,
    required this.restingHeartRate,
    this.footer,
    super.key,
  });

  final List<SleepTelemetryEpoch> epochs;
  final Map<String, double> baselineStageMinutes;
  final double? sleepDebtMinutes;
  final int? socialJetLagMinutes;
  final int? onsetLatencyMinutes;
  final double? restingHeartRate;
  final Widget? footer;

  @override
  State<SleepDetailScreen> createState() => _SleepDetailScreenState();
}

class _SleepDetailScreenState extends State<SleepDetailScreen> {
  int? _selectedIndex;

  @override
  Widget build(BuildContext context) {
    final selected = _selectedIndex == null || widget.epochs.isEmpty
        ? null
        : widget.epochs[_selectedIndex!.clamp(0, widget.epochs.length - 1)];
    final stages = _stageTotals(widget.epochs);
    final totalMinutes =
        stages.values.fold<double>(0, (total, minutes) => total + minutes);
    final sleepingRates = [
      for (final epoch in widget.epochs)
        if (epoch.heartRate != null) epoch.heartRate!,
    ];
    final minSleepingHr = sleepingRates.isEmpty
        ? null
        : sleepingRates.reduce((a, b) => a < b ? a : b);
    final dipPercent = minSleepingHr == null ||
            widget.restingHeartRate == null ||
            widget.restingHeartRate! <= 0
        ? null
        : ((widget.restingHeartRate! - minSleepingHr) /
                widget.restingHeartRate! *
                100)
            .clamp(0, 100)
            .toDouble();
    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
      children: [
        Row(
          children: [
            Expanded(
              child: Text('Sleep telemetry',
                  style: Theme.of(context).textTheme.headlineSmall),
            ),
            _badge(
              totalMinutes <= 0
                  ? 'NO STAGE DATA'
                  : '${(totalMinutes / 60).toStringAsFixed(1)} H',
              AppTheme.violet,
            ),
          ],
        ),
        const SizedBox(height: 4),
        const Text(
            'Recorded epochs are shown as 30-second stages. Tap or drag to inspect.',
            style: TextStyle(color: Color(0xff9aa6ba), fontSize: 12)),
        const SizedBox(height: 12),
        GlassCard(
          padding: const EdgeInsets.all(14),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Expanded(
                    child: Text('Sleep hypnogram',
                        style: Theme.of(context).textTheme.titleMedium),
                  ),
                  if (widget.onsetLatencyMinutes != null)
                    _badge(
                      'ONSET ${widget.onsetLatencyMinutes}m',
                      AppTheme.cyan,
                    ),
                ],
              ),
              const SizedBox(height: 8),
              SizedBox(
                height: 190,
                child: widget.epochs.isEmpty
                    ? const Center(
                        child: Text('No recorded sleep stages yet'),
                      )
                    : LayoutBuilder(
                        builder: (context, constraints) => GestureDetector(
                          behavior: HitTestBehavior.opaque,
                          onTapDown: (details) => _selectAt(
                            details.localPosition.dx,
                            constraints.maxWidth,
                          ),
                          onHorizontalDragUpdate: (details) => _selectAt(
                            details.localPosition.dx,
                            constraints.maxWidth,
                          ),
                          child: CustomPaint(
                            key: const ValueKey('sleep-hypnogram'),
                            size: Size(constraints.maxWidth, 190),
                            painter: _HypnogramPainter(
                              epochs: widget.epochs,
                              selectedIndex: _selectedIndex,
                            ),
                          ),
                        ),
                      ),
              ),
              if (selected != null)
                Container(
                  width: double.infinity,
                  margin: const EdgeInsets.only(top: 8),
                  padding:
                      const EdgeInsets.symmetric(horizontal: 11, vertical: 9),
                  decoration: BoxDecoration(
                    color: const Color(0xff0c111b),
                    borderRadius: BorderRadius.circular(12),
                    border: Border.all(color: AppTheme.border),
                  ),
                  child: Wrap(
                    spacing: 14,
                    runSpacing: 4,
                    children: [
                      Text(_clock(selected.at),
                          style: const TextStyle(
                              fontWeight: FontWeight.w700,
                              color: AppTheme.cyan)),
                      Text(_stageName(selected.stage)),
                      Text(selected.heartRate == null
                          ? 'HR —'
                          : 'HR ${selected.heartRate!.round()} bpm'),
                      Text(selected.hrvMs == null
                          ? 'HRV —'
                          : 'HRV ${selected.hrvMs!.round()} ms'),
                    ],
                  ),
                ),
              const SizedBox(height: 8),
              Wrap(
                spacing: 10,
                runSpacing: 5,
                children: [
                  for (final stage in _stageNames)
                    _legend(stage, _stageColor(stage)),
                  const Text('│ wake markers',
                      style: TextStyle(color: Color(0xff8994a6), fontSize: 10)),
                ],
              ),
            ],
          ),
        ),
        const SizedBox(height: 12),
        _stageBreakdown(stages, totalMinutes),
        const SizedBox(height: 12),
        _biometricChart(
          title: 'Overnight heart rate',
          points: _points((epoch) => epoch.heartRate),
          color: AppTheme.crimson,
          unit: 'bpm',
          trailing: dipPercent == null
              ? null
              : _badge('SLEEPING HR DIP ${dipPercent.round()}%', AppTheme.cyan),
        ),
        const SizedBox(height: 12),
        _biometricChart(
          title: 'Overnight HRV · skin temperature deviation',
          points: _points((epoch) => epoch.hrvMs),
          secondPoints: _points((epoch) => epoch.skinTemperatureC),
          color: AppTheme.cyan,
          secondColor: AppTheme.amber,
          unit: 'HRV ms',
          secondUnit: 'Temp Δ °C',
        ),
        const SizedBox(height: 12),
        Row(
          children: [
            Expanded(
              child: _insightCard(
                title: 'Sleep debt',
                value: widget.sleepDebtMinutes == null
                    ? '—'
                    : '${(widget.sleepDebtMinutes! / 60).toStringAsFixed(1)} h',
                subtitle: widget.sleepDebtMinutes == null
                    ? 'More nights needed'
                    : '7-day estimate',
                icon: Icons.hourglass_bottom,
                color: AppTheme.amber,
              ),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: _insightCard(
                title: 'Social jet lag',
                value: widget.socialJetLagMinutes == null
                    ? '—'
                    : '${(widget.socialJetLagMinutes!.abs() / 60).toStringAsFixed(1)} h',
                subtitle: widget.socialJetLagMinutes == null
                    ? 'Sleep history needed'
                    : widget.socialJetLagMinutes!.abs() < 60
                        ? 'Midpoint is consistent'
                        : widget.socialJetLagMinutes! > 0
                            ? 'Later on free days'
                            : 'Earlier on free days',
                icon: Icons.public,
                color: AppTheme.violet,
              ),
            ),
          ],
        ),
        if (widget.footer != null) ...[
          const SizedBox(height: 12),
          widget.footer!,
        ],
      ],
    );
  }

  void _selectAt(double dx, double width) {
    if (widget.epochs.isEmpty || width <= 0) return;
    final index = (dx / width * widget.epochs.length)
        .floor()
        .clamp(0, widget.epochs.length - 1);
    setState(() => _selectedIndex = index);
  }

  Widget _stageBreakdown(Map<String, double> totals, double totalMinutes) =>
      GlassCard(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('Stage breakdown · personal baseline',
                style: Theme.of(context).textTheme.titleMedium),
            const SizedBox(height: 12),
            for (final stage in _stageNames)
              _stageRow(stage, totals[stage] ?? 0, totalMinutes),
          ],
        ),
      );

  Widget _stageRow(String stage, double minutes, double totalMinutes) {
    final baseline = widget.baselineStageMinutes[stage];
    final fraction = totalMinutes <= 0 ? 0.0 : minutes / totalMinutes;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 5),
      child: Row(
        children: [
          SizedBox(
            width: 52,
            child: Text(stage,
                style: const TextStyle(color: Color(0xffbac4d3), fontSize: 11)),
          ),
          Expanded(
            child: ClipRRect(
              borderRadius: BorderRadius.circular(4),
              child: LinearProgressIndicator(
                value: fraction.clamp(0, 1).toDouble(),
                minHeight: 6,
                backgroundColor: const Color(0xff293244),
                valueColor: AlwaysStoppedAnimation<Color>(_stageColor(stage)),
              ),
            ),
          ),
          const SizedBox(width: 8),
          SizedBox(
            width: 96,
            child: Text(
              '${minutes.round()}m · ${baseline == null ? 'baseline —' : 'avg ${baseline.round()}m'}',
              textAlign: TextAlign.end,
              style: const TextStyle(color: Color(0xff8994a6), fontSize: 10),
            ),
          ),
        ],
      ),
    );
  }

  Widget _biometricChart({
    required String title,
    required List<FlSpot> points,
    required Color color,
    required String unit,
    List<FlSpot> secondPoints = const [],
    Color secondColor = AppTheme.amber,
    String? secondUnit,
    Widget? trailing,
  }) {
    final available = points.isNotEmpty || secondPoints.isNotEmpty;
    return GlassCard(
      padding: const EdgeInsets.all(15),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child:
                    Text(title, style: Theme.of(context).textTheme.titleMedium),
              ),
              if (trailing != null) trailing,
            ],
          ),
          const SizedBox(height: 6),
          if (secondUnit != null)
            Wrap(
              spacing: 12,
              children: [
                _legend(unit, color),
                _legend(secondUnit, secondColor),
              ],
            ),
          if (!available)
            const SizedBox(
              height: 120,
              child: Center(
                child: Text('Biometrics unavailable for this sleep window'),
              ),
            )
          else ...[
            if (points.isNotEmpty) _singleBiometricPlot(points, color, unit),
            if (secondPoints.isNotEmpty) ...[
              if (points.isNotEmpty) const SizedBox(height: 8),
              _singleBiometricPlot(secondPoints, secondColor, secondUnit ?? ''),
            ],
          ],
        ],
      ),
    );
  }

  Widget _singleBiometricPlot(
    List<FlSpot> points,
    Color color,
    String unit,
  ) {
    final minX = points.first.x;
    final maxX = points.last.x <= minX ? minX + 1 : points.last.x;
    final minY = points.map((point) => point.y).reduce((a, b) => a < b ? a : b);
    final maxY = points.map((point) => point.y).reduce((a, b) => a > b ? a : b);
    final padding = math.max(1.0, (maxY - minY).abs() * 0.15).toDouble();
    return Column(
      children: [
        SizedBox(
          height: 145,
          child: points.length < 2
              ? const Center(
                  child:
                      Text('At least two samples are needed to draw a trend'),
                )
              : LineChart(
                  LineChartData(
                    minX: minX,
                    maxX: maxX,
                    minY: minY - padding,
                    maxY: maxY + padding,
                    gridData: FlGridData(
                      show: true,
                      drawVerticalLine: false,
                      getDrawingHorizontalLine: (_) => const FlLine(
                        color: Color(0xff202a3b),
                        strokeWidth: 1,
                      ),
                    ),
                    borderData: FlBorderData(show: false),
                    titlesData: const FlTitlesData(
                      topTitles:
                          AxisTitles(sideTitles: SideTitles(showTitles: false)),
                      rightTitles:
                          AxisTitles(sideTitles: SideTitles(showTitles: false)),
                      leftTitles:
                          AxisTitles(sideTitles: SideTitles(showTitles: false)),
                      bottomTitles:
                          AxisTitles(sideTitles: SideTitles(showTitles: false)),
                    ),
                    lineBarsData: [_line(points, color)],
                  ),
                  duration: const Duration(milliseconds: 220),
                ),
        ),
        Align(
          alignment: Alignment.centerRight,
          child: Text(unit,
              style: const TextStyle(color: Color(0xff8994a6), fontSize: 10)),
        ),
      ],
    );
  }

  LineChartBarData _line(List<FlSpot> points, Color color) => LineChartBarData(
        spots: points,
        isCurved: true,
        curveSmoothness: 0.18,
        barWidth: 2,
        isStrokeCapRound: true,
        dotData: const FlDotData(show: false),
        color: color,
        belowBarData: BarAreaData(
          show: true,
          gradient: LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: [color.withAlpha(65), color.withAlpha(0)],
          ),
        ),
      );

  List<FlSpot> _points(double? Function(SleepTelemetryEpoch) selector) {
    final values = <FlSpot>[];
    for (final epoch in widget.epochs) {
      final value = selector(epoch);
      if (value == null || !value.isFinite) continue;
      values.add(FlSpot(
        epoch.at.millisecondsSinceEpoch.toDouble() /
            Duration.millisecondsPerMinute,
        value,
      ));
    }
    return values;
  }

  Widget _insightCard({
    required String title,
    required String value,
    required String subtitle,
    required IconData icon,
    required Color color,
  }) =>
      GlassCard(
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Icon(icon, color: color, size: 19),
            const SizedBox(height: 9),
            Text(title,
                style: const TextStyle(color: Color(0xffaeb9ca), fontSize: 11)),
            const SizedBox(height: 4),
            Text(value,
                style: Theme.of(context).textTheme.titleLarge?.copyWith(
                      color: color,
                      fontWeight: FontWeight.w800,
                    )),
            Text(subtitle,
                maxLines: 2,
                style: const TextStyle(color: Color(0xff8994a6), fontSize: 10)),
          ],
        ),
      );

  Widget _badge(String label, Color color) => Container(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 5),
        decoration: BoxDecoration(
          color: color.withAlpha(19),
          borderRadius: BorderRadius.circular(14),
          border: Border.all(color: color.withAlpha(65)),
        ),
        child: Text(label,
            style: TextStyle(
                color: color,
                fontSize: 9,
                fontWeight: FontWeight.w800,
                letterSpacing: 0.2)),
      );

  Widget _legend(String label, Color color) => Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            width: 7,
            height: 7,
            decoration: BoxDecoration(color: color, shape: BoxShape.circle),
          ),
          const SizedBox(width: 4),
          Text(label,
              style: const TextStyle(color: Color(0xffaeb9ca), fontSize: 10)),
        ],
      );

  Map<String, double> _stageTotals(List<SleepTelemetryEpoch> epochs) {
    final totals = <String, double>{};
    for (final epoch in epochs) {
      final name = _stageName(epoch.stage);
      totals[name] = (totals[name] ?? 0) + 0.5;
    }
    return totals;
  }
}

const _stageNames = ['Awake', 'REM', 'Light', 'Deep'];

String _stageName(String stage) {
  final value = stage.toLowerCase();
  if (value.contains('awake') || value.contains('wake')) return 'Awake';
  if (value.contains('rem')) return 'REM';
  if (value.contains('deep') || value.contains('slow') || value == 'sws') {
    return 'Deep';
  }
  if (value.contains('light') || value.contains('core')) return 'Light';
  return 'Light';
}

Color _stageColor(String stage) => switch (_stageName(stage)) {
      'Awake' => AppTheme.crimson,
      'REM' => AppTheme.violet,
      'Deep' => AppTheme.cyan,
      _ => const Color(0xff466f9f),
    };

String _clock(DateTime dateTime) {
  final local = dateTime.toLocal();
  final hour = local.hour % 12 == 0 ? 12 : local.hour % 12;
  return '$hour:${local.minute.toString().padLeft(2, '0')} '
      '${local.hour < 12 ? 'AM' : 'PM'}';
}

class _HypnogramPainter extends CustomPainter {
  const _HypnogramPainter({
    required this.epochs,
    required this.selectedIndex,
  });

  final List<SleepTelemetryEpoch> epochs;
  final int? selectedIndex;

  int _level(String stage) => switch (_stageName(stage)) {
        'Awake' => 3,
        'REM' => 2,
        'Light' => 1,
        _ => 0,
      };

  @override
  void paint(Canvas canvas, Size size) {
    const left = 35.0;
    const right = 6.0;
    const top = 9.0;
    const bottom = 20.0;
    final plot =
        Rect.fromLTRB(left, top, size.width - right, size.height - bottom);
    final rowHeight = plot.height / 4;
    final grid = Paint()
      ..color = const Color(0xff293244)
      ..strokeWidth = 1;
    for (var index = 0; index <= 4; index++) {
      final y = plot.top + index * rowHeight;
      canvas.drawLine(Offset(plot.left, y), Offset(plot.right, y), grid);
    }
    final labels = ['Awake', 'REM', 'Light', 'Deep'];
    final textStyle = const TextStyle(color: Color(0xff8994a6), fontSize: 9);
    for (var index = 0; index < labels.length; index++) {
      final painter = TextPainter(
        text: TextSpan(text: labels[index], style: textStyle),
        textDirection: TextDirection.ltr,
      )..layout(maxWidth: left - 4);
      painter.paint(
        canvas,
        Offset(0, plot.top + index * rowHeight + rowHeight / 2 - 6),
      );
    }
    if (epochs.isEmpty || plot.width <= 0) return;
    final step = plot.width / epochs.length;
    final stagePath = Path();
    for (var index = 0; index < epochs.length; index++) {
      final x = plot.left + step * (index + 0.5);
      final y = plot.bottom - (_level(epochs[index].stage) + 0.5) * rowHeight;
      if (index == 0) {
        stagePath.moveTo(x, y);
      } else {
        final previousY =
            plot.bottom - (_level(epochs[index - 1].stage) + 0.5) * rowHeight;
        stagePath.lineTo(x, previousY);
        stagePath.lineTo(x, y);
      }
      if (_stageName(epochs[index].stage) == 'Awake') {
        canvas.drawLine(
          Offset(x, plot.top),
          Offset(x, plot.top + 6),
          Paint()
            ..color = AppTheme.crimson
            ..strokeWidth = 2,
        );
      }
    }
    canvas.drawPath(
      stagePath,
      Paint()
        ..color = AppTheme.violet
        ..style = PaintingStyle.stroke
        ..strokeWidth = 2.8
        ..strokeJoin = StrokeJoin.round
        ..strokeCap = StrokeCap.round,
    );
    final selected = selectedIndex;
    if (selected != null) {
      final x = plot.left + step * (selected + 0.5);
      canvas.drawLine(
        Offset(x, plot.top),
        Offset(x, plot.bottom),
        Paint()
          ..color = AppTheme.cyan.withAlpha(210)
          ..strokeWidth = 1.3,
      );
      canvas.drawCircle(
        Offset(x,
            plot.bottom - (_level(epochs[selected].stage) + 0.5) * rowHeight),
        4,
        Paint()..color = AppTheme.cyan,
      );
    }
    final first = TextPainter(
      text: TextSpan(
          text: _clock(epochs.first.at),
          style: const TextStyle(color: Color(0xff8994a6), fontSize: 9)),
      textDirection: TextDirection.ltr,
    )..layout();
    final last = TextPainter(
      text: TextSpan(
          text: _clock(epochs.last.at.add(const Duration(seconds: 30))),
          style: const TextStyle(color: Color(0xff8994a6), fontSize: 9)),
      textDirection: TextDirection.ltr,
    )..layout();
    first.paint(canvas, Offset(plot.left, size.height - 14));
    last.paint(canvas, Offset(plot.right - last.width, size.height - 14));
  }

  @override
  bool shouldRepaint(_HypnogramPainter oldDelegate) =>
      oldDelegate.selectedIndex != selectedIndex ||
      oldDelegate.epochs != epochs;
}
