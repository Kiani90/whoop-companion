import 'dart:convert';

import '../biometrics/biometrics_engine.dart';
import 'app_database.dart';

enum BloodBiomarker {
  vitaminD('Vitamin D', 'ng/mL'),
  ferritin('Ferritin', 'ng/mL'),
  apoB('ApoB', 'mg/dL'),
  hba1c('HbA1c', '%'),
  cortisol('Cortisol', 'ug/dL'),
  magnesium('Magnesium', 'mg/dL');

  const BloodBiomarker(this.label, this.unit);
  final String label;
  final String unit;
}

class LabMetricComparison {
  const LabMetricComparison({
    required this.label,
    required this.unit,
    required this.beforeAverage,
    required this.afterAverage,
    required this.beforeSampleDays,
    required this.afterSampleDays,
  });

  final String label;
  final String unit;
  final double? beforeAverage;
  final double? afterAverage;
  final int beforeSampleDays;
  final int afterSampleDays;
}

class LabVault {
  LabVault(this._database);

  final AppDatabase _database;
  final _biometrics = BiometricsEngine();

  Future<void> logBiomarker({
    required BloodBiomarker biomarker,
    required double value,
    required DateTime measuredAt,
    String note = '',
  }) =>
      _database.appendLabBiomarker(
        at: measuredAt,
        biomarker: biomarker.name,
        value: value,
        unit: biomarker.unit,
        note: note,
      );

  Future<void> logSupplementStack({
    required String name,
    required String dose,
    required DateTime startedAt,
    String notes = '',
  }) =>
      _database.appendSupplementStack(
        startedAt: startedAt,
        stackName: name,
        dose: dose,
        notes: notes,
      );

  Future<List<Map<String, Object?>>> recentBiomarkers({int limit = 100}) =>
      _database.recentLabBiomarkers(limit: limit);

  Future<List<Map<String, Object?>>> recentSupplementStacks(
          {int limit = 100}) =>
      _database.recentSupplementStacks(limit: limit);

  Future<List<LabMetricComparison>> compareAround(
      DateTime interventionAt) async {
    final beforeStart = interventionAt.subtract(const Duration(days: 30));
    final afterEnd = interventionAt.add(const Duration(days: 30));
    final before = await _periodMetrics(beforeStart, interventionAt);
    final after = await _periodMetrics(interventionAt, afterEnd);
    return [
      _comparison('HRV (RMSSD)', 'ms', before.hrv, after.hrv),
      _comparison(
          'Estimated RHR (daily minimum)', 'bpm', before.rhr, after.rhr),
      _comparison('Deep sleep', 'min/night', before.deepSleep, after.deepSleep),
      _comparison('Estimated VO2 max', 'ml/kg/min', before.vo2, after.vo2),
    ];
  }

  static List<double> dailyMinimumRhrSamples(
    Iterable<Map<String, Object?>> samples,
  ) {
    final daily = <String, List<double>>{};
    for (final row in samples) {
      final timestamp =
          (row['hardware_timestamp_ms'] ?? row['sample_timestamp_ms']) as int?;
      final bpm = row['heart_rate_bpm'];
      if (timestamp == null || bpm is! num || bpm <= 0) continue;
      final day = DateTime.fromMillisecondsSinceEpoch(timestamp, isUtc: true)
          .toIso8601String()
          .substring(0, 10);
      daily.putIfAbsent(day, () => []).add(bpm.toDouble());
    }
    return [
      for (final rates in daily.values) rates.reduce((a, b) => a < b ? a : b),
    ];
  }

  LabMetricComparison _comparison(
    String label,
    String unit,
    List<double> before,
    List<double> after,
  ) =>
      LabMetricComparison(
        label: label,
        unit: unit,
        beforeAverage: _mean(before),
        afterAverage: _mean(after),
        beforeSampleDays: before.length,
        afterSampleDays: after.length,
      );

  Future<_PeriodMetrics> _periodMetrics(DateTime start, DateTime end) async {
    final sensor = await _database.sensorSamplesBetween(start, end);
    final realtime = await _database.realtimeSamplesBetween(start, end);
    final dailyRr = <String, List<int>>{};
    for (final row in [...sensor, ...realtime]) {
      final timestamp =
          (row['hardware_timestamp_ms'] ?? row['sample_timestamp_ms']) as int?;
      if (timestamp == null) continue;
      final day = DateTime.fromMillisecondsSinceEpoch(timestamp, isUtc: true)
          .toIso8601String()
          .substring(0, 10);
      final raw = row['rr_intervals_json'];
      if (raw is String) {
        final decoded = jsonDecode(raw);
        if (decoded is List) {
          dailyRr.putIfAbsent(day, () => []).addAll([
            for (final value in decoded)
              if (value is num) value.round(),
          ]);
        }
      }
    }

    final sleep = await _database.sleepSamplesBetween(start, end);
    final deepByNight = <String, int>{};
    for (final row in sleep) {
      final stage = (row['stage'] as String? ?? '').toLowerCase();
      if (!stage.contains('deep') && !stage.contains('slow')) continue;
      final timestamp = row['hardware_timestamp_ms'] as int?;
      final seconds = row['duration_seconds'] as int? ?? 0;
      if (timestamp == null || seconds <= 0) continue;
      final day = DateTime.fromMillisecondsSinceEpoch(timestamp, isUtc: true)
          .toIso8601String()
          .substring(0, 10);
      deepByNight.update(day, (total) => total + seconds,
          ifAbsent: () => seconds);
    }
    final vo2Rows = await _database.vo2SamplesBetween(start, end);
    final vo2ByDay = <String, List<double>>{};
    for (final row in vo2Rows) {
      final timestamp = row['measured_at_ms'] as int?;
      final value = row['vo2_max'];
      if (timestamp == null || value is! num) continue;
      final day = DateTime.fromMillisecondsSinceEpoch(timestamp, isUtc: true)
          .toIso8601String()
          .substring(0, 10);
      vo2ByDay.putIfAbsent(day, () => []).add(value.toDouble());
    }
    final vo2 = [
      for (final values in vo2ByDay.values)
        values.reduce((a, b) => a + b) / values.length,
    ];
    final hrv = <double>[];
    for (final intervals in dailyRr.values) {
      final result = _biometrics.hrvFromRr(intervals);
      if (result.acceptedIntervals >= 2 && result.rmssdMs.isFinite) {
        hrv.add(result.rmssdMs);
      }
    }
    final rhr = dailyMinimumRhrSamples([...sensor, ...realtime]);
    return _PeriodMetrics(
      hrv: hrv,
      rhr: rhr,
      deepSleep: deepByNight.values.map((seconds) => seconds / 60).toList(),
      vo2: vo2,
    );
  }

  double? _mean(List<double> values) =>
      values.isEmpty ? null : values.reduce((a, b) => a + b) / values.length;
}

class _PeriodMetrics {
  const _PeriodMetrics({
    required this.hrv,
    required this.rhr,
    required this.deepSleep,
    required this.vo2,
  });

  final List<double> hrv;
  final List<double> rhr;
  final List<double> deepSleep;
  final List<double> vo2;
}
