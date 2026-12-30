import 'package:flutter_test/flutter_test.dart';
import 'package:whoop_companion/integrations/strava_service.dart';

void main() {
  test('parses Strava time, GPS distance, elevation, and pace streams', () {
    final streams = StravaActivityStreams.fromJson({
      'time': {
        'data': [0, 1, 2]
      },
      'distance': {
        'data': [0, 3, 6]
      },
      'altitude': {
        'data': [100, 101, 102]
      },
      'velocity_smooth': {
        'data': [2.8, 3.0, 3.2]
      },
    });

    expect(streams.timeSeconds, [0, 1, 2]);
    expect(streams.distanceMeters.last, 6);
    expect(streams.altitudeMeters, [100, 101, 102]);
    expect(streams.speedMetersPerSecond, [2.8, 3.0, 3.2]);
  });

  test('derives speed from distance and elapsed time when pace is absent', () {
    final streams = StravaActivityStreams.fromJson({
      'time': {
        'data': [0, 2, 4]
      },
      'distance': {
        'data': [0, 6, 14]
      },
    });

    expect(streams.speedMetersPerSecond, [0, 3, 4]);
    expect(streams.altitudeMeters, [0, 0, 0]);
  });

  test('rejects streams without aligned time and distance samples', () {
    expect(
      () => StravaActivityStreams.fromJson({
        'time': {
          'data': [0, 1]
        },
        'distance': {
          'data': [0]
        },
      }),
      throwsFormatException,
    );
  });
}
