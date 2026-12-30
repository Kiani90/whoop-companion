import 'package:flutter/services.dart';

import 'whoop_ble_service.dart';

class HeartRateBroadcaster {
  const HeartRateBroadcaster();

  static const _channel = MethodChannel('whoop_companion/hr_broadcaster');

  Future<void> start() => _channel.invokeMethod<void>('start');

  Future<void> stop() => _channel.invokeMethod<void>('stop');

  Future<void> publish(HeartRateSample sample) => _channel.invokeMethod<void>(
        'publish',
        {
          'measurement': encodeHeartRateMeasurement(
            sample.bpm,
            sample.rrIntervalsMs,
          ),
        },
      );
}

Uint8List encodeHeartRateMeasurement(int bpm, List<int> rrIntervalsMs) {
  if (bpm < 1 || bpm > 255) throw ArgumentError.value(bpm, 'bpm');
  if (rrIntervalsMs.any((value) => value < 300 || value > 2000)) {
    throw ArgumentError.value(rrIntervalsMs, 'rrIntervalsMs');
  }
  final bytes = <int>[0x10, bpm];
  for (final interval in rrIntervalsMs.take(8)) {
    final ticks = (interval * 1024 / 1000).round();
    bytes
      ..add(ticks & 0xff)
      ..add((ticks >> 8) & 0xff);
  }
  return Uint8List.fromList(bytes);
}
