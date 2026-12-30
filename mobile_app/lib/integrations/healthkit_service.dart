import 'package:health/health.dart';

class HealthKitService {
  HealthKitService({Health? health}) : _health = health ?? Health();
  final Health _health;
  static const _readTypes = [
    HealthDataType.HEART_RATE,
    HealthDataType.HEART_RATE_VARIABILITY_RMSSD,
    HealthDataType.HEART_RATE_VARIABILITY_SDNN,
    HealthDataType.RESTING_HEART_RATE,
    HealthDataType.RESPIRATORY_RATE,
    HealthDataType.BLOOD_OXYGEN,
    HealthDataType.BODY_TEMPERATURE,
    HealthDataType.SLEEP_ASLEEP,
    HealthDataType.SLEEP_AWAKE,
    HealthDataType.SLEEP_DEEP,
    HealthDataType.SLEEP_REM,
    HealthDataType.WORKOUT,
  ];

  Future<bool> requestReadWriteAccess() async {
    await _health.configure();
    return _health.requestAuthorization(
      _readTypes,
      permissions: List<HealthDataAccess>.filled(
        _readTypes.length,
        HealthDataAccess.READ_WRITE,
      ),
    );
  }

  Future<List<HealthDataPoint>> read(DateTime start, DateTime end) async {
    if (!end.isAfter(start)) throw ArgumentError('End must follow start');
    final authorized = await requestReadWriteAccess();
    if (!authorized) throw StateError('Health data permission was not granted');
    final samples = await _health.getHealthDataFromTypes(
      types: _readTypes,
      startTime: start,
      endTime: end,
    );
    return _health.removeDuplicates(samples);
  }

  Future<void> writeSample({
    required HealthDataType type,
    required double value,
    required DateTime start,
    required DateTime end,
    HealthDataUnit? unit,
  }) async {
    if (!value.isFinite || !end.isAfter(start)) {
      throw ArgumentError(
          'Health sample must have a finite value and valid time range');
    }
    final authorized = await requestReadWriteAccess();
    if (!authorized) throw StateError('Health data permission was not granted');
    final written = await _health.writeHealthData(
      value: value,
      type: type,
      startTime: start,
      endTime: end,
      unit: unit,
    );
    if (!written) throw StateError('Health provider rejected the sample');
  }
}
