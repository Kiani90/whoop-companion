import 'dart:math' as math;

class RunStreamPoint {
  const RunStreamPoint({
    required this.elapsedSeconds,
    required this.distanceMeters,
    required this.altitudeMeters,
    required this.speedMetersPerSecond,
  });

  final int elapsedSeconds;
  final double distanceMeters;
  final double altitudeMeters;
  final double speedMetersPerSecond;
}

class PerformanceHeartSample {
  const PerformanceHeartSample({required this.at, required this.bpm});

  final DateTime at;
  final int bpm;
}

class OutdoorPerformance {
  const OutdoorPerformance({
    required this.matchedSamples,
    required this.estimatedVo2Max,
    required this.cardiacDriftPercent,
  });

  final int matchedSamples;
  final double? estimatedVo2Max;
  final double? cardiacDriftPercent;
}

class PerformanceAnalytics {
  const PerformanceAnalytics();

  OutdoorPerformance analyzeOutdoorActivity({
    required DateTime activityStart,
    required List<RunStreamPoint> stream,
    required List<PerformanceHeartSample> heartSamples,
    required bool isRun,
    double restingHeartRate = 55,
    double maxHeartRate = 190,
    Duration matchTolerance = const Duration(seconds: 2),
  }) {
    if (restingHeartRate < 25 ||
        maxHeartRate > 240 ||
        maxHeartRate <= restingHeartRate) {
      throw ArgumentError('Invalid resting or maximum heart-rate range');
    }
    if (matchTolerance.isNegative) {
      throw ArgumentError.value(matchTolerance, 'matchTolerance');
    }
    if (stream.length < 4 || heartSamples.isEmpty) {
      return const OutdoorPerformance(
        matchedSamples: 0,
        estimatedVo2Max: null,
        cardiacDriftPercent: null,
      );
    }

    final points = [...stream]
      ..sort((a, b) => a.elapsedSeconds.compareTo(b.elapsedSeconds));
    final heart = [...heartSamples]..sort((a, b) => a.at.compareTo(b.at));
    final matched = <_MatchedWorkload>[];
    var heartIndex = 0;
    for (var i = 0; i < points.length; i++) {
      final point = points[i];
      final target =
          activityStart.add(Duration(seconds: point.elapsedSeconds)).toUtc();
      while (heartIndex + 1 < heart.length &&
          heart[heartIndex + 1].at.toUtc().difference(target).abs() <
              heart[heartIndex].at.toUtc().difference(target).abs()) {
        heartIndex++;
      }
      final sample = heart[heartIndex];
      if (sample.at.toUtc().difference(target).abs() > matchTolerance ||
          sample.bpm < 35 ||
          sample.bpm > 220 ||
          !point.speedMetersPerSecond.isFinite ||
          point.speedMetersPerSecond < 0.5) {
        continue;
      }
      var grade = 0.0;
      if (i > 0) {
        final previous = points[i - 1];
        final distance = point.distanceMeters - previous.distanceMeters;
        if (distance > 0.5) {
          grade = ((point.altitudeMeters - previous.altitudeMeters) / distance)
              .clamp(-0.2, 0.2);
        }
      }
      final uphillGrade = grade > 0 ? grade : 0.0;
      final workload = isRun
          ? 3.5 +
              0.2 * point.speedMetersPerSecond * 60 +
              0.9 * point.speedMetersPerSecond * 60 * uphillGrade
          : point.speedMetersPerSecond * (1 + uphillGrade * 5);
      if (!workload.isFinite || workload <= 0) continue;
      final hrFraction =
          (sample.bpm - restingHeartRate) / (maxHeartRate - restingHeartRate);
      final vo2Max = isRun && hrFraction >= 0.3 && hrFraction <= 0.95
          ? 3.5 + (workload - 3.5) / hrFraction
          : null;
      matched.add(_MatchedWorkload(
        elapsedSeconds: point.elapsedSeconds,
        heartRate: sample.bpm.toDouble(),
        workload: workload,
        vo2Max: vo2Max,
      ));
    }

    final estimates = matched
        .map((item) => item.vo2Max)
        .whereType<double>()
        .where((value) => value.isFinite && value >= 10 && value <= 90)
        .toList()
      ..sort();
    final totalSeconds =
        points.last.elapsedSeconds - points.first.elapsedSeconds;
    final halfway = points.first.elapsedSeconds + totalSeconds / 2;
    final firstHalf = matched.where((item) => item.elapsedSeconds <= halfway);
    final secondHalf = matched.where((item) => item.elapsedSeconds > halfway);
    final firstRatio = _meanRatio(firstHalf);
    final secondRatio = _meanRatio(secondHalf);
    final drift = firstRatio == null || secondRatio == null || firstRatio <= 0
        ? null
        : ((secondRatio / firstRatio) - 1) * 100;
    return OutdoorPerformance(
      matchedSamples: matched.length,
      estimatedVo2Max:
          estimates.isEmpty ? null : estimates[estimates.length ~/ 2],
      cardiacDriftPercent: drift,
    );
  }

  double? _meanRatio(Iterable<_MatchedWorkload> samples) {
    final usable = samples.toList();
    if (usable.length < 3) return null;
    return usable
            .map((item) => item.heartRate / item.workload)
            .reduce((a, b) => a + b) /
        usable.length;
  }

  StrengthSetLoad analyzeStrengthSet({
    required String exercise,
    required int setNumber,
    required int reps,
    required double weightKg,
    required List<AccelerationSample> acceleration,
    required double cardiovascularTrimp,
  }) {
    if (exercise.trim().isEmpty ||
        setNumber < 1 ||
        reps < 1 ||
        !weightKg.isFinite ||
        weightKg < 0 ||
        !cardiovascularTrimp.isFinite ||
        cardiovascularTrimp < 0) {
      throw ArgumentError('Exercise, set, reps, weight, or TRIMP is invalid');
    }
    final dynamicMagnitudes = acceleration
        .where((sample) =>
            sample.xG.isFinite && sample.yG.isFinite && sample.zG.isFinite)
        .map((sample) =>
            math.sqrt(sample.xG * sample.xG +
                sample.yG * sample.yG +
                sample.zG * sample.zG) -
            1)
        .toList();
    final accelerationRmsG = dynamicMagnitudes.isEmpty
        ? 0.0
        : math.sqrt(dynamicMagnitudes
                .map((value) => value * value)
                .reduce((a, b) => a + b) /
            dynamicMagnitudes.length);
    final accelerationPeakG = dynamicMagnitudes.isEmpty
        ? 0.0
        : dynamicMagnitudes
            .map((value) => value.abs())
            .reduce((first, second) => first > second ? first : second);
    final volumeKgReps = weightKg * reps;
    final muscularLoad =
        math.log(1 + volumeKgReps / 100) + math.min(accelerationRmsG * 10, 10);
    return StrengthSetLoad(
      exercise: exercise.trim(),
      setNumber: setNumber,
      reps: reps,
      weightKg: weightKg,
      volumeKgReps: volumeKgReps,
      accelerationRmsG: accelerationRmsG,
      accelerationPeakG: accelerationPeakG,
      muscularLoad: muscularLoad,
      combinedLoad: cardiovascularTrimp + muscularLoad,
    );
  }

  double? fatigueDropoffPercent({
    required List<double> baselineIntensities,
    required double currentIntensity,
  }) {
    if (!currentIntensity.isFinite ||
        currentIntensity < 0 ||
        baselineIntensities.any((value) => !value.isFinite || value < 0)) {
      throw ArgumentError('Intensity values must be finite and non-negative');
    }
    final baseline =
        baselineIntensities.where((value) => value > 0).take(3).toList();
    if (baseline.isEmpty || baseline.reduce((a, b) => a + b) <= 0) {
      return null;
    }
    final mean = baseline.reduce((a, b) => a + b) / baseline.length;
    return ((mean - currentIntensity) / mean * 100).clamp(0.0, 100.0);
  }
}

class _MatchedWorkload {
  const _MatchedWorkload({
    required this.elapsedSeconds,
    required this.heartRate,
    required this.workload,
    required this.vo2Max,
  });

  final int elapsedSeconds;
  final double heartRate;
  final double workload;
  final double? vo2Max;
}

class AccelerationSample {
  const AccelerationSample(
      {required this.xG, required this.yG, required this.zG});

  final double xG;
  final double yG;
  final double zG;
}

class StrengthSetLoad {
  const StrengthSetLoad({
    required this.exercise,
    required this.setNumber,
    required this.reps,
    required this.weightKg,
    required this.volumeKgReps,
    required this.accelerationRmsG,
    required this.accelerationPeakG,
    required this.muscularLoad,
    required this.combinedLoad,
  });

  final String exercise;
  final int setNumber;
  final int reps;
  final double weightKg;
  final double volumeKgReps;
  final double accelerationRmsG;
  final double accelerationPeakG;
  final double muscularLoad;
  final double combinedLoad;
}

class NapPlan {
  const NapPlan({
    required this.sleepDebtMinutes,
    required this.recommendedMinutes,
    required this.wakeAt,
  });

  final double sleepDebtMinutes;
  final int recommendedMinutes;
  final DateTime wakeAt;
}

class AfternoonNapOptimizer {
  const AfternoonNapOptimizer();

  NapPlan plan({
    required DateTime now,
    required double sleepDebtMinutes,
    int? durationMinutes,
  }) {
    if (!sleepDebtMinutes.isFinite || sleepDebtMinutes < 0) {
      throw ArgumentError.value(sleepDebtMinutes, 'sleepDebtMinutes');
    }
    final recommended = sleepDebtMinutes >= 180 ? 90 : 20;
    final duration = durationMinutes ?? recommended;
    if (duration != 20 && duration != 90) {
      throw ArgumentError.value(duration, 'durationMinutes');
    }
    return NapPlan(
      sleepDebtMinutes: sleepDebtMinutes,
      recommendedMinutes: duration,
      wakeAt: now.add(Duration(minutes: duration)),
    );
  }
}
