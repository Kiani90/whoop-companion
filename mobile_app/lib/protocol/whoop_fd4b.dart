import 'dart:typed_data';

const fd4bServiceUuid = 'fd4b0001-cce1-4033-93ce-002d5875f58a';
const fd4bWriteUuid = 'fd4b0002-cce1-4033-93ce-002d5875f58a';
const fd4bCommandResponseUuid = 'fd4b0003-cce1-4033-93ce-002d5875f58a';
const fd4bEventUuid = 'fd4b0004-cce1-4033-93ce-002d5875f58a';
const fd4bDataUuid = 'fd4b0005-cce1-4033-93ce-002d5875f58a';

const packetCommand = 35;
const packetCommandResponse = 36;
const packetHistoricalData = 47;
const packetEvent = 48;
const packetMetadata = 49;
const commandLinkValid = 1;
const commandToggleRealtimeHr = 3;
const commandSetClock = 10;
const commandSetAlarmTime = 66;
const commandGetAlarmTime = 67;
const commandRunAlarm = 68;
const commandDisableAlarm = 69;
const commandRunHapticsPattern = 0x13;
const commandRunHapticsPatternFallback = 0x4f;
const alarmSlotIndex = 1;
const commandSendHistoricalData = 22;
const commandHistoricalDataResult = 23;
const commandGetHelloHarvard = 35;
const historyStart = 1;
const historyEnd = 2;
const historyComplete = 3;
const eventSingleTap = 13;
const eventDoubleTap = 14;

int crc16Modbus(List<int> bytes, {int initial = 0xffff}) {
  var crc = initial & 0xffff;
  for (final byte in bytes) {
    crc ^= byte & 0xff;
    for (var bit = 0; bit < 8; bit++) {
      crc = (crc & 1) != 0 ? (crc >> 1) ^ 0xa001 : crc >> 1;
    }
  }
  return crc & 0xffff;
}

int crc32(List<int> bytes) {
  var crc = 0xffffffff;
  for (final byte in bytes) {
    crc ^= byte & 0xff;
    for (var bit = 0; bit < 8; bit++) {
      crc = (crc & 1) != 0 ? (crc >> 1) ^ 0xedb88320 : crc >> 1;
    }
  }
  return (crc ^ 0xffffffff) & 0xffffffff;
}

class Fd4bFrame {
  const Fd4bFrame({
    required this.raw,
    required this.format,
    required this.roleA,
    required this.roleB,
    required this.packetType,
    required this.sequence,
    required this.opcode,
    required this.payload,
    required this.crc16Valid,
    required this.crc32Valid,
  });

  final Uint8List raw;
  final int format;
  final int roleA;
  final int roleB;
  final int packetType;
  final int sequence;
  final int opcode;
  final Uint8List payload;
  final bool crc16Valid;
  final bool crc32Valid;
  bool get checksumsValid => crc16Valid && crc32Valid;
  Uint8List get inner =>
      Uint8List.fromList([packetType, sequence, opcode, ...payload]);

  int? get eventId => packetType == packetEvent && payload.isNotEmpty
      ? opcode | (payload.first << 8)
      : null;

  static Fd4bFrame parse(List<int> input) {
    final raw = Uint8List.fromList(input);
    if (raw.length < 16 || raw[0] != 0xaa || raw[1] != 1) {
      throw const FormatException('Not a complete WHOOP 5.0 FD4B frame');
    }
    final data = ByteData.sublistView(raw);
    final declared = data.getUint16(2, Endian.little);
    if (declared < 8 || declared > 16384 || raw.length != declared + 8) {
      throw const FormatException('Invalid FD4B frame length');
    }
    final innerEnd = raw.length - 4;
    final inner = raw.sublist(8, innerEnd);
    if (inner.length < 4 || inner.length % 4 != 0) {
      throw const FormatException('FD4B payload is not four-byte aligned');
    }
    final expectedCrc16 = data.getUint16(6, Endian.little);
    final expectedCrc32 = data.getUint32(innerEnd, Endian.little);
    return Fd4bFrame(
      raw: raw,
      format: raw[1],
      roleA: raw[4],
      roleB: raw[5],
      packetType: inner[0],
      sequence: inner[1],
      opcode: inner[2],
      payload: Uint8List.fromList(inner.sublist(3)),
      crc16Valid: crc16Modbus(raw.sublist(0, 6)) == expectedCrc16,
      crc32Valid: crc32(inner) == expectedCrc32,
    );
  }
}

class Fd4bReassembler {
  final List<int> _buffer = [];
  bool get hasPendingData => _buffer.isNotEmpty;

  List<Uint8List> add(List<int> chunk) {
    _buffer.addAll(chunk);
    final frames = <Uint8List>[];
    while (_buffer.isNotEmpty) {
      final start = _buffer.indexOf(0xaa);
      if (start < 0) {
        _buffer.clear();
        break;
      }
      if (start > 0) _buffer.removeRange(0, start);
      if (_buffer.length < 8) break;
      final expectedHeaderCrc = _buffer[6] | (_buffer[7] << 8);
      if (crc16Modbus(_buffer.sublist(0, 6)) != expectedHeaderCrc) {
        _buffer.removeAt(0);
        continue;
      }
      final length = _buffer[2] | (_buffer[3] << 8);
      if (length < 8 || length > 16384) {
        _buffer.removeAt(0);
        continue;
      }
      final total = length + 8;
      if (_buffer.length < total) break;
      frames.add(Uint8List.fromList(_buffer.take(total).toList()));
      _buffer.removeRange(0, total);
    }
    return frames;
  }
}

Uint8List buildFd4bCommand(int opcode, [List<int> payload = const []]) {
  if (opcode < 0 || opcode > 255) throw RangeError.range(opcode, 0, 255);
  if (payload.any((byte) => byte < 0 || byte > 255)) {
    throw ArgumentError.value(
        payload, 'payload', 'Every payload element must fit in one byte');
  }
  final inner = <int>[
    packetCommand,
    _commandSequence++ & 0xff,
    opcode,
    ...payload
  ];
  while (inner.length % 4 != 0) {
    inner.add(0);
  }
  final declared = inner.length + 4;
  if (declared > 16384) {
    throw ArgumentError.value(
        payload.length, 'payload', 'Command frame exceeds 16 KiB');
  }
  final header = <int>[0xaa, 1, declared & 0xff, declared >> 8, 0, 1];
  final headerCrc = crc16Modbus(header);
  final bodyCrc = crc32(inner);
  return Uint8List.fromList([
    ...header,
    headerCrc & 0xff,
    headerCrc >> 8,
    ...inner,
    bodyCrc & 0xff,
    (bodyCrc >> 8) & 0xff,
    (bodyCrc >> 16) & 0xff,
    (bodyCrc >> 24) & 0xff,
  ]);
}

int _commandSequence = 0;

class HistoricalRecord {
  const HistoricalRecord({
    required this.version,
    required this.recordIndex,
    required this.unixSeconds,
    required this.subsecondRaw,
    required this.validityFlag,
    required this.heartRateBpm,
    required this.rrIntervalsMs,
    required this.dynamicAccelerationG,
    required this.gravityG,
    required this.skinTemperatureRaw,
    required this.skinTemperatureC,
    required this.spo2Raw,
    required this.spo2Percent,
    required this.rawInner,
    required this.rawFrame,
  });
  final int version, recordIndex, unixSeconds, subsecondRaw, validityFlag;
  final int? heartRateBpm;
  final List<int> rrIntervalsMs;
  final double? dynamicAccelerationG;
  final List<double>? gravityG;
  final int? skinTemperatureRaw, spo2Raw, spo2Percent;
  final double? skinTemperatureC;
  final Uint8List rawInner;
  final Uint8List rawFrame;
  DateTime get timestampUtc =>
      DateTime.fromMillisecondsSinceEpoch(unixSeconds * 1000, isUtc: true);
}

HistoricalRecord decodeHistoricalRecord(Fd4bFrame frame) {
  if (!frame.checksumsValid || frame.packetType != packetHistoricalData) {
    throw const FormatException(
        'Historical frame has invalid checksums or packet type');
  }
  final b = frame.inner;
  if (frame.sequence != 18 || b.length < 75) {
    throw const FormatException(
        'Unsupported or truncated historical v18 record');
  }
  final rrCount = b[15];
  if (rrCount > 8 || 16 + rrCount * 2 > b.length) {
    throw const FormatException('Invalid historical R-R interval count');
  }
  final bytes = ByteData.sublistView(b);
  double finiteFloat(int offset) {
    final value = bytes.getFloat32(offset, Endian.little);
    return value.isFinite ? value : double.nan;
  }

  final x = finiteFloat(37), y = finiteFloat(41), z = finiteFloat(45);
  final tempRaw = bytes.getUint16(65, Endian.little);
  final spo2Raw = b[74];
  return HistoricalRecord(
    version: frame.sequence,
    recordIndex: bytes.getUint32(3, Endian.little),
    unixSeconds: bytes.getUint32(7, Endian.little),
    subsecondRaw: bytes.getUint16(11, Endian.little),
    validityFlag: b[13],
    heartRateBpm: b[14] == 0 ? null : b[14],
    rrIntervalsMs: List.generate(
      rrCount,
      (i) => bytes.getUint16(16 + i * 2, Endian.little),
      growable: false,
    ),
    dynamicAccelerationG: finiteFloat(33).isFinite ? finiteFloat(33) : null,
    gravityG: [x, y, z].every((v) => v.isFinite) ? [x, y, z] : null,
    skinTemperatureRaw: tempRaw,
    skinTemperatureC: tempRaw >= 500 && tempRaw <= 4500 ? tempRaw / 100 : null,
    spo2Raw: spo2Raw,
    spo2Percent: spo2Raw >= 70 && spo2Raw <= 100 ? spo2Raw : null,
    rawInner: b,
    rawFrame: frame.raw,
  );
}

class HistoryEndMarker {
  const HistoryEndMarker(this.expectedRecordCount, this.endData);
  final int expectedRecordCount;
  final Uint8List endData;
}

HistoryEndMarker parseHistoryEnd(Fd4bFrame frame) {
  if (!frame.checksumsValid ||
      frame.packetType != packetMetadata ||
      frame.opcode != historyEnd ||
      frame.inner.length < 21) {
    throw const FormatException('Invalid HISTORY_END marker');
  }
  final b = frame.inner;
  return HistoryEndMarker(
    ByteData.sublistView(b).getUint32(9, Endian.little),
    Uint8List.fromList(b.sublist(13, 21)),
  );
}

Uint8List buildHistoricalDataResult(HistoryEndMarker marker) =>
    marker.endData.length == 8
        ? buildFd4bCommand(commandHistoricalDataResult, [1, ...marker.endData])
        : throw ArgumentError(
            'HISTORY_END acknowledgment requires exactly 8 bytes');

Uint8List buildToggleRealtimeHr(bool enabled) =>
    buildFd4bCommand(commandToggleRealtimeHr, [enabled ? 1 : 0]);

Uint8List buildSetClock(DateTime whenUtc) {
  final payload = ByteData(4)
    ..setUint32(
      0,
      whenUtc.toUtc().millisecondsSinceEpoch ~/ 1000,
      Endian.little,
    );
  return buildFd4bCommand(commandSetClock, payload.buffer.asUint8List());
}

Uint8List buildGetAlarmTime() => buildFd4bCommand(commandGetAlarmTime);

Uint8List buildGetHelloHarvard() =>
    buildFd4bCommand(commandGetHelloHarvard, [0]);
Uint8List buildSendHistoricalData() =>
    buildFd4bCommand(commandSendHistoricalData, [0]);

Uint8List buildSetAlarmTime(DateTime whenUtc) {
  final timestamp = ByteData(4)
    ..setUint32(
      0,
      whenUtc.toUtc().millisecondsSinceEpoch ~/ 1000,
      Endian.little,
    );
  return buildFd4bCommand(commandSetAlarmTime, [
    alarmSlotIndex,
    ...timestamp.buffer.asUint8List(),
    0,
  ]);
}

Uint8List buildDisableAlarm() =>
    buildFd4bCommand(commandDisableAlarm, [alarmSlotIndex]);

Uint8List buildRunHapticsPatternCommand({int patternId = 1}) =>
    buildFd4bCommand(commandRunHapticsPattern, [patternId, 0, 0, 0]);

Uint8List buildRunHapticsPatternFallbackCommand({int patternId = 1}) =>
    buildFd4bCommand(commandRunHapticsPatternFallback, [patternId, 0, 0, 0]);

Uint8List buildRunHapticPattern({int patternId = 1}) =>
    buildRunHapticsPatternCommand(patternId: patternId);

Uint8List buildRunAlarm() => buildFd4bCommand(commandRunAlarm);

bool isDoubleTapEvent(Fd4bFrame frame) =>
    frame.checksumsValid && frame.eventId == eventDoubleTap;

bool isSingleTapEvent(Fd4bFrame frame) =>
    frame.checksumsValid && frame.eventId == eventSingleTap;
