import 'dart:async';

// ignore: deprecated_member_use
import 'package:flutter/material.dart';

import '../biometrics/biometrics_engine.dart';
import '../biometrics/performance_analytics.dart';
import '../ble/hr_broadcaster.dart';
import '../ble/whoop_ble_service.dart';
import '../integrations/strava_service.dart';
import '../storage/app_database.dart';
import 'widgets/premium_components.dart';

class AdvancedPerformancePanel extends StatefulWidget {
  const AdvancedPerformancePanel({
    required this.database,
    required this.strava,
    required this.ble,
    required this.latestHeartRate,
    required this.sleepDebtMinutes,
    super.key,
  });

  final AppDatabase database;
  final StravaService? strava;
  final WhoopBleService? ble;
  final HeartRateSample? latestHeartRate;
  final double? sleepDebtMinutes;

  @override
  State<AdvancedPerformancePanel> createState() =>
      _AdvancedPerformancePanelState();
}

class _AdvancedPerformancePanelState extends State<AdvancedPerformancePanel> {
  final _performance = const PerformanceAnalytics();
  final _napOptimizer = const AfternoonNapOptimizer();
  final _engine = BiometricsEngine();
  final _broadcaster = const HeartRateBroadcaster();
  final _exercise = TextEditingController();
  final _reps = TextEditingController();
  final _weight = TextEditingController();
  bool _broadcasting = false;
  bool _working = false;
  String? _status;
  String? _analyzedActivity;
  OutdoorPerformance? _outdoorPerformance;
  int? _recommendedNapMinutes;
  double? _fatigueDropoffPercent;

  @override
  void didUpdateWidget(covariant AdvancedPerformancePanel oldWidget) {
    super.didUpdateWidget(oldWidget);
    final previous = oldWidget.latestHeartRate;
    final latest = widget.latestHeartRate;
    if (_broadcasting &&
        latest != null &&
        (previous == null || latest.at != previous.at)) {
      unawaited(_publish(latest));
    }
  }

  @override
  void dispose() {
    _exercise.dispose();
    _reps.dispose();
    _weight.dispose();
    if (_broadcasting) {
      unawaited(_broadcaster.stop().catchError((Object error) {
        debugPrint('Could not stop BLE heart-rate broadcaster: $error');
      }));
    }
    super.dispose();
  }

  Future<void> _run(Future<void> Function() action) async {
    setState(() {
      _working = true;
      _status = null;
    });
    try {
      await action();
    } catch (error) {
      if (mounted) setState(() => _status = 'Error: $error');
    } finally {
      if (mounted) setState(() => _working = false);
    }
  }

  Future<void> _toggleBroadcast(bool enabled) async {
    await _run(() async {
      if (enabled) {
        await _broadcaster.start();
        if (mounted) setState(() => _broadcasting = true);
        final latest = widget.latestHeartRate;
        if (latest != null) await _publish(latest);
        if (mounted) {
          setState(() {
            _status = latest == null
                ? 'Heart Rate service advertising; waiting for strap samples.'
                : 'Heart Rate service advertising to nearby BLE clients.';
          });
        }
      } else {
        await _broadcaster.stop();
        if (mounted) {
          setState(() {
            _broadcasting = false;
            _status = 'Heart Rate service stopped.';
          });
        }
      }
    });
  }

  Future<void> _publish(HeartRateSample sample) async {
    try {
      await _broadcaster.publish(sample);
    } catch (error) {
      if (mounted) {
        setState(() => _status = 'BLE broadcast update failed: $error');
      }
    }
  }

  Future<void> _analyzeLatestOutdoorActivity() async {
    await _run(() async {
      final strava = widget.strava;
      if (strava == null) throw StateError('Connect Strava before analysis');
      final activities = await strava.importRecentActivities(limit: 30);
      final activity = activities.where((item) {
        final type = item.type.toLowerCase();
        return type.contains('run') ||
            type.contains('ride') ||
            type.contains('cycling');
      }).firstOrNull;
      if (activity == null) {
        throw StateError('No recent outdoor run or ride was found in Strava');
      }
      final streams = await strava.fetchActivityStreams(activity.id);
      final stream = [
        for (var index = 0; index < streams.timeSeconds.length; index++)
          RunStreamPoint(
            elapsedSeconds: streams.timeSeconds[index],
            distanceMeters: streams.distanceMeters[index],
            altitudeMeters: streams.altitudeMeters[index],
            speedMetersPerSecond: streams.speedMetersPerSecond[index],
          ),
      ];
      final heartRows =
          await widget.database.recentRealtimeHeartRates(limit: 25000);
      final heartSamples = [
        for (final row in heartRows)
          if (row['sample_timestamp_ms'] is int && row['heart_rate_bpm'] is int)
            PerformanceHeartSample(
              at: DateTime.fromMillisecondsSinceEpoch(
                row['sample_timestamp_ms'] as int,
                isUtc: true,
              ),
              bpm: row['heart_rate_bpm'] as int,
            ),
      ];
      final type = activity.type.toLowerCase();
      final result = _performance.analyzeOutdoorActivity(
        activityStart: activity.start,
        stream: stream,
        heartSamples: heartSamples,
        isRun: type.contains('run'),
      );
      final vo2Max = result.estimatedVo2Max;
      if (vo2Max != null) {
        await widget.database.appendVo2Measurement(
          at: activity.start,
          vo2Max: vo2Max,
        );
      }
      if (mounted) {
        setState(() {
          _outdoorPerformance = result;
          _analyzedActivity = '${activity.name} · ${activity.type}';
          _status = result.matchedSamples == 0
              ? 'No local WHOOP heart-rate samples overlapped this Strava activity.'
              : 'Analyzed ${result.matchedSamples} time-aligned samples.';
        });
      }
    });
  }

  Future<void> _logStrengthSet() async {
    await _run(() async {
      final exercise = _exercise.text.trim();
      final reps = int.tryParse(_reps.text.trim());
      final weightKg = double.tryParse(_weight.text.trim());
      if (exercise.isEmpty || reps == null || weightKg == null) {
        throw ArgumentError(
            'Enter an exercise, whole-number reps, and weight in kg');
      }
      final now = DateTime.now().toUtc();
      final sensorRows = await widget.database.recentSensorTicks(limit: 500);
      final acceleration = <AccelerationSample>[];
      final movementWindowStart =
          now.subtract(const Duration(minutes: 2)).millisecondsSinceEpoch;
      for (final row in sensorRows) {
        final timestamp = row['hardware_timestamp_ms'] as int?;
        if (timestamp == null || timestamp < movementWindowStart) continue;
        final x = row['gravity_x'] as num?;
        final y = row['gravity_y'] as num?;
        final z = row['gravity_z'] as num?;
        if (x != null && y != null && z != null) {
          acceleration.add(
            AccelerationSample(
              xG: x.toDouble(),
              yG: y.toDouble(),
              zG: z.toDouble(),
            ),
          );
        }
      }
      final heartRows =
          await widget.database.recentRealtimeHeartRates(limit: 500);
      final lowerBound =
          now.subtract(const Duration(minutes: 2)).millisecondsSinceEpoch;
      final recentHeartSamples = <(int, double)>[
        for (final row in heartRows)
          if (row['sample_timestamp_ms'] is int &&
              row['sample_timestamp_ms'] as int >= lowerBound &&
              row['heart_rate_bpm'] is int)
            (
              row['sample_timestamp_ms'] as int,
              (row['heart_rate_bpm'] as int).toDouble()
            ),
      ]..sort((a, b) => a.$1.compareTo(b.$1));
      final recentRates =
          recentHeartSamples.map((sample) => sample.$2).toList();
      final cardioTrimp = _engine.edwardsTrimp(
        recentRates,
        190,
        sampleDurationsMinutes: sampleDurationsMinutes(
          recentHeartSamples.map((sample) => sample.$1).toList(),
        ),
      );
      final priorSets = await widget.database.recentStrengthSets(limit: 10000);
      final sessionStart =
          now.subtract(const Duration(hours: 3)).millisecondsSinceEpoch;
      final sameExercise = priorSets
          .where((row) =>
              (row['exercise'] as String).toLowerCase() ==
                  exercise.toLowerCase() &&
              (row['created_at_ms'] as int) >= sessionStart)
          .toList()
        ..sort((first, second) => (first['created_at_ms'] as int)
            .compareTo(second['created_at_ms'] as int));
      final setNumber = sameExercise.length + 1;
      final load = _performance.analyzeStrengthSet(
        exercise: exercise,
        setNumber: setNumber,
        reps: reps,
        weightKg: weightKg,
        acceleration: acceleration,
        cardiovascularTrimp: cardioTrimp,
      );
      final fatigueDropoff = _performance.fatigueDropoffPercent(
        baselineIntensities: [
          for (final row in sameExercise)
            (row['acceleration_rms_g'] as num).toDouble(),
        ],
        currentIntensity: load.accelerationRmsG,
      );
      await widget.database.appendStrengthSet(
        at: now,
        exercise: load.exercise,
        setNumber: load.setNumber,
        reps: load.reps,
        weightKg: load.weightKg,
        volumeKgReps: load.volumeKgReps,
        accelerationRmsG: load.accelerationRmsG,
        muscularLoad: load.muscularLoad,
        cardiovascularTrimp: cardioTrimp,
        combinedLoad: load.combinedLoad,
      );
      if (mounted) {
        setState(() {
          _status =
              'Logged ${load.exercise} set $setNumber · ${load.combinedLoad.toStringAsFixed(1)} combined load';
          _fatigueDropoffPercent = fatigueDropoff;
          _reps.clear();
        });
      }
    });
  }

  Future<void> _scheduleNap(int minutes) async {
    await _run(() async {
      final debt = widget.sleepDebtMinutes;
      final ble = widget.ble;
      if (debt == null) {
        throw StateError('Read sleep data from Health to calculate sleep debt');
      }
      if (ble == null) {
        throw StateError('Connect the strap before scheduling a wrist alarm');
      }
      final plan = _napOptimizer.plan(
        now: DateTime.now(),
        sleepDebtMinutes: debt,
        durationMinutes: minutes,
      );
      await ble.setAlarm(plan.wakeAt);
      if (mounted) {
        setState(() {
          _recommendedNapMinutes = plan.recommendedMinutes;
          _status =
              'Wrist alarm set for ${plan.wakeAt.toLocal()} after a $minutes-minute nap.';
        });
      }
    });
  }

  @override
  Widget build(BuildContext context) => Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const SizedBox(height: 20),
          Text(
            'Advanced performance tools',
            style: Theme.of(context).textTheme.headlineSmall,
          ),
          Card(
            child: Column(
              children: [
                SwitchListTile(
                  title: const Text('Broadcast live heart rate over BLE'),
                  subtitle: Text(
                    _broadcasting
                        ? 'Advertising Heart Rate Service 0x180D / Measurement 0x2A37'
                        : 'Lets compatible gym equipment subscribe to live HR and R-R.',
                  ),
                  value: _broadcasting,
                  onChanged: _working ? null : _toggleBroadcast,
                ),
                if (widget.latestHeartRate == null)
                  const Padding(
                    padding: EdgeInsets.fromLTRB(16, 0, 16, 12),
                    child: Text('Connect the strap to begin sending samples.'),
                  ),
              ],
            ),
          ),
          Card(
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Text('Outdoor performance',
                      style: Theme.of(context).textTheme.titleLarge),
                  const SizedBox(height: 6),
                  const Text(
                    'Aligns Strava time, GPS pace, and elevation with stored 1-second WHOOP HR. VO₂ max is estimated for runs; cycling GPS alone is insufficient for a valid VO₂ estimate.',
                  ),
                  const SizedBox(height: 8),
                  HapticActionButton(
                    label: 'Analyze latest Strava run or ride',
                    icon: Icons.insights,
                    onPressed: _working || widget.strava == null
                        ? null
                        : _analyzeLatestOutdoorActivity,
                  ),
                  if (_outdoorPerformance != null) ...[
                    Text(_analyzedActivity ?? 'Strava activity'),
                    Text(
                      'Time-aligned samples: ${_outdoorPerformance!.matchedSamples}',
                    ),
                    Text(
                      _outdoorPerformance!.estimatedVo2Max == null
                          ? 'Estimated VO₂ max: unavailable for this activity type/data'
                          : 'Estimated VO₂ max: ${_outdoorPerformance!.estimatedVo2Max!.toStringAsFixed(1)} ml/kg/min',
                    ),
                    Text(
                      _outdoorPerformance!.cardiacDriftPercent == null
                          ? 'Cardiac drift: insufficient matched samples'
                          : 'Cardiac drift: ${_outdoorPerformance!.cardiacDriftPercent!.toStringAsFixed(1)}%',
                    ),
                  ],
                ],
              ),
            ),
          ),
          _strengthTracker(),
          _napOptimizerCard(),
          if (_status != null)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 8),
              child: SelectableText(
                _status!,
                style: Theme.of(context).textTheme.bodySmall,
              ),
            ),
          const Text(
            'VO₂, cardiac drift, accelerometer-derived muscular load, and TRIMP are approximate training estimates. They are not clinical measurements.',
          ),
        ],
      );

  Widget _strengthTracker() => Card(
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text('Strength trainer & muscular load',
                  style: Theme.of(context).textTheme.titleLarge),
              const Text(
                'Rep-intensity proxy from recent strap acceleration; this is not calibrated barbell velocity.',
              ),
              if (_fatigueDropoffPercent != null)
                Text(
                  'Estimated intensity drop-off · ${_fatigueDropoffPercent!.toStringAsFixed(1)}%',
                ),
              TextField(
                controller: _exercise,
                textCapitalization: TextCapitalization.words,
                decoration: const InputDecoration(labelText: 'Exercise'),
              ),
              Row(
                children: [
                  Expanded(
                    child: TextField(
                      controller: _reps,
                      keyboardType: TextInputType.number,
                      decoration: const InputDecoration(labelText: 'Reps'),
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: TextField(
                      controller: _weight,
                      keyboardType:
                          const TextInputType.numberWithOptions(decimal: true),
                      decoration:
                          const InputDecoration(labelText: 'Weight · kg'),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 8),
              HapticActionButton(
                label: 'Log set with recent strap movement',
                icon: Icons.fitness_center,
                onPressed: _working ? null : _logStrengthSet,
              ),
              const SizedBox(height: 8),
              FutureBuilder<List<Map<String, Object?>>>(
                future: widget.database.recentStrengthSets(limit: 20),
                builder: (context, snapshot) {
                  if (snapshot.hasError) {
                    return Text(
                        'Could not load strength log: ${snapshot.error}');
                  }
                  final sets = snapshot.data ?? const [];
                  if (sets.isEmpty) {
                    return const Text('No strength sets logged.');
                  }
                  return Column(
                    children: [
                      for (final set in sets)
                        ListTile(
                          dense: true,
                          contentPadding: EdgeInsets.zero,
                          title: Text(
                            '${set['exercise']} · set ${set['set_number']}',
                          ),
                          subtitle: Text(
                            '${set['reps']} reps × ${set['weight_kg']} kg · '
                            'accel RMS ${set['acceleration_rms_g']} g · '
                            'intensity proxy',
                          ),
                          trailing: Text(
                            (set['combined_load'] as num).toStringAsFixed(1),
                          ),
                        ),
                    ],
                  );
                },
              ),
            ],
          ),
        ),
      );

  Widget _napOptimizerCard() {
    final debt = widget.sleepDebtMinutes;
    final selected = debt == null
        ? null
        : _napOptimizer.plan(now: DateTime.now(), sleepDebtMinutes: debt);
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text('Afternoon power-nap optimizer',
                style: Theme.of(context).textTheme.titleLarge),
            Text(
              debt == null
                  ? 'Read recent sleep in Health to calculate your current sleep debt.'
                  : 'Estimated sleep debt: ${(debt / 60).toStringAsFixed(1)} h · '
                      'recommended ${selected!.recommendedMinutes}-minute window.',
            ),
            if (_recommendedNapMinutes != null)
              Text('Last selected nap: $_recommendedNapMinutes minutes'),
            Wrap(
              spacing: 8,
              children: [
                OutlinedButton(
                  onPressed: _working || debt == null || widget.ble == null
                      ? null
                      : () => _scheduleNap(20),
                  child: const Text('20-minute power nap + wrist wake'),
                ),
                OutlinedButton(
                  onPressed: _working || debt == null || widget.ble == null
                      ? null
                      : () => _scheduleNap(90),
                  child: const Text('90-minute cycle + wrist wake'),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}
