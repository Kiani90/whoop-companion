import 'dart:async';
import 'dart:math' as math;

enum BreathPhase { inhale, exhale, stopped }

class BiofeedbackState {
  const BiofeedbackState({
    required this.phase,
    required this.phaseSecondsRemaining,
    required this.coherencePercent,
    this.error,
  });

  final BreathPhase phase;
  final double phaseSecondsRemaining;
  final double? coherencePercent;
  final String? error;
}

class MovementObservation {
  const MovementObservation(this.at, this.varianceG2);
  final DateTime at;
  final double varianceG2;
}

class BiofeedbackSettings {
  const BiofeedbackSettings({
    this.sedentaryNudgesEnabled = false,
    this.highStressNudgesEnabled = false,
    this.sedentaryMinutes = 60,
    this.lowMovementVarianceG2 = 0.015,
    this.stressThreshold = 75,
    this.stressDuration = const Duration(minutes: 10),
  });

  final bool sedentaryNudgesEnabled;
  final bool highStressNudgesEnabled;
  final int sedentaryMinutes;
  final double lowMovementVarianceG2;
  final double stressThreshold;
  final Duration stressDuration;

  BiofeedbackSettings copyWith({
    bool? sedentaryNudgesEnabled,
    bool? highStressNudgesEnabled,
    int? sedentaryMinutes,
    double? lowMovementVarianceG2,
    double? stressThreshold,
    Duration? stressDuration,
  }) =>
      BiofeedbackSettings(
        sedentaryNudgesEnabled:
            sedentaryNudgesEnabled ?? this.sedentaryNudgesEnabled,
        highStressNudgesEnabled:
            highStressNudgesEnabled ?? this.highStressNudgesEnabled,
        sedentaryMinutes: sedentaryMinutes ?? this.sedentaryMinutes,
        lowMovementVarianceG2:
            lowMovementVarianceG2 ?? this.lowMovementVarianceG2,
        stressThreshold: stressThreshold ?? this.stressThreshold,
        stressDuration: stressDuration ?? this.stressDuration,
      );
}

class BiofeedbackService {
  BiofeedbackService({
    required Future<void> Function() sendHapticPulse,
    this.tickInterval = const Duration(milliseconds: 250),
  }) : _sendHapticPulse = sendHapticPulse;

  static const breathPhaseDuration = Duration(milliseconds: 5500);
  static const movementSampleFreshness = Duration(minutes: 5);
  final Future<void> Function() _sendHapticPulse;
  final Duration tickInterval;
  final _states = StreamController<BiofeedbackState>.broadcast();
  final _rrObservations = <(DateTime, int)>[];
  Timer? _timer;
  DateTime? _breathingStartedAt;
  int _lastHapticPhase = -1;
  DateTime? _highStressStartedAt;
  BiofeedbackSettings settings = const BiofeedbackSettings();
  bool _sedentaryNudgeLatched = false;
  bool _stressNudgeLatched = false;
  bool _disposed = false;

  Stream<BiofeedbackState> get states => _states.stream;
  bool get breathing => _timer != null;

  Future<void> startBreathing({DateTime? startedAt}) async {
    _ensureOpen();
    stopBreathing();
    _breathingStartedAt = (startedAt ?? DateTime.now()).toUtc();
    _lastHapticPhase = -1;
    _updateBreathing();
    _timer = Timer.periodic(tickInterval, (_) => _updateBreathing());
  }

  void stopBreathing() {
    _timer?.cancel();
    _timer = null;
    _breathingStartedAt = null;
    if (!_disposed) {
      _states.add(const BiofeedbackState(
        phase: BreathPhase.stopped,
        phaseSecondsRemaining: 0,
        coherencePercent: null,
      ));
    }
  }

  void addRrIntervals(DateTime sampledAt, List<int> intervalsMs) {
    final end = sampledAt.toUtc();
    var cursor = end.subtract(Duration(
      milliseconds: intervalsMs.fold<int>(0, (sum, value) => sum + value),
    ));
    for (final interval in intervalsMs) {
      if (interval < 300 || interval > 2000) continue;
      cursor = cursor.add(Duration(milliseconds: interval));
      _rrObservations.add((cursor, interval));
    }
    final cutoff = end.subtract(const Duration(minutes: 2));
    _rrObservations.removeWhere((item) => item.$1.isBefore(cutoff));
  }

  double? coherencePercent({DateTime? at}) {
    final started = _breathingStartedAt;
    if (started == null || _rrObservations.length < 20) return null;
    final now = (at ?? DateTime.now()).toUtc();
    final observations = _rrObservations
        .where((item) => now.difference(item.$1) <= const Duration(minutes: 1))
        .toList();
    if (observations.length < 20) return null;
    final phaseSignals = <double>[];
    final intervals = <double>[];
    for (final item in observations) {
      final elapsed = item.$1.difference(started).inMicroseconds /
          Duration.microsecondsPerSecond;
      final phase = (elapsed % 11) / 11;
      phaseSignals.add(math.sin(2 * math.pi * phase));
      intervals.add(item.$2.toDouble());
    }
    final phaseMean =
        phaseSignals.reduce((a, b) => a + b) / phaseSignals.length;
    final intervalMean = intervals.reduce((a, b) => a + b) / intervals.length;
    var covariance = 0.0, phaseVariance = 0.0, intervalVariance = 0.0;
    for (var i = 0; i < intervals.length; i++) {
      final phaseDelta = phaseSignals[i] - phaseMean;
      final intervalDelta = intervals[i] - intervalMean;
      covariance += phaseDelta * intervalDelta;
      phaseVariance += phaseDelta * phaseDelta;
      intervalVariance += intervalDelta * intervalDelta;
    }
    final denominator = math.sqrt(phaseVariance * intervalVariance);
    if (denominator == 0) return 0;
    return (covariance.abs() / denominator * 100).clamp(0.0, 100.0);
  }

  Future<void> evaluateMovement(
    List<MovementObservation> observations, {
    DateTime? now,
  }) async {
    if (!settings.sedentaryNudgesEnabled || observations.length < 2) return;
    final current = (now ?? DateTime.now()).toUtc();
    final required = Duration(minutes: settings.sedentaryMinutes);
    final cutoff = current.subtract(required);
    final selected = observations
        .where((item) => !item.at.toUtc().isBefore(cutoff))
        .toList()
      ..sort((a, b) => a.at.compareTo(b.at));
    final continuouslyLow = selected.length >= 2 &&
        selected.first.at
            .toUtc()
            .isBefore(cutoff.add(const Duration(minutes: 2))) &&
        selected.last.at
            .toUtc()
            .isAfter(current.subtract(movementSampleFreshness)) &&
        [
          for (var index = 1; index < selected.length; index++)
            selected[index].at.difference(selected[index - 1].at).inMinutes
        ].every((gap) => gap <= 2) &&
        selected.every((item) =>
            item.varianceG2.isFinite &&
            item.varianceG2 <= settings.lowMovementVarianceG2);
    if (!continuouslyLow) {
      _sedentaryNudgeLatched = false;
    } else if (!_sedentaryNudgeLatched) {
      _sedentaryNudgeLatched = true;
      await _sendHapticPulse();
    }
  }

  Future<void> evaluateStress(double stressScore, {DateTime? at}) async {
    if (!stressScore.isFinite) return;
    final current = (at ?? DateTime.now()).toUtc();
    if (!settings.highStressNudgesEnabled ||
        stressScore < settings.stressThreshold) {
      _highStressStartedAt = null;
      _stressNudgeLatched = false;
      return;
    }
    _highStressStartedAt ??= current;
    if (!_stressNudgeLatched &&
        current.difference(_highStressStartedAt!) >= settings.stressDuration) {
      _stressNudgeLatched = true;
      await _sendHapticPulse();
    }
  }

  double? rrStressScore(List<int> intervalsMs) {
    final recent = _rrObservations
        .where((item) =>
            DateTime.now().toUtc().difference(item.$1) <=
            const Duration(minutes: 2))
        .map((item) => item.$2)
        .toList();
    final source = intervalsMs.length >= 8 ? intervalsMs : recent;
    final valid = source.where((value) => value >= 300 && value <= 2000);
    final intervals = valid.map((value) => value.toDouble()).toList();
    if (intervals.length < 8) return null;
    final mean = intervals.reduce((a, b) => a + b) / intervals.length;
    final bpm = 60000 / mean;
    final differences = [
      for (var i = 1; i < intervals.length; i++)
        intervals[i] - intervals[i - 1],
    ];
    final rmssd = math.sqrt(
        differences.map((value) => value * value).reduce((a, b) => a + b) /
            differences.length);
    final highRate = ((bpm - 60) / 40).clamp(0.0, 1.0);
    final lowVariability = ((60 - rmssd) / 50).clamp(0.0, 1.0);
    return ((highRate + lowVariability) / 2 * 100).roundToDouble();
  }

  void _updateBreathing() {
    final started = _breathingStartedAt;
    if (started == null || _disposed) return;
    final elapsed = DateTime.now().toUtc().difference(started).inMicroseconds /
        Duration.microsecondsPerSecond;
    final phaseIndex = (elapsed / 5.5).floor();
    final phaseElapsed = elapsed - phaseIndex * 5.5;
    _states.add(BiofeedbackState(
      phase: phaseIndex.isEven ? BreathPhase.inhale : BreathPhase.exhale,
      phaseSecondsRemaining: 5.5 - phaseElapsed,
      coherencePercent: coherencePercent(),
    ));
    if (phaseIndex != _lastHapticPhase) {
      _lastHapticPhase = phaseIndex;
      unawaited(_sendHapticPulse().catchError((Object error) {
        _states.add(BiofeedbackState(
          phase: phaseIndex.isEven ? BreathPhase.inhale : BreathPhase.exhale,
          phaseSecondsRemaining: 5.5 - phaseElapsed,
          coherencePercent: coherencePercent(),
          error: 'Wrist haptic failed: $error',
        ));
      }));
    }
  }

  void _ensureOpen() {
    if (_disposed) throw StateError('Biofeedback service is disposed');
  }

  Future<void> dispose() async {
    if (_disposed) return;
    stopBreathing();
    _disposed = true;
    await _states.close();
  }
}
