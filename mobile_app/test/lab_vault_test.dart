import 'package:flutter_test/flutter_test.dart';
import 'package:whoop_companion/storage/lab_vault.dart';

void main() {
  test('daily RHR summary takes one minimum per date and ignores invalid rows',
      () {
    final samples = [
      {
        'sample_timestamp_ms':
            DateTime.utc(2026, 12, 1, 8).millisecondsSinceEpoch,
        'heart_rate_bpm': 62,
      },
      {
        'sample_timestamp_ms':
            DateTime.utc(2026, 12, 1, 12).millisecondsSinceEpoch,
        'heart_rate_bpm': 54,
      },
      {
        'hardware_timestamp_ms':
            DateTime.utc(2026, 12, 2, 8).millisecondsSinceEpoch,
        'heart_rate_bpm': 58,
      },
      {
        'sample_timestamp_ms':
            DateTime.utc(2026, 12, 2, 9).millisecondsSinceEpoch,
        'heart_rate_bpm': 0,
      },
      {'heart_rate_bpm': 50},
    ];

    expect(LabVault.dailyMinimumRhrSamples(samples), [54, 58]);
  });

  test('blood biomarker catalog includes requested markers and units', () {
    expect(
      BloodBiomarker.values.map((item) => item.label),
      containsAll([
        'Vitamin D',
        'Ferritin',
        'ApoB',
        'HbA1c',
        'Cortisol',
        'Magnesium',
      ]),
    );
    expect(BloodBiomarker.hba1c.unit, '%');
  });
}
