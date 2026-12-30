import 'dart:math' as math;
import 'dart:typed_data';

import 'package:csv/csv.dart';

import '../integrations/strava_service.dart';

class HrvExplorerResult {
  const HrvExplorerResult({
    required this.acceptedIntervals,
    required this.ectopicCandidates,
    required this.meanRrMs,
    required this.sdnnMs,
    required this.rmssdMs,
    required this.sd1Ms,
    required this.sd2Ms,
    required this.lfPower,
    required this.hfPower,
    required this.lfHfRatio,
    required this.poincarePoints,
  });

  final List<int> acceptedIntervals;
  final int ectopicCandidates;
  final double? meanRrMs;
  final double? sdnnMs;
  final double? rmssdMs;
  final double? sd1Ms;
  final double? sd2Ms;
  final double? lfPower;
  final double? hfPower;
  final double? lfHfRatio;
  final List<(double, double)> poincarePoints;
}

class ClinicalAnalytics {
  const ClinicalAnalytics();

  HrvExplorerResult analyzeRrIntervals(List<int> intervalsMs) {
    final accepted = <int>[];
    var ectopicCandidates = 0;
    for (final interval in intervalsMs) {
      if (interval < 300 || interval > 2000) {
        ectopicCandidates++;
        continue;
      }
      if (accepted.isNotEmpty &&
          (interval - accepted.last).abs() / accepted.last > 0.20) {
        ectopicCandidates++;
        continue;
      }
      accepted.add(interval);
    }
    if (accepted.length < 2) {
      return HrvExplorerResult(
        acceptedIntervals: accepted,
        ectopicCandidates: ectopicCandidates,
        meanRrMs: accepted.isEmpty ? null : accepted.single.toDouble(),
        sdnnMs: null,
        rmssdMs: null,
        sd1Ms: null,
        sd2Ms: null,
        lfPower: null,
        hfPower: null,
        lfHfRatio: null,
        poincarePoints: const [],
      );
    }
    final mean = accepted.reduce((a, b) => a + b) / accepted.length;
    final variance = accepted
            .map((value) => math.pow(value - mean, 2).toDouble())
            .reduce((a, b) => a + b) /
        (accepted.length - 1);
    final differences = [
      for (var i = 1; i < accepted.length; i++) accepted[i] - accepted[i - 1],
    ];
    final differenceMean =
        differences.reduce((a, b) => a + b) / differences.length;
    final differenceVariance = differences.length < 2
        ? null
        : differences
                .map((value) => math.pow(value - differenceMean, 2).toDouble())
                .reduce((a, b) => a + b) /
            (differences.length - 1);
    final rmssd = math.sqrt(
        differences.map((value) => value * value).reduce((a, b) => a + b) /
            differences.length);
    final sdnn = math.sqrt(variance);
    final sd1 =
        differenceVariance == null ? null : math.sqrt(differenceVariance / 2);
    final sd2 =
        sd1 == null ? null : math.sqrt(math.max(0, 2 * variance - sd1 * sd1));
    final frequencies = _frequencyPowers(accepted);
    final lf = frequencies?.lf;
    final hf = frequencies?.hf;
    return HrvExplorerResult(
      acceptedIntervals: List.unmodifiable(accepted),
      ectopicCandidates: ectopicCandidates,
      meanRrMs: mean,
      sdnnMs: sdnn,
      rmssdMs: rmssd,
      sd1Ms: sd1,
      sd2Ms: sd2,
      lfPower: lf,
      hfPower: hf,
      lfHfRatio: hf == null || hf <= 0 ? null : lf! / hf,
      poincarePoints: List.unmodifiable([
        for (var i = 0; i + 1 < accepted.length; i++)
          (accepted[i].toDouble(), accepted[i + 1].toDouble()),
      ]),
    );
  }

  _BandPowers? _frequencyPowers(List<int> intervalsMs) {
    final times = <double>[];
    var elapsed = 0.0;
    for (final interval in intervalsMs) {
      elapsed += interval / 1000;
      times.add(elapsed);
    }
    if (times.length < 60 || times.last - times.first < 120) return null;
    final mean = intervalsMs.reduce((a, b) => a + b) / intervalsMs.length;
    final values = intervalsMs.map((value) => value - mean).toList();
    var lf = 0.0;
    var hf = 0.0;
    const frequencyStep = 0.005;
    for (var frequency = 0.04; frequency <= 0.4; frequency += frequencyStep) {
      final omega = 2 * math.pi * frequency;
      var cosineTwice = 0.0;
      var sineTwice = 0.0;
      for (final time in times) {
        cosineTwice += math.cos(2 * omega * time);
        sineTwice += math.sin(2 * omega * time);
      }
      final tau = math.atan2(sineTwice, cosineTwice) / (2 * omega);
      var projectedCosine = 0.0;
      var projectedSine = 0.0;
      var cosinePower = 0.0;
      var sinePower = 0.0;
      for (var i = 0; i < times.length; i++) {
        final angle = omega * (times[i] - tau);
        final cosine = math.cos(angle);
        final sine = math.sin(angle);
        projectedCosine += values[i] * cosine;
        projectedSine += values[i] * sine;
        cosinePower += cosine * cosine;
        sinePower += sine * sine;
      }
      final power = 0.5 *
          (projectedCosine * projectedCosine / math.max(cosinePower, 1e-12) +
              projectedSine * projectedSine / math.max(sinePower, 1e-12));
      if (frequency < 0.15) {
        lf += power * frequencyStep;
      } else {
        hf += power * frequencyStep;
      }
    }
    return _BandPowers(lf, hf);
  }

  String exportRawCsv(List<int> intervalsMs) {
    var previousAccepted = <int>[];
    final rows = <List<Object?>>[
      ['beat', 'elapsed_seconds', 'rr_interval_ms', 'ectopic_candidate'],
    ];
    var elapsed = 0.0;
    for (var index = 0; index < intervalsMs.length; index++) {
      final interval = intervalsMs[index];
      final candidate = interval < 300 ||
          interval > 2000 ||
          (previousAccepted.isNotEmpty &&
              (interval - previousAccepted.last).abs() / previousAccepted.last >
                  0.20);
      rows.add([index + 1, elapsed.toStringAsFixed(3), interval, candidate]);
      elapsed += interval / 1000;
      if (!candidate) previousAccepted.add(interval);
    }
    return const ListToCsvConverter().convert(rows);
  }

  Uint8List exportFit(DateTime startUtc, List<int> intervalsMs) =>
      FitFileBuilder.fromRrIntervals(
        startUtc: startUtc,
        rrIntervalsMs: intervalsMs,
      );

  Uint8List exportEdf(DateTime startUtc, List<int> intervalsMs) {
    if (intervalsMs.isEmpty ||
        intervalsMs.any((interval) => interval < 300 || interval > 2000)) {
      throw ArgumentError.value(intervalsMs, 'intervalsMs');
    }

    var elapsedSeconds = 0.0;
    final eventsByRecord = <int, StringBuffer>{};
    for (final interval in intervalsMs) {
      elapsedSeconds += interval / 1000;
      final recordIndex = (elapsedSeconds - 1e-9).floor();
      final buffer = eventsByRecord.putIfAbsent(recordIndex, StringBuffer.new);
      buffer
        ..write('+${elapsedSeconds.toStringAsFixed(3)}')
        ..write('\x14RR=$interval\x14\x00');
    }
    final recordCount = eventsByRecord.keys.isEmpty
        ? 1
        : eventsByRecord.keys.reduce(
              (first, second) => first > second ? first : second,
            ) +
            1;
    final annotationRecords = List<String>.generate(
      recordCount,
      (index) => eventsByRecord[index]?.toString() ?? '',
    );
    final samplesPerRecord = math.max(
      64,
      annotationRecords.fold<int>(0, (maxLength, record) {
        return math.max(maxLength, record.length);
      }),
    );
    final start = startUtc.toUtc();
    final header = <String>[
      _edfField('0', 8),
      _edfField('X X X X', 80),
      _edfField('Startdate ${_edfDate(start)} ${_edfTime(start)}', 80),
      _edfField(_edfDate(start), 8),
      _edfField(_edfTime(start), 8),
      _edfField('512', 8),
      _edfField('EDF+C', 44),
      _edfField('$recordCount', 8),
      _edfField('1', 8),
      _edfField('1', 4),
      _edfField('EDF Annotations', 16),
      _edfField('', 80),
      _edfField('', 8),
      _edfField('', 8),
      _edfField('', 8),
      _edfField('', 8),
      _edfField('', 8),
      _edfField('', 80),
      _edfField('$samplesPerRecord', 8),
      _edfField('', 32),
    ].join();
    final headerBytes = Uint8List.fromList(header.codeUnits);
    if (headerBytes.length != 512) {
      throw StateError('Generated EDF header has an invalid length');
    }
    final output = BytesBuilder(copy: false)..add(headerBytes);
    for (final record in annotationRecords) {
      final bytes = Uint8List(samplesPerRecord * 2);
      final view = ByteData.sublistView(bytes);
      for (var index = 0; index < record.length; index++) {
        view.setUint16(index * 2, record.codeUnitAt(index), Endian.little);
      }
      output.add(bytes);
    }
    return output.takeBytes();
  }

  String _edfField(String value, int width) {
    if (value.length > width || value.codeUnits.any((unit) => unit > 0x7f)) {
      throw ArgumentError.value(value, 'value', 'EDF field does not fit');
    }
    return value.padRight(width);
  }

  String _edfDate(DateTime value) => '${value.day.toString().padLeft(2, '0')}.'
      '${value.month.toString().padLeft(2, '0')}.'
      '${(value.year % 100).toString().padLeft(2, '0')}';

  String _edfTime(DateTime value) => '${value.hour.toString().padLeft(2, '0')}.'
      '${value.minute.toString().padLeft(2, '0')}.'
      '${value.second.toString().padLeft(2, '0')}';
}

class _BandPowers {
  const _BandPowers(this.lf, this.hf);
  final double lf;
  final double hf;
}

enum CyclePhase { follicular, luteal }

class CycleDailyMetrics {
  const CycleDailyMetrics({
    required this.date,
    required this.hrvMs,
    required this.restingHrBpm,
    required this.temperatureC,
  });

  final DateTime date;
  final double? hrvMs;
  final double? restingHrBpm;
  final double? temperatureC;
}

class CyclePhaseAnalysis {
  const CyclePhaseAnalysis({
    required this.phase,
    required this.cycleDay,
    required this.expectedHrvMs,
    required this.expectedRestingHrBpm,
    required this.physiologySupported,
  });

  final CyclePhase phase;
  final int cycleDay;
  final double expectedHrvMs;
  final double expectedRestingHrBpm;
  final bool physiologySupported;
}

class CyclePhaseTracker {
  const CyclePhaseTracker();

  CyclePhaseAnalysis analyze({
    required DateTime date,
    required DateTime cycleStart,
    required int cycleLengthDays,
    required List<CycleDailyMetrics> recentMetrics,
    required double baselineHrvMs,
    required double baselineRestingHrBpm,
  }) {
    if (cycleLengthDays < 21 || cycleLengthDays > 35) {
      throw ArgumentError.value(cycleLengthDays, 'cycleLengthDays');
    }
    if (!baselineHrvMs.isFinite ||
        baselineHrvMs <= 0 ||
        !baselineRestingHrBpm.isFinite ||
        baselineRestingHrBpm <= 0) {
      throw ArgumentError('Recovery baselines must be positive finite values');
    }
    final daysSinceStart =
        _dateOnly(date).difference(_dateOnly(cycleStart)).inDays;
    if (daysSinceStart < 0) {
      throw ArgumentError('Cycle start cannot be after the selected date');
    }
    final cycleDay = daysSinceStart % cycleLengthDays + 1;
    final currentCycleStart = _dateOnly(cycleStart).add(
        Duration(days: (daysSinceStart ~/ cycleLengthDays) * cycleLengthDays));
    final calendarPhase = cycleDay > cycleLengthDays ~/ 2
        ? CyclePhase.luteal
        : CyclePhase.follicular;
    final sorted = [...recentMetrics]..sort((a, b) => a.date.compareTo(b.date));
    final follicular = sorted.where((metric) {
      final day = _dateOnly(metric.date).difference(currentCycleStart).inDays;
      return day >= 0 && day < cycleLengthDays ~/ 2 && day <= cycleDay;
    });
    final latest = sorted
        .where((metric) =>
            _dateOnly(metric.date)
                .isAfter(_dateOnly(date).subtract(const Duration(days: 4))) &&
            !_dateOnly(metric.date).isAfter(_dateOnly(date)))
        .toList();
    final reference = follicular.toList();
    final hrvReference = _median(
        reference.map((item) => item.hrvMs).whereType<double>().toList());
    final rhrReference = _median(reference
        .map((item) => item.restingHrBpm)
        .whereType<double>()
        .toList());
    final tempReference = _median(reference
        .map((item) => item.temperatureC)
        .whereType<double>()
        .toList());
    final hrvRecent =
        _median(latest.map((item) => item.hrvMs).whereType<double>().toList());
    final rhrRecent = _median(
        latest.map((item) => item.restingHrBpm).whereType<double>().toList());
    final tempRecent = _median(
        latest.map((item) => item.temperatureC).whereType<double>().toList());
    final hasComparables = reference.length >= 3 &&
        latest.length >= 2 &&
        hrvReference != null &&
        rhrReference != null &&
        tempReference != null &&
        hrvRecent != null &&
        rhrRecent != null &&
        tempRecent != null;
    var phase = calendarPhase;
    var expectedHrv = baselineHrvMs;
    var expectedRhr = baselineRestingHrBpm;
    var physiologySupported = false;
    if (hasComparables) {
      final lutealSignals = [
        rhrRecent - rhrReference >= 2,
        tempRecent - tempReference >= 0.2,
        hrvRecent <= hrvReference * 0.9,
      ].where((signal) => signal).length;
      final follicularSignals = [
        rhrRecent - rhrReference < 1,
        tempRecent - tempReference < 0.1,
        hrvRecent >= hrvReference * 0.95,
      ].where((signal) => signal).length;
      if (lutealSignals >= 2) {
        phase = CyclePhase.luteal;
        physiologySupported = true;
      } else if (follicularSignals >= 2) {
        phase = CyclePhase.follicular;
        physiologySupported = true;
      }
      if (phase == CyclePhase.luteal) {
        expectedHrv = baselineHrvMs * hrvRecent / hrvReference;
        expectedRhr = baselineRestingHrBpm + rhrRecent - rhrReference;
      }
    }
    return CyclePhaseAnalysis(
      phase: phase,
      cycleDay: cycleDay,
      expectedHrvMs: expectedHrv,
      expectedRestingHrBpm: expectedRhr,
      physiologySupported: physiologySupported,
    );
  }

  DateTime _dateOnly(DateTime value) =>
      DateTime.utc(value.year, value.month, value.day);

  double? _median(List<double> values) {
    if (values.isEmpty) return null;
    values.sort();
    final middle = values.length ~/ 2;
    return values.length.isOdd
        ? values[middle]
        : (values[middle - 1] + values[middle]) / 2;
  }
}
