import 'dart:convert';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:http/http.dart' as http;

import '../biometrics/biometrics_engine.dart';
import '../biometrics/clinical_analytics.dart';
import '../storage/app_database.dart';

enum AiCoachProvider { openAI, anthropic }

extension AiCoachProviderDetails on AiCoachProvider {
  String get label => this == AiCoachProvider.openAI ? 'OpenAI' : 'Anthropic';
  String get secretKey =>
      this == AiCoachProvider.openAI ? 'openai_api_key' : 'anthropic_api_key';
}

class AiCoachTurn {
  const AiCoachTurn({required this.role, required this.content});
  final String role;
  final String content;
}

class CoachSummaryBuilder {
  CoachSummaryBuilder(this._database);

  final AppDatabase _database;
  final _biometrics = BiometricsEngine();
  final _clinical = const ClinicalAnalytics();

  Future<Map<String, Object?>> build14DaySummary({DateTime? now}) async {
    final end = (now ?? DateTime.now()).toUtc();
    final start = end.subtract(const Duration(days: 14));
    final sensor = await _database.sensorSamplesBetween(start, end);
    final realtime = await _database.realtimeSamplesBetween(start, end);
    final days = <String, _CoachDay>{};
    for (final row in [...sensor, ...realtime]) {
      final timestamp =
          (row['hardware_timestamp_ms'] ?? row['sample_timestamp_ms']) as int?;
      if (timestamp == null) continue;
      final dayKey = DateTime.fromMillisecondsSinceEpoch(timestamp, isUtc: true)
          .toIso8601String()
          .substring(0, 10);
      final day = days.putIfAbsent(dayKey, _CoachDay.new);
      final bpm = row['heart_rate_bpm'];
      if (bpm is num && bpm > 0) {
        day.heartRates.add(bpm.round());
        day.heartRateSamples.add((timestamp, bpm.round()));
      }
      final encodedRr = row['rr_intervals_json'];
      if (encodedRr is String) {
        final decoded = jsonDecode(encodedRr);
        if (decoded is List) {
          day.rrIntervals.addAll([
            for (final value in decoded)
              if (value is num && value >= 300 && value <= 2000) value.round(),
          ]);
        }
      }
    }

    final sleep = await _database.sleepSamplesBetween(start, end);
    for (final row in sleep) {
      final timestamp = row['hardware_timestamp_ms'] as int?;
      final seconds = row['duration_seconds'] as int? ?? 0;
      if (timestamp == null || seconds <= 0) continue;
      final dayKey = DateTime.fromMillisecondsSinceEpoch(timestamp, isUtc: true)
          .toIso8601String()
          .substring(0, 10);
      final stage = (row['stage'] as String? ?? '').toLowerCase();
      final category = stage.contains('deep')
          ? 'deep'
          : stage.contains('rem')
              ? 'rem'
              : stage.contains('awake')
                  ? 'awake'
                  : 'other';
      final day = days.putIfAbsent(dayKey, _CoachDay.new);
      day.sleepSeconds.update(category, (value) => value + seconds,
          ifAbsent: () => seconds);
    }

    final dailyHrv = <String, double>{};
    final dailyRhr = <String, double>{};
    final dailyStrain = <String, double>{};
    for (final entry in days.entries) {
      final day = entry.value;
      if (day.rrIntervals.length >= 2) {
        final result = _clinical.analyzeRrIntervals(day.rrIntervals);
        if (result.rmssdMs != null) dailyHrv[entry.key] = result.rmssdMs!;
      }
      if (day.heartRates.isNotEmpty) {
        dailyRhr[entry.key] =
            day.heartRates.reduce((a, b) => a < b ? a : b).toDouble();
        final heartRateSamples = day.heartRateSamples
          ..sort((first, second) => first.$1.compareTo(second.$1));
        dailyStrain[entry.key] = _biometrics.strainIndex(
          _biometrics.edwardsTrimp(
            heartRateSamples.map((sample) => sample.$2.toDouble()).toList(),
            190,
            sampleDurationsMinutes: sampleDurationsMinutes(
              heartRateSamples.map((sample) => sample.$1).toList(),
            ),
          ),
        );
      }
    }
    final hrvBaseline = dailyHrv.values.toList();
    final rhrBaseline = dailyRhr.values.toList();
    final daily = <Map<String, Object?>>[];
    final dateKeys = days.keys.toList()..sort();
    for (final key in dateKeys) {
      final day = days[key]!;
      final hrv = dailyHrv[key];
      final rhr = dailyRhr[key];
      int? recovery;
      if (hrv != null && rhr != null) {
        recovery = _biometrics
            .recovery(
              hrv: hrv,
              restingHr: rhr,
              hrvBaseline: hrvBaseline,
              restingHrBaseline: rhrBaseline,
            )
            .score;
      }
      daily.add({
        'date': key,
        'recoveryPct': recovery,
        'hrvRmssdMs': _rounded(hrv),
        'rhrEstimateBpm': _rounded(rhr),
        'strainEstimate': _rounded(dailyStrain[key]),
        'sleepMinutes': {
          for (final entry in day.sleepSeconds.entries)
            entry.key: (entry.value / 60).round(),
        },
      });
    }

    final latestBloodwork = <String, Map<String, Object?>>{};
    for (final row in await _database.recentLabBiomarkers(limit: 100)) {
      final marker = row['biomarker'];
      if (marker is! String || latestBloodwork.containsKey(marker)) continue;
      latestBloodwork[marker] = {
        'value': row['value'],
        'unit': row['unit'],
        'measuredAt': _dateFromEpoch(row['measured_at_ms']),
      };
    }
    final journal = <Map<String, Object?>>[];
    for (final row in await _database.recentJournalEntries(limit: 50)) {
      final timestamp = row['created_at_ms'];
      if (timestamp is! int || timestamp < start.millisecondsSinceEpoch) {
        continue;
      }
      final content = row['value']?.toString() ?? '';
      journal.add({
        'date': _dateFromEpoch(timestamp),
        'habit': content.length > 180 ? content.substring(0, 180) : content,
      });
      if (journal.length == 10) break;
    }

    return {
      'window': {
        'from': start.toIso8601String().substring(0, 10),
        'to': end.toIso8601String().substring(0, 10),
      },
      'daily': daily,
      'latestBloodwork': latestBloodwork,
      'journalHabits': journal,
      'methodNotes': [
        'Recovery, strain, and RHR are estimates from local samples.',
        'Missing values mean no adequate local data was recorded.',
      ],
    };
  }

  static double? _rounded(double? value) =>
      value == null ? null : double.parse(value.toStringAsFixed(1));

  static String? _dateFromEpoch(Object? epoch) => epoch is int
      ? DateTime.fromMillisecondsSinceEpoch(epoch, isUtc: true)
          .toIso8601String()
          .substring(0, 10)
      : null;
}

class AiCoachService {
  AiCoachService({
    http.Client? client,
    FlutterSecureStorage? secureStorage,
    Future<String?> Function(String key)? readSecret,
    Future<void> Function(String key, String value)? writeSecret,
    Future<void> Function(String key)? deleteSecret,
  })  : _client = client ?? http.Client(),
        _secureStorage = secureStorage ?? const FlutterSecureStorage(),
        _readSecret = readSecret,
        _writeSecret = writeSecret,
        _deleteSecret = deleteSecret;

  final http.Client _client;
  final FlutterSecureStorage _secureStorage;
  final Future<String?> Function(String key)? _readSecret;
  final Future<void> Function(String key, String value)? _writeSecret;
  final Future<void> Function(String key)? _deleteSecret;

  Future<void> saveApiKey(AiCoachProvider provider, String apiKey) async {
    final key = apiKey.trim();
    if (key.length < 12 || key.contains(RegExp(r'\s'))) {
      throw ArgumentError('Enter a valid API key without whitespace');
    }
    final write = _writeSecret;
    if (write != null) {
      await write(provider.secretKey, key);
    } else {
      await _secureStorage.write(key: provider.secretKey, value: key);
    }
  }

  Future<void> deleteApiKey(AiCoachProvider provider) async {
    final remove = _deleteSecret;
    if (remove != null) {
      await remove(provider.secretKey);
    } else {
      await _secureStorage.delete(key: provider.secretKey);
    }
  }

  Future<bool> hasApiKey(AiCoachProvider provider) async =>
      (await _readApiKey(provider)) != null;

  Future<String> ask({
    required AiCoachProvider provider,
    required String question,
    required Map<String, Object?> fourteenDaySummary,
    List<AiCoachTurn> conversation = const [],
  }) async {
    final prompt = question.trim();
    if (prompt.isEmpty) throw ArgumentError('Enter a question for the coach');
    if (jsonEncode(fourteenDaySummary).length > 16000) {
      throw ArgumentError('The wellness summary exceeds the safe size limit');
    }
    final key = await _readApiKey(provider);
    if (key == null) {
      throw StateError('Save a ${provider.label} API key before chatting');
    }
    if (provider == AiCoachProvider.openAI) {
      return _askOpenAi(key, prompt, fourteenDaySummary, conversation);
    }
    return _askAnthropic(key, prompt, fourteenDaySummary, conversation);
  }

  Future<String?> _readApiKey(AiCoachProvider provider) {
    final read = _readSecret;
    return read == null
        ? _secureStorage.read(key: provider.secretKey)
        : read(provider.secretKey);
  }

  Future<String> _askOpenAi(
    String key,
    String question,
    Map<String, Object?> summary,
    List<AiCoachTurn> history,
  ) async {
    final messages = <Map<String, String>>[
      {
        'role': 'system',
        'content': 'You are a wellness and training coach. Do not diagnose, '
            'prescribe medication, or claim these estimates are clinical. '
            'Mention uncertainty and suggest professional care for medical concerns. '
            'Use this compact 14-day local summary: ${jsonEncode(summary)}',
      },
      for (final turn in history)
        if (turn.role == 'user' || turn.role == 'assistant')
          {'role': turn.role, 'content': turn.content},
      {'role': 'user', 'content': question},
    ];
    final response = await _client.post(
      Uri.https('api.openai.com', '/v1/chat/completions'),
      headers: {
        'Authorization': 'Bearer $key',
        'Content-Type': 'application/json',
      },
      body: jsonEncode({
        'model': 'gpt-4o-mini',
        'messages': messages,
        'temperature': 0.4,
        'max_tokens': 700,
      }),
    );
    if (response.statusCode < 200 || response.statusCode >= 300) {
      throw AiCoachRequestException(
          'OpenAI request failed (${response.statusCode})');
    }
    final body = jsonDecode(response.body);
    Object? content;
    if (body is Map) {
      final choices = body['choices'];
      if (choices is List && choices.isNotEmpty && choices.first is Map) {
        final message = (choices.first as Map)['message'];
        if (message is Map) content = message['content'];
      }
    }
    if (content is! String || content.trim().isEmpty) {
      throw const FormatException('OpenAI returned an empty coach response');
    }
    return content.trim();
  }

  Future<String> _askAnthropic(
    String key,
    String question,
    Map<String, Object?> summary,
    List<AiCoachTurn> history,
  ) async {
    final response = await _client.post(
      Uri.https('api.anthropic.com', '/v1/messages'),
      headers: {
        'x-api-key': key,
        'anthropic-version': '2023-06-01',
        'Content-Type': 'application/json',
      },
      body: jsonEncode({
        'model': 'claude-3-5-haiku-latest',
        'max_tokens': 700,
        'system': 'You are a wellness and training coach. Do not diagnose or '
            'prescribe medication. State uncertainty and recommend professional '
            'care for medical concerns. Compact 14-day local summary: '
            '${jsonEncode(summary)}',
        'messages': [
          for (final turn in history)
            if (turn.role == 'user' || turn.role == 'assistant')
              {'role': turn.role, 'content': turn.content},
          {'role': 'user', 'content': question},
        ],
      }),
    );
    if (response.statusCode < 200 || response.statusCode >= 300) {
      throw AiCoachRequestException(
          'Anthropic request failed (${response.statusCode})');
    }
    final body = jsonDecode(response.body);
    final blocks = body is Map ? body['content'] : null;
    if (blocks is! List) {
      throw const FormatException('Anthropic returned an invalid response');
    }
    final text = blocks
        .whereType<Map>()
        .where((block) => block['type'] == 'text' && block['text'] is String)
        .map((block) => block['text'] as String)
        .join('\n')
        .trim();
    if (text.isEmpty) {
      throw const FormatException('Anthropic returned an empty coach response');
    }
    return text;
  }

  void close() => _client.close();
}

class AiCoachRequestException implements Exception {
  const AiCoachRequestException(this.message);
  final String message;
  @override
  String toString() => message;
}

class _CoachDay {
  final heartRates = <int>[];
  final heartRateSamples = <(int, int)>[];
  final rrIntervals = <int>[];
  final sleepSeconds = <String, int>{};
}
