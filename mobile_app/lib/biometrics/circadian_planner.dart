import 'dart:math' as math;

class SleepWindow {
  const SleepWindow({required this.start, required this.end});

  final DateTime start;
  final DateTime end;

  Duration get duration => end.difference(start);
}

class SleepEpochRecord {
  const SleepEpochRecord({required this.start, required this.duration});

  final DateTime start;
  final Duration duration;
}

class CircadianPlan {
  const CircadianPlan({
    required this.averageMidpointMinute,
    required this.averageSleepMinutes,
    required this.socialJetLagMinutes,
    required this.morningLightAtUtc,
    required this.caffeineCutoffAtUtc,
    required this.destinationUtcOffsetMinutes,
  });

  final int? averageMidpointMinute;
  final int? averageSleepMinutes;
  final int? socialJetLagMinutes;
  final DateTime? morningLightAtUtc;
  final DateTime? caffeineCutoffAtUtc;
  final int destinationUtcOffsetMinutes;
}

class CircadianPlanner {
  const CircadianPlanner();

  List<SleepWindow> windowsFromEpochs(List<SleepEpochRecord> epochs) {
    final sorted = epochs
        .where((epoch) => epoch.duration > Duration.zero)
        .toList()
      ..sort((a, b) => a.start.compareTo(b.start));
    if (sorted.isEmpty) return const [];

    final windows = <SleepWindow>[];
    var start = sorted.first.start;
    var end = start.add(sorted.first.duration);
    for (final epoch in sorted.skip(1)) {
      final epochEnd = epoch.start.add(epoch.duration);
      if (epoch.start.isAfter(end.add(const Duration(minutes: 45)))) {
        if (end.difference(start) >= const Duration(hours: 2)) {
          windows.add(SleepWindow(start: start, end: end));
        }
        start = epoch.start;
        end = epochEnd;
      } else if (epochEnd.isAfter(end)) {
        end = epochEnd;
      }
    }
    if (end.difference(start) >= const Duration(hours: 2)) {
      windows.add(SleepWindow(start: start, end: end));
    }
    return List.unmodifiable(windows);
  }

  CircadianPlan plan({
    required DateTime now,
    required List<SleepWindow> recentSleep,
    required int destinationUtcOffsetMinutes,
  }) {
    if (destinationUtcOffsetMinutes < -12 * 60 ||
        destinationUtcOffsetMinutes > 14 * 60) {
      throw ArgumentError.value(
        destinationUtcOffsetMinutes,
        'destinationUtcOffsetMinutes',
      );
    }
    final windows = recentSleep
        .where((window) =>
            window.end.isAfter(window.start) &&
            window.duration >= const Duration(hours: 2) &&
            window.duration <= const Duration(hours: 18))
        .toList();

    final midpoints = <int>[];
    final weekdays = <int>[];
    final weekends = <int>[];
    var totalMinutes = 0;
    for (final window in windows) {
      final midpoint = window.start.add(
        Duration(milliseconds: window.duration.inMilliseconds ~/ 2),
      );
      final minute = midpoint.hour * 60 + midpoint.minute;
      midpoints.add(minute);
      totalMinutes += window.duration.inMinutes;
      if (midpoint.weekday >= DateTime.saturday) {
        weekends.add(minute);
      } else {
        weekdays.add(minute);
      }
    }

    final meanMidpoint = _circularMean(midpoints);
    final socialJetLag = weekdays.isEmpty || weekends.isEmpty
        ? null
        : _circularDistance(_circularMean(weekdays), _circularMean(weekends));
    if (meanMidpoint == null || windows.isEmpty) {
      return CircadianPlan(
        averageMidpointMinute: null,
        averageSleepMinutes: null,
        socialJetLagMinutes: socialJetLag,
        morningLightAtUtc: null,
        caffeineCutoffAtUtc: null,
        destinationUtcOffsetMinutes: destinationUtcOffsetMinutes,
      );
    }

    final averageSleepMinutes = totalMinutes ~/ windows.length;
    final sleepOnset = (meanMidpoint - averageSleepMinutes ~/ 2 + 1440) % 1440;
    final localNow = now.toUtc().add(
          Duration(minutes: destinationUtcOffsetMinutes),
        );
    final lightAtUtc = _nextLocalTimeUtc(
      localNow,
      7 * 60 + 30,
      destinationUtcOffsetMinutes,
    );
    final caffeineMinute = (sleepOnset - 8 * 60 + 2880) % 1440;
    final caffeineAtUtc = _nextLocalTimeUtc(
      localNow,
      caffeineMinute,
      destinationUtcOffsetMinutes,
    );
    return CircadianPlan(
      averageMidpointMinute: meanMidpoint,
      averageSleepMinutes: averageSleepMinutes,
      socialJetLagMinutes: socialJetLag,
      morningLightAtUtc: lightAtUtc,
      caffeineCutoffAtUtc: caffeineAtUtc,
      destinationUtcOffsetMinutes: destinationUtcOffsetMinutes,
    );
  }

  DateTime _nextLocalTimeUtc(DateTime localNow, int minute, int offsetMinutes) {
    var local = DateTime.utc(
      localNow.year,
      localNow.month,
      localNow.day,
      minute ~/ 60,
      minute % 60,
    );
    if (!local.isAfter(localNow)) local = local.add(const Duration(days: 1));
    return local.subtract(Duration(minutes: offsetMinutes));
  }

  int? _circularMean(List<int> minutes) {
    if (minutes.isEmpty) return null;
    var x = 0.0, y = 0.0;
    for (final minute in minutes) {
      final angle = minute / 1440 * 2 * math.pi;
      x += math.cos(angle);
      y += math.sin(angle);
    }
    final angle = (math.atan2(y, x) + 2 * math.pi) % (2 * math.pi);
    return (angle / (2 * math.pi) * 1440).round() % 1440;
  }

  int? _circularDistance(int? first, int? second) {
    if (first == null || second == null) return null;
    final difference = (first - second).abs();
    return math.min(difference, 1440 - difference);
  }
}
