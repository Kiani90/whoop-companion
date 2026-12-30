import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:whoop_companion/integrations/automation_engine.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('recovery rules cap strain only below the configured threshold',
      () async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final engine = AutomationEngine(
      preferences: prefs,
      client: MockClient((_) async => http.Response('', 204)),
      launchShortcut: (_) async => true,
    );
    const rules = [
      RecoveryAutomationRule(
        enabled: true,
        recoveryBelow: 34,
        strainTargetCap: 8,
        setSleepGoalMode: true,
      ),
    ];

    expect(
      engine.evaluateRecovery(recoveryScore: 33, rules: rules).strainTargetCap,
      8,
    );
    expect(
      engine.evaluateRecovery(recoveryScore: 34, rules: rules).matched,
      isFalse,
    );
    expect(
      engine.evaluateRecovery(recoveryScore: null, rules: rules).matched,
      isFalse,
    );
    engine.close();
  });

  test('wake-up actions send minimal webhook and launch encoded shortcut',
      () async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    Map<String, dynamic>? sentBody;
    Uri? shortcutUri;
    final engine = AutomationEngine(
      preferences: prefs,
      client: MockClient((request) async {
        sentBody = jsonDecode(request.body) as Map<String, dynamic>;
        expect(request.url.toString(), 'https://example.test/hook');
        return http.Response('', 204);
      }),
      launchShortcut: (uri) async {
        shortcutUri = uri;
        return true;
      },
    );
    await engine.saveWakeUpActions(
      webhookUrl: 'https://example.test/hook',
      shortcutName: 'Morning check-in',
    );
    await engine.triggerWakeUp(
      DateTime.utc(2026, 12, 30, 7),
      event: WakeUpEvent.alarmDismissed,
    );

    expect(sentBody?['event'], 'whoop_alarm_dismissed');
    expect(sentBody?.keys, containsAll(['event', 'occurredAt']));
    expect(shortcutUri?.scheme, 'shortcuts');
    expect(shortcutUri?.host, 'run-shortcut');
    expect(shortcutUri?.queryParameters['name'], 'Morning check-in');
    engine.close();
  });

  test('scheduled alarm and dismissal share one persisted action cycle',
      () async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    var webhookCalls = 0;
    var shortcutCalls = 0;
    final engine = AutomationEngine(
      preferences: prefs,
      client: MockClient((request) async {
        webhookCalls++;
        final body = jsonDecode(request.body) as Map<String, dynamic>;
        expect(body['event'], 'whoop_alarm_fired');
        return http.Response('', 204);
      }),
      launchShortcut: (_) async {
        shortcutCalls++;
        return true;
      },
    );
    final alarmAt = DateTime.utc(2026, 12, 30, 7);
    await engine.saveWakeUpActions(
      webhookUrl: 'https://example.test/hook',
      shortcutName: 'Morning check-in',
    );
    await engine.scheduleWakeUpAlarm(alarmAt);

    expect(
      await engine.checkScheduledAlarm(
        now: alarmAt.subtract(const Duration(seconds: 1)),
      ),
      isFalse,
    );

    final concurrentChecks = await Future.wait([
      engine.checkScheduledAlarm(now: alarmAt),
      engine.checkScheduledAlarm(now: alarmAt),
    ]);
    expect(concurrentChecks, [true, true]);
    expect(webhookCalls, 1);
    expect(shortcutCalls, 1);
    expect(
      await engine.triggerWakeUpOnceForAlarm(
        alarmAt: alarmAt,
        occurredAt: alarmAt.add(const Duration(minutes: 2)),
        event: WakeUpEvent.alarmDismissed,
      ),
      isFalse,
    );

    final restoredEngine = AutomationEngine(
      preferences: prefs,
      client: MockClient((_) async => http.Response('', 204)),
      launchShortcut: (_) async => true,
    );
    expect(
      await restoredEngine.checkScheduledAlarm(
        now: alarmAt.add(const Duration(hours: 1)),
      ),
      isFalse,
    );
    expect(webhookCalls, 1);

    await engine.cancelScheduledWakeUpAlarm();
    engine.close();
    restoredEngine.close();
  });

  test('rejects insecure webhook URLs', () async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final engine = AutomationEngine(
      preferences: prefs,
      client: MockClient((_) async => http.Response('', 204)),
      launchShortcut: (_) async => true,
    );

    await expectLater(
      engine.saveWakeUpActions(
        webhookUrl: 'http://example.test/hook',
        shortcutName: '',
      ),
      throwsArgumentError,
    );
    engine.close();
  });
}
