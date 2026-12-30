import 'package:flutter_test/flutter_test.dart';
import 'package:whoop_companion/biometrics/biometrics_engine.dart';

void main() {
  final engine = BiometricsEngine();

  test('Edwards TRIMP ignores desk-level heart rates', () {
    expect(
      engine.edwardsTrimp(
        [55, 80, 108],
        190,
        restingHeartRate: 55,
      ),
      0,
    );
  });

  test('TRIMP begins at the physiological threshold', () {
    // max(RHR + 15, RHR + 0.4 * (MaxHR - RHR)) = 109 bpm.
    expect(
      engine.edwardsTrimp(
        [108.9, 109],
        190,
        restingHeartRate: 55,
      ),
      1,
    );
  });

  test('Edwards TRIMP weights zone scores by elapsed minutes', () {
    final score = engine.edwardsTrimp(
      [120, 120],
      190,
      restingHeartRate: 55,
      sampleDurationsMinutes: [0.25, 1.75],
    );

    expect(score, closeTo(4, 1e-12));
    expect(
      engine.edwardsTrimp(
        [120, 120],
        190,
        restingHeartRate: 55,
        sampleDurationsMinutes: sampleDurationsMinutes([0, 1000]),
      ),
      closeTo(2 / 60, 1e-12),
    );
    expect(
      () => engine.edwardsTrimp(
        [120],
        190,
        sampleDurationsMinutes: [1, 2],
      ),
      throwsArgumentError,
    );
  });

  test('Banister TRIMP also excludes below-threshold samples', () {
    final score = engine.banisterTrimp(
      heartRates: [60, 100, 109],
      restingHeartRate: 55,
      maxHeartRate: 190,
      sexFactor: 1.67,
    );
    final thresholdOnly = engine.banisterTrimp(
      heartRates: [109],
      restingHeartRate: 55,
      maxHeartRate: 190,
      sexFactor: 1.67,
    );

    expect(score, closeTo(thresholdOnly, 1e-12));
    expect(score, greaterThan(0));
  });

  test('recovery requires three distinct previous days', () {
    final today = DateTime(2026, 12, 30);
    final previous = [
      for (var daysAgo = 3; daysAgo >= 1; daysAgo--)
        DailyRecoverySample(
          date: today.subtract(Duration(days: daysAgo)),
          hrvMs: 48 + daysAgo.toDouble(),
          restingHrBpm: 59 + daysAgo.toDouble(),
        ),
    ];

    expect(
      engine.recoveryFromDailyHistory(
        today: today,
        hrvMs: 60,
        restingHrBpm: 55,
        previousDays: previous.take(2).toList(),
      ),
      isNull,
    );
    expect(
      engine.recoveryFromDailyHistory(
        today: today,
        hrvMs: 60,
        restingHrBpm: 55,
        previousDays: [
          ...previous.take(2),
          previous[1],
        ],
      ),
      isNull,
    );
    expect(
      engine
          .recoveryFromDailyHistory(
            today: today,
            hrvMs: 60,
            restingHrBpm: 55,
            previousDays: previous,
          )!
          .score,
      greaterThan(50),
    );
  });

  test('illness radar requires multiple available metric anomalies', () {
    final elevated = engine.assessMultiMetricIllness(
      restingHrDeltaBpm: 3,
      temperatureDeviationC: 0.4,
      hrvToBaselineRatio: 0.85,
      respiratoryRateDelta: 1,
    );
    final insufficient = engine.assessMultiMetricIllness(
      restingHrDeltaBpm: 3,
      temperatureDeviationC: 0.4,
    );

    expect(elevated.elevated, isTrue);
    expect(elevated.flaggedMetrics, 3);
    expect(elevated.score, 75);
    expect(insufficient.elevated, isFalse);
    expect(insufficient.score, isNull);
  });

  test('fitness form status uses TSB readiness bands', () {
    expect(engine.trainingFormStatus(6), 'Peaking');
    expect(engine.trainingFormStatus(0), 'Optimal');
    expect(engine.trainingFormStatus(-15), 'Maintaining');
    expect(engine.trainingFormStatus(-26), 'Overreaching');
  });
}
