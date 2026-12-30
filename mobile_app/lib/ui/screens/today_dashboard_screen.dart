import 'dart:math' as math;

// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../theme/app_theme.dart';
import '../widgets/premium_components.dart';

class RecoveryFactor {
  const RecoveryFactor({
    required this.label,
    required this.value,
    required this.unit,
    required this.progress,
    required this.status,
    required this.color,
    this.baselineDelta,
  });

  final String label;
  final double? value;
  final String unit;
  final double? progress;
  final String status;
  final Color color;
  final String? baselineDelta;
}

class TodayDashboardScreen extends StatefulWidget {
  const TodayDashboardScreen({
    required this.recovery,
    required this.strain,
    required this.sleepPerformance,
    required this.heartRate,
    required this.sleepHours,
    required this.factors,
    required this.zoneMinutes,
    required this.sleepDebtMinutes,
    required this.bedtime,
    required this.wakeWindowStart,
    required this.wakeWindowEnd,
    required this.onOpenSleep,
    this.activeCalories,
    super.key,
  });

  final int? recovery;
  final double? strain;
  final double? sleepPerformance;
  final int? heartRate;
  final double? sleepHours;
  final List<RecoveryFactor> factors;
  final List<double> zoneMinutes;
  final double? sleepDebtMinutes;
  final TimeOfDay bedtime;
  final DateTime wakeWindowStart;
  final DateTime wakeWindowEnd;
  final VoidCallback onOpenSleep;
  final double? activeCalories;

  @override
  State<TodayDashboardScreen> createState() => _TodayDashboardScreenState();
}

class _TodayDashboardScreenState extends State<TodayDashboardScreen>
    with SingleTickerProviderStateMixin {
  late final AnimationController _pulse = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 1250),
  )..repeat(reverse: true);

  @override
  void dispose() {
    _pulse.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final strain = widget.strain;
    final debt = widget.sleepDebtMinutes;
    final double? strainLoadMinutes =
        strain == null ? null : strain.clamp(0, 21).toDouble() * 2;
    final double? sleepNeedHours = strainLoadMinutes == null
        ? null
        : (7.5 + strainLoadMinutes / 60 + (debt ?? 0) / 60)
            .clamp(0, 16)
            .toDouble();
    final readiness = widget.recovery == null
        ? 'Waiting for a personal baseline'
        : widget.recovery! >= 67
            ? 'Recovery supports a focused training day.'
            : widget.recovery! >= 34
                ? 'Consider a moderate session and steady pacing.'
                : 'Prioritize recovery; keep training light today.';
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _heroCluster(),
        const SizedBox(height: 14),
        GlassCard(
          padding: const EdgeInsets.all(16),
          glowColor: widget.recovery == null
              ? null
              : _recoveryColor(widget.recovery!).withAlpha(30),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Expanded(
                    child: Text('Recovery factors',
                        style: Theme.of(context).textTheme.titleMedium),
                  ),
                  _statusChip(
                    widget.recovery == null
                        ? 'BUILDING BASELINE'
                        : widget.recovery! >= 67
                            ? 'READY'
                            : widget.recovery! >= 34
                                ? 'MODERATE'
                                : 'RECOVER',
                    widget.recovery == null
                        ? AppTheme.cyan
                        : _recoveryColor(widget.recovery!),
                  ),
                ],
              ),
              const SizedBox(height: 5),
              Text(readiness,
                  style: Theme.of(context).textTheme.bodySmall?.copyWith(
                        color: const Color(0xffaeb9ca),
                      )),
              const SizedBox(height: 12),
              for (final factor in widget.factors) ...[
                _factorRow(factor),
                if (factor != widget.factors.last) const SizedBox(height: 12),
              ],
            ],
          ),
        ),
        const SizedBox(height: 12),
        GlassCard(
          padding: const EdgeInsets.all(16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  const Icon(Icons.bedtime_outlined, color: AppTheme.violet),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text('Sleep need & bedtime',
                        style: Theme.of(context).textTheme.titleMedium),
                  ),
                  TextButton(
                    onPressed: widget.onOpenSleep,
                    child: const Text('Sleep details'),
                  ),
                ],
              ),
              Text(
                sleepNeedHours == null
                    ? 'Sleep need estimate appears with strain data.'
                    : '${sleepNeedHours.toStringAsFixed(1)} h tonight',
                style: Theme.of(context).textTheme.headlineSmall?.copyWith(
                      color: AppTheme.violet,
                      fontWeight: FontWeight.w700,
                    ),
              ),
              const SizedBox(height: 10),
              _sleepNeedBar(
                'Base need',
                '7h 30m',
                const Color(0xff43506a),
                7.5,
                sleepNeedHours,
              ),
              _sleepNeedBar(
                'Strain load',
                strainLoadMinutes == null
                    ? '—'
                    : '+${strainLoadMinutes.round()}m',
                AppTheme.amber,
                (strainLoadMinutes ?? 0) / 60,
                sleepNeedHours,
              ),
              _sleepNeedBar(
                'Sleep debt',
                debt == null ? 'Not enough history' : '+${debt.round()}m',
                AppTheme.crimson,
                (debt ?? 0) / 60,
                sleepNeedHours,
              ),
              _sleepNeedBar('Nap credit', '0m · not logged', AppTheme.cyan, 0,
                  sleepNeedHours),
              const SizedBox(height: 10),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  _timePill(Icons.nightlight_round,
                      'Bed ${widget.bedtime.format(context)}'),
                  _timePill(
                    Icons.wb_twilight,
                    'Wake window ${TimeOfDay.fromDateTime(widget.wakeWindowStart).format(context)}–${TimeOfDay.fromDateTime(widget.wakeWindowEnd).format(context)}',
                  ),
                ],
              ),
            ],
          ),
        ),
        const SizedBox(height: 12),
        GlassCard(
          padding: const EdgeInsets.all(16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Expanded(
                    child: Text('Live day strain',
                        style: Theme.of(context).textTheme.titleMedium),
                  ),
                  Text(
                    strain == null ? '—' : strain.toStringAsFixed(1),
                    style: Theme.of(context).textTheme.titleLarge?.copyWith(
                          color: AppTheme.amber,
                          fontWeight: FontWeight.w700,
                        ),
                  ),
                  const Text(' / 21'),
                ],
              ),
              const SizedBox(height: 4),
              Text(
                '${widget.activeCalories == null ? '—' : widget.activeCalories!.round()} active kcal  ·  '
                '${widget.heartRate == null ? 'No live HR' : '${widget.heartRate} bpm'}',
                style: Theme.of(context).textTheme.bodySmall?.copyWith(
                      color: const Color(0xffaeb9ca),
                    ),
              ),
              const SizedBox(height: 14),
              _zoneTimeBar(widget.zoneMinutes),
            ],
          ),
        ),
      ],
    );
  }

  Widget _heroCluster() => Column(
        children: [
          Row(
            children: [
              Expanded(
                child: _TelemetryRing(
                  label: 'RECOVERY',
                  value: widget.recovery?.toDouble(),
                  display:
                      widget.recovery == null ? '—' : '${widget.recovery}%',
                  color: AppTheme.emerald,
                  detail: widget.recovery == null ? 'baseline' : 'today',
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: _TelemetryRing(
                  label: 'STRAIN',
                  value: widget.strain == null
                      ? null
                      : widget.strain!.clamp(0, 21) / 21 * 100,
                  display: widget.strain?.toStringAsFixed(1) ?? '—',
                  color: AppTheme.amber,
                  detail: 'of 21',
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: _TelemetryRing(
                  label: 'SLEEP',
                  value: widget.sleepPerformance,
                  display: widget.sleepPerformance == null
                      ? '—'
                      : '${widget.sleepPerformance!.round()}%',
                  color: AppTheme.violet,
                  detail: 'performance',
                  onTap: widget.onOpenSleep,
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),
          GlassCard(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 13),
            glowColor: AppTheme.crimson.withAlpha(20),
            child: Row(
              children: [
                AnimatedBuilder(
                  animation: _pulse,
                  builder: (context, child) => Container(
                    width: 42,
                    height: 42,
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      color: AppTheme.crimson.withAlpha(20),
                      boxShadow: [
                        BoxShadow(
                          color: AppTheme.crimson
                              .withAlpha(20 + (_pulse.value * 35).round()),
                          blurRadius: 16,
                          spreadRadius: 2,
                        ),
                      ],
                    ),
                    child: const Icon(Icons.favorite,
                        color: AppTheme.crimson, size: 20),
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Text(
                    widget.heartRate == null
                        ? 'Waiting for live heart rate'
                        : 'Live heart rate',
                    style: Theme.of(context).textTheme.bodyMedium,
                  ),
                ),
                Text(
                  widget.heartRate == null ? '—' : '${widget.heartRate}',
                  style: Theme.of(context).textTheme.headlineSmall?.copyWith(
                        fontWeight: FontWeight.w800,
                        color: AppTheme.crimson,
                      ),
                ),
                const SizedBox(width: 4),
                const Text('BPM',
                    style: TextStyle(
                        color: Color(0xff9aa6ba),
                        fontSize: 11,
                        fontWeight: FontWeight.w700)),
              ],
            ),
          ),
        ],
      );

  Widget _factorRow(RecoveryFactor factor) {
    final hasValue = factor.value != null;
    return Column(
      children: [
        Row(
          children: [
            Expanded(
              child: Text(factor.label,
                  style: Theme.of(context).textTheme.bodyMedium),
            ),
            Text(
              hasValue
                  ? '${factor.value!.toStringAsFixed(factor.unit == 'ms' ? 0 : 1)} ${factor.unit}'
                  : '—',
              style: Theme.of(context).textTheme.labelLarge?.copyWith(
                    fontWeight: FontWeight.w700,
                  ),
            ),
            if (factor.baselineDelta != null) ...[
              const SizedBox(width: 8),
              _statusChip(factor.baselineDelta!, factor.color),
            ],
          ],
        ),
        const SizedBox(height: 6),
        ClipRRect(
          borderRadius: BorderRadius.circular(4),
          child: LinearProgressIndicator(
            minHeight: 5,
            value: hasValue ? factor.progress?.clamp(0, 1) : null,
            backgroundColor: const Color(0xff293244),
            valueColor: AlwaysStoppedAnimation<Color>(factor.color),
          ),
        ),
        const SizedBox(height: 3),
        Align(
          alignment: Alignment.centerRight,
          child: Text(
            factor.status,
            style: TextStyle(color: factor.color, fontSize: 10),
          ),
        ),
      ],
    );
  }

  Widget _sleepNeedBar(
    String label,
    String amount,
    Color color,
    double hours,
    double? totalHours,
  ) {
    final portion = totalHours == null || totalHours <= 0
        ? 0.0
        : (hours / totalHours).clamp(0.0, 1.0);
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Row(
        children: [
          SizedBox(
            width: 94,
            child: Text(label,
                style: Theme.of(context).textTheme.bodySmall?.copyWith(
                      color: const Color(0xffaeb9ca),
                    )),
          ),
          Expanded(
            child: ClipRRect(
              borderRadius: BorderRadius.circular(4),
              child: LinearProgressIndicator(
                minHeight: 5,
                value: portion,
                backgroundColor: const Color(0xff293244),
                valueColor: AlwaysStoppedAnimation<Color>(color),
              ),
            ),
          ),
          const SizedBox(width: 8),
          SizedBox(
            width: 92,
            child: Text(amount,
                textAlign: TextAlign.end,
                style: Theme.of(context).textTheme.labelSmall),
          ),
        ],
      ),
    );
  }

  Widget _zoneTimeBar(List<double> zoneMinutes) {
    const colors = [
      Color(0xff43c6ac),
      Color(0xff00d2ff),
      Color(0xffffb300),
      Color(0xffff7043),
      Color(0xffff3d57),
    ];
    final total = zoneMinutes.fold<double>(0, (sum, value) => sum + value);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (total <= 0)
          const Text('HR zone time appears as strap samples are recorded.',
              style: TextStyle(color: Color(0xff8994a6), fontSize: 12))
        else
          ClipRRect(
            borderRadius: BorderRadius.circular(6),
            child: Row(
              children: [
                for (var index = 0; index < zoneMinutes.length; index++)
                  if (zoneMinutes[index] > 0)
                    Expanded(
                      flex: math.max(
                          1, (zoneMinutes[index] / total * 1000).round()),
                      child: Container(height: 9, color: colors[index]),
                    ),
              ],
            ),
          ),
        const SizedBox(height: 9),
        Wrap(
          spacing: 12,
          runSpacing: 4,
          children: [
            for (var index = 0; index < 5; index++)
              Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Container(
                      width: 7,
                      height: 7,
                      decoration: BoxDecoration(
                          color: colors[index], shape: BoxShape.circle)),
                  const SizedBox(width: 4),
                  Text(
                      'Z${index + 1} ${zoneMinutes.length > index ? zoneMinutes[index].round() : 0}m',
                      style: const TextStyle(
                          color: Color(0xffaeb9ca), fontSize: 10)),
                ],
              ),
          ],
        ),
      ],
    );
  }

  Widget _statusChip(String label, Color color) => Container(
        padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 4),
        decoration: BoxDecoration(
          color: color.withAlpha(20),
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: color.withAlpha(70)),
        ),
        child: Text(label,
            style: TextStyle(
                color: color,
                fontSize: 9,
                letterSpacing: 0.3,
                fontWeight: FontWeight.w800)),
      );

  Widget _timePill(IconData icon, String label) => Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
        decoration: BoxDecoration(
          color: AppTheme.violet.withAlpha(16),
          borderRadius: BorderRadius.circular(18),
          border: Border.all(color: AppTheme.violet.withAlpha(50)),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: 14, color: AppTheme.violet),
            const SizedBox(width: 5),
            Text(label, style: const TextStyle(fontSize: 11)),
          ],
        ),
      );
}

Color _recoveryColor(int score) {
  if (score >= 67) return AppTheme.emerald;
  if (score >= 34) return AppTheme.amber;
  return AppTheme.crimson;
}

class _TelemetryRing extends StatelessWidget {
  const _TelemetryRing({
    required this.label,
    required this.value,
    required this.display,
    required this.color,
    required this.detail,
    this.onTap,
  });

  final String label;
  final double? value;
  final String display;
  final Color color;
  final String detail;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final extent = MediaQuery.sizeOf(context).width < 380 ? 94.0 : 108.0;
    return Semantics(
      button: onTap != null,
      label: '$label $display. $detail',
      child: InkWell(
        borderRadius: BorderRadius.circular(20),
        onTap: onTap == null
            ? null
            : () {
                HapticFeedback.lightImpact();
                onTap!();
              },
        child: Column(
          children: [
            SizedBox(
              width: extent,
              height: extent,
              child: Stack(
                alignment: Alignment.center,
                children: [
                  CustomPaint(
                    size: Size.square(extent),
                    painter: _TelemetryRingPainter(
                      progress: (value ?? 0).clamp(0, 100) / 100,
                      color: color,
                    ),
                  ),
                  Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(display,
                          style:
                              Theme.of(context).textTheme.titleLarge?.copyWith(
                                    fontWeight: FontWeight.w800,
                                    color: value == null
                                        ? const Color(0xffaeb9ca)
                                        : color,
                                  )),
                      Text(detail,
                          style:
                              Theme.of(context).textTheme.labelSmall?.copyWith(
                                    color: const Color(0xff8994a6),
                                    fontSize: 9,
                                  )),
                    ],
                  ),
                ],
              ),
            ),
            const SizedBox(height: 6),
            Text(label,
                style: Theme.of(context).textTheme.labelSmall?.copyWith(
                      letterSpacing: 0.7,
                      fontWeight: FontWeight.w800,
                    )),
          ],
        ),
      ),
    );
  }
}

class _TelemetryRingPainter extends CustomPainter {
  const _TelemetryRingPainter({required this.progress, required this.color});

  final double progress;
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final rect = Offset.zero & size;
    final center = rect.center;
    final radius = size.shortestSide * 0.40;
    final strokeWidth = size.shortestSide * 0.075;
    final ringRect = Rect.fromCircle(center: center, radius: radius);
    final track = Paint()
      ..color = const Color(0xff263044)
      ..style = PaintingStyle.stroke
      ..strokeWidth = strokeWidth;
    canvas.drawCircle(center, radius, track);
    if (progress <= 0) return;
    final glow = Paint()
      ..color = color.withAlpha(52)
      ..style = PaintingStyle.stroke
      ..strokeWidth = strokeWidth + 8
      ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 9);
    canvas.drawArc(ringRect, -math.pi / 2, math.pi * 2 * progress, false, glow);
    final gradient = SweepGradient(
      startAngle: -math.pi / 2,
      endAngle: -math.pi / 2 + math.pi * 2 * progress,
      colors: [
        color.withAlpha(115),
        color,
        Color.lerp(color, Colors.white, 0.3)!,
        color,
      ],
      stops: const [0, 0.35, 0.72, 1],
    );
    final arc = Paint()
      ..shader = gradient.createShader(ringRect)
      ..style = PaintingStyle.stroke
      ..strokeWidth = strokeWidth
      ..strokeCap = StrokeCap.round;
    canvas.drawArc(ringRect, -math.pi / 2, math.pi * 2 * progress, false, arc);
  }

  @override
  bool shouldRepaint(_TelemetryRingPainter oldDelegate) =>
      oldDelegate.progress != progress || oldDelegate.color != color;
}
