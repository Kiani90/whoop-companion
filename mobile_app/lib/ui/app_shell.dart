import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'package:archive/archive.dart';
import 'package:fl_chart/fl_chart.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart';
// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_tts/flutter_tts.dart';
import 'package:geolocator/geolocator.dart';
import 'package:health/health.dart';

import '../biometrics/biometrics_engine.dart';
import '../biometrics/circadian_planner.dart';
import '../biometrics/clinical_analytics.dart';
import '../ble/biofeedback_service.dart';
import '../ble/whoop_ble_service.dart';
import '../integrations/automation_engine.dart';
import '../integrations/healthkit_service.dart';
import '../integrations/strava_service.dart';
import '../protocol/whoop_fd4b.dart';
import '../storage/app_database.dart';
import 'advanced_performance_panel.dart';
import 'ai_coach_panel.dart';
import 'automation_panel.dart';
import 'biofeedback_panel.dart';
import 'clinical_analytics_panel.dart';
import 'circadian_planner_panel.dart';
import 'live_workout_coach.dart';
import 'lab_vault_panel.dart';
import 'metabolic_panel.dart';
import 'report_backup_panel.dart';
import 'screens/sleep_detail_screen.dart';
import 'screens/today_dashboard_screen.dart';
import 'trend_chart.dart';
import 'theme/app_theme.dart';
import 'widgets/premium_components.dart';

enum AlarmMode { exactTime, sleepGoal, inTheGreen }

enum _HealthSection { vitals, sleep, trends }

enum _TrainSection { live, strength, history }

enum _CoachPage {
  overview,
  journal,
  vault,
  reports,
  automation,
  settings,
  breathwork
}

double? _restingHrDelta(
  List<Map<String, Object?>> sensorRows,
  List<Map<String, Object?>> liveRows,
  List<double> healthValues,
) {
  final byDay = <String, double>{};
  for (final row in [...sensorRows, ...liveRows]) {
    final timestamp = row['hardware_timestamp_ms'] as int? ??
        row['sample_timestamp_ms'] as int?;
    final bpm = row['heart_rate_bpm'] as int?;
    if (timestamp == null || bpm == null) continue;
    final day = DateTime.fromMillisecondsSinceEpoch(timestamp, isUtc: true)
        .toIso8601String()
        .substring(0, 10);
    final previous = byDay[day];
    if (previous == null || bpm < previous) byDay[day] = bpm.toDouble();
  }
  final days = byDay.keys.toList()..sort();
  if (days.length >= 4) {
    final pastDays = days.take(days.length - 1).toList();
    final baseline = pastDays
        .skip(pastDays.length > 7 ? pastDays.length - 7 : 0)
        .map((day) => byDay[day]!)
        .toList();
    return byDay[days.last]! - _medianValue(baseline);
  }
  if (healthValues.length < 4) return null;
  return healthValues.first -
      _medianValue(healthValues.skip(1).take(7).toList());
}

double _medianValue(List<double> values) {
  final sorted = [...values]..sort();
  final middle = sorted.length ~/ 2;
  return sorted.length.isOdd
      ? sorted[middle]
      : (sorted[middle - 1] + sorted[middle]) / 2;
}

class AppShell extends StatefulWidget {
  const AppShell({super.key});

  @override
  State<AppShell> createState() => _AppShellState();
}

class _AppShellState extends State<AppShell> with WidgetsBindingObserver {
  static const _dashboardCacheDuration = Duration(minutes: 5);
  static const _titles = [
    'Today',
    'Health',
    'Train',
    'Alarm',
    'Coach',
  ];

  final _engine = BiometricsEngine();
  late final WorkoutTrimpAccumulator _workoutTrimp =
      WorkoutTrimpAccumulator(_engine);
  final _circadianPlanner = const CircadianPlanner();
  final _liveWorkoutCoach = const LiveWorkoutCoach();
  final _clinicalAnalytics = const ClinicalAnalytics();
  final _cycleTracker = const CyclePhaseTracker();
  final _clientId = TextEditingController();
  final _clientSecret = TextEditingController();
  final _journal = TextEditingController();
  final _caffeine = TextEditingController();
  final _csv = TextEditingController();
  final _tts = FlutterTts();
  final _workoutStopwatch = Stopwatch();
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
  Future<_DashboardData>? _dashboardFuture;
  DateTime? _dashboardCacheDate;
  DateTime? _dashboardCacheExpiresAt;
  List<HealthDataPoint> _healthPoints = [];
  StreamSubscription<HeartRateSample>? _hrSubscription;
  StreamSubscription<int>? _batterySubscription;
  StreamSubscription<bool>? _connectionStateSubscription;
  StreamSubscription<Fd4bCommandResponse>? _commandResponseSubscription;
  StreamSubscription<Position>? _positionSubscription;
  StreamSubscription<DateTime>? _singleTapSubscription;
  StreamSubscription<DateTime>? _doubleTapSubscription;
  StreamSubscription<DateTime>? _alarmFiredSubscription;
  Timer? _movementTimer;
  Timer? _alarmCheckTimer;
  double? _strainTargetCap;
  String? _lastWidgetSnapshot;
  String? _pendingWidgetSnapshot;
  HeartRateSample? _latestHr;
  int? _batteryPercent;
  bool _bleConnected = false;
  Fd4bCommandResponse? _lastFd4bResponse;
  String? _hapticCommandStatus;
  double? _latestStrain;
  double _latestRestingHeartRate = 55;
  final List<Position> _routePositions = [];
  final List<double> _liveHeartRateHistory = [];
  Position? _lastPosition;
  double _distanceMeters = 0;
  double? _paceSecondsPerKm;
  int _announcedKilometer = 0;
  int? _lastSpokenHrZone;
  bool _speechAvailable = false;
  String? _gpsStatus;
  String? _speechStatus;
  String? _status;
  int _tab = 0;
  _HealthSection _healthSection = _HealthSection.vitals;
  _TrainSection _trainSection = _TrainSection.live;
  _CoachPage _coachPage = _CoachPage.overview;
  int _trendPeriodDays = 7;
  bool _liveWorkoutStarted = false;
  int? _selectedNapMinutes;
  BiofeedbackSettings _biofeedbackSettings = const BiofeedbackSettings();
  AlarmMode _alarmMode = AlarmMode.exactTime;
  TimeOfDay _alarmTime = const TimeOfDay(hour: 7, minute: 0);
  TimeOfDay _bedtime = const TimeOfDay(hour: 22, minute: 30);
  double _sleepGoalHours = 8;
  double _greenThreshold = 67;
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
    _batterySubscription?.cancel();
    _connectionStateSubscription?.cancel();
    _commandResponseSubscription?.cancel();
    _positionSubscription?.cancel();
    _singleTapSubscription?.cancel();
    _doubleTapSubscription?.cancel();
    _alarmFiredSubscription?.cancel();
    _movementTimer?.cancel();
    _alarmCheckTimer?.cancel();
    unawaited(_tts.stop().catchError((Object error) {
      debugPrint('Could not stop workout voice cues: $error');
    }));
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
    final now = DateTime.now().toUtc();
    var nextCheck = scheduledAt;
    if (_alarmMode == AlarmMode.inTheGreen) {
      final windowStart = scheduledAt.subtract(const Duration(minutes: 30));
      nextCheck = now.isBefore(windowStart)
          ? windowStart
          : now.isBefore(scheduledAt)
              ? now.add(const Duration(minutes: 1))
              : scheduledAt;
    }
    final delay = nextCheck.difference(now);
    _alarmCheckTimer = Timer(
      delay.isNegative ? Duration.zero : delay,
      () => unawaited(_checkScheduledAlarm()),
    );
  }

  Future<void> _checkScheduledAlarm() async {
    try {
      final scheduledAt = await _automation.scheduledWakeUpAlarm();
      final now = DateTime.now().toUtc();
      if (_alarmMode == AlarmMode.inTheGreen &&
          scheduledAt != null &&
          now.isBefore(scheduledAt)) {
        final windowStart = scheduledAt.subtract(const Duration(minutes: 30));
        if (!now.isBefore(windowStart)) {
          final data = await _loadDashboard(await _db);
          if (data.recoveryScore != null &&
              data.recoveryScore! >= _greenThreshold) {
            final service = _ble;
            if (service != null) {
              await service.triggerAlarmNow(at: now);
            } else {
              await _handleAlarmFired(now, scheduledAt);
            }
            return;
          }
        }
        _scheduleAlarmCheck(scheduledAt);
        return;
      }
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
      if (mounted && _status == 'Working…') {
        setState(() => _status = 'Done');
      }
    } catch (error) {
      if (mounted) {
        setState(() {
          _status = 'Error: $error';
          final message = error.toString().toLowerCase();
          if (message.contains('os-level bond') ||
              message.contains('insufficientauthentication') ||
              message.contains('insufficientencryption')) {
            _hapticCommandStatus =
                'iOS OS Bond Required — pair once in official WHOOP app without forgetting in iOS Bluetooth Settings';
          }
        });
      }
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
    _bleConnected = service.isConnected;
    _batteryPercent = service.currentBatteryPercent;
    await _connectionStateSubscription?.cancel();
    _connectionStateSubscription = service.connectionStates.listen((connected) {
      if (!mounted) return;
      setState(() {
        _bleConnected = connected;
        _status = connected
            ? 'Strap reconnected'
            : 'Strap disconnected; reconnecting…';
      });
    });
    await _hrSubscription?.cancel();
    _hrSubscription = service.heartRates.listen((sample) {
      _biofeedback.addRrIntervals(sample.at, sample.rrIntervalsMs);
      final stressScore = _biofeedback.rrStressScore(sample.rrIntervalsMs);
      if (stressScore != null) {
        unawaited(_biofeedback.evaluateStress(stressScore, at: sample.at));
      }
      if (mounted) {
        setState(() {
          _latestHr = sample;
          if (_liveWorkoutStarted) {
            final totalTrimp = _workoutTrimp.addSample(
              at: sample.at,
              heartRate: sample.bpm.toDouble(),
              maxHeartRate: 190,
              restingHeartRate: _latestRestingHeartRate,
            );
            _liveHeartRateHistory.add(sample.bpm.toDouble());
            if (_liveHeartRateHistory.length > 300) {
              _liveHeartRateHistory.removeAt(0);
            }
            _latestStrain = _engine.strainIndex(totalTrimp);
          }
        });
        if (_liveWorkoutStarted) _announceHeartRateZone(sample.bpm);
      }
    });
    await _batterySubscription?.cancel();
    _batterySubscription = service.batteryPercent.listen((percent) {
      if (mounted) setState(() => _batteryPercent = percent);
    });
    await _commandResponseSubscription?.cancel();
    _commandResponseSubscription = service.commandResponses.listen((frame) {
      if (![
        commandRunHapticsPattern,
        commandRunHapticsPatternFallback,
        commandSetAlarmTime,
        commandGetAlarmTime,
        commandDisableAlarm,
        commandRunAlarm,
        commandGetHelloHarvard
      ].contains(frame.opcode)) {
        return;
      }
      if (mounted) {
        setState(() {
          _lastFd4bResponse = frame;
          if (frame.opcode == commandRunHapticsPattern ||
              frame.opcode == commandRunHapticsPatternFallback) {
            _hapticCommandStatus =
                frame.acknowledged ? 'HAPTICS_FIRED / ACK' : 'NACK';
          }
        });
      }
    });
    await _singleTapSubscription?.cancel();
    _singleTapSubscription = service.singleTaps.listen((at) {
      unawaited(_handleAlarmSnoozed(at));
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

  void _invalidateDashboard() {
    _dashboardFuture = null;
    _dashboardCacheDate = null;
    _dashboardCacheExpiresAt = null;
  }

  Future<void> _syncHistory() async {
    final service = _ble;
    if (service == null) return;
    await service.startHistoricalSync();
    _invalidateDashboard();
  }

  Future<void> _handleAlarmFired(DateTime at, DateTime? scheduledAt) async {
    try {
      _alarmCheckTimer?.cancel();
      _alarmCheckTimer = null;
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

  Future<void> _handleAlarmSnoozed(DateTime at) async {
    final service = _ble;
    if (service == null) return;
    final wakeAt = at.add(const Duration(minutes: 9));
    try {
      await _automation.scheduleWakeUpAlarm(wakeAt);
      await service.setAlarm(wakeAt);
      _scheduleAlarmCheck(wakeAt);
      if (mounted) {
        setState(() => _status = 'Strap tap detected; snoozed for 9 minutes.');
      }
    } catch (error) {
      if (mounted) {
        setState(() => _status = 'Could not snooze the strap alarm: $error');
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
    _lastFd4bResponse = null;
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
    _lastFd4bResponse = null;
    await _ble!.disableAlarm();
    await _automation.cancelScheduledWakeUpAlarm();
    _scheduleAlarmCheck(null);
    if (mounted) setState(() => _selectedNapMinutes = null);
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
        return _healthTab(db);
      case 2:
        return _train(db);
      case 3:
        return _alarm();
      case 4:
        return _coach(db);
      default:
        return _today(db);
    }
  }

  Future<void> _showStrapControls(AppDatabase db) async {
    await showModalBottomSheet<void>(
      context: context,
      backgroundColor: AppTheme.surface,
      showDragHandle: true,
      builder: (sheetContext) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 4, 16, 20),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Align(
                alignment: Alignment.centerLeft,
                child: Text(
                  _ble == null ? 'Connect your strap' : 'Strap controls',
                  style: Theme.of(context).textTheme.titleLarge,
                ),
              ),
              const SizedBox(height: 8),
              ListTile(
                leading: Icon(
                  _ble == null ? Icons.bluetooth_searching : Icons.sync,
                  color: AppTheme.cyan,
                ),
                title: Text(_ble == null ? 'Connect strap' : 'Sync history'),
                subtitle: Text(
                  _ble == null
                      ? 'Find and connect to a nearby supported strap'
                      : 'Import newly captured records to this device',
                ),
                onTap: () {
                  Navigator.pop(sheetContext);
                  _run(() async {
                    if (_ble == null) {
                      await _connect();
                    } else {
                      await _syncHistory();
                    }
                  });
                },
              ),
              ListTile(
                leading: const Icon(Icons.vibration, color: AppTheme.violet),
                title: const Text('Test wrist buzz'),
                subtitle: Text(
                  _ble == null ? 'Connect first' : 'Send a short test pulse',
                ),
                enabled: _ble != null,
                onTap: _ble == null
                    ? null
                    : () {
                        Navigator.pop(sheetContext);
                        _run(_ble!.testHaptic);
                      },
              ),
              if (_ble != null)
                ListTile(
                  leading:
                      const Icon(Icons.battery_5_bar, color: AppTheme.cyan),
                  title: const Text('Battery'),
                  trailing: Text(
                    _batteryPercent == null
                        ? 'Waiting for reading'
                        : '$_batteryPercent%',
                  ),
                ),
              if (_ble != null)
                ListTile(
                  leading: const Icon(Icons.info_outline, color: AppTheme.cyan),
                  title: const Text('Firmware'),
                  trailing: Text(_ble!.firmwareVersion ?? 'Not reported'),
                ),
              if (_ble != null)
                const ListTile(
                  leading: Icon(Icons.watch, color: AppTheme.cyan),
                  title: Text('Wrist detection'),
                  trailing: Text('Not reported by strap'),
                ),
              if (_ble != null)
                const ListTile(
                  leading:
                      Icon(Icons.battery_charging_full, color: AppTheme.cyan),
                  title: Text('Charging status'),
                  trailing: Text('Not reported by strap'),
                ),
            ],
          ),
        ),
      ),
    );
  }

  Future<void> _showQuickActions(AppDatabase db) async {
    await showModalBottomSheet<void>(
      context: context,
      backgroundColor: AppTheme.surface,
      showDragHandle: true,
      builder: (sheetContext) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 20),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Align(
                alignment: Alignment.centerLeft,
                child: Text(
                  'Quick actions',
                  style: Theme.of(context).textTheme.titleLarge,
                ),
              ),
              ListTile(
                leading: const Icon(Icons.play_circle_outline,
                    color: AppTheme.emerald),
                title: const Text('Start Live Workout'),
                subtitle: const Text('Open the live training view'),
                onTap: () {
                  Navigator.pop(sheetContext);
                  HapticFeedback.lightImpact();
                  final wasStarted = _liveWorkoutStarted;
                  setState(() {
                    _tab = 2;
                    _trainSection = _TrainSection.live;
                  });
                  if (!wasStarted) unawaited(_toggleLiveWorkout());
                },
              ),
              ListTile(
                leading: const Icon(Icons.edit_note, color: AppTheme.cyan),
                title: const Text('Log Habit / Caffeine'),
                subtitle: const Text('Add a journal note or caffeine dose'),
                onTap: () {
                  Navigator.pop(sheetContext);
                  _showQuickLogDialog(db);
                },
              ),
              ListTile(
                leading: const Icon(Icons.vibration, color: AppTheme.violet),
                title: const Text('Test Wrist Buzz'),
                subtitle: Text(_ble == null
                    ? 'Connect a strap first'
                    : 'Send a short test pulse'),
                enabled: _ble != null,
                onTap: _ble == null
                    ? null
                    : () {
                        Navigator.pop(sheetContext);
                        _run(_ble!.testHaptic);
                      },
              ),
              ListTile(
                leading: const Icon(Icons.sync, color: AppTheme.amber),
                title: const Text('Sync Now'),
                subtitle: Text(_ble == null
                    ? 'Connect and sync strap'
                    : 'Sync strap history'),
                onTap: () {
                  Navigator.pop(sheetContext);
                  _run(() async {
                    if (_ble == null) {
                      await _connect();
                    } else {
                      await _syncHistory();
                    }
                  });
                },
              ),
            ],
          ),
        ),
      ),
    );
  }

  Future<void> _showQuickLogDialog(AppDatabase db) async {
    final habitController = TextEditingController();
    final caffeineController = TextEditingController();
    try {
      final result = await showDialog<(String, String)>(
        context: context,
        builder: (dialogContext) => AlertDialog(
          title: const Text('Log habit or caffeine'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              TextField(
                controller: habitController,
                autofocus: true,
                decoration: const InputDecoration(
                  labelText: 'Habit, mood, or note',
                ),
              ),
              const SizedBox(height: 12),
              TextField(
                controller: caffeineController,
                keyboardType:
                    const TextInputType.numberWithOptions(decimal: true),
                decoration: const InputDecoration(
                  labelText: 'Caffeine amount (mg, optional)',
                ),
              ),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialogContext),
              child: const Text('Cancel'),
            ),
            HapticActionButton(
              label: 'Save',
              icon: Icons.check,
              onPressed: () => Navigator.pop(
                dialogContext,
                (habitController.text.trim(), caffeineController.text.trim()),
              ),
            ),
          ],
        ),
      );
      if (result == null) return;
      final habit = result.$1;
      final caffeine = result.$2.isEmpty ? null : double.tryParse(result.$2);
      if (habit.isEmpty && result.$2.isEmpty) {
        if (mounted) {
          setState(() => _status = 'Add a habit note or caffeine amount.');
        }
        return;
      }
      if (result.$2.isNotEmpty &&
          (caffeine == null || !caffeine.isFinite || caffeine <= 0)) {
        if (mounted) {
          setState(
              () => _status = 'Caffeine amount must be greater than zero.');
        }
        return;
      }
      await _run(() async {
        if (habit.isNotEmpty) {
          await db.appendJournal(category: 'daily', value: habit);
        }
        if (caffeine != null) {
          await db.appendCaffeine(caffeine);
        }
      });
    } finally {
      habitController.dispose();
      caffeineController.dispose();
    }
  }

  Future<void> _pickHistoricalImport() async {
    final result = await FilePicker.platform.pickFiles(
      type: FileType.custom,
      allowedExtensions: const ['db', 'sqlite', 'csv', 'zip'],
      withData: true,
    );
    if (result == null || result.files.isEmpty) return;
    final picked = result.files.single;
    final bytes = picked.bytes ??
        (picked.path == null ? null : await File(picked.path!).readAsBytes());
    if (bytes == null || bytes.isEmpty) {
      throw StateError('The selected import file could not be read');
    }

    final database = await _db;
    final extension = picked.extension?.toLowerCase();
    var count = 0;
    if (extension == 'db' || extension == 'sqlite') {
      count = await database.importSqliteBytes(
        bytes,
        sourceName: picked.name,
      );
    } else if (extension == 'csv') {
      count = await database.importHistoricalCsv(
        utf8.decode(bytes),
        sourceName: picked.name,
      );
    } else if (extension == 'zip') {
      final bundle = ZipDecoder().decodeBytes(bytes);
      var foundCsv = false;
      for (final entry in bundle.files) {
        if (!entry.isFile || !entry.name.toLowerCase().endsWith('.csv')) {
          continue;
        }
        foundCsv = true;
        final content = entry.content;
        count += await database.importHistoricalCsv(
          utf8.decode(content),
          sourceName: '${picked.name}:${entry.name}',
        );
      }
      if (!foundCsv) {
        throw const FormatException('ZIP contains no CSV data files');
      }
    } else {
      throw FormatException('Unsupported import format: $extension');
    }
    _invalidateDashboard();
    if (mounted) {
      setState(() {
        _status =
            'Imported $count historical rows from ${picked.name}; source records are retained locally.';
      });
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
              title: Text(
                _titles[_tab],
                style: Theme.of(context).textTheme.titleLarge?.copyWith(
                      fontWeight: FontWeight.w700,
                      letterSpacing: -0.3,
                    ),
              ),
              actions: [
                Padding(
                  padding: const EdgeInsets.only(right: 12),
                  child: StrapStatusPill(
                    connected: _bleConnected,
                    heartRate: _latestHr?.bpm,
                    batteryPercent: _batteryPercent,
                    onTap: () => _showStrapControls(db),
                  ),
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
            floatingActionButton: _tab == 0
                ? FloatingActionButton.extended(
                    onPressed: () {
                      HapticFeedback.lightImpact();
                      _showQuickActions(db);
                    },
                    icon: const Icon(Icons.add),
                    label: const Text('Quick add'),
                  )
                : null,
            bottomNavigationBar: NavigationBar(
              selectedIndex: _tab,
              onDestinationSelected: (index) {
                HapticFeedback.lightImpact();
                setState(() => _tab = index);
              },
              destinations: const [
                NavigationDestination(
                  icon: Icon(Icons.today_outlined),
                  selectedIcon: Icon(Icons.today),
                  label: 'Today',
                ),
                NavigationDestination(
                  icon: Icon(Icons.monitor_heart_outlined),
                  selectedIcon: Icon(Icons.monitor_heart),
                  label: 'Health',
                ),
                NavigationDestination(
                  icon: Icon(Icons.fitness_center_outlined),
                  selectedIcon: Icon(Icons.fitness_center),
                  label: 'Train',
                ),
                NavigationDestination(
                  icon: Icon(Icons.alarm_outlined),
                  selectedIcon: Icon(Icons.alarm),
                  label: 'Alarm',
                ),
                NavigationDestination(
                  icon: Icon(Icons.auto_awesome_outlined),
                  selectedIcon: Icon(Icons.auto_awesome),
                  label: 'Coach',
                ),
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
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 104),
            children: [
              Text(
                DateTime.now().toLocal().toIso8601String().substring(0, 10),
                style: Theme.of(context).textTheme.bodySmall?.copyWith(
                      color: const Color(0xff9aa6ba),
                      letterSpacing: 0.6,
                    ),
              ),
              const SizedBox(height: 4),
              Text(
                'Your day, at a glance',
                style: Theme.of(context).textTheme.headlineSmall?.copyWith(
                      fontWeight: FontWeight.w700,
                      letterSpacing: -0.5,
                    ),
              ),
              const SizedBox(height: 16),
              TodayDashboardScreen(
                recovery: data.recoveryScore,
                strain: data.strain,
                sleepPerformance: data.sleepHours == null
                    ? null
                    : (data.sleepHours! / 7.5 * 100).clamp(0, 100).toDouble(),
                heartRate: data.heartRate,
                sleepHours: data.sleepHours,
                factors: _todayRecoveryFactors(data),
                zoneMinutes: _todayZoneMinutes(data),
                sleepDebtMinutes: _healthSleepDebtMinutes(),
                bedtime: _bedtime,
                wakeWindowStart: _plannedAlarm()
                    .toLocal()
                    .subtract(const Duration(minutes: 30)),
                wakeWindowEnd:
                    _plannedAlarm().toLocal().add(const Duration(minutes: 30)),
                activeCalories: _healthValueByName('active_energy'),
                onOpenSleep: () {
                  HapticFeedback.lightImpact();
                  setState(() {
                    _tab = 1;
                    _healthSection = _HealthSection.sleep;
                  });
                },
              ),
              const SizedBox(height: 14),
              GlassCard(
                padding: const EdgeInsets.all(14),
                child: Row(
                  children: [
                    Icon(
                      data.illnessRadar.elevated
                          ? Icons.warning_amber_rounded
                          : Icons.health_and_safety_outlined,
                      color: data.illnessRadar.elevated
                          ? AppTheme.amber
                          : AppTheme.cyan,
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            'Illness & overtraining radar',
                            style: Theme.of(context).textTheme.titleSmall,
                          ),
                          Text(
                            data.illnessRadar.score == null
                                ? 'More baseline data needed'
                                : data.illnessRadar.elevated
                                    ? 'Several recovery metrics are outside baseline'
                                    : 'No multi-metric warning pattern detected',
                            style: Theme.of(context).textTheme.bodySmall,
                          ),
                        ],
                      ),
                    ),
                    Text(
                      data.illnessRadar.score == null
                          ? '—'
                          : '${data.illnessRadar.score}%',
                      style: Theme.of(context).textTheme.titleMedium,
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 14),
              GlassCard(
                padding: const EdgeInsets.all(16),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Expanded(
                          child: Text(
                            'Streaks & badges',
                            style: Theme.of(context).textTheme.titleMedium,
                          ),
                        ),
                        if (data.recoveryScore != null)
                          _badgeChip(
                            data.recoveryScore! >= 67
                                ? 'Recovery ready'
                                : 'Recovery reset',
                            data.recoveryScore! >= 67
                                ? AppTheme.emerald
                                : AppTheme.amber,
                          ),
                      ],
                    ),
                    const SizedBox(height: 12),
                    _journalStreak(db),
                    const SizedBox(height: 8),
                    Wrap(
                      spacing: 8,
                      children: [
                        if (data.sleepHours != null &&
                            data.sleepHours! >= _sleepGoalHours)
                          _badgeChip('Sleep goal', AppTheme.violet),
                        if (_strainTargetCap != null)
                          _badgeChip('Smart target', AppTheme.cyan),
                        if (data.sleepHours == null &&
                            _strainTargetCap == null &&
                            data.recoveryScore == null)
                          const Text(
                            'Your consistency badges will appear here.',
                            style: TextStyle(color: Color(0xff8994a6)),
                          ),
                      ],
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 14),
              _journalSummary(db),
              if (_strainTargetCap != null)
                _metricCard(
                  'Automated strain target cap',
                  '${_strainTargetCap!.toStringAsFixed(1)} / 21',
                ),
              const SizedBox(height: 16),
              _notice(BiometricsEngine.disclaimer),
            ],
          );
        },
      );

  List<RecoveryFactor> _todayRecoveryFactors(_DashboardData data) {
    final hrvDelta = data.hrvDeltaMs;
    final rhrDelta = data.restingHrDeltaBpm;
    final respDelta = data.respiratoryRateDelta;
    final tempDelta = data.temperatureDeltaC;
    final sleepPerformance =
        data.sleepHours == null ? null : data.sleepHours! / 7.5 * 100;
    return [
      RecoveryFactor(
        label: 'HRV · RMSSD',
        value: data.hrvMs,
        unit: 'ms',
        progress: data.hrvMs == null ? null : data.hrvMs! / 100,
        baselineDelta: hrvDelta == null
            ? null
            : '${hrvDelta >= 0 ? '+' : ''}${hrvDelta.round()} ms',
        status: hrvDelta == null
            ? 'Personal baseline pending'
            : hrvDelta >= 0
                ? 'Above personal baseline'
                : 'Below personal baseline',
        color: AppTheme.cyan,
      ),
      RecoveryFactor(
        label: 'Resting heart rate',
        value: data.restingHr,
        unit: 'bpm',
        progress: data.restingHr == null
            ? null
            : (1 - ((data.restingHr! - 40) / 80).clamp(0, 1)).toDouble(),
        baselineDelta: rhrDelta == null
            ? null
            : '${rhrDelta >= 0 ? '+' : ''}${rhrDelta.round()} bpm',
        status: rhrDelta == null
            ? 'Baseline comparison unavailable'
            : rhrDelta <= 0
                ? 'At or below baseline'
                : 'Above personal baseline',
        color: AppTheme.emerald,
      ),
      RecoveryFactor(
        label: 'Respiratory rate',
        value: data.respiratoryRate,
        unit: '/min',
        progress:
            data.respiratoryRate == null ? null : data.respiratoryRate! / 30,
        baselineDelta: respDelta == null
            ? null
            : '${respDelta >= 0 ? '+' : ''}${respDelta.toStringAsFixed(1)}',
        status: respDelta == null
            ? 'Baseline comparison unavailable'
            : respDelta <= 0
                ? 'At or below baseline'
                : 'Above personal baseline',
        color: AppTheme.violet,
      ),
      RecoveryFactor(
        label: 'Skin temperature',
        value: tempDelta,
        unit: '°C Δ',
        progress: tempDelta == null
            ? null
            : ((0.5 - tempDelta.abs()) / 0.5).clamp(0, 1).toDouble(),
        baselineDelta: tempDelta == null
            ? null
            : '${tempDelta >= 0 ? '+' : ''}${tempDelta.toStringAsFixed(2)}°',
        status: tempDelta == null
            ? 'Baseline comparison unavailable'
            : tempDelta.abs() < 0.3
                ? 'Near personal baseline'
                : 'Shift from personal baseline',
        color: AppTheme.amber,
      ),
      RecoveryFactor(
        label: 'Sleep performance',
        value: sleepPerformance,
        unit: '%',
        progress: sleepPerformance == null
            ? null
            : sleepPerformance.clamp(0, 100) / 100,
        status: sleepPerformance == null
            ? 'No sleep-stage data'
            : sleepPerformance >= 100
                ? 'Sleep need met'
                : 'Compared with 7.5 h base need',
        color: AppTheme.violet,
      ),
    ];
  }

  List<double> _todayZoneMinutes(_DashboardData data) {
    final todayStart = DateTime.now();
    final midnight = DateTime(todayStart.year, todayStart.month, todayStart.day)
        .toUtc()
        .millisecondsSinceEpoch;
    final samples = <(int, int)>[
      for (final row in data.sensorRows)
        if (row['hardware_timestamp_ms'] is int &&
            row['heart_rate_bpm'] is int &&
            (row['hardware_timestamp_ms'] as int) >= midnight)
          (row['hardware_timestamp_ms'] as int, row['heart_rate_bpm'] as int),
      for (final row in data.liveRows)
        if (row['sample_timestamp_ms'] is int &&
            row['heart_rate_bpm'] is int &&
            (row['sample_timestamp_ms'] as int) >= midnight)
          (row['sample_timestamp_ms'] as int, row['heart_rate_bpm'] as int),
    ]..sort((a, b) => a.$1.compareTo(b.$1));
    final minutes = List<double>.filled(5, 0);
    for (var index = 1; index < samples.length; index++) {
      final elapsedSeconds = (samples[index].$1 - samples[index - 1].$1) / 1000;
      if (elapsedSeconds <= 0 || elapsedSeconds > 30) continue;
      final zone = _hrZone(samples[index - 1].$2);
      minutes[zone - 1] += elapsedSeconds / 60;
    }
    return minutes;
  }

  Widget _badgeChip(String label, Color color) => Chip(
        avatar: Icon(Icons.stars, size: 15, color: color),
        label: Text(label),
        visualDensity: VisualDensity.compact,
        side: BorderSide(color: color.withAlpha(90)),
      );

  Widget _journalStreak(AppDatabase db) =>
      FutureBuilder<List<Map<String, Object?>>>(
        future: db.recentJournalEntries(limit: 100),
        builder: (context, snapshot) {
          if (snapshot.hasError) {
            return const Text('Journal streak unavailable');
          }
          final dates = <String>{};
          for (final entry in snapshot.data ?? const []) {
            final timestamp = entry['created_at_ms'] as int?;
            if (timestamp == null) continue;
            dates.add(
              DateTime.fromMillisecondsSinceEpoch(timestamp, isUtc: true)
                  .toLocal()
                  .toIso8601String()
                  .substring(0, 10),
            );
          }
          var day = DateTime.now();
          String key(DateTime value) =>
              value.toIso8601String().substring(0, 10);
          if (!dates.contains(key(day))) {
            day = day.subtract(const Duration(days: 1));
          }
          var streak = 0;
          while (dates.contains(key(day)) && streak < 365) {
            streak++;
            day = day.subtract(const Duration(days: 1));
          }
          return Row(
            children: [
              const Icon(Icons.local_fire_department,
                  color: AppTheme.amber, size: 20),
              const SizedBox(width: 8),
              Text(
                streak == 0
                    ? 'Start a journal streak today'
                    : '$streak-day journal streak',
                style: Theme.of(context).textTheme.bodyMedium,
              ),
            ],
          );
        },
      );

  Widget _journalSummary(AppDatabase db) =>
      FutureBuilder<List<Map<String, Object?>>>(
        future: db.recentJournalEntries(limit: 1),
        builder: (context, snapshot) {
          final latest =
              snapshot.data?.isNotEmpty == true ? snapshot.data!.first : null;
          return GlassCard(
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    const Icon(Icons.menu_book_outlined, color: AppTheme.cyan),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text('Daily journal',
                          style: Theme.of(context).textTheme.titleMedium),
                    ),
                    TextButton(
                      onPressed: () => _showQuickLogDialog(db),
                      child: const Text('Add'),
                    ),
                  ],
                ),
                Text(
                  latest == null
                      ? 'Capture a habit, mood, or note to spot patterns over time.'
                      : latest['value'] as String,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                        color: const Color(0xffc3ccda),
                      ),
                ),
              ],
            ),
          );
        },
      );

  Future<_DashboardData> _loadDashboard(AppDatabase db) {
    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);
    final cached = _dashboardFuture;
    final cacheExpiresAt = _dashboardCacheExpiresAt;
    if (cached != null &&
        _dashboardCacheDate == today &&
        (cacheExpiresAt == null || now.isBefore(cacheExpiresAt))) {
      return cached;
    }

    final load = _loadDashboardData(db, today);
    _dashboardFuture = load;
    _dashboardCacheDate = today;
    _dashboardCacheExpiresAt = null;
    load.then<void>(
      (_) {
        if (identical(_dashboardFuture, load)) {
          _dashboardCacheExpiresAt =
              DateTime.now().add(_dashboardCacheDuration);
        }
      },
      onError: (Object error, StackTrace stackTrace) {
        if (identical(_dashboardFuture, load)) _invalidateDashboard();
      },
    );
    return load;
  }

  Future<_DashboardData> _loadDashboardData(
    AppDatabase db,
    DateTime todayDate,
  ) async {
    final sensorRows = await db.recentSensorTicks(limit: 20000);
    final liveRows = await db.recentRealtimeHeartRates(limit: 3000);
    final sleepRows = await db.recentSleepEpochs(limit: 5000);
    final vo2Rows = await db.vo2SamplesBetween(
      DateTime.now().toUtc().subtract(const Duration(days: 90)),
      DateTime.now().toUtc().add(const Duration(days: 1)),
    );
    final rates = <int>[
      for (final row in sensorRows)
        if (row['heart_rate_bpm'] is int) row['heart_rate_bpm'] as int,
      for (final row in liveRows)
        if (row['heart_rate_bpm'] is int) row['heart_rate_bpm'] as int,
    ];
    final now = DateTime.now();
    final recoveryHistory = await _dailyRecoveryHistory(db, todayDate);
    DailyRecoverySample? todayRecovery;
    for (final sample in recoveryHistory) {
      final date = sample.date.toLocal();
      if (date.year == todayDate.year &&
          date.month == todayDate.month &&
          date.day == todayDate.day) {
        todayRecovery = sample;
        break;
      }
    }
    final latestLiveAt = _latestHr?.at.toLocal();
    final liveRr = latestLiveAt != null &&
            latestLiveAt.year == todayDate.year &&
            latestLiveAt.month == todayDate.month &&
            latestLiveAt.day == todayDate.day
        ? _latestHr!.rrIntervalsMs
        : const <int>[];
    final liveHrv = liveRr.length < 2 ? null : _engine.hrvFromRr(liveRr);
    final hrv = liveHrv != null && liveHrv.acceptedIntervals >= 2
        ? liveHrv.rmssdMs
        : todayRecovery?.hrvMs;
    var hrvBaseline = [
      for (final row in sensorRows)
        if (_rrFromRow(row).length >= 2)
          if (_engine.hrvFromRr(_rrFromRow(row)).acceptedIntervals >= 2)
            _engine.hrvFromRr(_rrFromRow(row)).rmssdMs,
    ];
    final restingHr = todayRecovery?.restingHrBpm;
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
    var previousRecoveryDays = recoveryHistory
        .where((sample) => DateTime(sample.date.toLocal().year,
                sample.date.toLocal().month, sample.date.toLocal().day)
            .isBefore(todayDate))
        .toList();
    if (cycleAnalysis?.phase == CyclePhase.luteal) {
      final completeBaseline = previousRecoveryDays
          .where(
              (sample) => sample.hrvMs != null && sample.restingHrBpm != null)
          .toList();
      if (completeBaseline.isNotEmpty) {
        final hrvMedian = _medianValue(
            completeBaseline.map((sample) => sample.hrvMs!).toList());
        final rhrMedian = _medianValue(
            completeBaseline.map((sample) => sample.restingHrBpm!).toList());
        if (hrvMedian > 0) {
          final hrvScale = cycleAnalysis!.expectedHrvMs / hrvMedian;
          final rhrOffset = cycleAnalysis.expectedRestingHrBpm - rhrMedian;
          previousRecoveryDays = [
            for (final sample in previousRecoveryDays)
              DailyRecoverySample(
                date: sample.date,
                hrvMs: sample.hrvMs == null ? null : sample.hrvMs! * hrvScale,
                restingHrBpm: sample.restingHrBpm == null
                    ? null
                    : sample.restingHrBpm! + rhrOffset,
              ),
          ];
        }
      }
    }
    final recovery = _engine
        .recoveryFromDailyHistory(
          today: todayDate,
          hrvMs: hrv,
          restingHrBpm: restingHr,
          previousDays: previousRecoveryDays,
        )
        ?.score;
    final todayStartMs =
        DateTime(now.year, now.month, now.day).toUtc().millisecondsSinceEpoch;
    final todayHeartSamples = <(int, double)>[
      for (final row in sensorRows)
        if ((row['hardware_timestamp_ms'] as int? ?? 0) >= todayStartMs &&
            row['hardware_timestamp_ms'] is int &&
            row['heart_rate_bpm'] is int)
          (
            row['hardware_timestamp_ms'] as int,
            (row['heart_rate_bpm'] as int).toDouble()
          ),
      for (final row in liveRows)
        if ((row['sample_timestamp_ms'] as int? ?? 0) >= todayStartMs &&
            row['sample_timestamp_ms'] is int &&
            row['heart_rate_bpm'] is int)
          (
            row['sample_timestamp_ms'] as int,
            (row['heart_rate_bpm'] as int).toDouble()
          ),
    ]..sort((a, b) => a.$1.compareTo(b.$1));
    final todayRates = todayHeartSamples.map((sample) => sample.$2).toList();
    _latestRestingHeartRate = restingHr ?? 55;
    final strain = _engine.strainIndex(
      _engine.edwardsTrimp(
        todayRates,
        190,
        restingHeartRate: _latestRestingHeartRate,
        sampleDurationsMinutes: sampleDurationsMinutes(
          todayHeartSamples.map((sample) => sample.$1).toList(),
        ),
      ),
    );
    final temperatureValues = [
      for (final row in sensorRows)
        if (row['skin_temperature_c'] is num)
          (row['skin_temperature_c'] as num).toDouble(),
    ];
    final healthTemperatureValues =
        _healthValues(HealthDataType.BODY_TEMPERATURE)
            .map((value) => value.$2)
            .toList();
    final temperatureHistory = temperatureValues.length >= 3
        ? temperatureValues
        : healthTemperatureValues;
    final temperatureDeviation = temperatureHistory.length < 3
        ? null
        : _engine.skinTemperatureDeviation(
            temperatureHistory.first,
            temperatureHistory.skip(1).toList(),
          );
    final respirationIntervals = <int>[
      for (final row in sensorRows.take(100).toList().reversed)
        ..._rrFromRow(row),
      ...?_latestHr?.rrIntervalsMs,
    ];
    final currentRespiration =
        _engine.respiratoryRateFromRr(respirationIntervals) ??
            _healthValue(HealthDataType.RESPIRATORY_RATE);
    final baselineRespiration = _healthValues(HealthDataType.RESPIRATORY_RATE)
        .skip(1)
        .map((value) => value.$2)
        .toList();
    final respirationDelta =
        currentRespiration == null || baselineRespiration.length < 2
            ? null
            : currentRespiration - _medianValue(baselineRespiration);
    final baselineHrvValue =
        hrvBaseline.length < 2 ? null : _medianValue(hrvBaseline);
    final hrvDeltaMs =
        hrv == null || baselineHrvValue == null ? null : hrv - baselineHrvValue;
    final restingHrHistory = _healthValues(HealthDataType.RESTING_HEART_RATE)
        .map((value) => value.$2)
        .toList();
    final restingHrDelta =
        _restingHrDelta(sensorRows, liveRows, restingHrHistory);
    final illnessRadar = _engine.assessMultiMetricIllness(
      restingHrDeltaBpm: restingHrDelta,
      temperatureDeviationC: temperatureDeviation,
      hrvToBaselineRatio:
          hrv == null || baselineHrvValue == null || baselineHrvValue <= 0
              ? null
              : hrv / baselineHrvValue,
      respiratoryRateDelta: respirationDelta,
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
    _latestStrain = _liveWorkoutStarted
        ? _engine.strainIndex(_workoutTrimp.totalTrimp)
        : strain;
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
      hasStrainSamples: todayRates.isNotEmpty,
      illnessRadar: illnessRadar,
      vo2MaxSamples: [
        for (final row in vo2Rows)
          if (row['vo2_max'] is num) (row['vo2_max'] as num).toDouble(),
      ],
      sleepHours: sleepHours,
      hrvDeltaMs: hrvDeltaMs,
      restingHrDeltaBpm: restingHrDelta,
      respiratoryRate: currentRespiration,
      respiratoryRateDelta: respirationDelta,
      temperatureDeltaC: temperatureDeviation,
    );
    unawaited(_publishWidgetScores(data));
    return data;
  }

  Future<List<DailyRecoverySample>> _dailyRecoveryHistory(
    AppDatabase db,
    DateTime today,
  ) async {
    final history = <DailyRecoverySample>[];
    for (final date in recoveryHistoryDays(today)) {
      final start = DateTime(date.year, date.month, date.day);
      final end = DateTime(date.year, date.month, date.day + 1);
      final sensorRows = await db.sensorSamplesBetween(start, end);
      final liveRows = await db.realtimeSamplesBetween(start, end);
      final daily = _RecoveryDayAccumulator();

      void addRow(Map<String, Object?> row) {
        final bpm = row['heart_rate_bpm'];
        if (bpm is num && bpm > 0) daily.heartRates.add(bpm.toDouble());
        final rr = _rrFromRow(row);
        if (rr.length >= 2) {
          final summary = _engine.hrvFromRr(rr);
          if (summary.acceptedIntervals >= 2) {
            daily.hrvValues.add(summary.rmssdMs);
          }
        }
      }

      for (final row in sensorRows) {
        addRow(row);
      }
      for (final row in liveRows) {
        addRow(row);
      }
      for (final point in _healthPoints) {
        final pointDate = point.dateTo.toLocal();
        if (pointDate.year != date.year ||
            pointDate.month != date.month ||
            pointDate.day != date.day ||
            point.value is! NumericHealthValue) {
          continue;
        }
        final value =
            (point.value as NumericHealthValue).numericValue.toDouble();
        if (!value.isFinite || value <= 0) continue;
        if (point.type == HealthDataType.HEART_RATE_VARIABILITY_RMSSD) {
          daily.hrvValues.add(value);
        } else if (point.type == HealthDataType.RESTING_HEART_RATE) {
          daily.healthRestingRates.add(value);
        }
      }

      history.add(
        DailyRecoverySample(
          date: date,
          hrvMs: daily.hrvValues.isEmpty ? null : _medianValue(daily.hrvValues),
          restingHrBpm: daily.healthRestingRates.isNotEmpty
              ? _medianValue(daily.healthRestingRates)
              : daily.heartRates.isEmpty
                  ? null
                  : daily.heartRates.reduce(
                      (first, second) => first < second ? first : second),
        ),
      );
    }
    return history;
  }

  Widget _healthTab(AppDatabase db) => Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 4),
            child: SegmentPills<_HealthSection>(
              options: const [
                SegmentOption(_HealthSection.vitals, 'Vitals'),
                SegmentOption(_HealthSection.sleep, 'Sleep'),
                SegmentOption(_HealthSection.trends, 'Trends'),
              ],
              selected: _healthSection,
              onSelected: (section) {
                setState(() => _healthSection = section);
              },
            ),
          ),
          Expanded(
            child: AnimatedSwitcher(
              duration: const Duration(milliseconds: 220),
              child: KeyedSubtree(
                key: ValueKey(_healthSection),
                child: _monitor(db),
              ),
            ),
          ),
        ],
      );

  Widget _monitor(AppDatabase db) => FutureBuilder<_DashboardData>(
        future: _loadDashboard(db),
        builder: (context, snapshot) {
          if (snapshot.hasError) return _errorView(snapshot.error!);
          if (!snapshot.hasData) {
            return const Center(child: CircularProgressIndicator());
          }
          final data = snapshot.data!;
          final cutoff = DateTime.now()
              .toUtc()
              .subtract(Duration(
                days: _healthSection == _HealthSection.trends
                    ? _trendPeriodDays
                    : 7,
              ))
              .millisecondsSinceEpoch;
          final sensorRows = data.sensorRows.reversed.where((row) {
            final timestamp = row['hardware_timestamp_ms'] as int?;
            return timestamp != null && timestamp >= cutoff;
          }).toList();
          final liveRows = data.liveRows.reversed.where((row) {
            final timestamp = row['sample_timestamp_ms'] as int?;
            return timestamp != null && timestamp >= cutoff;
          }).toList();
          final rates = [
            for (final row in sensorRows)
              if (row['heart_rate_bpm'] is int)
                (row['heart_rate_bpm'] as int).toDouble(),
            for (final row in liveRows)
              if (row['heart_rate_bpm'] is int)
                (row['heart_rate_bpm'] as int).toDouble(),
          ];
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
          final illness = data.illnessRadar.score?.toDouble();
          final balance = _fitnessBalance([...sensorRows, ...liveRows]);
          final balanceSeries = [
            TrendSeries(
              label: 'CTL',
              points: balance.ctl,
              color: AppTheme.emerald,
            ),
            TrendSeries(
              label: 'ATL',
              points: balance.atl,
              color: AppTheme.amber,
            ),
            TrendSeries(
              label: 'TSB',
              points: balance.tsb,
              color: AppTheme.violet,
            ),
          ];
          if (_healthSection == _HealthSection.sleep) {
            return _sleepSection(data);
          }
          if (_healthSection == _HealthSection.trends) {
            final hrvValues = [
              for (final row in [...sensorRows, ...liveRows])
                if (_rrFromRow(row).length >= 2)
                  _engine.hrvFromRr(_rrFromRow(row)).rmssdMs,
            ];
            return ListView(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
              children: [
                SegmentPills<int>(
                  options: const [
                    SegmentOption(7, '7D'),
                    SegmentOption(30, '30D'),
                    SegmentOption(90, '90D'),
                  ],
                  selected: _trendPeriodDays,
                  onSelected: (days) {
                    setState(() => _trendPeriodDays = days);
                  },
                ),
                const SizedBox(height: 8),
                TrendChart(
                  title: 'Heart rate · $_trendPeriodDays days',
                  series: [
                    TrendSeries(
                      label: 'bpm',
                      points: _spots(rates),
                      color: AppTheme.crimson,
                    ),
                  ],
                  unit: 'bpm',
                ),
                TrendChart(
                  title: 'HRV · recent samples',
                  series: [
                    TrendSeries(
                      label: 'RMSSD',
                      points: _spots(hrvValues),
                      color: AppTheme.cyan,
                    ),
                  ],
                  unit: 'ms',
                ),
                TrendChart(
                  title: 'Training load · CTL / ATL / TSB',
                  series: balanceSeries,
                  unit: 'load',
                ),
                if (balance.status != null)
                  Align(
                    alignment: Alignment.centerLeft,
                    child: Chip(
                      avatar: const Icon(Icons.monitor_heart_outlined,
                          size: 16, color: AppTheme.violet),
                      label: Text('Training form · ${balance.status}'),
                    ),
                  )
                else
                  _notice(
                    'Collect strap heart-rate workouts to calculate training form.',
                  ),
                _habitHeatmap(db),
                _notice(
                  'The journal heatmap shows logged days, not a causal or medical correlation.',
                ),
              ],
            );
          }
          return ListView(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
            children: [
              Text(
                'Vitals',
                style: Theme.of(context).textTheme.titleLarge?.copyWith(
                      fontWeight: FontWeight.w700,
                    ),
              ),
              const SizedBox(height: 12),
              _vitalsGrid(
                data: data,
                respRate: respRate,
                tempDeviation: tempDeviation,
                stress: stress,
                illness: illness,
                balance: balance,
              ),
              if (data.illnessRadar.elevated)
                _notice(
                  'Several available metrics have shifted from baseline. This is a wellness signal, not a diagnosis or a guaranteed 24–48 hour forecast.',
                ),
              const SizedBox(height: 16),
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
                'Stress, illness radar, SpO2, and CTL/ATL/TSB depend on available local data and are estimates, not diagnoses.',
              ),
            ],
          );
        },
      );

  Widget _vitalsGrid({
    required _DashboardData data,
    required double? respRate,
    required double? tempDeviation,
    required double? stress,
    required double? illness,
    required _FitnessBalance balance,
  }) {
    final width = (MediaQuery.sizeOf(context).width - 44) / 2;
    final sevenDayCutoff = DateTime.now()
        .toUtc()
        .subtract(const Duration(days: 7))
        .millisecondsSinceEpoch;
    final sevenDaySensorRows = data.sensorRows.where((row) {
      final timestamp = row['hardware_timestamp_ms'] as int?;
      return timestamp != null && timestamp >= sevenDayCutoff;
    }).toList();
    final sevenDayLiveRows = data.liveRows.where((row) {
      final timestamp = row['sample_timestamp_ms'] as int?;
      return timestamp != null && timestamp >= sevenDayCutoff;
    }).toList();
    final hrvValues = [
      for (final row in sevenDaySensorRows.reversed)
        if (_rrFromRow(row).length >= 2)
          _engine.hrvFromRr(_rrFromRow(row)).rmssdMs,
    ];
    final respValues = [
      for (final row in sevenDaySensorRows.reversed)
        if (_rrFromRow(row).length >= 12)
          _engine.respiratoryRateFromRr(_rrFromRow(row)),
    ].whereType<double>().toList();
    final heartValues = [
      for (final row in sevenDaySensorRows.reversed)
        if (row['heart_rate_bpm'] is int)
          (row['heart_rate_bpm'] as int).toDouble(),
      for (final row in sevenDayLiveRows.reversed)
        if (row['heart_rate_bpm'] is int)
          (row['heart_rate_bpm'] as int).toDouble(),
    ];
    final temperatureValues = [
      for (final row in sevenDaySensorRows.reversed)
        if (row['skin_temperature_c'] is num)
          (row['skin_temperature_c'] as num).toDouble(),
    ];
    final oxygenValues = [
      for (final row in sevenDaySensorRows.reversed)
        if (row['spo2_percent'] is num) (row['spo2_percent'] as num).toDouble(),
      ..._healthValuesByName('oxygen', cutoff: sevenDayCutoff),
    ];
    final allHeartValues = [
      for (final row in data.sensorRows)
        if (row['heart_rate_bpm'] is int)
          (row['heart_rate_bpm'] as int).toDouble(),
      for (final row in data.liveRows)
        if (row['heart_rate_bpm'] is int)
          (row['heart_rate_bpm'] as int).toDouble(),
    ];
    final baselineHrv = _hrvBaseline(data.sensorRows);
    final stressValues = <double>[];
    final illnessValues = <double>[];
    for (final row in sevenDaySensorRows.reversed) {
      final bpm = row['heart_rate_bpm'] as int?;
      final rr = _rrFromRow(row);
      if (bpm != null && rr.length >= 2 && baselineHrv.length >= 2) {
        stressValues.add(
          _engine.stressScore(
            hrvZ: _zScore(_engine.hrvFromRr(rr).rmssdMs, baselineHrv),
            restingHrZ: _zScore(bpm.toDouble(), allHeartValues),
          ),
        );
      }
      final temperature = row['skin_temperature_c'] as num?;
      if (bpm != null && temperature != null && temperatureValues.length >= 3) {
        final value = temperature.toDouble();
        final baseline =
            temperatureValues.where((sample) => sample != value).toList();
        if (baseline.length >= 2) {
          final deviation = _engine.skinTemperatureDeviation(value, baseline);
          if (deviation != null) {
            illnessValues.add(
              _engine.illnessRadar(
                temperatureDeviationC: deviation,
                restingHrZ: _zScore(bpm.toDouble(), allHeartValues),
              ),
            );
          }
        }
      }
    }
    final spo2 = _healthValueByName('oxygen') ??
        _numericField(sevenDaySensorRows, 'spo2_percent');
    final vo2Values = [
      ...data.vo2MaxSamples,
      ..._healthValuesByName('vo2', cutoff: sevenDayCutoff),
    ];
    final vo2 = vo2Values.isEmpty ? _healthValueByName('vo2') : vo2Values.last;
    final balanceText = balance.ctl.isEmpty
        ? 'No load data'
        : 'CTL ${balance.ctl.last.y.toStringAsFixed(1)} · '
            'ATL ${balance.atl.last.y.toStringAsFixed(1)} · '
            'TSB ${balance.tsb.last.y.toStringAsFixed(1)}';
    final tiles = <Widget>[
      _vitalTile(
        'HRV',
        data.hrvMs == null ? '—' : '${data.hrvMs!.toStringAsFixed(1)} ms',
        AppTheme.cyan,
        hrvValues,
      ),
      _vitalTile(
        'RHR',
        data.restingHr == null
            ? '—'
            : '${data.restingHr!.toStringAsFixed(0)} bpm',
        AppTheme.emerald,
        heartValues,
      ),
      _vitalTile(
        'Resp rate',
        respRate == null ? '—' : '${respRate.toStringAsFixed(1)} /min',
        AppTheme.violet,
        respValues,
      ),
      _vitalTile(
        'Skin temp',
        tempDeviation == null
            ? _latestTemperature(data.sensorRows)
            : '${tempDeviation.toStringAsFixed(2)} °C from baseline',
        AppTheme.amber,
        temperatureValues,
      ),
      _vitalTile(
        'SpO2',
        spo2 == null ? 'Unavailable' : '${spo2.toStringAsFixed(1)}%',
        AppTheme.cyan,
        oxygenValues,
      ),
      _vitalTile(
        'Stress',
        stress == null ? 'Unavailable' : '${stress.round()} / 100',
        AppTheme.amber,
        stressValues,
      ),
      _vitalTile(
        'Illness radar',
        illness == null ? 'Unavailable' : '${illness.round()} / 100',
        AppTheme.crimson,
        illnessValues,
      ),
      _vitalTile(
        'VO2 Max',
        vo2 == null ? 'Unavailable' : '${vo2.toStringAsFixed(1)} ml/kg/min',
        AppTheme.emerald,
        vo2Values,
      ),
      _vitalTile(
        'CTL / ATL / TSB',
        balanceText,
        AppTheme.violet,
        balance.tsb.map((spot) => spot.y).toList(),
      ),
    ];
    return Wrap(
      spacing: 12,
      runSpacing: 12,
      children: [
        for (final tile in tiles) SizedBox(width: width, child: tile),
      ],
    );
  }

  Widget _vitalTile(
    String title,
    String value,
    Color color,
    List<double> samples,
  ) =>
      GlassCard(
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(title,
                style: Theme.of(context).textTheme.labelMedium?.copyWith(
                      color: const Color(0xffaab4c4),
                    )),
            const SizedBox(height: 8),
            Text(
              value,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: Theme.of(context).textTheme.titleMedium?.copyWith(
                    color: color,
                    fontWeight: FontWeight.w700,
                  ),
            ),
            const SizedBox(height: 8),
            Align(
              alignment: Alignment.centerRight,
              child: MiniSparkline(
                values: samples.length > 7
                    ? samples.sublist(samples.length - 7)
                    : samples,
                color: color,
              ),
            ),
          ],
        ),
      );

  double? _numericField(List<Map<String, Object?>> rows, String key) {
    for (final row in rows) {
      final value = row[key];
      if (value is num) return value.toDouble();
    }
    return null;
  }

  double? _healthValueByName(String fragment) {
    final matching = _healthPoints
        .where((point) =>
            point.type.name.toLowerCase().contains(fragment.toLowerCase()) &&
            point.value is NumericHealthValue)
        .toList()
      ..sort((a, b) => b.dateTo.compareTo(a.dateTo));
    if (matching.isEmpty) return null;
    return (matching.first.value as NumericHealthValue).numericValue.toDouble();
  }

  List<double> _healthValuesByName(
    String fragment, {
    int? cutoff,
  }) {
    final values = [
      for (final point in _healthPoints)
        if (point.type.name.toLowerCase().contains(fragment.toLowerCase()) &&
            point.value is NumericHealthValue &&
            (cutoff == null ||
                point.dateTo.toUtc().millisecondsSinceEpoch >= cutoff))
          (
            point.dateTo.toUtc(),
            (point.value as NumericHealthValue).numericValue.toDouble(),
          ),
    ]..sort((a, b) => a.$1.compareTo(b.$1));
    return values.map((entry) => entry.$2).toList();
  }

  Widget _sleepSection(_DashboardData data) {
    final cutoffMs = DateTime.now()
        .toUtc()
        .subtract(const Duration(hours: 24))
        .millisecondsSinceEpoch;
    final rows = data.sleepRows.where((row) {
      final at = row['hardware_timestamp_ms'] as int?;
      return at != null &&
          at >= cutoffMs &&
          (row['duration_seconds'] as int? ?? 0) > 0;
    }).toList()
      ..sort((a, b) => (a['hardware_timestamp_ms'] as int)
          .compareTo(b['hardware_timestamp_ms'] as int));
    final metricRows = <(int, Map<String, Object?>)>[
      for (final row in data.sensorRows)
        if (row['hardware_timestamp_ms'] is int)
          (row['hardware_timestamp_ms'] as int, row),
      for (final row in data.liveRows)
        if (row['sample_timestamp_ms'] is int)
          (row['sample_timestamp_ms'] as int, row),
    ]..sort((a, b) => a.$1.compareTo(b.$1));
    final temperatureBaselineValues = [
      for (final row in data.sensorRows)
        if ((row['hardware_timestamp_ms'] as int? ?? cutoffMs) < cutoffMs &&
            row['skin_temperature_c'] is num)
          (row['skin_temperature_c'] as num).toDouble(),
    ];
    final baselineTemperature = temperatureBaselineValues.length < 3
        ? null
        : _medianValue(temperatureBaselineValues);
    final epochs = <SleepTelemetryEpoch>[];
    var metricIndex = 0;
    for (final row in rows) {
      final startMs = row['hardware_timestamp_ms'] as int;
      final duration = row['duration_seconds'] as int;
      final stage = row['stage'] as String? ?? 'Light';
      for (var offset = 0;
          offset < duration && epochs.length < 1800;
          offset += 30) {
        final atMs = startMs + offset * 1000;
        final targetMs = atMs + 15000;
        while (metricIndex + 1 < metricRows.length &&
            metricRows[metricIndex].$1 < targetMs - 60000) {
          metricIndex++;
        }
        Map<String, Object?>? nearest;
        var nearestDelta = 60001;
        for (final candidateIndex in [
          metricIndex,
          if (metricIndex + 1 < metricRows.length) metricIndex + 1,
        ]) {
          final candidate = metricRows[candidateIndex];
          final delta = (candidate.$1 - targetMs).abs();
          if (delta < nearestDelta) {
            nearestDelta = delta;
            nearest = candidate.$2;
          }
        }
        final rr = nearest == null ? const <int>[] : _rrFromRow(nearest);
        final hrv = rr.length < 2 ? null : _engine.hrvFromRr(rr).rmssdMs;
        final temperature = nearest?['skin_temperature_c'] as num?;
        epochs.add(
          SleepTelemetryEpoch(
            at: DateTime.fromMillisecondsSinceEpoch(atMs, isUtc: true),
            stage: stage,
            heartRate: nearest?['heart_rate_bpm'] is num
                ? (nearest!['heart_rate_bpm'] as num).toDouble()
                : null,
            hrvMs: hrv,
            skinTemperatureC: temperature == null || baselineTemperature == null
                ? null
                : temperature.toDouble() - baselineTemperature,
          ),
        );
      }
      if (epochs.length >= 1800) break;
    }
    final sleepWindows = _circadianPlanner.windowsFromEpochs([
      for (final row in data.sleepRows)
        if (row['hardware_timestamp_ms'] is int &&
            row['duration_seconds'] is int)
          SleepEpochRecord(
            start: DateTime.fromMillisecondsSinceEpoch(
              row['hardware_timestamp_ms'] as int,
              isUtc: true,
            ).toLocal(),
            duration: Duration(seconds: row['duration_seconds'] as int),
          ),
    ]);
    final plan = _circadianPlanner.plan(
      now: DateTime.now().toUtc(),
      recentSleep: sleepWindows,
      destinationUtcOffsetMinutes: DateTime.now().timeZoneOffset.inMinutes,
    );
    final stageByDay = <String, Map<String, int>>{};
    for (final row in data.sleepRows) {
      final at = row['hardware_timestamp_ms'] as int?;
      if (at == null || at >= cutoffMs) continue;
      final day = DateTime.fromMillisecondsSinceEpoch(at, isUtc: true)
          .toLocal()
          .toIso8601String()
          .substring(0, 10);
      final stage = _sleepStageKey(row['stage'] as String? ?? 'Light');
      final values = stageByDay.putIfAbsent(day, () => {});
      values[stage] =
          (values[stage] ?? 0) + (row['duration_seconds'] as int? ?? 0);
    }
    final baselineDays = stageByDay.keys.toList()..sort();
    final selectedBaselineDays = baselineDays.length > 7
        ? baselineDays.sublist(baselineDays.length - 7)
        : baselineDays;
    final baselineStageMinutes = <String, double>{};
    for (final stage in ['Awake', 'REM', 'Light', 'Deep']) {
      final minutes = [
        for (final day in selectedBaselineDays)
          (stageByDay[day]?[stage] ?? 0) / 60,
      ];
      if (minutes.isNotEmpty) {
        baselineStageMinutes[stage] =
            minutes.reduce((a, b) => a + b) / minutes.length;
      }
    }
    int? onsetLatency;
    if (rows.isNotEmpty) {
      final firstStart = DateTime.fromMillisecondsSinceEpoch(
        rows.first['hardware_timestamp_ms'] as int,
        isUtc: true,
      ).toLocal();
      var planned = DateTime(firstStart.year, firstStart.month, firstStart.day,
          _bedtime.hour, _bedtime.minute);
      if (planned.isAfter(firstStart)) {
        planned = planned.subtract(const Duration(days: 1));
      }
      final minutes = firstStart.difference(planned).inMinutes;
      if (minutes >= 0 && minutes <= 240) onsetLatency = minutes;
    }
    return SleepDetailScreen(
      epochs: epochs,
      baselineStageMinutes: baselineStageMinutes,
      sleepDebtMinutes: _healthSleepDebtMinutes(),
      socialJetLagMinutes: plan.socialJetLagMinutes,
      onsetLatencyMinutes: onsetLatency,
      restingHeartRate: data.restingHr,
      footer: CircadianPlannerPanel(sleepWindows: sleepWindows),
    );
  }

  String _sleepStageKey(String stage) {
    final value = stage.toLowerCase();
    if (value.contains('awake') || value.contains('wake')) return 'Awake';
    if (value.contains('rem')) return 'REM';
    if (value.contains('deep') || value.contains('slow') || value == 'sws') {
      return 'Deep';
    }
    return 'Light';
  }

  Widget _habitHeatmap(AppDatabase db) =>
      FutureBuilder<List<Map<String, Object?>>>(
        future: db.recentJournalEntries(limit: 500),
        builder: (context, snapshot) {
          if (snapshot.hasError) return _errorView(snapshot.error!);
          final counts = <String, int>{};
          for (final entry in snapshot.data ?? const []) {
            final timestamp = entry['created_at_ms'] as int?;
            if (timestamp == null) continue;
            final day =
                DateTime.fromMillisecondsSinceEpoch(timestamp, isUtc: true)
                    .toLocal()
                    .toIso8601String()
                    .substring(0, 10);
            counts[day] = (counts[day] ?? 0) + 1;
          }
          final today = DateTime.now();
          final start = today.subtract(const Duration(days: 89));
          return GlassCard(
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('Habit correlation heatmap',
                    style: Theme.of(context).textTheme.titleMedium),
                const SizedBox(height: 4),
                const Text('Journal activity across the last 90 days'),
                const SizedBox(height: 14),
                GridView.builder(
                  shrinkWrap: true,
                  physics: const NeverScrollableScrollPhysics(),
                  itemCount: 90,
                  gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
                    crossAxisCount: 13,
                    crossAxisSpacing: 5,
                    mainAxisSpacing: 5,
                  ),
                  itemBuilder: (context, index) {
                    final date = start.add(Duration(days: index));
                    final key = date.toIso8601String().substring(0, 10);
                    final count = counts[key] ?? 0;
                    return Tooltip(
                      message: '$key · $count entries',
                      child: DecoratedBox(
                        decoration: BoxDecoration(
                          color: count == 0
                              ? const Color(0xff242c3a)
                              : AppTheme.emerald.withAlpha(
                                  (80 + count.clamp(1, 3) * 45)
                                      .clamp(0, 255)
                                      .toInt(),
                                ),
                          borderRadius: BorderRadius.circular(3),
                        ),
                      ),
                    );
                  },
                ),
              ],
            ),
          );
        },
      );
  List<FlSpot> _spots(List<double> values) => [
        for (var index = 0; index < values.length; index++)
          FlSpot(index.toDouble(), values[index]),
      ];

  _FitnessBalance _fitnessBalance(List<Map<String, Object?>> rows) {
    final byDay = <String, List<(int, double)>>{};
    for (final row in rows) {
      final timestamp = row['sample_timestamp_ms'] as int? ??
          row['hardware_timestamp_ms'] as int?;
      final bpm = row['heart_rate_bpm'] as int?;
      if (timestamp == null || bpm == null) continue;
      final day = DateTime.fromMillisecondsSinceEpoch(timestamp, isUtc: true)
          .toIso8601String()
          .substring(0, 10);
      byDay.putIfAbsent(day, () => []).add((timestamp, bpm.toDouble()));
    }
    for (final samples in byDay.values) {
      samples.sort((first, second) => first.$1.compareTo(second.$1));
    }
    final today = DateTime.now().toUtc();
    final lastDay = DateTime.utc(today.year, today.month, today.day);
    final firstDay = lastDay.subtract(const Duration(days: 89));
    var ctl = 0.0, atl = 0.0;
    final ctlSpots = <FlSpot>[];
    final atlSpots = <FlSpot>[];
    final tsbSpots = <FlSpot>[];
    final firstDayKey = firstDay.toIso8601String().substring(0, 10);
    final lastDayKey = lastDay.toIso8601String().substring(0, 10);
    final hasTrainingData = byDay.entries
        .where((entry) =>
            entry.key.compareTo(firstDayKey) >= 0 &&
            entry.key.compareTo(lastDayKey) <= 0)
        .any(
          (entry) =>
              _engine.edwardsTrimp(
                entry.value.map((sample) => sample.$2).toList(),
                190,
                restingHeartRate: _latestRestingHeartRate,
                sampleDurationsMinutes: sampleDurationsMinutes(
                  entry.value.map((sample) => sample.$1).toList(),
                ),
              ) >
              0,
        );
    for (var index = 0; index < 90; index++) {
      final date = firstDay.add(Duration(days: index));
      final key = date.toIso8601String().substring(0, 10);
      final samples = byDay[key] ?? const <(int, double)>[];
      final score = _engine.strainIndex(
        _engine.edwardsTrimp(
          samples.map((sample) => sample.$2).toList(),
          190,
          restingHeartRate: _latestRestingHeartRate,
          sampleDurationsMinutes: sampleDurationsMinutes(
            samples.map((sample) => sample.$1).toList(),
          ),
        ),
      );
      ctl += (score - ctl) / 42;
      atl += (score - atl) / 7;
      ctlSpots.add(FlSpot(index.toDouble(), ctl));
      atlSpots.add(FlSpot(index.toDouble(), atl));
      tsbSpots.add(FlSpot(index.toDouble(), ctl - atl));
    }
    final tsb = ctlSpots.isEmpty ? null : ctl - atl;
    final status = !hasTrainingData || tsb == null
        ? null
        : _engine.trainingFormStatus(tsb);
    return _FitnessBalance(ctlSpots, atlSpots, tsbSpots, status);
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

  Widget _train(AppDatabase db) => Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 4),
            child: SegmentPills<_TrainSection>(
              options: const [
                SegmentOption(_TrainSection.live, 'Live GPS Coach'),
                SegmentOption(_TrainSection.strength, 'Strength'),
                SegmentOption(_TrainSection.history, 'History'),
              ],
              selected: _trainSection,
              onSelected: (section) {
                setState(() => _trainSection = section);
              },
            ),
          ),
          Expanded(
            child: AnimatedSwitcher(
              duration: const Duration(milliseconds: 220),
              child: KeyedSubtree(
                key: ValueKey(_trainSection),
                child: switch (_trainSection) {
                  _TrainSection.live => _liveWorkout(),
                  _TrainSection.strength => _strengthPanel(db),
                  _TrainSection.history => _workouts(db),
                },
              ),
            ),
          ),
        ],
      );

  Widget _strengthPanel(AppDatabase db) => Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'Strength & muscular load',
                  style: Theme.of(context).textTheme.titleLarge,
                ),
                const SizedBox(height: 4),
                const Text(
                  'Sets, reps, weights, movement load, and cardio strain.',
                ),
              ],
            ),
          ),
          Expanded(
            child: AdvancedPerformancePanel(
              database: db,
              strava: _strava,
              ble: _ble,
              latestHeartRate: _latestHr,
              sleepDebtMinutes: _healthSleepDebtMinutes(),
            ),
          ),
        ],
      );

  Widget _liveWorkout() {
    final bpm = _latestHr?.bpm;
    final zone = bpm == null ? null : _hrZone(bpm);
    final averagePace = _distanceMeters < 10
        ? null
        : _workoutStopwatch.elapsed.inSeconds / (_distanceMeters / 1000);
    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
      children: [
        GlassCard(
          padding: const EdgeInsets.all(18),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  const Icon(Icons.route, color: AppTheme.cyan),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      _liveWorkoutStarted
                          ? 'Workout in progress'
                          : 'Live GPS Coach',
                      style: Theme.of(context).textTheme.titleLarge,
                    ),
                  ),
                  if (_liveWorkoutStarted)
                    const Icon(Icons.circle, size: 9, color: AppTheme.emerald),
                ],
              ),
              const SizedBox(height: 14),
              _routePreview(),
              const SizedBox(height: 14),
              Row(
                children: [
                  Expanded(
                    child: _liveStat(
                      'HEART RATE',
                      bpm == null ? '—' : '$bpm bpm',
                      AppTheme.crimson,
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: _liveStat(
                      'STRAIN',
                      _latestStrain?.toStringAsFixed(1) ?? '—',
                      AppTheme.amber,
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 10),
              Row(
                children: [
                  Expanded(
                    child: _liveStat(
                      'DISTANCE',
                      '${(_distanceMeters / 1000).toStringAsFixed(2)} km',
                      AppTheme.cyan,
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: _liveStat(
                      'AVG PACE',
                      averagePace == null
                          ? '— /km'
                          : '${_formatPace(averagePace)} /km',
                      AppTheme.emerald,
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 10),
              Text(
                zone == null
                    ? 'Waiting for heart rate'
                    : 'Zone $zone · ${_zoneLabel(zone)}',
                style: Theme.of(context).textTheme.titleMedium?.copyWith(
                      color: AppTheme.cyan,
                      fontWeight: FontWeight.w700,
                    ),
              ),
              const SizedBox(height: 5),
              Text(
                'Elapsed ${_formatDuration(_workoutStopwatch.elapsed)}'
                '${_paceSecondsPerKm == null ? '' : ' · Current pace ${_formatPace(_paceSecondsPerKm!)} /km'}',
                style: Theme.of(context).textTheme.bodySmall,
              ),
              const SizedBox(height: 5),
              Text(
                _gpsStatus ??
                    (_liveWorkoutStarted
                        ? 'Waiting for a GPS fix…'
                        : 'GPS starts when you start a workout.'),
                style: Theme.of(context).textTheme.bodySmall,
              ),
              Text(
                _speechStatus ??
                    (_speechAvailable
                        ? 'Spoken HR-zone and kilometer split cues enabled.'
                        : 'Voice cues will be checked when a workout starts.'),
                style: Theme.of(context).textTheme.bodySmall,
              ),
              const SizedBox(height: 14),
              HapticActionButton(
                expanded: true,
                label:
                    _liveWorkoutStarted ? 'End workout' : 'Start live workout',
                icon: _liveWorkoutStarted ? Icons.stop : Icons.play_arrow,
                onPressed: _toggleLiveWorkout,
              ),
            ],
          ),
        ),
        const SizedBox(height: 12),
        TrendChart(
          title: 'Live heart-rate trace',
          series: [
            TrendSeries(
              label: 'bpm',
              points: _spots(_liveHeartRateHistory),
              color: AppTheme.crimson,
            ),
          ],
          unit: 'bpm',
          height: 170,
        ),
      ],
    );
  }

  Widget _routePreview() => Container(
        height: 180,
        width: double.infinity,
        decoration: BoxDecoration(
          color: const Color(0xff0c121c),
          borderRadius: BorderRadius.circular(16),
          border: Border.all(color: AppTheme.border),
        ),
        clipBehavior: Clip.antiAlias,
        child: _routePositions.isEmpty
            ? const Column(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Icon(Icons.location_searching,
                      size: 30, color: AppTheme.cyan),
                  SizedBox(height: 8),
                  Text('Waiting for GPS route'),
                  SizedBox(height: 4),
                  Text(
                    'Allow location while using the app to track distance and pace.',
                    textAlign: TextAlign.center,
                    style: TextStyle(color: Color(0xff8994a6), fontSize: 12),
                  ),
                ],
              )
            : CustomPaint(
                painter: _RoutePathPainter(
                  positions: List<Position>.unmodifiable(_routePositions),
                ),
                child: Align(
                  alignment: Alignment.topLeft,
                  child: Padding(
                    padding: const EdgeInsets.all(12),
                    child: Text(
                      '${_routePositions.length} GPS points',
                      style: const TextStyle(
                        color: Color(0xffaab4c4),
                        fontSize: 11,
                      ),
                    ),
                  ),
                ),
              ),
      );

  Future<void> _toggleLiveWorkout() async {
    if (_liveWorkoutStarted) {
      setState(() {
        _liveWorkoutStarted = false;
        _gpsStatus = 'Workout ended.';
      });
      _workoutStopwatch.stop();
      await _positionSubscription?.cancel();
      _positionSubscription = null;
      try {
        await _tts.stop();
      } catch (error) {
        debugPrint('Could not stop workout voice cues: $error');
      }
      return;
    }

    _workoutStopwatch
      ..reset()
      ..start();
    setState(() {
      _liveWorkoutStarted = true;
      _gpsStatus = 'Requesting location permission…';
      _speechStatus = 'Checking speech support…';
      _distanceMeters = 0;
      _paceSecondsPerKm = null;
      _announcedKilometer = 0;
      _lastSpokenHrZone = null;
      _lastPosition = null;
      _routePositions.clear();
      _liveHeartRateHistory.clear();
      _workoutTrimp.reset();
      _latestStrain = 0;
    });
    await Future.wait([_prepareVoiceCues(), _startGpsTracking()]);
    final latest = _latestHr;
    if (latest != null) _announceHeartRateZone(latest.bpm);
  }

  Future<void> _prepareVoiceCues() async {
    try {
      await _tts.setLanguage('en-US');
      await _tts.setSpeechRate(0.48);
      if (!mounted) return;
      setState(() {
        _speechAvailable = true;
        _speechStatus = 'Spoken HR-zone and kilometer split cues enabled.';
      });
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _speechAvailable = false;
        _speechStatus = 'Voice cues unavailable: $error';
      });
    }
  }

  Future<void> _startGpsTracking() async {
    try {
      if (!await Geolocator.isLocationServiceEnabled()) {
        throw StateError('Location services are turned off.');
      }
      var permission = await Geolocator.checkPermission();
      if (permission == LocationPermission.denied ||
          permission == LocationPermission.unableToDetermine) {
        permission = await Geolocator.requestPermission();
      }
      if (permission != LocationPermission.whileInUse &&
          permission != LocationPermission.always) {
        throw StateError('Location permission was denied.');
      }
      _positionSubscription = Geolocator.getPositionStream(
        locationSettings: const LocationSettings(
          accuracy: LocationAccuracy.best,
          distanceFilter: 3,
        ),
      ).listen(
        _handlePosition,
        onError: (Object error, StackTrace stack) {
          if (mounted) {
            setState(() => _gpsStatus = 'GPS stream unavailable: $error');
          }
        },
      );
      if (mounted) {
        setState(() => _gpsStatus = 'GPS active · acquiring route points…');
      }
    } catch (error) {
      if (mounted) {
        setState(() =>
            _gpsStatus = 'GPS unavailable: $error. HR workout remains active.');
      }
    }
  }

  void _handlePosition(Position position) {
    if (!_liveWorkoutStarted) return;
    final previous = _lastPosition;
    final segmentMeters = previous == null
        ? null
        : Geolocator.distanceBetween(
            previous.latitude,
            previous.longitude,
            position.latitude,
            position.longitude,
          );
    if (!_liveWorkoutCoach.acceptGpsUpdate(
      accuracyMeters: position.accuracy,
      speedMetersPerSecond: position.speed,
      segmentMeters: segmentMeters,
    )) {
      if (mounted) {
        setState(() => _gpsStatus =
            'Filtered GPS jitter · waiting for a valid moving fix.');
      }
      return;
    }
    if (previous != null) {
      final elapsedSeconds =
          position.timestamp.difference(previous.timestamp).inMilliseconds /
              1000;
      if (segmentMeters != null && elapsedSeconds > 0) {
        _distanceMeters += segmentMeters;
        if (elapsedSeconds <= 60) {
          _paceSecondsPerKm = elapsedSeconds * 1000 / segmentMeters;
        }
      }
    }
    _lastPosition = position;
    _routePositions.add(position);
    if (_routePositions.length > 2000) {
      _routePositions.removeRange(0, 1000);
    }
    if (mounted) {
      setState(() =>
          _gpsStatus = 'GPS active · ${position.accuracy.round()} m accuracy');
    }
    _announceDistanceSplits();
  }

  void _announceHeartRateZone(int bpm) {
    final zone = _hrZone(bpm);
    if (zone == _lastSpokenHrZone) return;
    _lastSpokenHrZone = zone;
    unawaited(_speakCue('Heart rate zone $zone, ${_zoneLabel(zone)}.'));
  }

  void _announceDistanceSplits() {
    final completedKilometers = (_distanceMeters / 1000).floor();
    while (_announcedKilometer < completedKilometers) {
      _announcedKilometer++;
      final pace = _paceSecondsPerKm;
      final splitMessage = pace == null
          ? '$_announcedKilometer kilometer split.'
          : '$_announcedKilometer kilometer split. Current pace ${_formatPace(pace)} per kilometer.';
      unawaited(_speakCue(splitMessage));
    }
  }

  Future<void> _speakCue(String cue) async {
    if (!_speechAvailable) return;
    try {
      await _tts.speak(cue);
    } catch (error) {
      if (mounted) {
        setState(() {
          _speechAvailable = false;
          _speechStatus = 'Voice cues unavailable: $error';
        });
      }
    }
  }

  int _hrZone(int bpm) {
    if (bpm < 114) return 1;
    if (bpm < 133) return 2;
    if (bpm < 152) return 3;
    if (bpm < 171) return 4;
    return 5;
  }

  String _zoneLabel(int zone) => switch (zone) {
        1 => 'Recovery',
        2 => 'Aerobic',
        3 => 'Tempo',
        4 => 'Threshold',
        _ => 'Peak',
      };

  String _formatPace(double secondsPerKm) {
    final seconds = secondsPerKm.round();
    return '${seconds ~/ 60}:${(seconds % 60).toString().padLeft(2, '0')}';
  }

  String _formatDuration(Duration duration) {
    final hours = duration.inHours;
    final minutes = duration.inMinutes.remainder(60).toString().padLeft(2, '0');
    final seconds = duration.inSeconds.remainder(60).toString().padLeft(2, '0');
    return hours > 0 ? '$hours:$minutes:$seconds' : '$minutes:$seconds';
  }

  Widget _liveStat(String label, String value, Color color) => GlassCard(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(label,
                style: Theme.of(context).textTheme.labelSmall?.copyWith(
                      color: const Color(0xff8994a6),
                    )),
            const SizedBox(height: 5),
            Text(value,
                style: Theme.of(context).textTheme.titleLarge?.copyWith(
                      color: color,
                      fontWeight: FontWeight.w700,
                    )),
          ],
        ),
      );

  Widget _coach(AppDatabase db) {
    if (_coachPage == _CoachPage.overview) {
      return ListView(
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
        children: [
          Text(
            'AI Coach',
            style: Theme.of(context).textTheme.headlineSmall?.copyWith(
                  fontWeight: FontWeight.w700,
                ),
          ),
          const SizedBox(height: 10),
          SizedBox(
            height: 500,
            child: ClipRRect(
              borderRadius: BorderRadius.circular(20),
              child: AiCoachPanel(database: db),
            ),
          ),
          const SizedBox(height: 16),
          Text('Your tools',
              style: Theme.of(context).textTheme.titleLarge?.copyWith(
                    fontWeight: FontWeight.w700,
                  )),
          const SizedBox(height: 8),
          _coachToolCard(
            icon: Icons.science_outlined,
            title: 'Bloodwork & Supplements',
            subtitle: 'Local lab records and 30-day comparisons',
            color: AppTheme.violet,
            onTap: () => setState(() => _coachPage = _CoachPage.vault),
          ),
          _coachToolCard(
            icon: Icons.picture_as_pdf_outlined,
            title: 'Doctor PDF Report',
            subtitle: 'Generate and share a 30-day health summary',
            color: AppTheme.cyan,
            onTap: () => setState(() => _coachPage = _CoachPage.reports),
          ),
          _coachToolCard(
            icon: Icons.auto_awesome,
            title: 'IF/THEN Automations',
            subtitle: 'Recovery rules, wake-up webhooks, and widgets',
            color: AppTheme.amber,
            onTap: () => setState(() => _coachPage = _CoachPage.automation),
          ),
          _coachToolCard(
            icon: Icons.settings_outlined,
            title: 'Settings',
            subtitle: 'Strava, BLE broadcaster, CSV import, and backups',
            color: AppTheme.emerald,
            onTap: () => setState(() => _coachPage = _CoachPage.settings),
          ),
          _coachToolCard(
            icon: Icons.nightlight_outlined,
            title: 'Journal & metabolism',
            subtitle: 'Daily habits, caffeine clearance, and meal timing',
            color: AppTheme.amber,
            onTap: () => setState(() => _coachPage = _CoachPage.journal),
          ),
          _coachToolCard(
            icon: Icons.air,
            title: 'Biofeedback Breathwork',
            subtitle: '5.5 second inhale/exhale and HRV coherence',
            color: AppTheme.cyan,
            onTap: () => setState(() => _coachPage = _CoachPage.breathwork),
          ),
        ],
      );
    }

    final title = switch (_coachPage) {
      _CoachPage.journal => 'Journal & metabolism',
      _CoachPage.vault => 'Bloodwork & Supplements',
      _CoachPage.reports => 'Reports & encrypted backup',
      _CoachPage.automation => 'IF/THEN Automations',
      _CoachPage.settings => 'Settings',
      _CoachPage.breathwork => 'Biofeedback Breathwork',
      _CoachPage.overview => 'AI Coach',
    };
    final panel = switch (_coachPage) {
      _CoachPage.journal => _journalPage(db),
      _CoachPage.vault => LabVaultPanel(database: db),
      _CoachPage.reports => ReportBackupPanel(database: db),
      _CoachPage.automation => AutomationPanel(
          engine: _automation,
          currentRecovery: _latestRecoveryScore,
          onApply: _applyAutomationOutcome,
          onUpdateWidget: _publishCurrentWidgetScores,
        ),
      _CoachPage.settings => _settings(),
      _CoachPage.breathwork => BiofeedbackPanel(
          service: _biofeedback,
          connected: _bleConnected,
          settings: _biofeedbackSettings,
          onSettingsChanged: _updateBiofeedbackSettings,
        ),
      _CoachPage.overview => const SizedBox.shrink(),
    };
    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(12, 0, 16, 4),
          child: Row(
            children: [
              IconButton(
                tooltip: 'Back to Coach',
                onPressed: () =>
                    setState(() => _coachPage = _CoachPage.overview),
                icon: const Icon(Icons.arrow_back),
              ),
              Expanded(
                child:
                    Text(title, style: Theme.of(context).textTheme.titleLarge),
              ),
            ],
          ),
        ),
        Expanded(child: panel),
      ],
    );
  }

  Widget _coachToolCard({
    required IconData icon,
    required String title,
    required String subtitle,
    required Color color,
    required VoidCallback onTap,
  }) =>
      Padding(
        padding: const EdgeInsets.only(bottom: 8),
        child: GlassCard(
          onTap: onTap,
          padding: const EdgeInsets.all(14),
          child: Row(
            children: [
              Icon(icon, color: color),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(title, style: Theme.of(context).textTheme.titleMedium),
                    const SizedBox(height: 3),
                    Text(subtitle,
                        style: Theme.of(context).textTheme.bodySmall),
                  ],
                ),
              ),
              const Icon(Icons.chevron_right, color: Color(0xff778195)),
            ],
          ),
        ),
      );

  Widget _alarm() {
    final recovery = _latestRecoveryScore;
    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
      children: [
        GlassCard(
          padding: const EdgeInsets.all(20),
          child: Row(
            children: [
              const Icon(Icons.bedtime, color: AppTheme.violet, size: 32),
              const SizedBox(width: 14),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      TimeOfDay.now().format(context),
                      style: Theme.of(context).textTheme.displaySmall?.copyWith(
                            fontWeight: FontWeight.w700,
                            letterSpacing: -1,
                          ),
                    ),
                    const SizedBox(height: 4),
                    Text(
                      'Next wake · ${TimeOfDay.fromDateTime(_plannedAlarm().toLocal()).format(context)}',
                      style: Theme.of(context).textTheme.bodySmall,
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: 16),
        SegmentPills<AlarmMode>(
          options: const [
            SegmentOption(AlarmMode.exactTime, 'Exact Time'),
            SegmentOption(AlarmMode.sleepGoal, 'Sleep Goal'),
            SegmentOption(AlarmMode.inTheGreen, 'In the Green'),
          ],
          selected: _alarmMode,
          onSelected: (mode) {
            setState(() => _alarmMode = mode);
          },
        ),
        const SizedBox(height: 12),
        if (_alarmMode == AlarmMode.exactTime) ...[
          GlassCard(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
            child: ListTile(
              contentPadding: EdgeInsets.zero,
              title: const Text('Wake time'),
              subtitle:
                  const Text('Set an exact time on your connected strap.'),
              trailing: TextButton(
                onPressed: () => _pickTime((time) {
                  _alarmTime = time;
                }),
                child: Text(_alarmTime.format(context)),
              ),
            ),
          ),
        ] else if (_alarmMode == AlarmMode.sleepGoal) ...[
          GlassCard(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
            child: Column(
              children: [
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  title: const Text('Bedtime'),
                  subtitle: const Text(
                      'Set a bedtime and your target sleep duration.'),
                  trailing: TextButton(
                    onPressed: () => _pickTime((time) {
                      _bedtime = time;
                    }),
                    child: Text(_bedtime.format(context)),
                  ),
                ),
                Text(
                    'Sleep goal · ${_sleepGoalHours.toStringAsFixed(1)} hours'),
                Slider(
                  min: 5,
                  max: 10,
                  divisions: 10,
                  value: _sleepGoalHours,
                  label: '${_sleepGoalHours.toStringAsFixed(1)} h',
                  onChanged: (value) => setState(() => _sleepGoalHours = value),
                ),
              ],
            ),
          ),
        ] else ...[
          GlassCard(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
            child: Column(
              children: [
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  title: const Text('Target wake time'),
                  subtitle: Text(
                    'Recovery estimate: ${recovery == null ? 'unavailable' : '$recovery / 100'}',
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
                  min: 67,
                  max: 90,
                  divisions: 23,
                  value: _greenThreshold,
                  label: _greenThreshold.round().toString(),
                  onChanged: (value) => setState(() => _greenThreshold = value),
                ),
                _notice(
                  'The app checks your local Recovery estimate once per minute during the 30 minutes before this target while active. At ${_greenThreshold.round()}% it sends RUN_ALARM; otherwise the exact-time strap alarm remains the fallback.',
                ),
              ],
            ),
          ),
        ],
        const SizedBox(height: 12),
        GlassCard(
          padding: const EdgeInsets.all(16),
          child: Row(
            children: [
              const Icon(Icons.alarm, color: AppTheme.violet),
              const SizedBox(width: 10),
              const Expanded(child: Text('Planned alarm')),
              Text(
                TimeOfDay.fromDateTime(_plannedAlarm().toLocal())
                    .format(context),
                style: Theme.of(context).textTheme.titleMedium,
              ),
            ],
          ),
        ),
        const SizedBox(height: 10),
        HapticActionButton(
          expanded: true,
          label: 'Set strap alarm',
          icon: Icons.alarm_add,
          onPressed: _ble == null ? null : () => _run(_setAlarm),
        ),
        OutlinedButton.icon(
          onPressed: _ble == null ? null : () => _run(_ble!.readAlarmTime),
          icon: const Icon(Icons.sync),
          label: const Text('Read alarm from strap'),
        ),
        const SizedBox(height: 8),
        _notice(
          'Single strap tap snoozes for 9 minutes; double tap dismisses the alarm. '
          'On iOS, an fd4b0002 “Encryption/Authentication insufficient” write needs an OS bond: pair with the official WHOOP app, then reconnect.',
        ),
        GlassCard(
          padding: const EdgeInsets.all(16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text('Power nap', style: Theme.of(context).textTheme.titleMedium),
              const SizedBox(height: 4),
              const Text(
                  'Schedule a wrist wake-up after a short rest or full cycle.'),
              const SizedBox(height: 12),
              Row(
                children: [
                  Expanded(
                    child: HapticActionButton(
                      expanded: true,
                      label: '20 min',
                      icon: Icons.bolt,
                      onPressed: _ble == null
                          ? null
                          : () => _run(() => _setNapAlarm(20)),
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: OutlinedButton.icon(
                      onPressed: _ble == null
                          ? null
                          : () {
                              HapticFeedback.lightImpact();
                              _run(() => _setNapAlarm(90));
                            },
                      icon: const Icon(Icons.bedtime),
                      label: const Text('90 min'),
                    ),
                  ),
                ],
              ),
              if (_selectedNapMinutes != null)
                Padding(
                  padding: const EdgeInsets.only(top: 8),
                  child: Text('$_selectedNapMinutes-minute wake-up scheduled.'),
                ),
            ],
          ),
        ),
        const SizedBox(height: 10),
        GlassCard(
          onTap: () => setState(() {
            _tab = 4;
            _coachPage = _CoachPage.breathwork;
          }),
          padding: const EdgeInsets.all(16),
          child: const Row(
            children: [
              Icon(Icons.air, color: AppTheme.cyan),
              SizedBox(width: 10),
              Expanded(child: Text('Open Biofeedback Breathwork')),
              Icon(Icons.chevron_right, color: Color(0xff778195)),
            ],
          ),
        ),
        const SizedBox(height: 14),
        HapticActionButton(
          expanded: true,
          label: 'Test Wrist Buzz',
          icon: Icons.vibration,
          onPressed: _ble == null
              ? null
              : () => _run(() async {
                    if (mounted) {
                      setState(() {
                        _lastFd4bResponse = null;
                        _hapticCommandStatus = 'Awaiting strap ACK…';
                      });
                    }
                    await _ble!.testHaptic();
                    if (mounted) {
                      setState(() => _status =
                          'Test pattern sent; waiting for an FD4B response frame.');
                    }
                  }),
        ),
        const SizedBox(height: 4),
        Text(
          'Command status: ${_ble == null ? 'Connect a strap to test' : _hapticCommandStatus ?? _status ?? 'Ready'}',
          style: Theme.of(context).textTheme.bodySmall,
        ),
        const SizedBox(height: 8),
        GlassCard(
          padding: const EdgeInsets.all(14),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text('Strap confirmation',
                  style: Theme.of(context).textTheme.titleSmall),
              const SizedBox(height: 4),
              Chip(
                avatar: Icon(
                  _lastFd4bResponse == null
                      ? Icons.hourglass_top
                      : _lastFd4bResponse!.acknowledged
                          ? Icons.check_circle
                          : Icons.error_outline,
                  size: 18,
                  color: _lastFd4bResponse == null
                      ? AppTheme.amber
                      : _lastFd4bResponse!.acknowledged
                          ? AppTheme.emerald
                          : AppTheme.crimson,
                ),
                label: Text(
                  _lastFd4bResponse == null
                      ? 'Awaiting Strap Confirmation'
                      : _lastFd4bResponse!.acknowledged
                          ? 'Confirmed by Strap'
                          : 'Strap Rejected (Fallback Active)',
                  style: const TextStyle(fontWeight: FontWeight.w700),
                ),
                side: BorderSide(
                  color: _lastFd4bResponse == null
                      ? AppTheme.amber.withAlpha(100)
                      : _lastFd4bResponse!.acknowledged
                          ? AppTheme.emerald.withAlpha(100)
                          : AppTheme.crimson.withAlpha(100),
                ),
              ),
              if (_lastFd4bResponse != null) ...[
                const SizedBox(height: 4),
                SelectableText(
                  'opcode 0x${_lastFd4bResponse!.opcode.toRadixString(16).padLeft(2, '0').toUpperCase()} · '
                  'status ${_lastFd4bResponse!.status == null ? 'missing' : '0x${_lastFd4bResponse!.status!.toRadixString(16).padLeft(2, '0').toUpperCase()}'}\n'
                  '${_lastFd4bResponse!.rawHex}',
                  style: Theme.of(context).textTheme.bodySmall,
                ),
              ],
              const SizedBox(height: 4),
              const Text(
                'FD4B response type 0x24 is treated as ACK only when its first status byte is 0x01.',
                style: TextStyle(color: Color(0xff8994a6), fontSize: 11),
              ),
            ],
          ),
        ),
        Align(
          alignment: Alignment.centerRight,
          child: TextButton(
            onPressed: _ble == null ? null : () => _run(_disableAlarm),
            child: const Text('Disable alarm'),
          ),
        ),
        if (_ble == null)
          const Text(
            'Connect a strap from the status pill to configure alarms and wrist haptics.',
            style: TextStyle(color: Color(0xff8994a6)),
          ),
      ],
    );
  }

  Future<void> _setNapAlarm(int minutes) async {
    final whenUtc = DateTime.now().toUtc().add(Duration(minutes: minutes));
    await _automation.scheduleWakeUpAlarm(whenUtc);
    try {
      await _ble!.setAlarm(whenUtc);
      _scheduleAlarmCheck(whenUtc);
      if (mounted) setState(() => _selectedNapMinutes = minutes);
    } catch (_) {
      await _automation.cancelScheduledWakeUpAlarm();
      rethrow;
    }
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
              HapticActionButton(
                label: 'Sync Strava activities to this device',
                icon: Icons.download,
                onPressed: _strava == null
                    ? null
                    : () => _run(() async {
                          await _strava!.importRecentActivities();
                          if (mounted) setState(() {});
                        }),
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
                HapticActionButton(
                  label: 'Save journal entry',
                  icon: Icons.check,
                  onPressed: () => _run(() async {
                    final value = _journal.text.trim();
                    if (value.isEmpty) {
                      throw ArgumentError('Enter a journal note first');
                    }
                    await db.appendJournal(category: 'daily', value: value);
                    _journal.clear();
                    if (mounted) setState(() {});
                  }),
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
                HapticActionButton(
                  label: 'Log caffeine',
                  icon: Icons.coffee,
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
          HapticActionButton(
            label: 'Connect Strava',
            icon: Icons.link,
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
                _invalidateDashboard();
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
            onTap: () => setState(() => _coachPage = _CoachPage.overview),
          ),
          ListTile(
            contentPadding: EdgeInsets.zero,
            leading: const Icon(Icons.bluetooth_searching),
            title: const Text('BLE heart-rate broadcaster'),
            subtitle:
                const Text('Open Train → Strength to manage broadcasting.'),
            trailing: const Icon(Icons.chevron_right),
            onTap: () => setState(() {
              _tab = 2;
              _trainSection = _TrainSection.strength;
            }),
          ),
          ListTile(
            contentPadding: EdgeInsets.zero,
            leading: const Icon(Icons.lock_outline),
            title: const Text('Encrypted backup & PDF report'),
            trailing: const Icon(Icons.chevron_right),
            onTap: () => setState(() => _coachPage = _CoachPage.reports),
          ),
          ListTile(
            contentPadding: EdgeInsets.zero,
            leading: const Icon(Icons.sync, color: AppTheme.cyan),
            title: const Text('Lossless strap history sync'),
            subtitle: const Text('Append verified historical batches locally'),
            onTap: _ble == null ? null : () => _run(_syncHistory),
          ),
          const SizedBox(height: 16),
          Text('Import history', style: Theme.of(context).textTheme.titleLarge),
          HapticActionButton(
            label: 'Choose CSV, SQLite, or WHOOP ZIP',
            icon: Icons.folder_open,
            onPressed: () => _run(_pickHistoricalImport),
          ),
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
          HapticActionButton(
            label: 'Import CSV rows locally',
            icon: Icons.upload_file,
            onPressed: () => _run(() async {
              final count = await (await _db).importHistoricalCsv(_csv.text);
              _invalidateDashboard();
              if (mounted) {
                setState(() => _status = 'Archived $count CSV rows locally');
              }
            }),
          ),
          _notice(
            'Imports retain source rows locally. CSV provider columns are preserved verbatim so no historical fields are discarded.',
          ),
          FutureBuilder<List<Map<String, Object?>>>(
            future: _db.then((database) => database.recentImportedRows()),
            builder: (context, snapshot) {
              if (snapshot.hasError) {
                return Text(
                    'Could not read archived imports: ${snapshot.error}');
              }
              final rows = snapshot.data ?? const [];
              if (rows.isEmpty) {
                return const ListTile(
                  title: Text('No imported history yet'),
                  subtitle: Text('Imported source rows stay on this device.'),
                );
              }
              return ExpansionTile(
                title: Text('Recent archived rows · ${rows.length}'),
                children: [
                  for (final row in rows)
                    ListTile(
                      dense: true,
                      title: Text(
                        DateTime.fromMillisecondsSinceEpoch(
                          row['imported_at_ms'] as int,
                          isUtc: true,
                        ).toLocal().toString(),
                      ),
                      subtitle: Text(
                        row['row_json'] as String,
                        maxLines: 3,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                ],
              );
            },
          ),
          const SizedBox(height: 12),
          _notice(BiometricsEngine.disclaimer),
        ],
      );

  Widget _metricCard(String title, String value) => GlassCard(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
        child: ListTile(
          contentPadding: EdgeInsets.zero,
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
    required this.hasStrainSamples,
    required this.illnessRadar,
    required this.vo2MaxSamples,
    required this.sleepHours,
    required this.hrvDeltaMs,
    required this.restingHrDeltaBpm,
    required this.respiratoryRate,
    required this.respiratoryRateDelta,
    required this.temperatureDeltaC,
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
  final bool hasStrainSamples;
  final IllnessRadarAssessment illnessRadar;
  final List<double> vo2MaxSamples;
  final double? sleepHours;
  final double? hrvDeltaMs;
  final double? restingHrDeltaBpm;
  final double? respiratoryRate;
  final double? respiratoryRateDelta;
  final double? temperatureDeltaC;
}

class _DailyCycleAccumulator {
  final hrv = <double>[];
  final restingRates = <double>[];
  final temperatures = <double>[];
}

class _RecoveryDayAccumulator {
  final hrvValues = <double>[];
  final heartRates = <double>[];
  final healthRestingRates = <double>[];
}

class _FitnessBalance {
  const _FitnessBalance(this.ctl, this.atl, this.tsb, this.status);
  final List<FlSpot> ctl;
  final List<FlSpot> atl;
  final List<FlSpot> tsb;
  final String? status;
}

class _RoutePathPainter extends CustomPainter {
  const _RoutePathPainter({required this.positions});

  final List<Position> positions;

  @override
  void paint(Canvas canvas, Size size) {
    if (positions.isEmpty) return;
    var minLatitude = positions.first.latitude;
    var maxLatitude = minLatitude;
    var minLongitude = positions.first.longitude;
    var maxLongitude = minLongitude;
    for (final position in positions.skip(1)) {
      minLatitude = math.min(minLatitude, position.latitude);
      maxLatitude = math.max(maxLatitude, position.latitude);
      minLongitude = math.min(minLongitude, position.longitude);
      maxLongitude = math.max(maxLongitude, position.longitude);
    }

    const padding = 22.0;
    final latitudeRange = maxLatitude - minLatitude;
    final longitudeRange = maxLongitude - minLongitude;
    final usableWidth = math.max(1.0, size.width - padding * 2);
    final usableHeight = math.max(1.0, size.height - padding * 2);
    final scale = math.min(
      usableWidth / (longitudeRange == 0 ? 1 : longitudeRange),
      usableHeight / (latitudeRange == 0 ? 1 : latitudeRange),
    );
    final drawnWidth = longitudeRange * scale;
    final drawnHeight = latitudeRange * scale;
    final offsetX = (size.width - drawnWidth) / 2;
    final offsetY = (size.height - drawnHeight) / 2;
    final points = [
      for (final position in positions)
        Offset(
          offsetX + (position.longitude - minLongitude) * scale,
          size.height - offsetY - (position.latitude - minLatitude) * scale,
        ),
    ];

    final path = Path()..moveTo(points.first.dx, points.first.dy);
    for (final point in points.skip(1)) {
      path.lineTo(point.dx, point.dy);
    }
    canvas.drawPath(
      path,
      Paint()
        ..color = AppTheme.cyan.withAlpha(55)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 8
        ..strokeCap = StrokeCap.round
        ..strokeJoin = StrokeJoin.round,
    );
    canvas.drawPath(
      path,
      Paint()
        ..color = AppTheme.cyan
        ..style = PaintingStyle.stroke
        ..strokeWidth = 3
        ..strokeCap = StrokeCap.round
        ..strokeJoin = StrokeJoin.round,
    );
    canvas.drawCircle(points.first, 5, Paint()..color = AppTheme.emerald);
    canvas.drawCircle(points.last, 5, Paint()..color = AppTheme.crimson);
  }

  @override
  bool shouldRepaint(covariant _RoutePathPainter oldDelegate) =>
      oldDelegate.positions != positions;
}
