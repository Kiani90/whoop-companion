import 'package:flutter_test/flutter_test.dart';
import 'package:whoop_companion/ble/biofeedback_service.dart';

void main() {
  test('high-stress reminder waits for threshold duration and pulses once',
      () async {
    var pulses = 0;
    final service = BiofeedbackService(
      sendHapticPulse: () async {
        pulses++;
      },
    )..settings = const BiofeedbackSettings(
        highStressNudgesEnabled: true,
        stressThreshold: 70,
        stressDuration: Duration(minutes: 2),
      );
    final now = DateTime.utc(2026, 12, 1);

    await service.evaluateStress(85, at: now);
    await service.evaluateStress(90, at: now.add(const Duration(minutes: 1)));
    expect(pulses, 0);
    await service.evaluateStress(90, at: now.add(const Duration(minutes: 2)));
    await service.evaluateStress(90, at: now.add(const Duration(minutes: 3)));
    expect(pulses, 1);
    await service.dispose();
  });

  test('sedentary detector requires a continuous low-variance window',
      () async {
    var pulses = 0;
    final service = BiofeedbackService(
      sendHapticPulse: () async {
        pulses++;
      },
    )..settings = const BiofeedbackSettings(
        sedentaryNudgesEnabled: true,
        sedentaryMinutes: 60,
      );
    final now = DateTime.utc(2026, 12, 1, 14);
    final observations = [
      for (var minute = 0; minute <= 60; minute++)
        MovementObservation(
          now.subtract(Duration(minutes: 60 - minute)),
          0.001,
        ),
    ];

    await service.evaluateMovement(observations, now: now);
    await service.evaluateMovement(observations, now: now);
    expect(pulses, 1);

    await service.evaluateMovement([
      ...observations,
      MovementObservation(now, 0.2),
    ], now: now);
    expect(pulses, 1);
    await service.dispose();
  });

  test('R-R stress estimate requires enough valid intervals', () {
    final service = BiofeedbackService(sendHapticPulse: () async {});

    expect(service.rrStressScore([800, 810, 790]), isNull);
    expect(
      service.rrStressScore(List.filled(12, 500)),
      greaterThan(50),
    );
  });

  test('breathing session emits inhale state and synchronized pulse', () async {
    var pulses = 0;
    final service = BiofeedbackService(
      sendHapticPulse: () async {
        pulses++;
      },
    );
    final states = <BiofeedbackState>[];
    final subscription = service.states.listen(states.add);

    await service.startBreathing();
    await Future<void>.delayed(Duration.zero);
    expect(states.last.phase, BreathPhase.inhale);
    expect(pulses, 1);
    service.stopBreathing();
    await Future<void>.delayed(Duration.zero);
    expect(states.last.phase, BreathPhase.stopped);
    await subscription.cancel();
    await service.dispose();
  });
}
