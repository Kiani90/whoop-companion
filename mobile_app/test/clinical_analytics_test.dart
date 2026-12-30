import 'dart:math' as math;

import 'package:flutter_test/flutter_test.dart';
import 'package:whoop_companion/biometrics/clinical_analytics.dart';
import 'package:whoop_companion/integrations/strava_service.dart';

void main() {
  const analytics = ClinicalAnalytics();

  test('computes Poincare metrics and marks implausible intervals', () {
    final result = analytics.analyzeRrIntervals([
      1000,
      1010,
      1030,
      2100,
      1040,
      280,
      1042,
    ]);

    expect(result.acceptedIntervals, [1000, 1010, 1030, 1040, 1042]);
    expect(result.ectopicCandidates, 2);
    expect(result.sd1Ms, isNotNull);
    expect(result.sd2Ms, greaterThan(result.sd1Ms!));
    expect(result.rmssdMs, greaterThan(0));
    expect(result.poincarePoints, hasLength(4));
  });

  test('estimates LF/HF ratio from a long low-frequency modulation', () {
    final intervals = [
      for (var beat = 0; beat < 360; beat++)
        1000 + (35 * math.sin(2 * math.pi * 0.1 * beat)).round(),
    ];
    final result = analytics.analyzeRrIntervals(intervals);

    expect(result.lfPower, greaterThan(0));
    expect(result.hfPower, greaterThan(0));
    expect(result.lfHfRatio, greaterThan(1));
  });

  test('raw CSV preserves intervals and FIT export uses FIT framing', () {
    const intervals = [900, 910, 920];
    final csv = analytics.exportRawCsv(intervals);
    final fit = analytics.exportFit(
      DateTime.utc(2026, 1, 1),
      intervals,
    );

    expect(csv, contains('rr_interval_ms'));
    expect(csv, contains('910'));
    expect(String.fromCharCodes(fit.sublist(8, 12)), '.FIT');
    expect(fit.length, greaterThan(20));
    expect(
      () => FitFileBuilder.fromRrIntervals(
        startUtc: DateTime.utc(2026),
        rrIntervalsMs: [250],
      ),
      throwsArgumentError,
    );
  });

  test('EDF+ export has a valid fixed header and time-stamped RR annotations',
      () {
    final edf = analytics.exportEdf(
      DateTime.utc(2026, 1, 1),
      const [900, 1100, 1000],
    );
    final header = String.fromCharCodes(edf.sublist(0, 512));
    final annotationText = String.fromCharCodes([
      for (var index = 512; index + 1 < edf.length; index += 2) edf[index],
    ]);

    expect(edf.length, greaterThan(512));
    expect(header.substring(0, 8).trim(), '0');
    expect(header.substring(192, 236).trim(), 'EDF+C');
    expect(header.substring(236, 244).trim(), '3');
    expect(header.substring(256, 272).trim(), 'EDF Annotations');
    expect(annotationText, contains('RR=900'));
    expect(annotationText, contains('RR=1100'));
    expect(() => analytics.exportEdf(DateTime.utc(2026), [250]),
        throwsArgumentError);
  });

  test('cycle-phase physiology adjusts luteal HRV and RHR baselines', () {
    const tracker = CyclePhaseTracker();
    final start = DateTime.utc(2026, 1, 1);
    final metrics = [
      for (var day = 0; day < 3; day++)
        CycleDailyMetrics(
          date: start.add(Duration(days: day)),
          hrvMs: 60,
          restingHrBpm: 55,
          temperatureC: 36.5,
        ),
      for (var day = 13; day < 16; day++)
        CycleDailyMetrics(
          date: start.add(Duration(days: day)),
          hrvMs: 50,
          restingHrBpm: 58,
          temperatureC: 36.8,
        ),
    ];
    final result = tracker.analyze(
      date: start.add(const Duration(days: 15)),
      cycleStart: start,
      cycleLengthDays: 28,
      recentMetrics: metrics,
      baselineHrvMs: 60,
      baselineRestingHrBpm: 55,
    );

    expect(result.phase, CyclePhase.luteal);
    expect(result.cycleDay, 16);
    expect(result.physiologySupported, isTrue);
    expect(result.expectedHrvMs, 50);
    expect(result.expectedRestingHrBpm, 58);
  });
}
