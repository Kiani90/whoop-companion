import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:pdf/widgets.dart' as pw;
import 'package:printing/printing.dart';

import '../biometrics/biometrics_engine.dart';
import '../biometrics/clinical_analytics.dart';
import '../storage/app_database.dart';

class EncryptedBackupCodec {
  EncryptedBackupCodec({AesGcm? cipher, Pbkdf2? kdf})
      : _cipher = cipher ?? AesGcm.with256bits(),
        _kdf = kdf ?? Pbkdf2.hmacSha256(iterations: _iterations, bits: 256);

  static const _magic = <int>[0x57, 0x48, 0x4f, 0x4f, 0x50, 0x42, 0x4b, 0x31];
  static const _saltLength = 16;
  static const _iterations = 210000;
  final AesGcm _cipher;
  final Pbkdf2 _kdf;

  Future<Uint8List> encrypt(
    List<int> cleartext, {
    required String password,
  }) async {
    _validatePassword(password);
    final random = Random.secure();
    final salt = List<int>.generate(_saltLength, (_) => random.nextInt(256));
    final nonce = _cipher.newNonce();
    final key = await _deriveKey(password, salt);
    final box = await _cipher.encrypt(
      cleartext,
      secretKey: key,
      nonce: nonce,
      aad: _magic,
    );
    return Uint8List.fromList([
      ..._magic,
      ...salt,
      ...nonce,
      ...box.cipherText,
      ...box.mac.bytes,
    ]);
  }

  Future<Uint8List> decrypt(
    List<int> encrypted, {
    required String password,
  }) async {
    _validatePassword(password);
    final headerLength = _magic.length + _saltLength + _cipher.nonceLength;
    final minLength = headerLength + _cipher.macAlgorithm.macLength;
    if (encrypted.length < minLength || !_startsWithMagic(encrypted)) {
      throw const FormatException('Not a supported encrypted WHOOP backup');
    }
    var offset = _magic.length;
    final salt = encrypted.sublist(offset, offset += _saltLength);
    final nonce = encrypted.sublist(offset, offset += _cipher.nonceLength);
    final macLength = _cipher.macAlgorithm.macLength;
    final macStart = encrypted.length - macLength;
    final ciphertext = encrypted.sublist(offset, macStart);
    final mac = Mac(encrypted.sublist(macStart));
    final key = await _deriveKey(password, salt);
    try {
      final cleartext = await _cipher.decrypt(
        SecretBox(ciphertext, nonce: nonce, mac: mac),
        secretKey: key,
        aad: _magic,
      );
      return Uint8List.fromList(cleartext);
    } on SecretBoxAuthenticationError {
      throw const FormatException(
          'Backup password is incorrect or the file was modified');
    }
  }

  bool _startsWithMagic(List<int> input) {
    for (var index = 0; index < _magic.length; index++) {
      if (input[index] != _magic[index]) return false;
    }
    return true;
  }

  Future<SecretKey> _deriveKey(String password, List<int> salt) =>
      _kdf.deriveKey(secretKey: SecretKey(utf8.encode(password)), nonce: salt);

  void _validatePassword(String password) {
    if (password.length < 10) {
      throw ArgumentError('Use a backup password with at least 10 characters');
    }
  }
}

class ChallengeCodeCodec {
  ChallengeCodeCodec({EncryptedBackupCodec? backupCodec})
      : _backupCodec = backupCodec ?? EncryptedBackupCodec();

  final EncryptedBackupCodec _backupCodec;

  Future<String> create({
    required int streakDays,
    required int recoveryGreenDays,
    required String password,
    DateTime? generatedAt,
  }) async {
    if (streakDays < 0 ||
        recoveryGreenDays < 0 ||
        recoveryGreenDays > streakDays) {
      throw ArgumentError('Challenge streak totals are inconsistent');
    }
    final payload = utf8.encode(jsonEncode({
      'version': 1,
      'streakDays': streakDays,
      'recoveryGreenDays': recoveryGreenDays,
      'generatedAt': (generatedAt ?? DateTime.now()).toUtc().toIso8601String(),
    }));
    final encrypted = await _backupCodec.encrypt(payload, password: password);
    return 'WHC1.${base64Url.encode(encrypted).replaceAll('=', '')}';
  }

  Future<Map<String, Object?>> open(
    String code, {
    required String password,
  }) async {
    if (!code.startsWith('WHC1.')) {
      throw const FormatException('Unsupported challenge code');
    }
    final encoded = code.substring(5);
    final normalized = encoded.padRight((encoded.length + 3) ~/ 4 * 4, '=');
    final bytes = base64Url.decode(normalized);
    final cleartext = await _backupCodec.decrypt(bytes, password: password);
    final payload = jsonDecode(utf8.decode(cleartext));
    if (payload is! Map<String, Object?> || payload['version'] != 1) {
      throw const FormatException('Invalid challenge summary');
    }
    return payload;
  }
}

class ThirtyDayReportData {
  const ThirtyDayReportData({
    required this.from,
    required this.to,
    required this.meanDailyRhr,
    required this.meanDailyHrv,
    required this.meanDailyRespiratoryRate,
    required this.meanSpo2,
    required this.deepSleepMinutes,
    required this.remSleepMinutes,
    required this.otherSleepMinutes,
    required this.poincareSd1,
    required this.poincareSd2,
    required this.ectopicCandidates,
  });

  final DateTime from;
  final DateTime to;
  final double? meanDailyRhr;
  final double? meanDailyHrv;
  final double? meanDailyRespiratoryRate;
  final double? meanSpo2;
  final double? deepSleepMinutes;
  final double? remSleepMinutes;
  final double? otherSleepMinutes;
  final double? poincareSd1;
  final double? poincareSd2;
  final int ectopicCandidates;
}

class ReportAndBackup {
  ReportAndBackup(
    this._database, {
    EncryptedBackupCodec? backupCodec,
  }) : _backupCodec = backupCodec ?? EncryptedBackupCodec();

  final AppDatabase _database;
  final EncryptedBackupCodec _backupCodec;
  final _biometrics = BiometricsEngine();
  final _clinical = const ClinicalAnalytics();

  Future<ThirtyDayReportData> collectThirtyDayMetrics({
    DateTime? now,
  }) async {
    final end = (now ?? DateTime.now()).toUtc();
    final start = end.subtract(const Duration(days: 30));
    final sensor = await _database.sensorSamplesBetween(start, end);
    final live = await _database.realtimeSamplesBetween(start, end);
    final heartByDay = <String, List<int>>{};
    final rrByDay = <String, List<(DateTime, int)>>{};
    final spo2 = <double>[];
    final allRr = <(DateTime, int)>[];
    for (final row in [...sensor, ...live]) {
      final timestamp =
          (row['hardware_timestamp_ms'] ?? row['sample_timestamp_ms']) as int?;
      if (timestamp == null) continue;
      final at = DateTime.fromMillisecondsSinceEpoch(timestamp, isUtc: true);
      final day = _dayKey(at);
      final bpm = row['heart_rate_bpm'];
      if (bpm is num && bpm > 0) {
        heartByDay.putIfAbsent(day, () => []).add(bpm.round());
      }
      final oxygen = row['spo2_percent'];
      if (oxygen is num && oxygen >= 50 && oxygen <= 100) {
        spo2.add(oxygen.toDouble());
      }
      final encodedRr = row['rr_intervals_json'];
      if (encodedRr is String) {
        final decoded = jsonDecode(encodedRr);
        if (decoded is List) {
          for (final item in decoded) {
            if (item is! num) continue;
            final interval = item.round();
            if (interval < 300 || interval > 2000) continue;
            rrByDay.putIfAbsent(day, () => []).add((at, interval));
            allRr.add((at, interval));
          }
        }
      }
    }

    final rhr = [
      for (final rates in heartByDay.values)
        if (rates.isNotEmpty) rates.reduce(min).toDouble(),
    ];
    final hrv = <double>[];
    final respiratory = <double>[];
    for (final samples in rrByDay.values) {
      samples.sort((a, b) => a.$1.compareTo(b.$1));
      final intervals = samples.map((sample) => sample.$2).toList();
      final analysis = _clinical.analyzeRrIntervals(intervals);
      final rmssd = analysis.rmssdMs;
      if (rmssd != null && rmssd.isFinite) hrv.add(rmssd);
      final rate = _biometrics.respiratoryRateFromRr(intervals);
      if (rate != null && rate.isFinite) respiratory.add(rate);
    }

    final sleep = await _database.sleepSamplesBetween(start, end);
    final sleepByStage = <String, Map<String, int>>{};
    for (final row in sleep) {
      final timestamp = row['hardware_timestamp_ms'] as int?;
      final seconds = row['duration_seconds'] as int? ?? 0;
      if (timestamp == null || seconds <= 0) continue;
      final day =
          _dayKey(DateTime.fromMillisecondsSinceEpoch(timestamp, isUtc: true));
      final stage = (row['stage'] as String? ?? '').toLowerCase();
      final category = stage.contains('deep')
          ? 'deep'
          : stage.contains('rem')
              ? 'rem'
              : 'other';
      final stages = sleepByStage.putIfAbsent(day, () => {});
      stages.update(category, (value) => value + seconds,
          ifAbsent: () => seconds);
    }
    final stageMinutes = <String, double>{};
    for (final day in sleepByStage.values) {
      for (final entry in day.entries) {
        stageMinutes.update(
          entry.key,
          (value) => value + entry.value / 60,
          ifAbsent: () => entry.value / 60,
        );
      }
    }
    final sleepNights = sleepByStage.length;
    final latestDay = allRr.map((sample) => sample.$1).fold<DateTime?>(null,
        (latest, at) => latest == null || at.isAfter(latest) ? at : latest);
    final latestSamples = latestDay == null
        ? <(DateTime, int)>[]
        : (rrByDay[_dayKey(latestDay)] ?? <(DateTime, int)>[])
      ..sort((a, b) => a.$1.compareTo(b.$1));
    final latestIntervals = latestSamples.map((sample) => sample.$2).toList();
    final poincare = _clinical.analyzeRrIntervals(
      latestIntervals.length > 1000
          ? latestIntervals.sublist(latestIntervals.length - 1000)
          : latestIntervals,
    );
    return ThirtyDayReportData(
      from: start,
      to: end,
      meanDailyRhr: _mean(rhr),
      meanDailyHrv: _mean(hrv),
      meanDailyRespiratoryRate: _mean(respiratory),
      meanSpo2: _mean(spo2),
      deepSleepMinutes: _meanByNight(stageMinutes['deep'], sleepNights),
      remSleepMinutes: _meanByNight(stageMinutes['rem'], sleepNights),
      otherSleepMinutes: _meanByNight(stageMinutes['other'], sleepNights),
      poincareSd1: poincare.sd1Ms,
      poincareSd2: poincare.sd2Ms,
      ectopicCandidates: poincare.ectopicCandidates,
    );
  }

  Future<Uint8List> generateThirtyDayPdf({DateTime? now}) async {
    final report = await collectThirtyDayMetrics(now: now);
    final document = pw.Document();
    String metric(double? value, String unit) =>
        value == null ? 'Unavailable' : '${value.toStringAsFixed(1)} $unit';
    document.addPage(
      pw.MultiPage(
        build: (context) => [
          pw.Header(
            level: 0,
            child: pw.Text('WHOOP Companion - 30-day wellness report'),
          ),
          pw.Text(
            'Period: ${report.from.toIso8601String().substring(0, 10)} to '
            '${report.to.toIso8601String().substring(0, 10)}',
          ),
          pw.SizedBox(height: 12),
          pw.Text('Heart and breathing metrics',
              style: pw.TextStyle(fontWeight: pw.FontWeight.bold)),
          pw.Bullet(
              text:
                  'Mean daily minimum HR: ${metric(report.meanDailyRhr, 'bpm')}'),
          pw.Bullet(
              text:
                  'Mean daily HRV RMSSD: ${metric(report.meanDailyHrv, 'ms')}'),
          pw.Bullet(
              text:
                  'Mean estimated respiratory rate: ${metric(report.meanDailyRespiratoryRate, '/min')}'),
          pw.Bullet(text: 'Mean SpO2 sample: ${metric(report.meanSpo2, '%')}'),
          pw.SizedBox(height: 12),
          pw.Text('Sleep architecture',
              style: pw.TextStyle(fontWeight: pw.FontWeight.bold)),
          pw.Bullet(
              text:
                  'Deep sleep: ${metric(report.deepSleepMinutes, 'min/night')}'),
          pw.Bullet(
              text:
                  'REM sleep: ${metric(report.remSleepMinutes, 'min/night')}'),
          pw.Bullet(
              text:
                  'Other recorded sleep: ${metric(report.otherSleepMinutes, 'min/night')}'),
          pw.SizedBox(height: 12),
          pw.Text('Latest available R-R / Poincare summary',
              style: pw.TextStyle(fontWeight: pw.FontWeight.bold)),
          pw.Bullet(text: 'SD1: ${metric(report.poincareSd1, 'ms')}'),
          pw.Bullet(text: 'SD2: ${metric(report.poincareSd2, 'ms')}'),
          pw.Bullet(
              text: 'Ectopic/outlier candidates: ${report.ectopicCandidates}'),
          pw.SizedBox(height: 20),
          pw.Text(
            'Wellness estimates from locally recorded samples; this report is not a diagnosis or substitute for clinical evaluation. '
            'R-R outlier candidates are signal-quality flags, not a medical finding. '
            'Share this report only with someone you choose.',
          ),
        ],
      ),
    );
    return Uint8List.fromList(await document.save());
  }

  Future<bool> shareThirtyDayPdf({DateTime? now}) async {
    final bytes = await generateThirtyDayPdf(now: now);
    return Printing.sharePdf(
      bytes: bytes,
      filename: 'whoop-companion-30-day-report.pdf',
    );
  }

  Future<File> exportEncryptedBackupFile(String password) async {
    final directory = await getApplicationDocumentsDirectory();
    final stamp = DateTime.now().toUtc().toIso8601String().replaceAll(':', '-');
    final snapshot = File(
      p.join(directory.path, 'whoop-snapshot-$stamp.sqlite'),
    );
    try {
      await _database.exportSnapshot(snapshot.path);
      final encrypted = await _backupCodec.encrypt(
        await snapshot.readAsBytes(),
        password: password,
      );
      final file =
          File(p.join(directory.path, 'whoop-backup-$stamp.whoopbackup'));
      await file.writeAsBytes(encrypted, flush: true);
      return file;
    } finally {
      if (await snapshot.exists()) await snapshot.delete();
    }
  }

  Future<void> importEncryptedBackupFile(
    File encryptedFile,
    String password,
  ) async {
    final directory = await getTemporaryDirectory();
    final stamp = DateTime.now().microsecondsSinceEpoch;
    final cleartextSnapshot =
        File(p.join(directory.path, 'whoop-restore-$stamp.sqlite'));
    try {
      final cleartext = await _backupCodec.decrypt(
        await encryptedFile.readAsBytes(),
        password: password,
      );
      await cleartextSnapshot.writeAsBytes(cleartext, flush: true);
      await _database.replaceWithSnapshot(cleartextSnapshot);
    } finally {
      if (await cleartextSnapshot.exists()) {
        await cleartextSnapshot.delete();
      }
    }
  }

  Future<String> createChallengeCode({
    required int streakDays,
    required int recoveryGreenDays,
    required String password,
    DateTime? generatedAt,
  }) async {
    return ChallengeCodeCodec(backupCodec: _backupCodec).create(
      streakDays: streakDays,
      recoveryGreenDays: recoveryGreenDays,
      password: password,
      generatedAt: generatedAt,
    );
  }

  Future<Map<String, Object?>> openChallengeCode(
    String code, {
    required String password,
  }) async {
    return ChallengeCodeCodec(backupCodec: _backupCodec)
        .open(code, password: password);
  }

  static String _dayKey(DateTime date) =>
      date.toUtc().toIso8601String().substring(0, 10);

  static double? _mean(List<double> values) =>
      values.isEmpty ? null : values.reduce((a, b) => a + b) / values.length;

  static double? _meanByNight(double? total, int nights) =>
      total == null || nights == 0 ? null : total / nights;
}
