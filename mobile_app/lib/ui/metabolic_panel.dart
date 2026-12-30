import 'dart:async';
import 'dart:convert';

import 'package:fl_chart/fl_chart.dart';
// ignore: deprecated_member_use
import 'package:flutter/material.dart';

import '../biometrics/biometrics_engine.dart';
import '../biometrics/metabolic_model.dart';
import '../storage/app_database.dart';
import 'trend_chart.dart';

class MetabolicPanel extends StatefulWidget {
  const MetabolicPanel({required this.database, super.key});

  final AppDatabase database;

  @override
  State<MetabolicPanel> createState() => _MetabolicPanelState();
}

class _MetabolicPanelState extends State<MetabolicPanel> {
  final _simulator = const AlcoholMealRecoverySimulator();
  final _engine = BiometricsEngine();
  double _drinks = 0;
  double _mealCalories = 0;
  double _weightKg = 70;
  double _fastingHours = 16;
  Timer? _refreshTimer;
  late DateTime _lastDrinkAt;
  late DateTime _lastMealAt;

  @override
  void initState() {
    super.initState();
    final now = DateTime.now();
    _lastDrinkAt = now.subtract(const Duration(hours: 2));
    _lastMealAt = now.subtract(const Duration(hours: 1));
    _refreshTimer = Timer.periodic(const Duration(minutes: 1), (_) {
      if (mounted) setState(() {});
    });
  }

  @override
  void dispose() {
    _refreshTimer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) =>
      FutureBuilder<List<List<Map<String, Object?>>>>(
        future: Future.wait<List<Map<String, Object?>>>(
          [
            widget.database.recentSensorTicks(limit: 1000),
            widget.database.recentRealtimeHeartRates(limit: 1000),
          ],
        ),
        builder: (context, snapshot) {
          if (snapshot.hasError) {
            return Card(
              child: ListTile(
                title: const Text('Metabolic timing unavailable'),
                subtitle: Text('${snapshot.error}'),
              ),
            );
          }
          final now = DateTime.now();
          final simulation = _simulator.simulate(
            now: now,
            standardDrinks: _drinks,
            lastDrinkAt: _lastDrinkAt,
            lastMealAt: _lastMealAt,
            mealCalories: _mealCalories,
            bodyWeightKg: _weightKg,
          );
          final window = FastingWindow(
            lastMealAt: _lastMealAt,
            targetHours: _fastingHours,
          );
          final storedAndLive = [
            ...(snapshot.data?[0] ?? const <Map<String, Object?>>[]),
            ...(snapshot.data?[1] ?? const <Map<String, Object?>>[]),
          ];
          final overlay = window.overlay([
            for (final row in storedAndLive)
              if (row['hardware_timestamp_ms'] is int ||
                  row['sample_timestamp_ms'] is int)
                _curveSample(row),
          ]);
          final fastingHrv = <FlSpot>[];
          final fedHrv = <FlSpot>[];
          final fastingTemperature = <FlSpot>[];
          final fedTemperature = <FlSpot>[];
          for (final sample in overlay) {
            final x = sample.hoursFromStart;
            if (sample.hrvMs != null) {
              (sample.isFasting ? fastingHrv : fedHrv)
                  .add(FlSpot(x, sample.hrvMs!));
            }
            if (sample.skinTemperatureC != null) {
              (sample.isFasting ? fastingTemperature : fedTemperature)
                  .add(FlSpot(x, sample.skinTemperatureC!));
            }
          }
          final currentPoint = simulation.points.isEmpty
              ? null
              : simulation.points.firstWhere(
                  (point) => point.hoursFromNow >= 0,
                  orElse: () => simulation.points.first,
                );
          return Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text('Alcohol & late-meal recovery simulator',
                  style: Theme.of(context).textTheme.titleLarge),
              const SizedBox(height: 8),
              Text(
                'Estimates only. Standard drinks and clearance vary by person; this is not medical or safety guidance.',
                style: Theme.of(context).textTheme.bodySmall,
              ),
              _timeRow('Last drink', _lastDrinkAt, (value) {
                setState(() => _lastDrinkAt = value);
              }),
              Text('Standard drinks · ${_drinks.toStringAsFixed(1)}'),
              Slider(
                min: 0,
                max: 8,
                divisions: 16,
                value: _drinks,
                onChanged: (value) => setState(() => _drinks = value),
              ),
              _timeRow('Last meal', _lastMealAt, (value) {
                setState(() => _lastMealAt = value);
              }),
              Text('Meal size · ${_mealCalories.round()} kcal'),
              Slider(
                min: 0,
                max: 2000,
                divisions: 20,
                value: _mealCalories,
                onChanged: (value) => setState(() => _mealCalories = value),
              ),
              Text('Body mass · ${_weightKg.round()} kg'),
              Slider(
                min: 35,
                max: 150,
                divisions: 23,
                value: _weightKg,
                onChanged: (value) => setState(() => _weightKg = value),
              ),
              if (currentPoint != null)
                Card(
                  child: ListTile(
                    title: Text(
                      'Estimated now: +${currentPoint.predictedRhrIncreaseBpm.toStringAsFixed(1)} bpm RHR · '
                      '${currentPoint.predictedDeepSleepReductionPercent.toStringAsFixed(0)}% less slow-wave sleep',
                    ),
                    subtitle: Text(
                      'Alcohol clearance estimate: ${simulation.alcoholClearanceAt.toLocal()} · '
                      'meal timeline: ${simulation.mealClearanceAt.toLocal()}',
                    ),
                  ),
                ),
              TrendChart(
                title: 'Estimated overnight RHR increase',
                unit: 'bpm',
                series: [
                  TrendSeries(
                    label: 'RHR estimate',
                    points: [
                      for (final point in simulation.points)
                        FlSpot(
                          point.hoursFromNow,
                          point.predictedRhrIncreaseBpm,
                        ),
                    ],
                    color: const Color(0xffff6b6b),
                  ),
                ],
              ),
              TrendChart(
                title: 'Estimated slow-wave sleep reduction',
                unit: '%',
                series: [
                  TrendSeries(
                    label: 'Reduction estimate',
                    points: [
                      for (final point in simulation.points)
                        FlSpot(
                          point.hoursFromNow,
                          point.predictedDeepSleepReductionPercent,
                        ),
                    ],
                    color: const Color(0xff9e8cff),
                  ),
                ],
              ),
              const SizedBox(height: 8),
              Text('Intermittent fasting window',
                  style: Theme.of(context).textTheme.titleMedium),
              _timeRow('Last caloric intake', _lastMealAt, (value) {
                setState(() => _lastMealAt = value);
              }),
              Text(
                'Target · ${_fastingHours.toStringAsFixed(0)} h · '
                '${window.elapsedHours(now).toStringAsFixed(1)} h elapsed',
              ),
              Slider(
                min: 8,
                max: 24,
                divisions: 16,
                value: _fastingHours,
                onChanged: (value) => setState(() => _fastingHours = value),
              ),
              _metricChart(
                'HRV during fasting window',
                fastingHrv,
                fedHrv,
                'ms',
              ),
              _metricChart(
                'Skin temperature during fasting window',
                fastingTemperature,
                fedTemperature,
                '°C',
              ),
              if (overlay.isEmpty)
                const Text(
                  'No recent local HRV or skin-temperature samples to overlay yet.',
                ),
              const SizedBox(height: 8),
            ],
          );
        },
      );

  MetabolicCurveSample _curveSample(Map<String, Object?> row) {
    final at = DateTime.fromMillisecondsSinceEpoch(
      (row['hardware_timestamp_ms'] ?? row['sample_timestamp_ms']) as int,
      isUtc: true,
    );
    final rrText = row['rr_intervals_json'];
    double? hrv;
    if (rrText is String) {
      final decoded = jsonDecode(rrText);
      if (decoded is List) {
        final rr = [
          for (final value in decoded)
            if (value is num) value.round(),
        ];
        if (rr.length >= 2) {
          final result = _engine.hrvFromRr(rr);
          if (result.acceptedIntervals >= 2) hrv = result.rmssdMs;
        }
      }
    }
    final temperature = row['skin_temperature_c'];
    return MetabolicCurveSample(
      at: at,
      hrvMs: hrv,
      skinTemperatureC: temperature is num ? temperature.toDouble() : null,
    );
  }

  Widget _metricChart(
    String title,
    List<FlSpot> fasting,
    List<FlSpot> fed,
    String unit,
  ) =>
      TrendChart(
        title: title,
        unit: unit,
        series: [
          if (fasting.length > 1)
            TrendSeries(
              label: 'Fasting',
              points: fasting,
              color: const Color(0xff9bf26b),
            ),
          if (fed.length > 1)
            TrendSeries(
              label: 'After target',
              points: fed,
              color: const Color(0xffffb454),
            ),
        ],
      );

  Widget _timeRow(
    String label,
    DateTime value,
    ValueChanged<DateTime> onChanged,
  ) =>
      ListTile(
        contentPadding: EdgeInsets.zero,
        title: Text(label),
        subtitle: Text(value.toLocal().toString()),
        trailing: IconButton(
          icon: const Icon(Icons.schedule),
          tooltip: 'Choose $label time',
          onPressed: () async {
            final date = await showDatePicker(
              context: context,
              initialDate: value,
              firstDate: DateTime.now().subtract(const Duration(days: 30)),
              lastDate: DateTime.now(),
            );
            if (date == null || !mounted) return;
            final time = await showTimePicker(
              context: context,
              initialTime: TimeOfDay.fromDateTime(value),
            );
            if (time == null || !mounted) return;
            onChanged(DateTime(
              date.year,
              date.month,
              date.day,
              time.hour,
              time.minute,
            ));
          },
        ),
      );
}
