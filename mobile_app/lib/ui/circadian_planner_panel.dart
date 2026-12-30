// ignore: deprecated_member_use
import 'package:flutter/material.dart';

import '../biometrics/circadian_planner.dart';

class CircadianPlannerPanel extends StatefulWidget {
  const CircadianPlannerPanel({
    required this.sleepWindows,
    super.key,
  });

  final List<SleepWindow> sleepWindows;

  @override
  State<CircadianPlannerPanel> createState() => _CircadianPlannerPanelState();
}

class _CircadianPlannerPanelState extends State<CircadianPlannerPanel> {
  final _planner = const CircadianPlanner();
  late int _destinationOffsetMinutes = DateTime.now().timeZoneOffset.inMinutes;

  @override
  Widget build(BuildContext context) {
    final plan = _planner.plan(
      now: DateTime.now(),
      recentSleep: widget.sleepWindows,
      destinationUtcOffsetMinutes: _destinationOffsetMinutes,
    );
    final destinationHours = _destinationOffsetMinutes / 60;
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('Circadian rhythm & travel',
                style: Theme.of(context).textTheme.titleLarge),
            const SizedBox(height: 4),
            Text(
              plan.averageMidpointMinute == null
                  ? 'Import or collect sleep epochs to estimate your rolling midpoint.'
                  : 'Average sleep midpoint · ${_formatMinute(plan.averageMidpointMinute!)}'
                      '${plan.socialJetLagMinutes == null ? '' : ' · social jet lag ${_formatDuration(plan.socialJetLagMinutes!)}'}',
            ),
            const SizedBox(height: 10),
            Text('Destination UTC offset · ${_formatOffset(destinationHours)}'),
            Slider(
              min: -720,
              max: 840,
              divisions: 26,
              value: _destinationOffsetMinutes.toDouble(),
              label: _formatOffset(destinationHours),
              onChanged: (value) => setState(
                () => _destinationOffsetMinutes = value.round(),
              ),
            ),
            if (plan.morningLightAtUtc != null)
              ListTile(
                contentPadding: EdgeInsets.zero,
                leading: const Icon(Icons.wb_sunny_outlined),
                title: const Text('Morning light window'),
                subtitle: Text(
                  _destinationLocalTime(
                    plan.morningLightAtUtc!,
                    _destinationOffsetMinutes,
                  ),
                ),
              ),
            if (plan.caffeineCutoffAtUtc != null)
              ListTile(
                contentPadding: EdgeInsets.zero,
                leading: const Icon(Icons.coffee_outlined),
                title: const Text('Estimated caffeine cutoff'),
                subtitle: Text(
                  _destinationLocalTime(
                    plan.caffeineCutoffAtUtc!,
                    _destinationOffsetMinutes,
                  ),
                ),
              ),
            const Text(
              'Travel guidance is a clock-shift estimate, not medical advice. Daylight-saving rules are not inferred from a UTC offset.',
              style: TextStyle(fontSize: 12),
            ),
          ],
        ),
      ),
    );
  }

  String _formatMinute(int minute) =>
      '${(minute ~/ 60).toString().padLeft(2, '0')}:'
      '${(minute % 60).toString().padLeft(2, '0')}';

  String _formatDuration(int minutes) => '${minutes ~/ 60}h ${minutes % 60}m';

  String _formatOffset(double hours) =>
      'UTC${hours < 0 ? '' : '+'}${hours.toStringAsFixed(1)}';

  String _destinationLocalTime(DateTime utc, int offsetMinutes) {
    final local = utc.toUtc().add(Duration(minutes: offsetMinutes));
    final date =
        local.toIso8601String().substring(0, 16).replaceFirst('T', ' ');
    return '$date destination time';
  }
}
