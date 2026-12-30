import 'dart:math' as math;

class HrvSummary {
  const HrvSummary(this.rmssdMs, this.sdnnMs, this.acceptedIntervals);
  final double rmssdMs;
  final double sdnnMs;
  final int acceptedIntervals;
}

class RecoveryEstimate {
  const RecoveryEstimate(this.score, this.hrvZ, this.restingHrZ);
  final int score;
  final double hrvZ;
  final double restingHrZ;
}

class IllnessRadarAssessment {
  const IllnessRadarAssessment({
    required this.score,
    required this.availableMetrics,
    required this.flaggedMetrics,
  });

  final int? score;
  final int availableMetrics;
  final int flaggedMetrics;
  bool get elevated => availableMetrics >= 3 && flaggedMetrics >= 3;
}

class SleepEpoch {
  const SleepEpoch(this.stage, this.seconds);
  final String stage;
  final int seconds;
}

List<double> sampleDurationsMinutes(
  List<int> sampleTimestampsMs, {
  Duration maximumGap = const Duration(seconds: 30),
}) {
  final durations = List<double>.filled(sampleTimestampsMs.length, 0);
  for (var index = 0; index + 1 < sampleTimestampsMs.length; index++) {
    final milliseconds =
        sampleTimestampsMs[index + 1] - sampleTimestampsMs[index];
    if (milliseconds > 0 && milliseconds <= maximumGap.inMilliseconds) {
      durations[index] = milliseconds / Duration.millisecondsPerMinute;
    }
  }
  return durations;
}

class DailyRecoverySample {
  const DailyRecoverySample({
    required this.date,
    required this.hrvMs,
    required this.restingHrBpm,
  });

  final DateTime date;
  final double? hrvMs;
  final double? restingHrBpm;
}

List<DateTime> recoveryHistoryDays(DateTime today, {int previousDays = 14}) {
  if (previousDays < 0) {
    throw ArgumentError.value(previousDays, 'previousDays');
  }
  final day = DateTime(today.year, today.month, today.day);
  return [
    for (var daysAgo = 0; daysAgo <= previousDays; daysAgo++)
      DateTime(day.year, day.month, day.day - daysAgo),
  ];
}

class BiometricsEngine {
  static const disclaimer =
      'Experimental wellness estimates; not clinically validated and not a diagnosis.';

  HrvSummary hrvFromRr(List<int> intervalsMs) {
    final accepted = <double>[];
    for (final rr in intervalsMs) {
      if (rr < 300 || rr > 2000) continue;
      if (accepted.isNotEmpty &&
          (rr - accepted.last).abs() / accepted.last > 0.20) {
        continue;
      }
      accepted.add(rr.toDouble());
    }
    if (accepted.length < 2) return const HrvSummary(0, 0, 0);
    final differences = <double>[
      for (var i = 1; i < accepted.length; i++) accepted[i] - accepted[i - 1],
    ];
    final rmssd = math.sqrt(
        differences.map((v) => v * v).reduce((a, b) => a + b) /
            differences.length);
    final mean = accepted.reduce((a, b) => a + b) / accepted.length;
    final variance = accepted
            .map((v) => math.pow(v - mean, 2).toDouble())
            .reduce((a, b) => a + b) /
        (accepted.length - 1);
    return HrvSummary(rmssd, math.sqrt(variance), accepted.length);
  }

  RecoveryEstimate recovery({
    required double hrv,
    required double restingHr,
    required List<double> hrvBaseline,
    required List<double> restingHrBaseline,
  }) {
    final hz = _zScore(hrv, hrvBaseline);
    final rz = _zScore(restingHr, restingHrBaseline);
    final score = (100 / (1 + math.exp(-(0.75 * hz - 0.75 * rz))))
        .round()
        .clamp(0, 100)
        .toInt();
    return RecoveryEstimate(score, hz, rz);
  }

  RecoveryEstimate? recoveryFromDailyHistory({
    required DateTime today,
    required double? hrvMs,
    required double? restingHrBpm,
    required List<DailyRecoverySample> previousDays,
  }) {
    if (hrvMs == null ||
        restingHrBpm == null ||
        !hrvMs.isFinite ||
        !restingHrBpm.isFinite) {
      return null;
    }
    final todayDate = DateTime(today.year, today.month, today.day);
    final byDate = <String, DailyRecoverySample>{};
    for (final sample in previousDays) {
      final date = sample.date.toLocal();
      final day = DateTime(date.year, date.month, date.day);
      if (!day.isBefore(todayDate) ||
          sample.hrvMs == null ||
          sample.restingHrBpm == null ||
          !sample.hrvMs!.isFinite ||
          !sample.restingHrBpm!.isFinite) {
        continue;
      }
      final key = '${day.year}-${day.month}-${day.day}';
      byDate[key] = sample;
    }
    if (byDate.length < 3) return null;
    final baseline = byDate.values.toList()
      ..sort((first, second) => first.date.compareTo(second.date));
    return recovery(
      hrv: hrvMs,
      restingHr: restingHrBpm,
      hrvBaseline: baseline.map((sample) => sample.hrvMs!).toList(),
      restingHrBaseline:
          baseline.map((sample) => sample.restingHrBpm!).toList(),
    );
  }

  double _zScore(double value, List<double> baseline) {
    if (baseline.length < 2) return 0;
    final mean = baseline.reduce((a, b) => a + b) / baseline.length;
    final variance = baseline
            .map((v) => math.pow(v - mean, 2).toDouble())
            .reduce((a, b) => a + b) /
        (baseline.length - 1);
    final sd = math.sqrt(variance);
    return sd == 0 ? 0 : (value - mean) / sd;
  }

  SleepEpoch classifySleepEpoch({
    required int seconds,
    required double heartRate,
    required double movementVariance,
    required double? rmssd,
  }) {
    if (movementVariance > 0.08 || heartRate > 100) {
      return SleepEpoch('Awake', seconds);
    }
    if (heartRate < 55 && (rmssd ?? 0) > 40 && movementVariance < 0.015) {
      return SleepEpoch('Deep', seconds);
    }
    if ((rmssd ?? 0) > 35 && heartRate >= 55 && heartRate < 85) {
      return SleepEpoch('REM', seconds);
    }
    return SleepEpoch('Light', seconds);
  }

  double sleepDebtMinutes({
    required double goalHours,
    required List<double> sleepHoursLastSevenDays,
  }) =>
      math.max(
        0.0,
        goalHours * 7 -
            sleepHoursLastSevenDays.fold<double>(0, (a, b) => a + b),
      ) *
      60;

  double banisterTrimp({
    required List<double> heartRates,
    required double restingHeartRate,
    required double maxHeartRate,
    required double sexFactor,
  }) {
    if (maxHeartRate <= restingHeartRate || sexFactor <= 0) {
      throw ArgumentError('Invalid heart-rate range or sex factor');
    }
    final minimumTrainingHeartRate =
        _minimumTrainingHeartRate(restingHeartRate, maxHeartRate);
    return heartRates.fold<double>(0, (sum, hr) {
      if (!hr.isFinite || hr < minimumTrainingHeartRate) return sum;
      final reserve =
          ((hr - restingHeartRate) / (maxHeartRate - restingHeartRate))
              .clamp(0.0, 1.0);
      return sum + reserve * 0.64 * math.exp(sexFactor * reserve);
    });
  }

  double edwardsTrimp(
    List<double> heartRates,
    double maxHeartRate, {
    double restingHeartRate = 55,
    List<double>? sampleDurationsMinutes,
  }) {
    if (maxHeartRate <= restingHeartRate || restingHeartRate < 25) {
      throw ArgumentError('Invalid resting or maximum heart-rate range');
    }
    if (sampleDurationsMinutes != null &&
        sampleDurationsMinutes.length != heartRates.length) {
      throw ArgumentError.value(
        sampleDurationsMinutes.length,
        'sampleDurationsMinutes',
        'Must match the number of heart-rate samples',
      );
    }
    final minimumTrainingHeartRate =
        _minimumTrainingHeartRate(restingHeartRate, maxHeartRate);
    var score = 0.0;
    for (var index = 0; index < heartRates.length; index++) {
      final durationMinutes = sampleDurationsMinutes?[index] ?? 1.0;
      if (!durationMinutes.isFinite || durationMinutes < 0) {
        throw ArgumentError.value(
          durationMinutes,
          'sampleDurationsMinutes',
          'Durations must be finite and non-negative',
        );
      }
      final hr = heartRates[index];
      if (!hr.isFinite || hr < minimumTrainingHeartRate) continue;
      final fraction = hr / maxHeartRate;
      final zoneWeight = fraction < 0.6
          ? 1
          : fraction < 0.7
              ? 2
              : fraction < 0.8
                  ? 3
                  : fraction < 0.9
                      ? 4
                      : 5;
      score += zoneWeight * durationMinutes;
    }
    return score;
  }

  double _minimumTrainingHeartRate(
          double restingHeartRate, double maxHeartRate) =>
      math.max(
        restingHeartRate + 15,
        restingHeartRate + 0.40 * (maxHeartRate - restingHeartRate),
      );

  double strainIndex(double edwardsScore) {
    if (!edwardsScore.isFinite || edwardsScore < 0) {
      throw ArgumentError.value(edwardsScore);
    }
    return (21 * math.log(1 + edwardsScore) / math.log(1001)).clamp(0.0, 21.0);
  }

  double? skinTemperatureDeviation(
    double currentCelsius,
    List<double> priorFourteenDays,
  ) {
    if (priorFourteenDays.isEmpty) return null;
    final sorted = [...priorFourteenDays]..sort();
    final middle = sorted.length ~/ 2;
    final median = sorted.length.isOdd
        ? sorted[middle]
        : (sorted[middle - 1] + sorted[middle]) / 2;
    return currentCelsius - median;
  }

  double stressScore({required double hrvZ, required double restingHrZ}) =>
      (100 / (1 + math.exp(-(restingHrZ - hrvZ))))
          .round()
          .clamp(0, 100)
          .toDouble();

  double illnessRadar(
          {required double temperatureDeviationC,
          required double restingHrZ}) =>
      (100 / (1 + math.exp(-(temperatureDeviationC * 1.5 + restingHrZ * 0.7))))
          .round()
          .toDouble();

  IllnessRadarAssessment assessMultiMetricIllness({
    double? restingHrDeltaBpm,
    double? temperatureDeviationC,
    double? hrvToBaselineRatio,
    double? respiratoryRateDelta,
  }) {
    final inputs = [
      restingHrDeltaBpm,
      temperatureDeviationC,
      hrvToBaselineRatio,
      respiratoryRateDelta,
    ];
    if (inputs.any((value) => value != null && !value.isFinite)) {
      throw ArgumentError('Illness radar metrics must be finite');
    }
    final available = inputs.whereType<double>().length;
    final flagged = [
      restingHrDeltaBpm != null && restingHrDeltaBpm >= 3,
      temperatureDeviationC != null && temperatureDeviationC >= 0.4,
      hrvToBaselineRatio != null && hrvToBaselineRatio <= 0.9,
      respiratoryRateDelta != null && respiratoryRateDelta >= 2,
    ].where((value) => value).length;
    return IllnessRadarAssessment(
      score: available < 3 ? null : (flagged / available * 100).round(),
      availableMetrics: available,
      flaggedMetrics: flagged,
    );
  }

  List<double> fitnessFatigueBalance(
    List<double> dailyStrain, {
    double ctlDays = 42,
    double atlDays = 7,
  }) {
    if (ctlDays <= 0 || atlDays <= 0) {
      throw ArgumentError('Time constants must be positive');
    }
    var ctl = 0.0, atl = 0.0;
    for (final load in dailyStrain) {
      ctl += (load - ctl) / ctlDays;
      atl += (load - atl) / atlDays;
    }
    return [ctl, atl, ctl - atl];
  }

  String trainingFormStatus(double tsb) {
    if (!tsb.isFinite) throw ArgumentError.value(tsb, 'tsb');
    if (tsb >= 5) return 'Peaking';
    if (tsb >= -10) return 'Optimal';
    if (tsb >= -25) return 'Maintaining';
    return 'Overreaching';
  }

  double? respiratoryRateFromRr(List<int> intervalsMs) {
    if (intervalsMs.length < 12 ||
        intervalsMs.any((v) => v < 300 || v > 2000)) {
      return null;
    }
    final times = <double>[0];
    for (var i = 1; i < intervalsMs.length; i++) {
      times.add(times.last + (intervalsMs[i - 1] + intervalsMs[i]) / 2000);
    }
    final values = intervalsMs.map((value) => value.toDouble()).toList();
    final secondDerivatives = _naturalSplineSecondDerivatives(times, values);
    final samples = <double>[];
    for (var t = times.first; t <= times.last; t += 0.25) {
      var i = 0;
      while (i + 1 < times.length && times[i + 1] < t) {
        i++;
      }
      if (i + 1 >= times.length) {
        samples.add(values.last);
        continue;
      }
      final width = times[i + 1] - times[i];
      final a = (times[i + 1] - t) / width;
      final b = (t - times[i]) / width;
      samples.add(
        a * values[i] +
            b * values[i + 1] +
            ((a * a * a - a) * secondDerivatives[i] +
                    (b * b * b - b) * secondDerivatives[i + 1]) *
                width *
                width /
                6,
      );
    }
    if (samples.length < 16) return null;
    final mean = samples.reduce((a, b) => a + b) / samples.length;
    var bestFrequency = 0.0, bestPower = 0.0;
    for (var frequency = 0.1; frequency <= 0.5; frequency += 0.01) {
      var real = 0.0, imaginary = 0.0;
      for (var i = 0; i < samples.length; i++) {
        final angle = 2 * math.pi * frequency * i * 0.25;
        real += (samples[i] - mean) * math.cos(angle);
        imaginary -= (samples[i] - mean) * math.sin(angle);
      }
      final power = real * real + imaginary * imaginary;
      if (power > bestPower) {
        bestPower = power;
        bestFrequency = frequency;
      }
    }

    return bestFrequency * 60;
  }

  List<double> _naturalSplineSecondDerivatives(
    List<double> x,
    List<double> y,
  ) {
    final count = x.length;
    final second = List<double>.filled(count, 0);
    if (count < 3) return second;
    final upper = List<double>.filled(count, 0);
    final result = List<double>.filled(count, 0);
    for (var i = 1; i < count - 1; i++) {
      final left = x[i] - x[i - 1];
      final right = x[i + 1] - x[i];
      final span = x[i + 1] - x[i - 1];
      final pivot = 2 * span - left * upper[i - 1];
      upper[i] = right / pivot;
      final slopeDelta =
          6 * ((y[i + 1] - y[i]) / right - (y[i] - y[i - 1]) / left);
      result[i] = (slopeDelta - left * result[i - 1]) / pivot;
    }
    for (var i = count - 2; i > 0; i--) {
      second[i] = result[i] - upper[i] * second[i + 1];
    }
    return second;
  }
}

class WorkoutTrimpAccumulator {
  WorkoutTrimpAccumulator(
    this._engine, {
    this.maximumGap = const Duration(seconds: 30),
  });

  final BiometricsEngine _engine;
  final Duration maximumGap;
  double totalTrimp = 0;
  DateTime? _previousAt;
  double? _previousHeartRate;

  double addSample({
    required DateTime at,
    required double heartRate,
    required double maxHeartRate,
    required double restingHeartRate,
  }) {
    if (!heartRate.isFinite || heartRate <= 0) return totalTrimp;

    final previousAt = _previousAt;
    final previousHeartRate = _previousHeartRate;
    if (previousAt != null && previousHeartRate != null) {
      final elapsed = at.difference(previousAt);
      if (!elapsed.isNegative &&
          elapsed > Duration.zero &&
          elapsed <= maximumGap) {
        totalTrimp += _engine.edwardsTrimp(
          [previousHeartRate],
          maxHeartRate,
          restingHeartRate: restingHeartRate,
          sampleDurationsMinutes: [
            elapsed.inMicroseconds / Duration.microsecondsPerMinute,
          ],
        );
      }
    }

    _previousAt = at;
    _previousHeartRate = heartRate;
    return totalTrimp;
  }

  void reset() {
    totalTrimp = 0;
    _previousAt = null;
    _previousHeartRate = null;
  }
}
