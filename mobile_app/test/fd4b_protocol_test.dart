import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:whoop_companion/protocol/whoop_fd4b.dart';

File _historyCapture() {
  final candidates = [
    File('tests/fixtures/history_capture_synthetic.jsonl'),
    File('../tests/fixtures/history_capture_synthetic.jsonl'),
  ];
  return candidates.firstWhere(
    (file) => file.existsSync(),
    orElse: () => throw StateError(
        'Could not locate tests/fixtures/history_capture_synthetic.jsonl'),
  );
}

void main() {
  group('FD4B checksums and framing', () {
    test('matches standard CRC vectors', () {
      final bytes = '123456789'.codeUnits;
      expect(crc16Modbus(bytes), 0x4b37);
      expect(crc32(bytes), 0xcbf43926);
    });

    test('builds a checksummed command frame', () {
      final frame =
          Fd4bFrame.parse(buildFd4bCommand(commandToggleRealtimeHr, [1]));
      expect(frame.checksumsValid, isTrue);
      expect(frame.packetType, packetCommand);
      expect(frame.opcode, commandToggleRealtimeHr);
      expect(frame.payload.first, 1);
    });

    test('alarm and haptic commands use the requested opcodes and payloads',
        () {
      final alarmAt = DateTime.utc(2026, 12, 30, 7);
      final clockAt = DateTime.utc(2026, 12, 30, 6);
      final clock = Fd4bFrame.parse(buildSetClock(clockAt));
      final setAlarm = Fd4bFrame.parse(buildSetAlarmTime(alarmAt));
      final getAlarm = Fd4bFrame.parse(buildGetAlarmTime());
      final runAlarm = Fd4bFrame.parse(buildRunAlarm());
      final disable = Fd4bFrame.parse(buildDisableAlarm());
      final haptic = Fd4bFrame.parse(buildRunHapticPattern());
      final hapticFallback =
          Fd4bFrame.parse(buildRunHapticsPatternFallbackCommand(patternId: 3));

      expect(clock.checksumsValid, isTrue);
      expect(clock.opcode, 0x0a);
      expect(
        ByteData.sublistView(clock.payload).getUint32(0, Endian.little),
        clockAt.millisecondsSinceEpoch ~/ 1000,
      );
      expect(setAlarm.checksumsValid, isTrue);
      expect(setAlarm.opcode, 0x42);
      expect(
        setAlarm.payload[0],
        alarmSlotIndex,
      );
      expect(
        ByteData.sublistView(setAlarm.payload, 1, 5)
            .getUint32(0, Endian.little),
        alarmAt.millisecondsSinceEpoch ~/ 1000,
      );
      expect(setAlarm.payload[5], 0); // Alarm flags.
      expect(setAlarm.payload.length, 9); // Aligned command body + padding.
      expect(getAlarm.opcode, 0x43);
      expect(runAlarm.opcode, 0x44);
      expect(disable.checksumsValid, isTrue);
      expect(disable.opcode, 0x45);
      expect(disable.payload.first, alarmSlotIndex);
      expect(haptic.checksumsValid, isTrue);
      expect(haptic.opcode, 0x13);
      expect(haptic.payload.take(4), [1, 0, 0, 0]);
      expect(hapticFallback.opcode, 0x4f);
      expect(hapticFallback.payload.take(4), [3, 0, 0, 0]);
    });

    test('rejects invalid boundaries and trailing bytes', () {
      final valid = buildFd4bCommand(commandGetHelloHarvard);
      expect(() => Fd4bFrame.parse(valid.sublist(0, valid.length - 1)),
          throwsFormatException);
      expect(() => Fd4bFrame.parse([...valid, 0]), throwsFormatException);
      final wrongHeader = [...valid]..[0] = 0;
      expect(() => Fd4bFrame.parse(wrongHeader), throwsFormatException);
    });

    test('reassembles a frame split at arbitrary boundaries', () {
      final valid = buildFd4bCommand(commandSendHistoricalData);
      final parser = Fd4bReassembler();
      expect(parser.add(valid.sublist(0, 5)), isEmpty);
      final frames = parser.add(valid.sublist(5));
      expect(frames, hasLength(1));
      expect(Fd4bFrame.parse(frames.single).checksumsValid, isTrue);
    });

    test('checks header CRC before trusting the declared frame length', () {
      final valid = buildFd4bCommand(commandGetHelloHarvard);
      final badHeader = [...valid]
        ..[2] = 0x00
        ..[3] = 0x10;
      final parser = Fd4bReassembler();

      expect(parser.add([...badHeader, ...valid]), [valid]);
    });

    test('recognizes single- and double-tap gesture event identifiers', () {
      Fd4bFrame gesture(int eventId) => Fd4bFrame(
            raw: Uint8List(0),
            format: 1,
            roleA: 0,
            roleB: 0,
            packetType: packetEvent,
            sequence: 0,
            opcode: eventId & 0xff,
            payload: Uint8List.fromList([eventId >> 8]),
            crc16Valid: true,
            crc32Valid: true,
          );

      expect(isSingleTapEvent(gesture(eventSingleTap)), isTrue);
      expect(isDoubleTapEvent(gesture(eventDoubleTap)), isTrue);
      expect(isSingleTapEvent(gesture(eventDoubleTap)), isFalse);
    });
  });

  test('validates synthetic frames and parses historical records', () {
    final lines = _historyCapture().readAsLinesSync();
    var checkedFrames = 0;
    final records = <HistoricalRecord>[];
    var historyEnds = 0;
    for (final line in lines) {
      final notification = jsonDecode(line) as Map<String, dynamic>;
      for (final entry in notification['frames'] as List<dynamic>) {
        final captured = entry as Map<String, dynamic>;
        final raw = _decodeHex(captured['frame_hex'] as String);
        final frame = Fd4bFrame.parse(raw);
        expect(frame.crc16Valid, captured['crc16_ok']);
        expect(frame.crc32Valid, captured['crc32_ok']);
        expect(frame.checksumsValid, isTrue);
        expect(frame.packetType, captured['packet_type']);
        expect(frame.sequence, captured['sequence']);
        expect(frame.opcode, captured['opcode']);
        checkedFrames++;
        if (frame.packetType == packetHistoricalData) {
          records.add(decodeHistoricalRecord(frame));
        }
        if (frame.packetType == packetMetadata && frame.opcode == historyEnd) {
          expect(parseHistoryEnd(frame).endData, hasLength(8));
          historyEnds++;
        }
      }
    }
    expect(checkedFrames, 59);
    expect(records, hasLength(20));
    expect(records.first.recordIndex, 100000);
    expect(records.last.recordIndex, 100019);
    expect(records.first.timestampUtc.toIso8601String(),
        '2024-01-01T00:00:00.000Z');
    expect(records[1].rrIntervalsMs, [800, 810]);
    expect(records.first.heartRateBpm, 70);
    expect(records.first.skinTemperatureC!, closeTo(32, 0.001));
    expect(records.first.gravityG![0], closeTo(0.1, 0.00001));
    expect(records.first.gravityG![1], closeTo(0.2, 0.00001));
    expect(records.first.gravityG![2], closeTo(0.9, 0.00001));
    expect(records.every((record) => record.spo2Percent == 98), isTrue);
    expect(historyEnds, 5);
  });

  test('builds a trim acknowledgment from verified batch metadata', () {
    final lines = _historyCapture().readAsLinesSync();
    Fd4bFrame? end;
    for (final line in lines) {
      final row = jsonDecode(line) as Map<String, dynamic>;
      for (final captured in row['frames'] as List<dynamic>) {
        final item = captured as Map<String, dynamic>;
        if (item['packet_type'] == packetMetadata &&
            item['opcode'] == historyEnd) {
          end = Fd4bFrame.parse(_decodeHex(item['frame_hex'] as String));
          break;
        }
      }
      if (end != null) break;
    }
    final marker = parseHistoryEnd(end!);
    expect(marker.expectedRecordCount, 51);
    final ack = Fd4bFrame.parse(buildHistoricalDataResult(marker));
    expect(ack.checksumsValid, isTrue);
    expect(ack.packetType, packetCommand);
    expect(ack.opcode, commandHistoricalDataResult);
    expect(ack.payload.take(9).toList(), [1, ...marker.endData]);
  });
}

List<int> _decodeHex(String hex) {
  if (hex.length.isOdd) throw const FormatException('Odd-length hex data');
  return [
    for (var i = 0; i < hex.length; i += 2)
      int.parse(hex.substring(i, i + 2), radix: 16),
  ];
}
