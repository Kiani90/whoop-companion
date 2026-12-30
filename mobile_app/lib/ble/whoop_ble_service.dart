import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_blue_plus/flutter_blue_plus.dart';

import '../protocol/whoop_fd4b.dart';
import '../storage/app_database.dart';

const _heartRateUuid = '00002a37-0000-1000-8000-00805f9b34fb';
const _batteryUuid = '00002a19-0000-1000-8000-00805f9b34fb';
const _firmwareRevisionUuid = '00002a26-0000-1000-8000-00805f9b34fb';
const _fd4bDiagnosticUuid = 'fd4b0007-cce1-4033-93ce-002d5875f58a';
const strapAlarmTapWindow = Duration(minutes: 10);

bool isAlarmTapWithinRingWindow({
  required bool alarmArmed,
  DateTime? ringStartedAt,
  DateTime? scheduledAt,
  required DateTime tappedAt,
}) {
  if (!alarmArmed) return false;
  for (final reference in [ringStartedAt, scheduledAt]) {
    if (reference == null) continue;
    final elapsed = tappedAt.toUtc().difference(reference.toUtc());
    if (!elapsed.isNegative && elapsed <= strapAlarmTapWindow) return true;
  }
  return false;
}

class HeartRateSample {
  const HeartRateSample(this.at, this.bpm, this.rrIntervalsMs);
  final DateTime at;
  final int bpm;
  final List<int> rrIntervalsMs;
}

class Fd4bCommandResponse {
  const Fd4bCommandResponse({
    required this.opcode,
    required this.sequence,
    required this.status,
    required this.rawHex,
  });

  factory Fd4bCommandResponse.fromFrame(Fd4bFrame frame) {
    if (frame.packetType != packetCommandResponse) {
      throw ArgumentError('Expected an FD4B command response frame');
    }
    return Fd4bCommandResponse(
      opcode: frame.opcode,
      sequence: frame.sequence,
      status: frame.payload.isEmpty ? null : frame.payload.first,
      rawHex: frame.raw
          .map((byte) => byte.toRadixString(16).padLeft(2, '0'))
          .join(' '),
    );
  }

  final int opcode;
  final int sequence;
  final int? status;
  final String rawHex;

  bool get acknowledged => status == 0x01;
}

class WhoopBleService {
  WhoopBleService(this._database);
  final AppDatabase _database;
  final _heartRates = StreamController<HeartRateSample>.broadcast();
  final _singleTaps = StreamController<DateTime>.broadcast();
  final _doubleTaps = StreamController<DateTime>.broadcast();
  final _alarmFirings = StreamController<DateTime>.broadcast();
  final _battery = StreamController<int>.broadcast();
  final _commandResponses = StreamController<Fd4bCommandResponse>.broadcast();
  final _connectionStates = StreamController<bool>.broadcast();
  final _subscriptions = <StreamSubscription<List<int>>>[];
  final _reassemblers = <String, Fd4bReassembler>{};
  final _pendingRecords = <HistoricalRecord>[];
  BluetoothDevice? _device;
  BluetoothCharacteristic? _commandCharacteristic;
  StreamSubscription<BluetoothConnectionState>? _connectionStateSubscription;
  Timer? _alarmTimer;
  Timer? _reconnectTimer;
  DateTime? _scheduledAlarmAt;
  DateTime? _alarmRingingAt;
  String? _firmwareVersion;
  int? _batteryValue;
  int? _hapticFallbackSequence;
  bool _alarmDeadlineReported = false;
  bool _alarmArmed = false;
  bool _connected = false;
  bool _reconnecting = false;
  bool _disposed = false;

  Stream<HeartRateSample> get heartRates => _heartRates.stream;
  Stream<DateTime> get singleTaps => _singleTaps.stream;
  Stream<DateTime> get doubleTaps => _doubleTaps.stream;
  Stream<DateTime> get alarmFirings => _alarmFirings.stream;
  Stream<int> get batteryPercent => _battery.stream;
  Stream<Fd4bCommandResponse> get commandResponses => _commandResponses.stream;
  Stream<bool> get connectionStates => _connectionStates.stream;
  bool get isConnected => _connected;
  bool get alarmArmed => _alarmArmed;
  DateTime? get scheduledAlarmAt => _scheduledAlarmAt;
  String? get firmwareVersion => _firmwareVersion;
  int? get currentBatteryPercent => _batteryValue;

  Future<BluetoothDevice> scanAndConnect(
      {Duration timeout = const Duration(seconds: 20)}) async {
    await FlutterBluePlus.startScan(
      withServices: [Guid(fd4bServiceUuid)],
      timeout: timeout,
    );
    final results = await FlutterBluePlus.scanResults
        .firstWhere(
          (items) => items.any((item) => item.advertisementData.serviceUuids
              .any((uuid) => uuid.str128.toLowerCase() == fd4bServiceUuid)),
        )
        .timeout(timeout);
    final device = results
        .firstWhere((item) => item.advertisementData.serviceUuids
            .any((uuid) => uuid.str128.toLowerCase() == fd4bServiceUuid))
        .device;
    await FlutterBluePlus.stopScan();
    await device.connect(
        timeout: const Duration(seconds: 15), autoConnect: false);
    _device = device;
    _watchConnection(device);
    try {
      await device.createBond();
    } catch (error) {
      debugPrint('WHOOP bonding was unavailable or declined: $error');
    }
    await _discoverAndSubscribe(device);
    _setConnected(true);
    return device;
  }

  void _watchConnection(BluetoothDevice device) {
    unawaited(_connectionStateSubscription?.cancel());
    _connectionStateSubscription = device.connectionState.listen(
      (state) {
        if (_device != device || _disposed) return;
        if (state == BluetoothConnectionState.disconnected) {
          _commandCharacteristic = null;
          _setConnected(false);
          _reconnectTimer?.cancel();
          _reconnectTimer = Timer(
            const Duration(seconds: 1),
            () => unawaited(_reconnectDevice(device)),
          );
        } else if (state == BluetoothConnectionState.connected) {
          _setConnected(true);
        }
      },
      onError: (Object error, StackTrace stack) {
        debugPrint('WHOOP connection-state stream failed: $error');
      },
    );
  }

  void _setConnected(bool connected) {
    if (_connected == connected) return;
    _connected = connected;
    if (!_connectionStates.isClosed) _connectionStates.add(connected);
  }

  Future<void> _reconnectDevice(BluetoothDevice device) async {
    if (_reconnecting || _disposed || _device != device) return;
    _reconnecting = true;
    var attempt = 0;
    try {
      while (!_disposed && _device == device) {
        await _cancelCharacteristicSubscriptions();
        _reassemblers.clear();
        try {
          await device.connect(
            timeout: const Duration(seconds: 15),
            autoConnect: false,
          );
          await _discoverAndSubscribe(device);
          _setConnected(true);
          debugPrint('WHOOP strap reconnected');
          return;
        } catch (error) {
          debugPrint('WHOOP reconnect attempt failed: $error');
          try {
            await device.disconnect();
          } catch (disconnectError) {
            debugPrint(
                'Could not reset the strap connection before retrying: $disconnectError');
          }
          attempt++;
          final seconds = attempt >= 5 ? 30 : 1 << attempt;
          await Future<void>.delayed(Duration(seconds: seconds));
        }
      }
    } finally {
      _reconnecting = false;
    }
  }

  Future<void> _cancelCharacteristicSubscriptions() async {
    for (final subscription in _subscriptions) {
      await subscription.cancel();
    }
    _subscriptions.clear();
  }

  Future<void> _discoverAndSubscribe(BluetoothDevice device) async {
    final services = await device.discoverServices();
    BluetoothCharacteristic? command;
    for (final service in services) {
      for (final characteristic in service.characteristics) {
        final uuid = characteristic.uuid.str128.toLowerCase();
        if (uuid == fd4bWriteUuid) command = characteristic;
        if (uuid == _firmwareRevisionUuid) {
          try {
            final value = await characteristic.read();
            _firmwareVersion = String.fromCharCodes(value).trim();
          } catch (error) {
            debugPrint('Could not read strap firmware revision: $error');
          }
        }
        if (uuid == _heartRateUuid ||
            uuid == _batteryUuid ||
            uuid == fd4bCommandResponseUuid ||
            uuid == fd4bEventUuid ||
            uuid == fd4bDataUuid ||
            uuid == _fd4bDiagnosticUuid) {
          if (!characteristic.properties.notify &&
              !characteristic.properties.indicate) {
            continue;
          }
          try {
            await characteristic.setNotifyValue(true);
            _subscriptions.add(characteristic.onValueReceived.listen(
              (value) => _onNotification(uuid, value),
              onError: (Object error, StackTrace stack) =>
                  debugPrint('Notification stream error for $uuid: $error'),
            ));
          } catch (error) {
            debugPrint('Could not subscribe to $uuid; continuing: $error');
          }
          if (uuid == _batteryUuid) {
            try {
              final value = await characteristic.read();
              if (value.isNotEmpty) {
                _setBattery(value.first.clamp(0, 100).toInt());
              }
            } catch (error) {
              debugPrint('Could not read strap battery level: $error');
            }
          }
        }
      }
    }
    if (command == null ||
        (!command.properties.write &&
            !command.properties.writeWithoutResponse)) {
      throw StateError('WHOOP fd4b0002 writable characteristic was not found');
    }
    _commandCharacteristic = command;
    await _send(buildGetHelloHarvard());
    await _send(buildSetClock(DateTime.now().toUtc()));
    await _send(buildToggleRealtimeHr(true));
  }

  void _onNotification(String uuid, List<int> value) {
    if (uuid == _heartRateUuid) {
      final sample = _decodeHeartRate(value);
      if (sample != null) {
        _heartRates.add(sample);
        final deviceId = _device?.remoteId.str;
        if (deviceId != null) {
          unawaited(_database
              .appendRealtimeHeartRate(
            deviceId: deviceId,
            at: sample.at,
            bpm: sample.bpm,
            rrIntervalsMs: sample.rrIntervalsMs,
            rawMeasurement: value,
          )
              .catchError((Object error, StackTrace stack) {
            debugPrint('Could not persist live heart-rate sample: $error');
          }));
        }
      }
      return;
    }
    if (uuid == _batteryUuid && value.isNotEmpty) {
      _setBattery(value.first.clamp(0, 100).toInt());
      return;
    }
    if (uuid != fd4bCommandResponseUuid &&
        uuid != fd4bEventUuid &&
        uuid != fd4bDataUuid &&
        uuid != _fd4bDiagnosticUuid) {
      return;
    }
    final parser = _reassemblers.putIfAbsent(uuid, Fd4bReassembler.new);
    for (final raw in parser.add(value)) {
      unawaited(
          _handleFrame(raw, uuid).catchError((Object error, StackTrace stack) {
        debugPrint(
            'FD4B frame processing failed; no trim acknowledgment sent: $error');
      }));
    }
  }

  void _setBattery(int percent) {
    _batteryValue = percent.clamp(0, 100).toInt();
    _battery.add(_batteryValue!);
  }

  HeartRateSample? _decodeHeartRate(List<int> data) {
    if (data.length < 2) return null;
    final flags = data[0];
    var offset = 1;
    final wide = (flags & 1) != 0;
    if (wide && data.length < 3) return null;
    final bpm = wide ? data[1] | (data[2] << 8) : data[1];
    offset += wide ? 2 : 1;
    final rr = <int>[];
    if ((flags & 0x10) != 0) {
      while (offset + 1 < data.length) {
        final ticks = data[offset] | (data[offset + 1] << 8);
        rr.add((ticks * 1000 / 1024).round());
        offset += 2;
      }
    }
    return HeartRateSample(DateTime.now().toUtc(), bpm, rr);
  }

  Future<void> _handleFrame(Uint8List raw, String sourceUuid) async {
    final frame = Fd4bFrame.parse(raw);
    if (!frame.checksumsValid) {
      debugPrint('Dropped FD4B frame with invalid CRC');
      return;
    }
    if (sourceUuid == fd4bCommandResponseUuid &&
        frame.packetType == packetCommandResponse) {
      final response = Fd4bCommandResponse.fromFrame(frame);
      _commandResponses.add(response);
      if (response.opcode == commandRunHapticsPattern &&
          response.sequence == _hapticFallbackSequence) {
        _hapticFallbackSequence = null;
        if (!response.acknowledged) {
          unawaited(
            _send(buildRunHapticsPatternFallbackCommand(patternId: 3))
                .catchError((Object error, StackTrace stack) {
              debugPrint('Fallback wrist haptic pattern failed: $error');
            }),
          );
        }
      }
      if (response.opcode == commandGetHelloHarvard) {
        final printable = String.fromCharCodes(
          frame.payload.where((byte) => byte >= 0x20 && byte <= 0x7e),
        );
        final match = RegExp(
          r'(?:fw|firmware|version)[\s:=_-]*([0-9][A-Za-z0-9._-]*)',
          caseSensitive: false,
        ).firstMatch(printable);
        if (match != null) _firmwareVersion = match.group(1);
      }
    } else if (frame.packetType == packetHistoricalData) {
      _pendingRecords.add(decodeHistoricalRecord(frame));
    } else if (frame.packetType == packetMetadata &&
        frame.opcode == historyEnd) {
      final marker = parseHistoryEnd(frame);
      final batch = List<HistoricalRecord>.unmodifiable(_pendingRecords);
      if (batch.isNotEmpty) {
        if (batch.length != marker.expectedRecordCount) {
          throw StateError(
            'History batch is incomplete (${batch.length}/${marker.expectedRecordCount}); trim was not acknowledged',
          );
        }
        await _database.commitHistoricalBatch(
          deviceId: _device!.remoteId.str,
          records: batch,
          marker: marker,
        );
        _pendingRecords.clear();
        await _send(buildHistoricalDataResult(marker));
      }
    } else if (frame.packetType == packetEvent &&
        (sourceUuid == fd4bCommandResponseUuid ||
            sourceUuid == fd4bEventUuid ||
            sourceUuid == _fd4bDiagnosticUuid)) {
      final occurredAt = DateTime.now().toUtc();
      final ringStartedAt = _alarmRingingAt;
      if (!isAlarmTapWithinRingWindow(
            alarmArmed: _alarmArmed,
            ringStartedAt: ringStartedAt,
            scheduledAt: _scheduledAlarmAt,
            tappedAt: occurredAt,
          )) {
        return;
      }
      if (isSingleTapEvent(frame)) {
        _singleTaps.add(occurredAt);
      } else if (isDoubleTapEvent(frame)) {
        _alarmArmed = false;
        _alarmTimer?.cancel();
        _doubleTaps.add(occurredAt);
      }
    }
  }

  Future<void> startHistoricalSync() async {
    _pendingRecords.clear();
    await _send(buildGetHelloHarvard());
    await _send(buildSendHistoricalData());
  }

  Future<void> readAlarmTime() => _send(buildGetAlarmTime());

  Future<void> setAlarm(DateTime whenUtc) async {
    final scheduledAt = whenUtc.toUtc();
    await _send(buildSetClock(DateTime.now().toUtc()));
    await _send(buildSetAlarmTime(scheduledAt));
    _scheduledAlarmAt = scheduledAt;
    _alarmRingingAt = null;
    _alarmDeadlineReported = false;
    _alarmArmed = true;
    _scheduleAlarmTimer();
  }

  Future<void> snoozeAlarm({Duration duration = const Duration(minutes: 9)}) =>
      setAlarm(DateTime.now().toUtc().add(duration));

  Future<void> disableAlarm() async {
    await _send(buildDisableAlarm());
    _alarmTimer?.cancel();
    _alarmTimer = null;
    _scheduledAlarmAt = null;
    _alarmRingingAt = null;
    _alarmDeadlineReported = false;
    _alarmArmed = false;
  }

  void _scheduleAlarmTimer() {
    _alarmTimer?.cancel();
    final scheduledAt = _scheduledAlarmAt;
    if (!_alarmArmed || scheduledAt == null) return;
    final delay = scheduledAt.difference(DateTime.now().toUtc());
    _alarmTimer = Timer(
      delay.isNegative ? Duration.zero : delay,
      checkAlarmDeadline,
    );
  }

  void checkAlarmDeadline({DateTime? now}) {
    final scheduledAt = _scheduledAlarmAt;
    if (!_alarmArmed ||
        _alarmDeadlineReported ||
        scheduledAt == null ||
        (now ?? DateTime.now().toUtc()).toUtc().isBefore(scheduledAt)) {
      return;
    }
    final ringStartedAt = (now ?? DateTime.now().toUtc()).toUtc();
    _alarmDeadlineReported = true;
    _alarmTimer?.cancel();
    unawaited(_send(buildRunAlarm()).catchError(
      (Object error, StackTrace stack) {
        debugPrint('Could not send scheduled RUN_ALARM command: $error');
      },
    ));
    _alarmRingingAt = ringStartedAt;
    _alarmFirings.add(ringStartedAt);
  }

  Future<void> triggerAlarmNow({DateTime? at}) async {
    if (!_alarmArmed || _alarmDeadlineReported) return;
    await _send(buildRunAlarm());
    _alarmTimer?.cancel();
    _alarmDeadlineReported = true;
    final ringStartedAt = (at ?? DateTime.now()).toUtc();
    _alarmRingingAt = ringStartedAt;
    _alarmFirings.add(ringStartedAt);
  }

  Future<void> runAlarm() => _send(buildRunAlarm());

  Future<void> testHaptic() => _sendHapticPattern();

  Future<void> sendHapticPulse() => _sendHapticPattern();

  Future<void> _sendHapticPattern() async {
    final frame = buildRunHapticsPatternCommand();
    _hapticFallbackSequence = Fd4bFrame.parse(frame).sequence;
    await _send(frame);
  }

  Future<void> _send(Uint8List frame) async {
    final characteristic = _commandCharacteristic;
    if (characteristic == null) {
      throw StateError('WHOOP command channel is not connected');
    }
    try {
      await characteristic.write(
        frame,
        withoutResponse: !characteristic.properties.write,
      );
    } catch (error) {
      final message = error.toString().toLowerCase();
      final compactMessage = message.replaceAll(RegExp(r'[\s_-]+'), '');
      if (compactMessage.contains('insufficientauthentication') ||
          compactMessage.contains('insufficientencryption') ||
          compactMessage.contains('authenticationinsufficient') ||
          compactMessage.contains('encryptioninsufficient')) {
        throw StateError(
          'iOS rejected the fd4b0002 write because the strap requires an OS-level bond. '
          'Pair it through the official WHOOP app first, then reconnect here. ($error)',
        );
      }
      rethrow;
    }
  }

  Future<void> disconnect() async {
    _reconnectTimer?.cancel();
    _reconnectTimer = null;
    await _connectionStateSubscription?.cancel();
    _connectionStateSubscription = null;
    for (final subscription in _subscriptions) {
      await subscription.cancel();
    }
    _subscriptions.clear();
    final device = _device;
    _device = null;
    _commandCharacteristic = null;
    _setConnected(false);
    if (device != null) await device.disconnect();
  }

  Future<void> dispose() async {
    if (_disposed) return;
    _disposed = true;
    _alarmTimer?.cancel();
    _alarmTimer = null;
    _reconnectTimer?.cancel();
    _reconnectTimer = null;
    await disconnect();
    await _heartRates.close();
    await _singleTaps.close();
    await _doubleTaps.close();
    await _alarmFirings.close();
    await _battery.close();
    await _commandResponses.close();
    await _connectionStates.close();
  }
}
