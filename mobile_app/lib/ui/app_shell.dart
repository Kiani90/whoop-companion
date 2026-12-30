import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;

import 'package:fl_chart/fl_chart.dart';
import 'package:flutter/foundation.dart';
// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:health/health.dart';

import '../biometrics/biometrics_engine.dart';
import '../biometrics/clinical_analytics.dart';
import '../ble/biofeedback_service.dart';
import '../ble/whoop_ble_service.dart';
import '../integrations/automation_engine.dart';
import '../integrations/healthkit_service.dart';
import '../integrations/strava_service.dart';
import '../storage/app_database.dart';
import 'advanced_performance_panel.dart';
import 'ai_coach_panel.dart';
import 'automation_panel.dart';
import 'biofeedback_panel.dart';
import 'clinical_analytics_panel.dart';
import 'lab_vault_panel.dart';
import 'metabolic_panel.dart';
import 'progress_ring.dart';
import 'report_backup_panel.dart';
import 'trend_chart.dart';

enum AlarmMode { exactTime, sleepGoal, inTheGreen }

class AppShell extends StatefulWidget {
  const AppShell({super.key});

  @override
  State<AppShell> createState() => _AppShellState();
}

class _AppShellState extends State<AppShell> with WidgetsBindingObserver {
  static const _titles = [
    'Today',
    'Health monitor',
    'Smart haptic alarm',
    'Workouts',
    'Journal',
    'Settings',
    'More',
    'Biofeedback',
    'Lab vault',
    'AI Coach',
    'Reports & backup',
    'Automation',
  ];

  final _engine = BiometricsEngine();
  final _clinicalAnalytics = const ClinicalAnalytics();
  final _cycleTracker = const CyclePhaseTracker();
  final _clientId = TextEditingController();
  final _clientSecret = TextEditingController();
  final _journal = TextEditingController();
  final _caffeine = TextEditingController();
  final _csv = TextEditingController();
  late final Future<AppDatabase> _databaseFuture = AppDatabase.open();
  late final BiofeedbackService _biofeedback = BiofeedbackService(
    sendHapticPulse: () async {
      final ble = _ble;
      if (ble == null) {
        throw StateError('Connect the WHOOP strap to send a wrist pulse');
      }
      await ble.sendHapticPulse();
    },
  );
  late final AutomationEngine _automation = AutomationEngine();
  final _widgetExporter = const HomeWidgetExporter();
  WhoopBleService? _ble;
  StravaService? _strava;
  HealthKitService? _health;
  List<HealthDataPoint> _healthPoints = [];
  StreamSubscription<HeartRateSample>? _hrSubscription;
  StreamSubscription<DateTime>? _doubleTapSubscription;
  StreamSubscription<DateTime>? _alarmFiredSubscription;
  Timer? _movementTimer;
  Timer? _alarmCheckTimer;
  double? _strainTargetCap;
  String? _lastWidgetSnapshot;
  String? _pendingWidgetSnapshot;
  HeartRateSample? _latestHr;
  String? _status;
  int _tab = 0;
  BiofeedbackSettings _biofeedbackSettings = const BiofeedbackSettings();
  AlarmMode _alarmMode = AlarmMode.exactTime;
  TimeOfDay _alarmTime = const TimeOfDay(hour: 7, minute: 0);
  TimeOfDay _bedtime = const TimeOfDay(hour: 22, minute: 30);
  double _sleepGoalHours = 8;
  double _greenThreshold = 60;
  double _caffeineHalfLifeHours = 5;
  bool _cycleTrackingEnabled = false;
  DateTime? _cycleStartDate;
  int _cycleLengthDays = 28;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    unawaited(_restoreScheduledAlarm());
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _clientId.dispose();
    _clientSecret.dispose();
    _journal.dispose();
    _caffeine.dispose();
    _csv.dispose();
    _hrSubscription?.cancel();
    _doubleTapSubscription?.cancel();
    _alarmFiredSubscription?.cancel();
    _movementTimer?.cancel();
    _alarmCheckTimer?.cancel();
    final ble = _ble;
    if (ble != null) {
      unawaited(ble.dispose().catchError((Object error, StackTrace stack) {
        debugPrint('BLE service cleanup failed: $error');
      }));
    }
    unawaited(
        _biofeedback.dispose().catchError((Object error, StackTrace stack) {
      debugPrint('Biofeedback service cleanup failed: $error');
    }));
    _automation.close();
    _strava?.dispose();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      _ble?.checkAlarmDeadline();
      unawaited(_checkScheduledAlarm());
    }
  }

  Future<void> _restoreScheduledAlarm() async {
    try {
      final scheduledAt = await _automation.scheduledWakeUpAlarm();
      if (!mounted) {
        return;
      }
      _scheduleAlarmCheck(scheduledAt);
      await _checkScheduledAlarm();
    } catch (error) {
      if (mounted) {
        setState(() => _status = 'Could not restore alarm timer: $error');
      }
    }
  }

  void _scheduleAlarmCheck(DateTime? scheduledAt) {
    _alarmCheckTimer?.cancel();
    _alarmCheckTimer = null;
    if (scheduledAt == null) return;
    final delay = scheduledAt.difference(DateTime.now().toUtc());
    _alarmCheckTimer = Timer(
      delay.isNegative ? Duration.zero : delay,
      () => unawaited(_checkScheduledAlarm()),
    );
  }

  Future<void> _checkScheduledAlarm() async {
    try {
      final fired = await _automation.checkScheduledAlarm();
      if (fired && mounted) {
        setState(() =>
            _status = 'Scheduled alarm time reached; wake-up actions ran.');
      }
    } catch (error) {
      if (mounted) {
        setState(() => _status = 'Scheduled wake-up action failed: $error');
      }
    }
  }

  Future<AppDatabase> get _db => _databaseFuture;

  Future<void> _run(Future<void> Function() action) async {
    setState(() => _status = 'Working…');
    try {
      await action();
      if (mounted) setState(() => _status = 'Done');
    } catch (error) {
      if (mounted) setState(() => _status = 'Error: $error');
    }
  }

  void _updateBiofeedbackSettings(BiofeedbackSettings settings) {
    setState(() => _biofeedbackSettings = settings);
    _biofeedback.settings = settings;
    if (settings.sedentaryNudgesEnabled && _ble != null) {
      unawaited(_checkMovementNudge());
    }
  }

  Future<void> _checkMovementNudge() async {
    if (_ble == null || !_biofeedbackSettings.sedentaryNudgesEnabled) return;
    try {
      final rows = await (await _db).recentSensorTicks(limit: 20000);
      final byMinute = <int, List<double>>{};
      final suppliedVariance = <int, double>{};
      for (final row in rows) {
        final timestamp = row['hardware_timestamp_ms'];
        if (timestamp is! int) continue;
        final minute = timestamp ~/ Duration.millisecondsPerMinute;
        final variance = row['acceleration_variance'];
        if (variance is num) suppliedVariance[minute] = variance.toDouble();
        final dynamicG = row['dynamic_acceleration_g'];
        if (dynamicG is num) {
          byMinute.putIfAbsent(minute, () => []).add(dynamicG.toDouble());
        }
      }
      final observations = <MovementObservation>[];
      final minutes = {...byMinute.keys, ...suppliedVariance.keys}.toList()
        ..sort();
      for (final minute in minutes) {
        final samples = byMinute[minute] ?? const <double>[];
        final mean = samples.isEmpty
            ? 0.0
            : samples.reduce((a, b) => a + b) / samples.length;
        final variance = suppliedVariance[minute] ??
            (samples.length < 2
                ? double.infinity
                : samples
                        .map((value) => math.pow(value - mean, 2).toDouble())
                        .reduce((a, b) => a + b) /
                    samples.length);
        observations.add(MovementObservation(
          DateTime.fromMillisecondsSinceEpoch(
            (minute + 1) * Duration.millisecondsPerMinute,
            isUtc: true,
          ),
          variance,
        ));
      }
      await _biofeedback.evaluateMovement(observations);
    } catch (error) {
      if (mounted) {
        setState(() => _status = 'Movement nudge check failed: $error');
      }
    }
  }

  Future<void> _connect() async {
    final service = WhoopBleService(await _db);
    final device = await service.scanAndConnect();
    _ble = service;
    await _hrSubscription?.cancel();
    _hrSubscription = service.heartRates.listen((sample) {
      _biofeedback.addRrIntervals(sample.at, sample.rrIntervalsMs);
      final stressScore = _biofeedback.rrStressScore(sample.rrIntervalsMs);
      if (stressScore != null) {
        unawaited(_biofeedback.evaluateStress(stressScore, at: sample.at));
      }
      if (mounted) setState(() => _latestHr = sample);
    });
    await _doubleTapSubscription?.cancel();
    _doubleTapSubscription = service.doubleTaps.listen((at) {
      unawaited(_handleAlarmDismissed(at, service.scheduledAlarmAt));
    });
    await _alarmFiredSubscription?.cancel();
    _alarmFiredSubscription = service.alarmFirings.listen((at) {
      unawaited(_handleAlarmFired(at, service.scheduledAlarmAt));
    });
    _biofeedback.settings = _biofeedbackSettings;
    _movementTimer ??= Timer.periodic(
      const Duration(minutes: 1),
      (_) => _checkMovementNudge(),
    );
    if (mounted) {
      setState(() => _status = 'Connected to ${device.platformName}');
    }
  }

  Future<void> _handleAlarmFired(DateTime at, DateTime? scheduledAt) async {
    try {
      final cycle = scheduledAt ?? await _automation.scheduledWakeUpAlarm();
      if (cycle == null) {
        throw StateError('The scheduled alarm cycle could not be identified');
      }
      final triggered = await _automation.triggerWakeUpOnceForAlarm(
        alarmAt: cycle,
        occurredAt: at,
        event: WakeUpEvent.alarmFired,
      );
      if (triggered && mounted) {
        setState(() =>
            _status = 'Scheduled alarm time reached; wake-up actions ran.');
      }
    } catch (error) {
      if (mounted) {
        setState(() => _status = 'Scheduled wake-up action failed: $error');
      }
    }
  }

  Future<void> _handleAlarmDismissed(DateTime at, DateTime? scheduledAt) async {
    final failures = <String>[];
    DateTime? cycle = scheduledAt;
    try {
      cycle ??= await _automation.scheduledWakeUpAlarm();
    } catch (error) {
      failures.add('Could not read the scheduled alarm: $error');
    }
    try {
      await _ble?.disableAlarm();
    } catch (error) {
      failures.add('Could not disable the strap alarm: $error');
    }
    if (cycle == null) {
      failures.add('The scheduled alarm cycle could not be identified');
    } else {
      try {
        await _automation.triggerWakeUpOnceForAlarm(
          alarmAt: cycle,
          occurredAt: at,
          event: WakeUpEvent.alarmDismissed,
        );
      } catch (error) {
        failures.add('Wake-up action failed: $error');
      }
    }
    try {
      await _automation.cancelScheduledWakeUpAlarm();
    } catch (error) {
      failures.add('Could not clear the scheduled alarm: $error');
    }
    _scheduleAlarmCheck(null);
    if (mounted) {
      setState(() => _status = failures.isEmpty
          ? 'Alarm dismissed; configured wake-up actions processed.'
          : 'Alarm dismissed; ${failures.join('; ')}');
    }
  }

  Future<void> _setAlarm() async {
    final whenUtc = _plannedAlarm();
    await _automation.scheduleWakeUpAlarm(whenUtc);
    try {
      await _ble!.setAlarm(whenUtc);
      _scheduleAlarmCheck(whenUtc);
    } catch (_) {
      await _automation.cancelScheduledWakeUpAlarm();
      rethrow;
    }
  }

  Future<void> _disableAlarm() async {
    await _ble!.disableAlarm();
    await _automation.cancelScheduledWakeUpAlarm();
    _scheduleAlarmCheck(null);
  }

  void _applyAutomationOutcome(RecoveryAutomationOutcome outcome) {
    if (!outcome.matched) return;
    setState(() {
      _strainTargetCap = outcome.strainTargetCap;
      if (outcome.setSleepGoalMode) _alarmMode = AlarmMode.sleepGoal;
    });
  }

  Future<void> _publishCurrentWidgetScores() async {
    if (defaultTargetPlatform != TargetPlatform.iOS) {
      throw UnsupportedError('The widget App Group bridge is iOS-only.');
    }
    final data = await _loadDashboard(await _db);
    await _widgetExporter.publish(
      recovery: data.recoveryScore,
      strain: data.strain,
      sleepHours: data.sleepHours,
    );
    _lastWidgetSnapshot = _widgetSnapshot(data);
  }

  Future<void> _publishWidgetScores(_DashboardData data) async {
    if (defaultTargetPlatform != TargetPlatform.iOS) return;
    final snapshot = _widgetSnapshot(data);
    if (snapshot == _lastWidgetSnapshot || snapshot == _pendingWidgetSnapshot) {
      return;
    }
    _pendingWidgetSnapshot = snapshot;
    try {
      await _widgetExporter.publish(
        recovery: data.recoveryScore,
        strain: data.strain,
        sleepHours: data.sleepHours,
      );
      _lastWidgetSnapshot = snapshot;
    } catch (error) {
      if (mounted) {
        setState(() => _status = 'Widget data export failed: $error');
      }
    } finally {
      if (_pendingWidgetSnapshot == snapshot) _pendingWidgetSnapshot = null;
    }
  }

  String _widgetSnapshot(_DashboardData data) => jsonEncode({
        'recovery': data.recoveryScore,
        'strain': data.strain,
        'sleepHours': data.sleepHours,
      });

  Widget _body(AppDatabase db) {
    switch (_tab) {
      case 0:
        return _today(db);
      case 1:
        return _monitor(db);
      case 2:
        return _alarm();
      case 3:
        return _workouts(db);
      case 4:
        return _journalPage(db);
      case 5:
        return _settings();
      case 6:
        return _more();
      case 7:
        return BiofeedbackPanel(
          service: _biofeedback,
          connected: _ble != null,
          settings: _biofeedbackSettings,
          onSettingsChanged: _updateBiofeedbackSettings,
        );
      case 8:
        return LabVaultPanel(database: db);
      case 9:
        return AiCoachPanel(database: db);
      case 10:
        return ReportBackupPanel(database: db);
      case 11:
        return AutomationPanel(
          engine: _automation,
          currentRecovery: _latestRecoveryScore,
          onApply: _applyAutomationOutcome,
          onUpdateWidget: _publishCurrentWidgetScores,
        );
      default:
        return _settings();
    }
  }

  @override
  Widget build(BuildContext context) => FutureBuilder<AppDatabase>(
        future: _databaseFuture,
        builder: (context, snapshot) {
          if (snapshot.hasError) {
            return Scaffold(
              body: Center(
                  child:
                      Text('Local database failed to open: ${snapshot.error}')),
            );
          }
          if (!snapshot.hasData) {
            return const Scaffold(
                body: Center(child: CircularProgressIndicator()));
          }
          final db = snapshot.data!;
          _strava ??= StravaService(db);
          return Scaffold(
            appBar: AppBar(
              title: Text(_titles[_tab]),
              actions: [
                IconButton(
                  tooltip: _ble == null ? 'Connect WHOOP' : 'Sync history',
                  onPressed: () => _run(() async {
                    if (_ble == null) {
                      await _connect();
                    } else {
                      await _ble!.startHistoricalSync();
                    }
                  }),
                  icon: Icon(_ble == null ? Icons.bluetooth : Icons.sync),
                ),
              ],
            ),
            body: SafeArea(
              child: Column(
                children: [
                  if (_status != null)
                    Padding(
                      padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
                      child: Align(
                        alignment: Alignment.centerLeft,
                        child: Text(_status!,
                            style: Theme.of(context).textTheme.bodySmall),
                      ),
                    ),
                  Expanded(child: _body(db)),
                ],
              ),
            ),
            bottomNavigationBar: NavigationBar(
              selectedIndex: _tab >= 6 ? 6 : _tab,
              onDestinationSelected: (index) => setState(() => _tab = index),
              destinations: const [
                NavigationDestination(icon: Icon(Icons.today), label: 'Today'),
                NavigationDestination(
                    icon: Icon(Icons.monitor_heart), label: 'Monitor'),
                NavigationDestination(icon: Icon(Icons.alarm), label: 'Alarm'),
                NavigationDestination(
                    icon: Icon(Icons.directions_run), label: 'Workouts'),
                NavigationDestination(
                    icon: Icon(Icons.edit_note), label: 'Journal'),
                NavigationDestination(
                    icon: Icon(Icons.settings), label: 'Settings'),
                NavigationDestination(
                    icon: Icon(Icons.more_horiz), label: 'More'),
              ],
            ),
          );
        },
      );

  Widget _today(AppDatabase db) => FutureBuilder<_DashboardData>(
        future: _loadDashboard(db),
        builder: (context, snapshot) {
          if (snapshot.hasError) return _errorView(snapshot.error!);
          if (!snapshot.hasData) {
            return const Center(child: CircularProgressIndicator());
          }
          final data = snapshot.data!;
          return ListView(
            padding: const EdgeInsets.all(16),
            children: [
              Text(
                'Your day, at a glance',
                style: Theme.of(context).textTheme.headlineSmall,
              ),
              const SizedBox(height: 12),
              Row(
                children: [
                  Expanded(
                    child: ProgressRing(
                      label: 'Recovery',
                      value: data.recoveryScore?.toDouble(),
                      detail: data.recoveryScore == null
                          ? 'Need more HRV data'
                          : 'estimated / 100',
                      color: const Color(0xff9bf26b),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: ProgressRing(
                      label: 'Strain',
                      value: data.strain,
                      maxValue: 21,
                      detail: data.strain == null
                          ? 'No HR samples'
                          : 'sample estimate / 21',
                      color: const Color(0xffffb454),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: ProgressRing(
                      label: 'Sleep',
                      value: data.sleepHours == null
                          ? null
                          : (data.sleepHours! / _sleepGoalHours * 100),
                      maxValue: 100,
                      detail: data.sleepHours == null
                          ? 'No sleep-stage data'
                          : '${data.sleepHours!.toStringAsFixed(1)} / ${_sleepGoalHours.toStringAsFixed(0)} h',
                      color: const Color(0xff9e8cff),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 12),
              _metricCard(
                'Live heart rate',
                data.heartRate == null ? 'No sample' : '${data.heartRate} bpm',
              ),
              _metricCard(
                'RMSSD',
                data.hrvMs == null
                    ? 'No R-R sample'
                    : '${data.hrvMs!.toStringAsFixed(1)} ms',
              ),
              if (_strainTargetCap != null)
                _metricCard(
                  'Automated strain target cap',
                  '${_strainTargetCap!.toStringAsFixed(1)} / 21',
                ),
              _metricCard('Historical records',
                  '${data.sensorRows.length} stored locally'),
              const SizedBox(height: 12),
              _notice(BiometricsEngine.disclaimer),
              _notice(
                'Recovery, strain, and sleep rings use only data available on this device. '
                'Sample-based strain and recovery are estimates, not clinical or WHOOP scores.',
              ),
            ],
          );
        },
      );

  Future<_DashboardData> _loadDashboard(AppDatabase db) async {
    final sensorRows = await db.recentSensorTicks(limit: 120);
    final liveRows = await db.recentRealtimeHeartRates(limit: 3000);
    final sleepRows = await db.recentSleepEpochs(limit: 100);
    final rates = <int>[
      for (final row in sensorRows)
        if (row['heart_rate_bpm'] is int) row['heart_rate_bpm'] as int,
      for (final row in liveRows)
        if (row['heart_rate_bpm'] is int) row['heart_rate_bpm'] as int,
    ];
    final latestRr = _latestRr(sensorRows);
    final liveRr = _latestHr?.rrIntervalsMs ?? latestRr;
    final hrvSummary = liveRr.isEmpty ? null : _engine.hrvFromRr(liveRr);
    final hrv = hrvSummary == null || hrvSummary.acceptedIntervals < 2
        ? _healthValue(HealthDataType.HEART_RATE_VARIABILITY_RMSSD)
        : hrvSummary.rmssdMs;
    var hrvBaseline = [
      for (final row in sensorRows)
        if (_rrFromRow(row).length >= 2)
          if (_engine.hrvFromRr(_rrFromRow(row)).acceptedIntervals >= 2)
            _engine.hrvFromRr(_rrFromRow(row)).rmssdMs,
    ];
    final restingHr = _healthValue(HealthDataType.RESTING_HEART_RATE) ??
        (rates.isEmpty
            ? null
            : rates.reduce((a, b) => a < b ? a : b).toDouble());
    var restingHrBaseline = rates.map((value) => value.toDouble()).toList();
    CyclePhaseAnalysis? cycleAnalysis;
    if (_cycleTrackingEnabled &&
        _cycleStartDate != null &&
        hrvBaseline.length >= 2 &&
        restingHrBaseline.length >= 2) {
      final baselineHrv =
          hrvBaseline.reduce((a, b) => a + b) / hrvBaseline.length;
      final baselineRhr =
          restingHrBaseline.reduce((a, b) => a + b) / restingHrBaseline.length;
      cycleAnalysis = _cycleTracker.analyze(
        date: DateTime.now(),
        cycleStart: _cycleStartDate!,
        cycleLengthDays: _cycleLengthDays,
        recentMetrics: _cycleDailyMetrics(sensorRows),
        baselineHrvMs: baselineHrv,
        baselineRestingHrBpm: baselineRhr,
      );
      if (cycleAnalysis.phase == CyclePhase.luteal) {
        hrvBaseline = hrvBaseline
            .map((value) => value * cycleAnalysis!.expectedHrvMs / baselineHrv)
            .toList();
        final rhrOffset = cycleAnalysis.expectedRestingHrBpm - baselineRhr;
        restingHrBaseline =
            restingHrBaseline.map((value) => value + rhrOffset).toList();
      }
    }
    final recovery = hrv == null ||
            restingHr == null ||
            hrvBaseline.length < 2 ||
            rates.length < 2
        ? null
        : _engine
            .recovery(
              hrv: hrv,
              restingHr: restingHr,
              hrvBaseline: hrvBaseline,
              restingHrBaseline: restingHrBaseline,
            )
            .score;
    final strain = rates.isEmpty
        ? null
        : _engine.strainIndex(
            _engine.edwardsTrimp(
              rates.map((value) => value.toDouble()).toList(),
              190,
            ),
          );
    final nowMs = DateTime.now().toUtc().millisecondsSinceEpoch;
    final sleepSeconds = sleepRows.fold<int>(0, (total, row) {
      final timestamp = row['hardware_timestamp_ms'] as int?;
      final seconds = row['duration_seconds'] as int? ?? 0;
      return timestamp != null &&
              nowMs - timestamp < const Duration(hours: 24).inMilliseconds
          ? total + seconds
          : total;
    });
    final resolvedSleepSeconds =
        sleepSeconds == 0 ? _healthSleepSeconds() : sleepSeconds;
    final sleepHours =
        resolvedSleepSeconds == 0 ? null : resolvedSleepSeconds / 3600;
    _latestRecoveryScore = recovery;
    final data = _DashboardData(
      sensorRows: sensorRows,
      liveRows: liveRows,
      sleepRows: sleepRows,
      heartRate: _latestHr?.bpm ??
          (liveRows.isNotEmpty
              ? liveRows.first['heart_rate_bpm'] as int?
              : sensorRows.isEmpty
                  ? _healthValue(HealthDataType.HEART_RATE)?.round()
                  : sensorRows.first['heart_rate_bpm'] as int?) ??
          _healthValue(HealthDataType.HEART_RATE)?.round(),
      restingHr: restingHr,
      hrvMs: hrv,
      recoveryScore: recovery,
      cycleAnalysis: cycleAnalysis,
      strain: strain,
      sleepHours: sleepHours,
    );
    unawaited(_publishWidgetScores(data));
    return data;
  }

  Widget _monitor(AppDatabase db) => FutureBuilder<_DashboardData>(
        future: _loadDashboard(db),
        builder: (context, snapshot) {
          if (snapshot.hasError) return _errorView(snapshot.error!);
          if (!snapshot.hasData) {
            return const Center(child: CircularProgressIndicator());
          }
          final data = snapshot.data!;
          final sensorRows = data.sensorRows.reversed.toList();
          final liveRows = data.liveRows.reversed.toList();
          final rates = [
            for (final row in sensorRows)
              if (row['heart_rate_bpm'] is int)
                (row['heart_rate_bpm'] as int).toDouble(),
            for (final row in liveRows)
              if (row['heart_rate_bpm'] is int)
                (row['heart_rate_bpm'] as int).toDouble(),
          ];
          final hrSpots = _spots(rates);
          final rr = _allRrIntervals(data);
          final respRate =
              (rr.isEmpty ? null : _engine.respiratoryRateFromRr(rr)) ??
                  _healthValue(HealthDataType.RESPIRATORY_RATE);
          final hrvExplorer = _clinicalAnalytics.analyzeRrIntervals(rr);
          final hrv = data.hrvMs;
          final allRates = rates;
          final restingHr = data.restingHr;
          final tempRows = data.sensorRows
              .where((row) => row['skin_temperature_c'] is num)
              .toList();
          final localTemperatures = tempRows
              .map((row) => (row['skin_temperature_c'] as num).toDouble())
              .toList();
          final temperatures = localTemperatures.length >= 2
              ? localTemperatures
              : _healthValues(HealthDataType.BODY_TEMPERATURE)
                  .map((entry) => entry.$2)
                  .toList();
          final tempDeviation = temperatures.length < 2
              ? null
              : _engine.skinTemperatureDeviation(
                  temperatures.first,
                  temperatures.skip(1).toList(),
                );
          final baselineHrv = _hrvBaseline(data.sensorRows);
          final hrvZ = hrv == null ? 0.0 : _zScore(hrv, baselineHrv);
          final restingHrZ =
              restingHr == null ? 0.0 : _zScore(restingHr, allRates);
          final stress = hrv == null ||
                  restingHr == null ||
                  baselineHrv.length < 2 ||
                  allRates.length < 2
              ? null
              : _engine.stressScore(hrvZ: hrvZ, restingHrZ: restingHrZ);
          final illness = tempDeviation == null || restingHr == null
              ? null
              : _engine.illnessRadar(
                  temperatureDeviationC: tempDeviation,
                  restingHrZ: restingHrZ,
                );
          final balance = _fitnessBalance(data.liveRows);
          final balanceSeries = [
            TrendSeries(
              label: 'CTL',
              points: balance.ctl,
              color: const Color(0xff9bf26b),
            ),
            TrendSeries(
              label: 'ATL',
              points: balance.atl,
              color: const Color(0xffffb454),
            ),
            TrendSeries(
              label: 'TSB',
              points: balance.tsb,
              color: const Color(0xff9e8cff),
            ),
          ];
          return ListView(
            padding: const EdgeInsets.all(16),
            children: [
              TrendChart(
                title: 'Heart rate',
                series: [
                  TrendSeries(
                    label: 'bpm',
                    points: hrSpots,
                    color: const Color(0xffff6b6b),
                  ),
                ],
                unit: 'bpm',
              ),
              const SizedBox(height: 12),
              _metricCard('HRV (RMSSD)',
                  hrv == null ? 'Unavailable' : '${hrv.toStringAsFixed(1)} ms'),
              _metricCard(
                'Resting / lowest observed heart rate',
                restingHr == null
                    ? 'Unavailable'
                    : '${restingHr.toStringAsFixed(0)} bpm',
              ),
              _metricCard(
                'Respiratory rate',
                respRate == null
                    ? 'Need 12+ valid R-R intervals'
                    : '${respRate.toStringAsFixed(1)} /min',
              ),
              _metricCard(
                  'Skin temperature', _latestTemperature(data.sensorRows)),
              _metricCard(
                'Temperature deviation',
                tempDeviation == null
                    ? 'Need a personal baseline'
                    : '${tempDeviation.toStringAsFixed(2)} °C',
              ),
              _metricCard('Stress estimate',
                  stress == null ? 'Unavailable' : '${stress.round()} / 100'),
              _metricCard('Illness radar',
                  illness == null ? 'Unavailable' : '${illness.round()} / 100'),
              const SizedBox(height: 12),
              TrendChart(
                title: 'Training load balance · CTL / ATL / TSB',
                series: balanceSeries,
                unit: 'load',
              ),
              ClinicalAnalyticsPanel(
                result: hrvExplorer,
                rrIntervalsMs: rr,
                recordedAt: _rrRecordingStart(data),
              ),
              CycleTrackingCard(
                enabled: _cycleTrackingEnabled,
                cycleStart: _cycleStartDate,
                cycleLengthDays: _cycleLengthDays,
                analysis: data.cycleAnalysis,
                onEnabledChanged: (enabled) => setState(() {
                  _cycleTrackingEnabled = enabled;
                }),
                onChooseStart: _chooseCycleStart,
                onLengthChanged: (days) => setState(() {
                  _cycleLengthDays = days;
                }),
              ),
              _notice(
                'RHR is shown as the lowest captured heart rate, not a validated resting measurement. '
                'Stress, illness radar, and CTL/ATL/TSB are experimental estimates from local samples. '
                'They are not diagnoses or medical advice.',
              ),
            ],
          );
        },
      );

  List<FlSpot> _spots(List<double> values) => [
        for (var index = 0; index < values.length; index++)
          FlSpot(index.toDouble(), values[index]),
      ];

  _FitnessBalance _fitnessBalance(List<Map<String, Object?>> rows) {
    final byDay = <String, List<double>>{};
    for (final row in rows) {
      final timestamp = row['sample_timestamp_ms'] as int?;
      final bpm = row['heart_rate_bpm'] as int?;
      if (timestamp == null || bpm == null) continue;
      final day = DateTime.fromMillisecondsSinceEpoch(timestamp, isUtc: true)
          .toIso8601String()
          .substring(0, 10);
      byDay.putIfAbsent(day, () => []).add(bpm.toDouble());
    }
    var ctl = 0.0;
    var atl = 0.0;
    final ctlSpots = <FlSpot>[];
    final atlSpots = <FlSpot>[];
    final tsbSpots = <FlSpot>[];
    final days = byDay.keys.toList()..sort();
    for (var index = 0; index < days.length; index++) {
      final score = _engine.strainIndex(
        _engine.edwardsTrimp(byDay[days[index]]!, 190),
      );
      ctl += (score - ctl) / 42;
      atl += (score - atl) / 7;
      ctlSpots.add(FlSpot(index.toDouble(), ctl));
      atlSpots.add(FlSpot(index.toDouble(), atl));
      tsbSpots.add(FlSpot(index.toDouble(), ctl - atl));
    }
    return _FitnessBalance(ctlSpots, atlSpots, tsbSpots);
  }

  List<double> _hrvBaseline(List<Map<String, Object?>> rows) => [
        for (final row in rows)
          if (_rrFromRow(row).length >= 2)
            _engine.hrvFromRr(_rrFromRow(row)).rmssdMs,
      ];

  List<CycleDailyMetrics> _cycleDailyMetrics(
    List<Map<String, Object?>> sensorRows,
  ) {
    final daily = <DateTime, _DailyCycleAccumulator>{};
    DateTime dateKey(DateTime date) =>
        DateTime.utc(date.year, date.month, date.day);
    for (final row in sensorRows) {
      final timestamp = row['hardware_timestamp_ms'] as int?;
      if (timestamp == null) continue;
      final date = dateKey(
        DateTime.fromMillisecondsSinceEpoch(timestamp, isUtc: true),
      );
      final accumulator = daily.putIfAbsent(date, _DailyCycleAccumulator.new);
      final bpm = row['heart_rate_bpm'] as int?;
      if (bpm != null) accumulator.restingRates.add(bpm.toDouble());
      final temperature = row['skin_temperature_c'] as num?;
      if (temperature != null) {
        accumulator.temperatures.add(temperature.toDouble());
      }
      final rr = _rrFromRow(row);
      final summary = rr.length < 2 ? null : _engine.hrvFromRr(rr);
      if (summary != null && summary.acceptedIntervals >= 2) {
        accumulator.hrv.add(summary.rmssdMs);
      }
    }
    for (final point in _healthPoints) {
      if (point.value is! NumericHealthValue) continue;
      final date = dateKey(point.dateTo.toUtc());
      final accumulator = daily.putIfAbsent(date, _DailyCycleAccumulator.new);
      final value = (point.value as NumericHealthValue).numericValue.toDouble();
      switch (point.type) {
        case HealthDataType.RESTING_HEART_RATE:
          accumulator.restingRates.add(value);
          break;
        case HealthDataType.HEART_RATE_VARIABILITY_RMSSD:
          accumulator.hrv.add(value);
          break;
        case HealthDataType.BODY_TEMPERATURE:
          accumulator.temperatures.add(
            point.unit == HealthDataUnit.DEGREE_FAHRENHEIT
                ? (value - 32) * 5 / 9
                : value,
          );
          break;
        default:
          break;
      }
    }
    final dates = daily.keys.toList()..sort();
    return [
      for (final date in dates)
        CycleDailyMetrics(
          date: date,
          hrvMs: _meanOrNull(daily[date]!.hrv),
          restingHrBpm: daily[date]!.restingRates.isEmpty
              ? null
              : daily[date]!.restingRates.reduce((a, b) => a < b ? a : b),
          temperatureC: _meanOrNull(daily[date]!.temperatures),
        ),
    ];
  }

  double? _meanOrNull(List<double> values) =>
      values.isEmpty ? null : values.reduce((a, b) => a + b) / values.length;

  double _zScore(double value, List<double> values) {
    if (values.length < 2) return 0;
    final mean = values.reduce((a, b) => a + b) / values.length;
    final variance = values
            .map((item) => (item - mean) * (item - mean))
            .reduce((a, b) => a + b) /
        (values.length - 1);
    return variance == 0 ? 0 : (value - mean) / math.sqrt(variance);
  }

  List<int> _rrFromRow(Map<String, Object?> row) {
    final value = row['rr_intervals_json'];
    if (value is! String || value.isEmpty) return const [];
    final decoded = jsonDecode(value);
    if (decoded is! List) return const [];
    return decoded.whereType<num>().map((item) => item.toInt()).toList();
  }

  List<int> _latestRr(List<Map<String, Object?>> rows) {
    for (final row in rows) {
      final intervals = _rrFromRow(row);
      if (intervals.isNotEmpty) return intervals;
    }
    return const [];
  }

  List<int> _allRrIntervals(_DashboardData data) {
    final liveIntervals = [
      for (final row in data.liveRows.reversed) ..._rrFromRow(row),
    ];
    if (liveIntervals.isNotEmpty) return liveIntervals;
    final historical = [
      for (final row in data.sensorRows.reversed) ..._rrFromRow(row),
    ];
    return historical.isNotEmpty
        ? historical
        : (_latestHr?.rrIntervalsMs ?? const <int>[]);
  }

  DateTime _rrRecordingStart(_DashboardData data) {
    final rows = data.liveRows.isNotEmpty ? data.liveRows : data.sensorRows;
    if (rows.isEmpty) return DateTime.now().toUtc();
    final key = data.liveRows.isNotEmpty
        ? 'sample_timestamp_ms'
        : 'hardware_timestamp_ms';
    final timestamp = rows.last[key] as int?;
    return timestamp == null
        ? DateTime.now().toUtc()
        : DateTime.fromMillisecondsSinceEpoch(timestamp, isUtc: true);
  }

  String _latestTemperature(List<Map<String, Object?>> rows) {
    for (final row in rows) {
      final value = row['skin_temperature_c'] as num?;
      if (value != null) return '${value.toStringAsFixed(2)} °C';
    }
    final healthTemperature = _healthValue(HealthDataType.BODY_TEMPERATURE);
    return healthTemperature == null
        ? 'No valid sensor reading'
        : '${healthTemperature.toStringAsFixed(2)} °C · Apple Health';
  }

  double? _healthValue(HealthDataType type) {
    final values = _healthValues(type);
    return values.isEmpty ? null : values.first.$2;
  }

  List<(DateTime, double)> _healthValues(HealthDataType type) {
    final values = <(DateTime, double)>[];
    for (final point in _healthPoints) {
      if (point.type != type || point.value is! NumericHealthValue) continue;
      var value = (point.value as NumericHealthValue).numericValue.toDouble();
      if (type == HealthDataType.BODY_TEMPERATURE &&
          point.unit == HealthDataUnit.DEGREE_FAHRENHEIT) {
        value = (value - 32) * 5 / 9;
      }
      values.add((point.dateTo.toUtc(), value));
    }
    values.sort((a, b) => b.$1.compareTo(a.$1));
    return values;
  }

  int _healthSleepSeconds() {
    final now = DateTime.now().toUtc();
    final cutoff = now.subtract(const Duration(hours: 24));
    final sleepPoints = _healthPoints.where((point) =>
        point.dateTo.isAfter(cutoff) &&
        (point.type == HealthDataType.SLEEP_ASLEEP ||
            point.type == HealthDataType.SLEEP_DEEP ||
            point.type == HealthDataType.SLEEP_REM));
    final hasStages = sleepPoints.any((point) =>
        point.type == HealthDataType.SLEEP_DEEP ||
        point.type == HealthDataType.SLEEP_REM);
    return sleepPoints
        .where((point) => hasStages
            ? point.type == HealthDataType.SLEEP_DEEP ||
                point.type == HealthDataType.SLEEP_REM
            : point.type == HealthDataType.SLEEP_ASLEEP)
        .fold<int>(0, (total, point) {
      final start = point.dateFrom.toUtc().isBefore(cutoff)
          ? cutoff
          : point.dateFrom.toUtc();
      final end =
          point.dateTo.toUtc().isAfter(now) ? now : point.dateTo.toUtc();
      return end.isAfter(start)
          ? total + end.difference(start).inSeconds
          : total;
    });
  }

  double? _healthSleepDebtMinutes() {
    final now = DateTime.now().toUtc();
    final cutoff = now.subtract(const Duration(days: 7));
    final sleepPoints = _healthPoints
        .where((point) =>
            point.dateTo.toUtc().isAfter(cutoff) &&
            (point.type == HealthDataType.SLEEP_ASLEEP ||
                point.type == HealthDataType.SLEEP_DEEP ||
                point.type == HealthDataType.SLEEP_REM))
        .toList();
    if (sleepPoints.isEmpty) return null;
    final hasStages = sleepPoints.any((point) =>
        point.type == HealthDataType.SLEEP_DEEP ||
        point.type == HealthDataType.SLEEP_REM);
    final selected = sleepPoints.where((point) => hasStages
        ? point.type == HealthDataType.SLEEP_DEEP ||
            point.type == HealthDataType.SLEEP_REM
        : point.type == HealthDataType.SLEEP_ASLEEP);
    final nights = selected
        .map((point) =>
            point.dateTo.toLocal().toIso8601String().substring(0, 10))
        .toSet();
    if (nights.length < 5) return null;
    var totalSeconds = 0;
    for (final point in selected) {
      final start = point.dateFrom.toUtc().isBefore(cutoff)
          ? cutoff
          : point.dateFrom.toUtc();
      final end =
          point.dateTo.toUtc().isAfter(now) ? now : point.dateTo.toUtc();
      if (end.isAfter(start)) totalSeconds += end.difference(start).inSeconds;
    }
    final goalSeconds = const Duration(hours: 8).inSeconds * 7;
    return math.max(0, (goalSeconds - totalSeconds) / 60).toDouble();
  }

  Widget _alarm() {
    final recovery = _latestRecoveryScore;
    final greenReady = recovery != null && recovery >= _greenThreshold;
    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        SegmentedButton<AlarmMode>(
          segments: const [
            ButtonSegment(
                value: AlarmMode.exactTime, label: Text('Exact time')),
            ButtonSegment(
                value: AlarmMode.sleepGoal, label: Text('Sleep goal')),
            ButtonSegment(
                value: AlarmMode.inTheGreen, label: Text('In the Green')),
          ],
          selected: {_alarmMode},
          onSelectionChanged: (selection) =>
              setState(() => _alarmMode = selection.first),
        ),
        const SizedBox(height: 16),
        if (_alarmMode == AlarmMode.exactTime) ...[
          ListTile(
            contentPadding: EdgeInsets.zero,
            title: const Text('Wake time'),
            subtitle: const Text('Set the exact time on the connected strap.'),
            trailing: TextButton(
              onPressed: () => _pickTime((time) {
                _alarmTime = time;
              }),
              child: Text(_alarmTime.format(context)),
            ),
          ),
        ] else if (_alarmMode == AlarmMode.sleepGoal) ...[
          ListTile(
            contentPadding: EdgeInsets.zero,
            title: const Text('Bedtime'),
            subtitle: const Text(
                'Sleep goal is calculated from this planned bedtime.'),
            trailing: TextButton(
              onPressed: () => _pickTime((time) {
                _bedtime = time;
              }),
              child: Text(_bedtime.format(context)),
            ),
          ),
          Text('Sleep goal · ${_sleepGoalHours.toStringAsFixed(1)} hours'),
          Slider(
            min: 5,
            max: 10,
            divisions: 10,
            value: _sleepGoalHours,
            label: '${_sleepGoalHours.toStringAsFixed(1)} h',
            onChanged: (value) => setState(() => _sleepGoalHours = value),
          ),
        ] else ...[
          ListTile(
            contentPadding: EdgeInsets.zero,
            title: const Text('Target wake time'),
            subtitle: Text(
              'Current recovery estimate: ${recovery == null ? 'unavailable' : '$recovery / 100'}',
            ),
            trailing: TextButton(
              onPressed: () => _pickTime((time) {
                _alarmTime = time;
              }),
              child: Text(_alarmTime.format(context)),
            ),
          ),
          Text('Minimum recovery score · ${_greenThreshold.round()}'),
          Slider(
            min: 40,
            max: 90,
            divisions: 10,
            value: _greenThreshold,
            label: _greenThreshold.round().toString(),
            onChanged: (value) => setState(() => _greenThreshold = value),
          ),
          _notice(
            greenReady
                ? 'Your local estimate meets the threshold. This schedules the selected target as an exact-time alarm.'
                : 'No qualifying recovery estimate is available. The strap supports exact-time alarms; it cannot wake adaptively based on recovery.',
          ),
        ],
        const SizedBox(height: 12),
        _metricCard('Planned alarm', _plannedAlarm().toLocal().toString()),
        const SizedBox(height: 8),
        FilledButton.icon(
          onPressed: _ble == null ||
                  (_alarmMode == AlarmMode.inTheGreen && !greenReady)
              ? null
              : () => _run(_setAlarm),
          icon: const Icon(Icons.alarm_add),
          label: const Text('Set strap alarm'),
        ),
        OutlinedButton.icon(
          onPressed: _ble == null ? null : () => _run(_ble!.testHaptic),
          icon: const Icon(Icons.vibration),
          label: const Text('Test buzz'),
        ),
        TextButton(
          onPressed: _ble == null ? null : () => _run(_disableAlarm),
          child: const Text('Disable alarm'),
        ),
        if (_ble == null)
          _notice(
              'Connect your strap using the Bluetooth button to configure or test its haptic alarm.'),
      ],
    );
  }

  int? _latestRecoveryScore;

  DateTime _plannedAlarm() {
    final now = DateTime.now();
    if (_alarmMode == AlarmMode.sleepGoal) {
      var bedtime = DateTime(
          now.year, now.month, now.day, _bedtime.hour, _bedtime.minute);
      if (bedtime.isBefore(now)) bedtime = bedtime.add(const Duration(days: 1));
      return bedtime
          .add(Duration(minutes: (_sleepGoalHours * 60).round()))
          .toUtc();
    }
    var alarm = DateTime(
        now.year, now.month, now.day, _alarmTime.hour, _alarmTime.minute);
    if (alarm.isBefore(now)) alarm = alarm.add(const Duration(days: 1));
    return alarm.toUtc();
  }

  Future<void> _pickTime(ValueChanged<TimeOfDay> onSelected) async {
    final picked = await showTimePicker(
      context: context,
      initialTime: _alarmMode == AlarmMode.sleepGoal ? _bedtime : _alarmTime,
    );
    if (picked != null && mounted) setState(() => onSelected(picked));
  }

  Future<void> _chooseCycleStart() async {
    final today = DateTime.now();
    final picked = await showDatePicker(
      context: context,
      initialDate: _cycleStartDate ?? today.subtract(const Duration(days: 14)),
      firstDate: today.subtract(const Duration(days: 365)),
      lastDate: today,
    );
    if (picked != null && mounted) {
      setState(() => _cycleStartDate = picked);
    }
  }

  Widget _workouts(AppDatabase db) => FutureBuilder<List<Map<String, Object?>>>(
        future: db.recentWorkouts(),
        builder: (context, snapshot) {
          if (snapshot.hasError) return _errorView(snapshot.error!);
          final workouts = snapshot.data ?? const [];
          return ListView(
            padding: const EdgeInsets.all(16),
            children: [
              Text('Strava ↔ Workouts',
                  style: Theme.of(context).textTheme.headlineSmall),
              const SizedBox(height: 8),
              _notice(
                'Import recent Strava activities into this device, or export captured heart-rate samples as a .FIT upload to Strava.',
              ),
              FilledButton.icon(
                onPressed: _strava == null
                    ? null
                    : () => _run(() async {
                          await _strava!.importRecentActivities();
                          if (mounted) setState(() {});
                        }),
                icon: const Icon(Icons.download),
                label: const Text('Sync Strava activities to this device'),
              ),
              OutlinedButton.icon(
                onPressed: _strava == null
                    ? null
                    : () => _run(() async {
                          final rows =
                              (await db.recentRealtimeHeartRates(limit: 3600))
                                  .reversed
                                  .toList();
                          final rates = rows
                              .map((row) => row['heart_rate_bpm'] as int)
                              .toList();
                          if (rates.isEmpty) {
                            throw StateError(
                                'No locally captured HR samples to export');
                          }
                          final start = DateTime.fromMillisecondsSinceEpoch(
                            rows.first['sample_timestamp_ms'] as int,
                            isUtc: true,
                          );
                          final fit = FitFileBuilder.fromHeartRates(
                            startUtc: start,
                            heartRates: rates,
                            secondsBetweenSamples: 1,
                          );
                          await _strava!.uploadFit(
                            fitBytes: fit,
                            name: 'WHOOP heart-rate workout',
                            description: 'Locally captured heart-rate samples',
                          );
                        }),
                icon: const Icon(Icons.upload),
                label: const Text('Export recent HR as .FIT to Strava'),
              ),
              const SizedBox(height: 16),
              Text('Recent workouts (${workouts.length})'),
              const SizedBox(height: 8),
              if (workouts.isEmpty)
                const Card(
                  child: ListTile(
                    title: Text('No workouts synced yet'),
                    subtitle: Text(
                        'Connect Strava in Settings, then sync activities.'),
                  ),
                ),
              for (final workout in workouts)
                Card(
                  child: ListTile(
                    leading: Icon(
                      workout['source'] == 'strava'
                          ? Icons.sync_alt
                          : Icons.directions_run,
                    ),
                    title: Text(workout['activity'] as String),
                    subtitle: Text(
                      '${workout['source']} · ${DateTime.fromMillisecondsSinceEpoch(workout['start_ms'] as int, isUtc: true).toLocal()}',
                    ),
                  ),
                ),
              AdvancedPerformancePanel(
                database: db,
                strava: _strava,
                ble: _ble,
                latestHeartRate: _latestHr,
                sleepDebtMinutes: _healthSleepDebtMinutes(),
              ),
            ],
          );
        },
      );

  Widget _journalPage(AppDatabase db) =>
      FutureBuilder<List<Map<String, Object?>>>(
        future: db.recentCaffeineLogs(limit: 30),
        builder: (context, caffeineSnapshot) =>
            FutureBuilder<List<Map<String, Object?>>>(
          future: db.recentJournalEntries(limit: 30),
          builder: (context, journalSnapshot) {
            if (caffeineSnapshot.hasError) {
              return _errorView(caffeineSnapshot.error!);
            }
            if (journalSnapshot.hasError) {
              return _errorView(journalSnapshot.error!);
            }
            final caffeine = caffeineSnapshot.data ?? const [];
            final journal = journalSnapshot.data ?? const [];
            final clearance = _caffeineCurve(caffeine);
            return ListView(
              padding: const EdgeInsets.all(16),
              children: [
                MetabolicPanel(database: db),
                const SizedBox(height: 16),
                Text('Daily journal',
                    style: Theme.of(context).textTheme.headlineSmall),
                const SizedBox(height: 8),
                TextField(
                  controller: _journal,
                  minLines: 2,
                  maxLines: 4,
                  decoration: const InputDecoration(
                    labelText: 'Habit, mood, or note',
                    border: OutlineInputBorder(),
                  ),
                ),
                FilledButton(
                  onPressed: () => _run(() async {
                    final value = _journal.text.trim();
                    if (value.isEmpty) {
                      throw ArgumentError('Enter a journal note first');
                    }
                    await db.appendJournal(category: 'daily', value: value);
                    _journal.clear();
                    if (mounted) setState(() {});
                  }),
                  child: const Text('Save journal entry'),
                ),
                const SizedBox(height: 16),
                TextField(
                  controller: _caffeine,
                  keyboardType:
                      const TextInputType.numberWithOptions(decimal: true),
                  decoration: const InputDecoration(
                    labelText: 'Caffeine amount (mg)',
                    border: OutlineInputBorder(),
                  ),
                ),
                FilledButton.tonal(
                  onPressed: () => _run(() async {
                    final amount = double.tryParse(_caffeine.text.trim());
                    if (amount == null || !amount.isFinite || amount <= 0) {
                      throw ArgumentError(
                          'Enter a caffeine amount greater than zero');
                    }
                    await db.appendCaffeine(amount);
                    _caffeine.clear();
                    if (mounted) setState(() {});
                  }),
                  child: const Text('Log caffeine'),
                ),
                const SizedBox(height: 16),
                Text(
                  'Clearance estimate · ${_caffeineHalfLifeHours.toStringAsFixed(1)} h half-life',
                  style: Theme.of(context).textTheme.titleMedium,
                ),
                Slider(
                  min: 3,
                  max: 8,
                  divisions: 10,
                  value: _caffeineHalfLifeHours,
                  label: '${_caffeineHalfLifeHours.toStringAsFixed(1)} h',
                  onChanged: (value) =>
                      setState(() => _caffeineHalfLifeHours = value),
                ),
                TrendChart(
                  title: 'Estimated caffeine remaining (next 12 h)',
                  series: [
                    TrendSeries(
                      label: 'mg',
                      points: clearance,
                      color: const Color(0xffffb454),
                    ),
                  ],
                  unit: 'mg',
                ),
                _notice(
                  'The curve is a rough first-order estimate using your logged doses and selected half-life. '
                  'It is not a personalized pharmacokinetic model or medical guidance.',
                ),
                const SizedBox(height: 12),
                Text('Recent journal entries'),
                for (final entry in journal)
                  Card(
                    child: ListTile(
                      title: Text(entry['value'] as String),
                      subtitle: Text(
                        DateTime.fromMillisecondsSinceEpoch(
                          entry['created_at_ms'] as int,
                          isUtc: true,
                        ).toLocal().toString(),
                      ),
                    ),
                  ),
              ],
            );
          },
        ),
      );

  Widget _more() => ListView(
        padding: const EdgeInsets.all(16),
        children: [
          Text('More tools', style: Theme.of(context).textTheme.headlineSmall),
          const SizedBox(height: 12),
          Card(
            child: ListTile(
              leading: const Icon(Icons.self_improvement),
              title: const Text('Biofeedback & haptic reset'),
              subtitle: const Text(
                'Resonant breathing, R-R coherence and optional nudges.',
              ),
              trailing: const Icon(Icons.chevron_right),
              onTap: () => setState(() => _tab = 7),
            ),
          ),
          Card(
            child: ListTile(
              leading: const Icon(Icons.science_outlined),
              title: const Text('Bloodwork & supplement vault'),
              subtitle: const Text(
                'Local lab records and descriptive 30-day comparisons.',
              ),
              trailing: const Icon(Icons.chevron_right),
              onTap: () => setState(() => _tab = 8),
            ),
          ),
          Card(
            child: ListTile(
              leading: const Icon(Icons.chat_outlined),
              title: const Text('AI Coach'),
              subtitle: const Text(
                'Ask training questions using a consented 14-day summary.',
              ),
              trailing: const Icon(Icons.chevron_right),
              onTap: () => setState(() => _tab = 9),
            ),
          ),
          Card(
            child: ListTile(
              leading: const Icon(Icons.picture_as_pdf_outlined),
              title: const Text('Reports & encrypted backup'),
              subtitle: const Text(
                'Create a 30-day PDF, restore a password-protected backup, or share an encrypted challenge code.',
              ),
              trailing: const Icon(Icons.chevron_right),
              onTap: () => setState(() => _tab = 10),
            ),
          ),
          Card(
            child: ListTile(
              leading: const Icon(Icons.auto_awesome),
              title: const Text('Automation & wake-up actions'),
              subtitle: const Text(
                'Configure local recovery rules, HTTPS webhooks, and Shortcuts.',
              ),
              trailing: const Icon(Icons.chevron_right),
              onTap: () => setState(() => _tab = 11),
            ),
          ),
        ],
      );

  List<FlSpot> _caffeineCurve(List<Map<String, Object?>> logs) {
    if (logs.isEmpty) return const [];
    final now = DateTime.now().toUtc().millisecondsSinceEpoch;
    final entries = [
      for (final row in logs)
        if (row['hardware_timestamp_ms'] is int && row['caffeine_mg'] is num)
          (
            row['hardware_timestamp_ms'] as int,
            (row['caffeine_mg'] as num).toDouble()
          ),
    ];
    return [
      for (var step = 0; step <= 24; step++)
        FlSpot(
          step / 2,
          entries.fold<double>(0, (total, entry) {
            final elapsedHours = (now + step * 30 * 60 * 1000 - entry.$1) /
                Duration.millisecondsPerHour;
            return elapsedHours < 0
                ? total
                : total +
                    entry.$2 *
                        math
                            .pow(0.5, elapsedHours / _caffeineHalfLifeHours)
                            .toDouble();
          }),
        ),
    ];
  }

  Widget _settings() => ListView(
        padding: const EdgeInsets.all(16),
        children: [
          Text('Connections', style: Theme.of(context).textTheme.headlineSmall),
          TextField(
            controller: _clientId,
            keyboardType: TextInputType.number,
            decoration: const InputDecoration(labelText: 'Strava client ID'),
          ),
          TextField(
            controller: _clientSecret,
            obscureText: true,
            decoration: const InputDecoration(
              labelText: 'Strava client secret (memory only)',
            ),
          ),
          FilledButton(
            onPressed: _strava == null
                ? null
                : () => _run(() async {
                      await _strava!.authorize(
                        clientId: _clientId.text.trim(),
                        clientSecret: _clientSecret.text,
                        redirectUrl: 'whoopcompanion://oauthredirect',
                      );
                      _clientSecret.clear();
                    }),
            child: const Text('Connect Strava'),
          ),
          const SizedBox(height: 16),
          Text('Health data', style: Theme.of(context).textTheme.titleLarge),
          OutlinedButton(
            onPressed: () => _run(() async {
              final health = _health ??= HealthKitService();
              final points = await health.read(
                DateTime.now().subtract(const Duration(days: 7)),
                DateTime.now(),
              );
              for (final point in points) {
                if (point.type != HealthDataType.SLEEP_ASLEEP &&
                    point.type != HealthDataType.SLEEP_DEEP &&
                    point.type != HealthDataType.SLEEP_REM) {
                  continue;
                }
                final duration =
                    point.dateTo.difference(point.dateFrom).inSeconds;
                if (duration > 0) {
                  await (await _db).appendSleepEpoch(
                    deviceId: 'health-${point.type.name}',
                    at: point.dateTo,
                    durationSeconds: duration,
                    stage: point.type.name,
                  );
                }
              }
              if (mounted) {
                setState(() {
                  _healthPoints = points;
                  _status = 'Read ${points.length} Health samples';
                });
              }
            }),
            child: const Text('Read Apple Health / Health Connect'),
          ),
          OutlinedButton(
            onPressed: _latestHr == null
                ? null
                : () => _run(() async {
                      final sample = _latestHr;
                      if (sample == null) {
                        return;
                      }
                      final health = _health ??= HealthKitService();
                      await health.writeSample(
                        type: HealthDataType.HEART_RATE,
                        value: sample.bpm.toDouble(),
                        start: sample.at,
                        end: sample.at.add(const Duration(seconds: 1)),
                        unit: HealthDataUnit.BEATS_PER_MINUTE,
                      );
                    }),
            child: const Text('Write latest HR sample to Health'),
          ),
          const SizedBox(height: 16),
          Text('AI Coach · bring your own key',
              style: Theme.of(context).textTheme.titleLarge),
          ListTile(
            contentPadding: EdgeInsets.zero,
            title: const Text('Configure secure API key and open chat'),
            subtitle: const Text(
              'Keys are stored in OS secure storage; chat sends a 14-day summary only after explicit consent.',
            ),
            trailing: const Icon(Icons.chevron_right),
            onTap: () => setState(() => _tab = 9),
          ),
          const SizedBox(height: 16),
          Text('Import history', style: Theme.of(context).textTheme.titleLarge),
          TextField(
            controller: _csv,
            minLines: 4,
            maxLines: 8,
            decoration: const InputDecoration(
              labelText: 'Paste NOOP / WHOOP CSV export',
              alignLabelWithHint: true,
              border: OutlineInputBorder(),
            ),
          ),
          OutlinedButton(
            onPressed: () => _run(() async {
              final count = await (await _db).importHistoricalCsv(_csv.text);
              if (mounted) {
                setState(() => _status = 'Archived $count CSV rows locally');
              }
            }),
            child: const Text('Import CSV rows locally'),
          ),
          _notice(
            'CSV content is archived locally; importing does not yet map provider-specific columns into charts.',
          ),
          const SizedBox(height: 12),
          _notice(BiometricsEngine.disclaimer),
        ],
      );

  Widget _metricCard(String title, String value) => Card(
        child: ListTile(
          title: Text(title),
          trailing: Text(value, style: Theme.of(context).textTheme.titleMedium),
        ),
      );

  Widget _notice(String text) => Padding(
        padding: const EdgeInsets.symmetric(vertical: 8),
        child: Text(text, style: Theme.of(context).textTheme.bodySmall),
      );

  Widget _errorView(Object error) => Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Text('Could not load this screen: $error'),
        ),
      );
}

class _DashboardData {
  const _DashboardData({
    required this.sensorRows,
    required this.liveRows,
    required this.sleepRows,
    required this.heartRate,
    required this.restingHr,
    required this.hrvMs,
    required this.recoveryScore,
    required this.cycleAnalysis,
    required this.strain,
    required this.sleepHours,
  });

  final List<Map<String, Object?>> sensorRows;
  final List<Map<String, Object?>> liveRows;
  final List<Map<String, Object?>> sleepRows;
  final int? heartRate;
  final double? restingHr;
  final double? hrvMs;
  final int? recoveryScore;
  final CyclePhaseAnalysis? cycleAnalysis;
  final double? strain;
  final double? sleepHours;
}

class _DailyCycleAccumulator {
  final hrv = <double>[];
  final restingRates = <double>[];
  final temperatures = <double>[];
}

class _FitnessBalance {
  const _FitnessBalance(this.ctl, this.atl, this.tsb);
  final List<FlSpot> ctl;
  final List<FlSpot> atl;
  final List<FlSpot> tsb;
}
