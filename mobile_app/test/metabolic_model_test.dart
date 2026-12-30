import 'package:flutter_test/flutter_test.dart';
import 'package:whoop_companion/biometrics/metabolic_model.dart';

void main() {
  const simulator = AlcoholMealRecoverySimulator();

  test('alcohol and late meal burdens decline across the clearance timeline',
      () {
    final now = DateTime.utc(2026, 12, 1, 23);
    final result = simulator.simulate(
      now: now,
      standardDrinks: 2,
      lastDrinkAt: now.subtract(const Duration(minutes: 30)),
      lastMealAt: now.subtract(const Duration(minutes: 45)),
      mealCalories: 800,
      bodyWeightKg: 80,
    );

    expect(result.points.first.alcoholRemainingGrams, greaterThan(0));
    expect(
      result.points.last.alcoholRemainingGrams,
      lessThan(result.points.first.alcoholRemainingGrams),
    );
    expect(
      result.points.last.predictedRhrIncreaseBpm,
      lessThan(result.points.first.predictedRhrIncreaseBpm),
    );
    expect(result.alcoholClearanceAt.isAfter(now), isTrue);
  });

  test('rejects invalid simulation inputs', () {
    expect(
      () => simulator.simulate(
        now: DateTime.utc(2026),
        standardDrinks: -1,
        lastDrinkAt: DateTime.utc(2026),
        lastMealAt: DateTime.utc(2026),
        mealCalories: 500,
        bodyWeightKg: 70,
      ),
      throwsArgumentError,
    );
  });

  test('empty drink and meal inputs do not invent a recovery impact', () {
    final now = DateTime.utc(2026, 12, 1, 23);
    final result = simulator.simulate(
      now: now,
      standardDrinks: 0,
      lastDrinkAt: now,
      lastMealAt: now,
      mealCalories: 0,
      bodyWeightKg: 70,
    );

    expect(result.points.first.predictedRhrIncreaseBpm, 0);
    expect(result.points.first.predictedDeepSleepReductionPercent, 0);
    expect(result.alcoholClearanceAt, now);
    expect(result.mealClearanceAt, now);
  });

  test('fasting overlay separates target-window and post-target samples', () {
    final mealAt = DateTime.utc(2026, 12, 1, 18);
    final window = FastingWindow(lastMealAt: mealAt, targetHours: 12);
    final samples = window.overlay([
      MetabolicCurveSample(
        at: mealAt.add(const Duration(hours: 3)),
        hrvMs: 42,
        skinTemperatureC: 36.2,
      ),
      MetabolicCurveSample(
        at: mealAt.add(const Duration(hours: 14)),
        hrvMs: 48,
        skinTemperatureC: 36.1,
      ),
    ]);

    expect(samples.map((sample) => sample.isFasting), [true, false]);
    expect(samples.first.hoursFromStart, 3);
    expect(window.elapsedHours(mealAt.add(const Duration(hours: 14))), 14);
  });
}
