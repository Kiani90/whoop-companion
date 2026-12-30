import 'dart:math' as math;

class RecoveryTimelinePoint {
  const RecoveryTimelinePoint({
    required this.hoursFromNow,
    required this.alcoholRemainingGrams,
    required this.mealClearanceFraction,
    required this.predictedRhrIncreaseBpm,
    required this.predictedDeepSleepReductionPercent,
  });

  final double hoursFromNow;
  final double alcoholRemainingGrams;
  final double mealClearanceFraction;
  final double predictedRhrIncreaseBpm;
  final double predictedDeepSleepReductionPercent;
}

class RecoverySimulation {
  const RecoverySimulation({
    required this.alcoholClearanceAt,
    required this.mealClearanceAt,
    required this.points,
  });

  final DateTime alcoholClearanceAt;
  final DateTime mealClearanceAt;
  final List<RecoveryTimelinePoint> points;
}

class AlcoholMealRecoverySimulator {
  const AlcoholMealRecoverySimulator();

  RecoverySimulation simulate({
    required DateTime now,
    required double standardDrinks,
    required DateTime lastDrinkAt,
    required DateTime lastMealAt,
    required double mealCalories,
    required double bodyWeightKg,
    Duration horizon = const Duration(hours: 18),
  }) {
    if (!standardDrinks.isFinite ||
        standardDrinks < 0 ||
        !mealCalories.isFinite ||
        mealCalories < 0 ||
        !bodyWeightKg.isFinite ||
        bodyWeightKg <= 0 ||
        horizon <= Duration.zero) {
      throw ArgumentError('Simulation inputs must be finite and in range');
    }

    final grams = standardDrinks * 14;
    final clearanceHours = grams / (bodyWeightKg * 0.1);
    final alcoholClearanceAt =
        lastDrinkAt.add(Duration(minutes: (clearanceHours * 60).ceil()));
    final mealHours = mealCalories == 0
        ? 0.0
        : (2 + mealCalories / 500).clamp(2.0, 6.0).toDouble();
    final mealClearanceAt = mealHours == 0
        ? lastMealAt
        : lastMealAt.add(Duration(minutes: (mealHours * 60).round()));
    final points = <RecoveryTimelinePoint>[];
    final steps = (horizon.inMinutes / 30).ceil();
    for (var step = 0; step <= steps; step++) {
      final at = now.add(Duration(minutes: step * 30));
      final hoursAfterDrink =
          at.difference(lastDrinkAt).inMinutes / Duration.minutesPerHour;
      final hoursAfterMeal =
          at.difference(lastMealAt).inMinutes / Duration.minutesPerHour;
      final alcoholRemaining =
          (grams - math.max(0, hoursAfterDrink) * bodyWeightKg * 0.1)
              .clamp(0.0, grams)
              .toDouble();
      final mealFraction = mealHours == 0
          ? 1.0
          : (hoursAfterMeal / mealHours).clamp(0.0, 1.0).toDouble();
      final alcoholBurden = grams == 0 ? 0.0 : alcoholRemaining / grams;
      final mealBurden = mealHours == 0 ? 0.0 : 1 - mealFraction;
      final lateMealFactor = mealHours == 0
          ? 0.0
          : hoursAfterMeal < 3
              ? (3 - hoursAfterMeal) / 3
              : 0.0;
      final rhrIncrease =
          (alcoholBurden * math.min(12.0, standardDrinks * 2.0) +
                  mealBurden * lateMealFactor * 3)
              .clamp(0.0, 15.0)
              .toDouble();
      final deepSleepReduction =
          (alcoholBurden * math.min(45.0, standardDrinks * 8.0) +
                  mealBurden * lateMealFactor * 15)
              .clamp(0.0, 60.0)
              .toDouble();
      points.add(RecoveryTimelinePoint(
        hoursFromNow: step * 0.5,
        alcoholRemainingGrams: alcoholRemaining,
        mealClearanceFraction: mealFraction,
        predictedRhrIncreaseBpm: rhrIncrease,
        predictedDeepSleepReductionPercent: deepSleepReduction,
      ));
    }
    return RecoverySimulation(
      alcoholClearanceAt: alcoholClearanceAt,
      mealClearanceAt: mealClearanceAt,
      points: List.unmodifiable(points),
    );
  }
}

class MetabolicCurveSample {
  const MetabolicCurveSample({
    required this.at,
    required this.hrvMs,
    required this.skinTemperatureC,
  });

  final DateTime at;
  final double? hrvMs;
  final double? skinTemperatureC;
}

class FastingOverlaySample {
  const FastingOverlaySample({
    required this.hoursFromStart,
    required this.hrvMs,
    required this.skinTemperatureC,
    required this.isFasting,
  });

  final double hoursFromStart;
  final double? hrvMs;
  final double? skinTemperatureC;
  final bool isFasting;
}

class FastingWindow {
  const FastingWindow({
    required this.lastMealAt,
    required this.targetHours,
  });

  final DateTime lastMealAt;
  final double targetHours;

  DateTime get targetCompletion =>
      lastMealAt.add(Duration(minutes: (targetHours * 60).round()));

  double elapsedHours(DateTime now) =>
      math.max(0, now.difference(lastMealAt).inMinutes / 60);

  List<FastingOverlaySample> overlay(
    List<MetabolicCurveSample> samples,
  ) {
    final included = samples
        .where((sample) => !sample.at.isBefore(lastMealAt))
        .toList()
      ..sort((a, b) => a.at.compareTo(b.at));
    return List.unmodifiable([
      for (final sample in included)
        FastingOverlaySample(
          hoursFromStart: sample.at.difference(lastMealAt).inMinutes / 60,
          hrvMs: sample.hrvMs,
          skinTemperatureC: sample.skinTemperatureC,
          isFasting: sample.at.isBefore(targetCompletion),
        ),
    ]);
  }
}
