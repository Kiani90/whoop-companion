import 'package:flutter_test/flutter_test.dart';
import 'package:whoop_companion/ble/hr_broadcaster.dart';

void main() {
  test('encodes Heart Rate Measurement with 1/1024-second R-R values', () {
    final value = encodeHeartRateMeasurement(72, [1000, 750]);

    expect(value, [0x10, 72, 0x00, 0x04, 0x00, 0x03]);
  });

  test('limits notifications to the standard 20-byte ATT payload', () {
    final value = encodeHeartRateMeasurement(120, List.filled(20, 1000));

    expect(value.length, 18);
  });

  test('rejects invalid heart rate and R-R values', () {
    expect(() => encodeHeartRateMeasurement(0, []), throwsArgumentError);
    expect(() => encodeHeartRateMeasurement(70, [250]), throwsArgumentError);
  });
}
