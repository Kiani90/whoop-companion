import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_appauth/flutter_appauth.dart';
import 'package:http/http.dart' as http;

import '../storage/app_database.dart';

class StravaActivity {
  const StravaActivity({
    required this.id,
    required this.name,
    required this.type,
    required this.start,
    required this.elapsedSeconds,
    required this.distanceMeters,
  });
  final String id, name, type;
  final DateTime start;
  final int elapsedSeconds;
  final double distanceMeters;

  DateTime get end => start.add(Duration(seconds: elapsedSeconds));

  factory StravaActivity.fromJson(Map<String, dynamic> json) => StravaActivity(
        id: json['id'].toString(),
        name: json['name'] as String? ?? 'Activity',
        type: json['sport_type'] as String? ??
            json['type'] as String? ??
            'Workout',
        start: DateTime.parse(json['start_date'] as String).toUtc(),
        elapsedSeconds: (json['elapsed_time'] as num).toInt(),
        distanceMeters: (json['distance'] as num?)?.toDouble() ?? 0,
      );
}

class StravaActivityStreams {
  const StravaActivityStreams({
    required this.timeSeconds,
    required this.distanceMeters,
    required this.altitudeMeters,
    required this.speedMetersPerSecond,
  });

  final List<int> timeSeconds;
  final List<double> distanceMeters;
  final List<double> altitudeMeters;
  final List<double> speedMetersPerSecond;

  factory StravaActivityStreams.fromJson(Map<String, dynamic> json) {
    List<dynamic> stream(String name) {
      final value = json[name];
      return value is Map<String, dynamic> && value['data'] is List
          ? value['data'] as List<dynamic>
          : const [];
    }

    final times =
        stream('time').whereType<num>().map((v) => v.toInt()).toList();
    final distances =
        stream('distance').whereType<num>().map((v) => v.toDouble()).toList();
    final altitudes =
        stream('altitude').whereType<num>().map((v) => v.toDouble()).toList();
    final speeds = stream('velocity_smooth')
        .whereType<num>()
        .map((v) => v.toDouble())
        .toList();
    if (times.length < 2 || distances.length != times.length) {
      throw const FormatException(
          'Strava activity has incomplete time/distance streams');
    }
    return StravaActivityStreams(
      timeSeconds: List.unmodifiable(times),
      distanceMeters: List.unmodifiable(distances),
      altitudeMeters: List.unmodifiable(
        altitudes.length == times.length
            ? altitudes
            : List<double>.filled(times.length, 0),
      ),
      speedMetersPerSecond: List.unmodifiable(
        speeds.length == times.length
            ? speeds
            : _deriveSpeeds(times, distances),
      ),
    );
  }

  static List<double> _deriveSpeeds(List<int> times, List<double> distances) =>
      [
        for (var i = 0; i < times.length; i++)
          i == 0 || times[i] <= times[i - 1]
              ? 0
              : (distances[i] - distances[i - 1]) / (times[i] - times[i - 1]),
      ];
}

class StravaService {
  StravaService(this._database, {http.Client? client})
      : _http = client ?? http.Client();
  final AppDatabase _database;
  final http.Client _http;
  final FlutterAppAuth _appAuth = const FlutterAppAuth();
  String? _clientId;
  String? _clientSecret;
  String? _redirectUrl;
  String? _accessToken;
  String? _refreshToken;
  DateTime? _expiresAt;

  Future<void> authorize({
    required String clientId,
    required String clientSecret,
    required String redirectUrl,
  }) async {
    if (clientId.trim().isEmpty || clientSecret.isEmpty) {
      throw ArgumentError('Strava client ID and secret are required');
    }
    _clientId = clientId.trim();
    _clientSecret = clientSecret;
    _redirectUrl = redirectUrl;
    final response = await _appAuth.authorizeAndExchangeCode(
      AuthorizationTokenRequest(
        clientId,
        redirectUrl,
        clientSecret: clientSecret,
        serviceConfiguration: const AuthorizationServiceConfiguration(
          authorizationEndpoint:
              'https://www.strava.com/oauth/mobile/authorize',
          tokenEndpoint: 'https://www.strava.com/oauth/token',
        ),
        scopes: const ['activity:read_all', 'activity:write'],
        additionalParameters: const {'approval_prompt': 'auto'},
      ),
    );
    if (response.accessToken == null) {
      throw StateError('Strava authorization returned no access token');
    }
    _accessToken = response.accessToken;
    _refreshToken = response.refreshToken;
    _expiresAt = response.accessTokenExpirationDateTime;
  }

  Future<List<StravaActivity>> importRecentActivities({int limit = 50}) async {
    final token = await _validAccessToken();
    final response = await _http.get(
      Uri.https('www.strava.com', '/api/v3/athlete/activities', {
        'per_page': limit.clamp(1, 200).toString(),
      }),
      headers: {'Authorization': 'Bearer $token'},
    );
    if (response.statusCode != 200) {
      throw StateError(
          'Strava activity import failed: HTTP ${response.statusCode}');
    }
    final body = jsonDecode(response.body);
    if (body is! List) {
      throw const FormatException('Unexpected Strava activity response');
    }
    final activities = <StravaActivity>[];
    for (final item in body) {
      if (item is! Map<String, dynamic>) continue;
      final activity = StravaActivity.fromJson(item);
      activities.add(activity);
      await _database.storeWorkout(
        source: 'strava',
        externalId: activity.id,
        start: activity.start,
        end: activity.end,
        activity: activity.type,
        payload: {
          'name': activity.name,
          'distance_m': activity.distanceMeters,
          'strava_id': activity.id,
        },
      );
    }
    return activities;
  }

  Future<StravaActivityStreams> fetchActivityStreams(String activityId) async {
    if (!RegExp(r'^\d+$').hasMatch(activityId)) {
      throw ArgumentError.value(activityId, 'activityId');
    }
    final token = await _validAccessToken();
    final response = await _http.get(
      Uri.https(
        'www.strava.com',
        '/api/v3/activities/$activityId/streams',
        {
          'keys': 'time,distance,altitude,velocity_smooth',
          'key_by_type': 'true',
        },
      ),
      headers: {'Authorization': 'Bearer $token'},
    );
    if (response.statusCode != 200) {
      throw StateError(
          'Strava activity stream request failed: HTTP ${response.statusCode}');
    }
    final body = jsonDecode(response.body);
    if (body is! Map<String, dynamic>) {
      throw const FormatException('Unexpected Strava activity stream response');
    }
    return StravaActivityStreams.fromJson(body);
  }

  Future<String> uploadFit({
    required Uint8List fitBytes,
    required String name,
    String description = '',
  }) async {
    final token = await _validAccessToken();
    final request = http.MultipartRequest(
      'POST',
      Uri.https('www.strava.com', '/api/v3/uploads'),
    )
      ..headers['Authorization'] = 'Bearer $token'
      ..fields['data_type'] = 'fit'
      ..fields['name'] = name
      ..fields['description'] = description
      ..files.add(http.MultipartFile.fromBytes(
        'file',
        fitBytes,
        filename: 'whoop_workout.fit',
      ));
    final streamed = await _http.send(request);
    final response = await http.Response.fromStream(streamed);
    if (response.statusCode < 200 || response.statusCode >= 300) {
      throw StateError('Strava FIT upload failed: HTTP ${response.statusCode}');
    }
    final decoded = jsonDecode(response.body) as Map<String, dynamic>;
    final id = decoded['id']?.toString();
    if (id == null) {
      throw const FormatException('Strava upload response has no ID');
    }
    return id;
  }

  Future<String> _validAccessToken() async {
    if (_accessToken == null) throw StateError('Connect Strava before syncing');
    if (_expiresAt != null &&
        _expiresAt!
            .isBefore(DateTime.now().toUtc().add(const Duration(minutes: 1)))) {
      if (_refreshToken == null) {
        throw StateError('Strava session expired; reconnect to continue');
      }
      final response = await _appAuth.token(
        TokenRequest(
          _clientId!,
          _redirectUrl!,
          clientSecret: _clientSecret,
          refreshToken: _refreshToken,
          serviceConfiguration: const AuthorizationServiceConfiguration(
            authorizationEndpoint:
                'https://www.strava.com/oauth/mobile/authorize',
            tokenEndpoint: 'https://www.strava.com/oauth/token',
          ),
        ),
      );
      if (response.accessToken == null) {
        throw StateError('Strava token refresh failed; reconnect to continue');
      }
      _accessToken = response.accessToken;
      _refreshToken = response.refreshToken ?? _refreshToken;
      _expiresAt = response.accessTokenExpirationDateTime;
    }
    return _accessToken!;
  }

  void dispose() => _http.close();
}

class FitFileBuilder {
  static const _fitEpoch = 631065600000;

  static Uint8List fromHeartRates({
    required DateTime startUtc,
    required List<int> heartRates,
    required int secondsBetweenSamples,
  }) {
    if (heartRates.isEmpty ||
        secondsBetweenSamples <= 0 ||
        heartRates.any((rate) => rate < 25 || rate > 240)) {
      throw ArgumentError(
          'FIT export requires plausible HR samples and positive spacing');
    }
    final data = <int>[];
    void definition(int local, int global, List<List<int>> fields) {
      data.addAll(
          [0x40 | local, 0, 0, global & 0xff, global >> 8, fields.length]);
      for (final field in fields) {
        data.addAll(field);
      }
    }

    void message(int local, List<int> payload) {
      data.addAll([local, ...payload]);
    }

    final startSeconds =
        (startUtc.toUtc().millisecondsSinceEpoch - _fitEpoch) ~/ 1000;
    definition(0, 0, [
      [0, 1, 0],
      [1, 2, 0x84],
      [2, 2, 0x84],
      [3, 4, 0x8c],
      [4, 4, 0x86],
    ]);
    message(0, [4, 255, 255, 0, 0, 0, 0, ..._u32(startSeconds)]);
    definition(0, 20, [
      [253, 4, 0x86],
      [3, 1, 0x02],
    ]);
    for (var i = 0; i < heartRates.length; i++) {
      message(0,
          [..._u32(startSeconds + i * secondsBetweenSamples), heartRates[i]]);
    }
    return _assemble(data);
  }

  static Uint8List fromRrIntervals({
    required DateTime startUtc,
    required List<int> rrIntervalsMs,
  }) {
    if (rrIntervalsMs.isEmpty ||
        rrIntervalsMs.any((value) => value < 300 || value > 2000)) {
      throw ArgumentError('FIT HRV export requires valid R-R intervals');
    }
    final data = <int>[];
    void definition(int local, int global, List<List<int>> fields) {
      data.addAll(
          [0x40 | local, 0, 0, global & 0xff, global >> 8, fields.length]);
      for (final field in fields) {
        data.addAll(field);
      }
    }

    void message(int local, List<int> payload) {
      data.addAll([local, ...payload]);
    }

    final startSeconds =
        (startUtc.toUtc().millisecondsSinceEpoch - _fitEpoch) ~/ 1000;
    definition(0, 0, [
      [0, 1, 0],
      [1, 2, 0x84],
      [2, 2, 0x84],
      [3, 4, 0x8c],
      [4, 4, 0x86],
    ]);
    message(0, [4, 255, 255, 0, 0, 0, 0, ..._u32(startSeconds)]);
    var offset = 0;
    while (offset < rrIntervalsMs.length) {
      final count = (rrIntervalsMs.length - offset).clamp(1, 127);
      definition(0, 78, [
        [0, count * 2, 0x84],
      ]);
      final payload = <int>[];
      for (final interval in rrIntervalsMs.skip(offset).take(count)) {
        payload.add(interval & 0xff);
        payload.add((interval >> 8) & 0xff);
      }
      message(0, payload);
      offset += count;
    }
    return _assemble(data);
  }

  static Uint8List _assemble(List<int> data) {
    final payload = Uint8List.fromList(data);
    final header = <int>[
      14,
      0x20,
      0,
      0,
      payload.length & 0xff,
      (payload.length >> 8) & 0xff,
      (payload.length >> 16) & 0xff,
      payload.length >> 24,
      0x2e,
      0x46,
      0x49,
      0x54,
    ];
    final headerCrc = _fitCrc(header);
    header.addAll([headerCrc & 0xff, headerCrc >> 8]);
    final file = [...header, ...payload];
    final crc = _fitCrc(file);
    file.addAll([crc & 0xff, crc >> 8]);
    return Uint8List.fromList(file);
  }

  static List<int> _u32(int value) => [
        value & 0xff,
        (value >> 8) & 0xff,
        (value >> 16) & 0xff,
        value >> 24,
      ];

  static int _fitCrc(List<int> bytes) {
    var crc = 0;
    for (final byte in bytes) {
      crc ^= byte & 0xff;
      for (var bit = 0; bit < 8; bit++) {
        crc = (crc & 1) != 0 ? (crc >> 1) ^ 0xa001 : crc >> 1;
      }
    }
    return crc & 0xffff;
  }
}
