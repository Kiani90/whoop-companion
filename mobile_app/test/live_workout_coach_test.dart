import 'package:flutter_test/flutter_test.dart';
import 'package:whoop_companion/ui/live_workout_coach.dart';

void main() {
  const coach = LiveWorkoutCoach();

  test('rejects stationary GPS jitter and inaccurate fixes', () {
    expect(
      coach.acceptGpsUpdate(
        accuracyMeters: 15,
        speedMetersPerSecond: 0.2,
        segmentMeters: 11,
      ),
      isFalse,
    );
    expect(
      coach.acceptGpsUpdate(
        accuracyMeters: 20.1,
        speedMetersPerSecond: 3,
        segmentMeters: 30,
      ),
      isFalse,
    );
    expect(
      coach.acceptGpsUpdate(
        accuracyMeters: 10,
        speedMetersPerSecond: 0.2,
        segmentMeters: 30,
      ),
      isTrue,
    );
  });

  test('rejects small position noise and GPS jumps', () {
    for (final delta in [0.0, 7.99, 100.01, 180.0]) {
      expect(
        coach.acceptGpsUpdate(
          accuracyMeters: 5,
          speedMetersPerSecond: 2,
          segmentMeters: delta,
        ),
        isFalse,
        reason: '$delta meters must be filtered',
      );
    }
    expect(
      coach.acceptGpsUpdate(
        accuracyMeters: 5,
        speedMetersPerSecond: 2,
        segmentMeters: 8,
      ),
      isTrue,
    );
  });

  test('requires a moving first fix before anchoring a route', () {
    expect(
      coach.acceptGpsUpdate(
        accuracyMeters: 4,
        speedMetersPerSecond: 0,
      ),
      isFalse,
    );
    expect(
      coach.acceptGpsUpdate(
        accuracyMeters: 4,
        speedMetersPerSecond: 0.8,
      ),
      isTrue,
    );
  });
}
