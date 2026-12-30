import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:whoop_companion/ble/whoop_ble_service.dart';
import 'package:whoop_companion/protocol/whoop_fd4b.dart';

Fd4bFrame _response(List<int> payload) => Fd4bFrame(
      raw: Uint8List.fromList([0xaa, 0x01]),
      format: 1,
      roleA: 0,
      roleB: 0,
      packetType: packetCommandResponse,
      sequence: 4,
      opcode: commandRunHapticsPattern,
      payload: Uint8List.fromList(payload),
      crc16Valid: true,
      crc32Valid: true,
    );

void main() {
  test('strap alarm taps are accepted only in the first ten ringing minutes',
      () {
    final ringStartedAt = DateTime.utc(2026, 12, 30, 12);

    expect(
      isAlarmTapWithinRingWindow(
        alarmArmed: true,
        ringStartedAt: ringStartedAt,
        tappedAt: ringStartedAt.subtract(const Duration(seconds: 1)),
      ),
      isFalse,
    );
    expect(
      isAlarmTapWithinRingWindow(
        alarmArmed: true,
        ringStartedAt: ringStartedAt,
        tappedAt: ringStartedAt.add(const Duration(minutes: 10)),
      ),
      isTrue,
    );
    expect(
      isAlarmTapWithinRingWindow(
        alarmArmed: true,
        ringStartedAt: ringStartedAt,
        tappedAt: ringStartedAt.add(const Duration(minutes: 10, seconds: 1)),
      ),
      isFalse,
    );
  });

  test('strap alarm taps also use the scheduled time and require an armed alarm',
      () {
    final scheduledAt = DateTime.utc(2026, 12, 30, 12);
    final ringStartedAt = scheduledAt.add(const Duration(minutes: 12));

    expect(
      isAlarmTapWithinRingWindow(
        alarmArmed: true,
        scheduledAt: scheduledAt,
        tappedAt: scheduledAt.add(const Duration(minutes: 9)),
      ),
      isTrue,
    );
    expect(
      isAlarmTapWithinRingWindow(
        alarmArmed: true,
        scheduledAt: scheduledAt,
        tappedAt: scheduledAt.add(const Duration(minutes: 10, seconds: 1)),
      ),
      isFalse,
    );
    expect(
      isAlarmTapWithinRingWindow(
        alarmArmed: true,
        ringStartedAt: ringStartedAt,
        scheduledAt: scheduledAt,
        tappedAt: ringStartedAt.add(const Duration(minutes: 9)),
      ),
      isTrue,
    );
    expect(
      isAlarmTapWithinRingWindow(
        alarmArmed: false,
        ringStartedAt: ringStartedAt,
        scheduledAt: scheduledAt,
        tappedAt: ringStartedAt.add(const Duration(minutes: 1)),
      ),
      isFalse,
    );
  });

  test('FD4B command response status 0x01 is an ACK', () {
    final response = Fd4bCommandResponse.fromFrame(_response([0x01]));

    expect(response.acknowledged, isTrue);
    expect(response.opcode, commandRunHapticsPattern);
    expect(response.status, 0x01);
    expect(response.rawHex, 'aa 01');
  });

  test('any other or missing response status is a NACK', () {
    expect(
      Fd4bCommandResponse.fromFrame(_response([0x00])).acknowledged,
      isFalse,
    );
    expect(
      Fd4bCommandResponse.fromFrame(_response([])).acknowledged,
      isFalse,
    );
  });

  test('rejects non-response packet types', () {
    final command = Fd4bFrame(
      raw: Uint8List(0),
      format: 1,
      roleA: 0,
      roleB: 0,
      packetType: packetCommand,
      sequence: 4,
      opcode: commandRunHapticsPattern,
      payload: Uint8List(0),
      crc16Valid: true,
      crc32Valid: true,
    );

    expect(
      () => Fd4bCommandResponse.fromFrame(command),
      throwsArgumentError,
    );
  });
}
