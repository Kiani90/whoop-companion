import 'package:flutter_test/flutter_test.dart';
import 'package:whoop_companion/biometrics/circadian_planner.dart';

void main() {
  const planner = CircadianPlanner();

  test('combines contiguous sleep epochs and splits overnight gaps', () {
    final start = DateTime(2026, 1, 5, 23);
    final windows = planner.windowsFromEpochs([
      SleepEpochRecord(start: start, duration: const Duration(hours: 2)),
      SleepEpochRecord(
        start: start.add(const Duration(hours: 2)),
        duration: const Duration(hours: 2),
      ),
      SleepEpochRecord(
        start: start.add(const Duration(days: 1, hours: 2)),
        duration: const Duration(hours: 4),
      ),
    ]);

    expect(windows, hasLength(2));
    expect(windows.first.duration, const Duration(hours: 4));
  });

  test('calculates social jet lag and destination-local recommendations', () {
    final windows = [
      for (final day in [5, 6, 7, 8, 9])
        SleepWindow(
          start: DateTime(2026, 1, day, 23),
          end: DateTime(2026, 1, day + 1, 7),
        ),
      for (final day in [10, 11])
        SleepWindow(
          start: DateTime(2026, 1, day, 1),
          end: DateTime(2026, 1, day, 9),
        ),
    ];
    final plan = planner.plan(
      now: DateTime.utc(2026, 1, 12, 12),
      recentSleep: windows,
      destinationUtcOffsetMinutes: 120,
    );

    expect(plan.averageMidpointMinute, isNotNull);
    expect(plan.socialJetLagMinutes, 80);
    expect(plan.morningLightAtUtc, isNotNull);
    expect(plan.caffeineCutoffAtUtc, isNotNull);
    expect(plan.morningLightAtUtc!.hour, 5);
  });

  test('does not invent a rhythm without valid sleep windows', () {
    final plan = planner.plan(
      now: DateTime.utc(2026, 1, 1),
      recentSleep: const [],
      destinationUtcOffsetMinutes: 0,
    );

    expect(plan.averageMidpointMinute, isNull);
    expect(plan.socialJetLagMinutes, isNull);
    expect(plan.morningLightAtUtc, isNull);
    expect(plan.caffeineCutoffAtUtc, isNull);
  });
}
