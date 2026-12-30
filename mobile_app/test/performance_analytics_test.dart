import 'package:flutter_test/flutter_test.dart';
import 'package:whoop_companion/biometrics/performance_analytics.dart';

void main() {
  const analytics = PerformanceAnalytics();

  test('matches run pace and elevation to local HR and estimates VO2/drift',
      () {
    final start = DateTime.utc(2026, 1, 1);
    final stream = [
      for (var second = 0; second < 120; second++)
        RunStreamPoint(
          elapsedSeconds: second,
          distanceMeters: second * 3,
          altitudeMeters: 10 + second * 0.03,
          speedMetersPerSecond: 3,
        ),
    ];
    final heart = [
      for (var second = 0; second < 120; second++)
        PerformanceHeartSample(
          at: start.add(Duration(seconds: second)),
          bpm: second < 60 ? 140 : 154,
        ),
    ];

    final result = analytics.analyzeOutdoorActivity(
      activityStart: start,
      stream: stream,
      heartSamples: heart,
      isRun: true,
    );

    expect(result.matchedSamples, 120);
    expect(result.estimatedVo2Max, inInclusiveRange(40, 70));
    expect(result.cardiacDriftPercent, closeTo(10, 0.5));
  });

  test('ride analysis reports workload drift but not unsupported VO2', () {
    final start = DateTime.utc(2026, 1, 1);
    final stream = [
      for (var second = 0; second < 120; second++)
        RunStreamPoint(
          elapsedSeconds: second,
          distanceMeters: second * 8,
          altitudeMeters: 100,
          speedMetersPerSecond: 8,
        ),
    ];
    final heart = [
      for (var second = 0; second < 120; second++)
        PerformanceHeartSample(
          at: start.add(Duration(seconds: second)),
          bpm: second < 60 ? 130 : 143,
        ),
    ];

    final result = analytics.analyzeOutdoorActivity(
      activityStart: start,
      stream: stream,
      heartSamples: heart,
      isRun: false,
    );

    expect(result.estimatedVo2Max, isNull);
    expect(result.cardiacDriftPercent, closeTo(10, 0.5));
  });

  test('strength load includes volume and dynamic three-axis intensity', () {
    final result = analytics.analyzeStrengthSet(
      exercise: 'Deadlift',
      setNumber: 1,
      reps: 8,
      weightKg: 100,
      acceleration: const [
        AccelerationSample(xG: 0, yG: 0, zG: 1.5),
        AccelerationSample(xG: 0, yG: 0, zG: 1),
      ],
      cardiovascularTrimp: 12,
    );

    expect(result.volumeKgReps, 800);
    expect(result.accelerationRmsG, closeTo(0.35355, 0.0001));
    expect(result.accelerationPeakG, closeTo(0.5, 0.0001));
    expect(result.muscularLoad, greaterThan(0));
    expect(result.combinedLoad, closeTo(12 + result.muscularLoad, 0.0001));
  });

  test('strength intensity drop-off compares recent sets with early sets', () {
    expect(
      analytics.fatigueDropoffPercent(
        baselineIntensities: [0.8, 1.0, 1.2, 0.7],
        currentIntensity: 0.6,
      ),
      closeTo(40, 0.001),
    );
    expect(
      analytics.fatigueDropoffPercent(
        baselineIntensities: const [],
        currentIntensity: 0.5,
      ),
      isNull,
    );
  });

  test('nap duration recommendation follows sleep-debt threshold', () {
    const optimizer = AfternoonNapOptimizer();
    final now = DateTime.utc(2026, 1, 1, 14);

    expect(
      optimizer.plan(now: now, sleepDebtMinutes: 120).recommendedMinutes,
      20,
    );
    final highDebt = optimizer.plan(now: now, sleepDebtMinutes: 240);
    expect(highDebt.recommendedMinutes, 90);
    expect(highDebt.wakeAt, now.add(const Duration(minutes: 90)));
  });
}
