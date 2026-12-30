// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:whoop_companion/ui/screens/sleep_detail_screen.dart';
import 'package:whoop_companion/ui/screens/today_dashboard_screen.dart';
import 'package:whoop_companion/ui/theme/app_theme.dart';

void main() {
  testWidgets('Today dashboard opens sleep details from its sleep ring',
      (tester) async {
    var openedSleep = false;
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.dark,
        home: Scaffold(
          body: SingleChildScrollView(
            child: TodayDashboardScreen(
              recovery: 78,
              strain: 0,
              sleepPerformance: 91,
              heartRate: 62,
              sleepHours: 6.8,
              factors: const [],
              zoneMinutes: const [0, 0, 0, 0, 0],
              sleepDebtMinutes: 24,
              bedtime: const TimeOfDay(hour: 22, minute: 30),
              wakeWindowStart: DateTime(2026, 1, 1, 6, 30),
              wakeWindowEnd: DateTime(2026, 1, 1, 7, 30),
              onOpenSleep: () => openedSleep = true,
            ),
          ),
        ),
      ),
    );
    await tester.pump(const Duration(milliseconds: 80));

    await tester.tap(find.text('SLEEP'));
    expect(openedSleep, isTrue);
    expect(find.text('Sleep need & bedtime'), findsOneWidget);
    expect(find.text('Live day strain'), findsOneWidget);
  });

  testWidgets('Sleep hypnogram scrubbing reveals epoch biometrics',
      (tester) async {
    final start = DateTime(2026, 2, 1, 23);
    final epochs = [
      SleepTelemetryEpoch(
        at: start,
        stage: 'Light',
        heartRate: 65,
        hrvMs: 42,
        skinTemperatureC: 33.2,
      ),
      SleepTelemetryEpoch(
        at: start.add(const Duration(seconds: 30)),
        stage: 'Deep',
        heartRate: 58,
        hrvMs: 51,
        skinTemperatureC: 33.1,
      ),
      SleepTelemetryEpoch(
        at: start.add(const Duration(seconds: 60)),
        stage: 'REM',
        heartRate: 61,
        hrvMs: 47,
        skinTemperatureC: 33.3,
      ),
    ];
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.dark,
        home: Scaffold(
          body: SleepDetailScreen(
            epochs: epochs,
            baselineStageMinutes: const {'Light': 180, 'Deep': 90},
            sleepDebtMinutes: 45,
            socialJetLagMinutes: 75,
            onsetLatencyMinutes: 12,
            restingHeartRate: 54,
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    final chart = find.byKey(const ValueKey('sleep-hypnogram'));
    final origin = tester.getTopLeft(chart);
    final size = tester.getSize(chart);
    await tester.tapAt(Offset(origin.dx + size.width * 0.1, origin.dy + 60));
    await tester.pumpAndSettle();

    expect(find.textContaining('HR 65 bpm'), findsOneWidget);
    expect(find.textContaining('HRV 42 ms'), findsOneWidget);
    expect(find.text('Sleep hypnogram'), findsOneWidget);
  });
}
