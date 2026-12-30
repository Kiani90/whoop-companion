import 'dart:convert';

import 'package:home_widget/home_widget.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:url_launcher/url_launcher.dart';

class RecoveryAutomationRule {
  const RecoveryAutomationRule({
    required this.enabled,
    required this.recoveryBelow,
    required this.strainTargetCap,
    required this.setSleepGoalMode,
  });

  final bool enabled;
  final int recoveryBelow;
  final double strainTargetCap;
  final bool setSleepGoalMode;

  Map<String, Object?> toJson() => {
        'enabled': enabled,
        'recoveryBelow': recoveryBelow,
        'strainTargetCap': strainTargetCap,
        'setSleepGoalMode': setSleepGoalMode,
      };

  factory RecoveryAutomationRule.fromJson(Map<String, dynamic> json) =>
      RecoveryAutomationRule(
        enabled: json['enabled'] == true,
        recoveryBelow: (json['recoveryBelow'] as num?)?.toInt() ?? 34,
        strainTargetCap: (json['strainTargetCap'] as num?)?.toDouble() ?? 8,
        setSleepGoalMode: json['setSleepGoalMode'] == true,
      );

  void validate() {
    if (recoveryBelow < 0 ||
        recoveryBelow > 100 ||
        !strainTargetCap.isFinite ||
        strainTargetCap < 0 ||
        strainTargetCap > 21) {
      throw ArgumentError('Recovery rule values are outside valid ranges');
    }
  }
}

class RecoveryAutomationOutcome {
  const RecoveryAutomationOutcome({
    required this.matched,
    required this.strainTargetCap,
    required this.setSleepGoalMode,
  });

  final bool matched;
  final double? strainTargetCap;
  final bool setSleepGoalMode;
}

class WakeUpActionSettings {
  const WakeUpActionSettings({
    required this.webhookUrl,
    required this.shortcutName,
  });

  final String webhookUrl;
  final String shortcutName;
}

enum WakeUpEvent {
  alarmFired('whoop_alarm_fired'),
  alarmDismissed('whoop_alarm_dismissed'),
  test('whoop_alarm_test');

  const WakeUpEvent(this.wireName);

  final String wireName;
}

class AutomationEngine {
  AutomationEngine({
    SharedPreferences? preferences,
    http.Client? client,
    Future<bool> Function(Uri uri)? launchShortcut,
  })  : _preferences = preferences,
        _client = client ?? http.Client(),
        _launchShortcut = launchShortcut ??
            ((uri) => launchUrl(uri, mode: LaunchMode.externalApplication));

  static const _rulesKey = 'recovery_automation_rules_v1';
  static const _webhookKey = 'wakeup_webhook_url_v1';
  static const _shortcutKey = 'wakeup_shortcut_name_v1';
  static const _scheduledAlarmKey = 'scheduled_wakeup_alarm_v1';
  static const _handledWakeUpCyclesKey = 'handled_wakeup_alarm_cycles_v1';
  static const _minimumRecovery = 0;
  static const _maximumRecovery = 100;
  final SharedPreferences? _preferences;
  final http.Client _client;
  final Future<bool> Function(Uri uri) _launchShortcut;
  final _pendingAlarmActions = <String, Future<bool>>{};

  Future<SharedPreferences> get _prefs async {
    final preferences = _preferences;
    return preferences ?? await SharedPreferences.getInstance();
  }

  Future<List<RecoveryAutomationRule>> loadRules() async {
    final encoded = (await _prefs).getString(_rulesKey);
    if (encoded == null) return const [];
    final decoded = jsonDecode(encoded);
    if (decoded is! List) {
      throw const FormatException('Stored automation rules are invalid');
    }
    return [
      for (final item in decoded)
        if (item is Map<String, dynamic>)
          RecoveryAutomationRule.fromJson(item)
        else
          throw const FormatException('Stored automation rule is invalid'),
    ];
  }

  Future<void> saveRules(List<RecoveryAutomationRule> rules) async {
    for (final rule in rules) {
      rule.validate();
    }
    final saved = await (await _prefs).setString(_rulesKey, jsonEncode(rules));
    if (!saved) throw StateError('Could not save automation rules locally');
  }

  RecoveryAutomationOutcome evaluateRecovery({
    required int? recoveryScore,
    required List<RecoveryAutomationRule> rules,
  }) {
    if (recoveryScore == null ||
        recoveryScore < _minimumRecovery ||
        recoveryScore > _maximumRecovery) {
      return const RecoveryAutomationOutcome(
        matched: false,
        strainTargetCap: null,
        setSleepGoalMode: false,
      );
    }
    final matches = rules.where((rule) {
      rule.validate();
      return rule.enabled && recoveryScore < rule.recoveryBelow;
    }).toList();
    if (matches.isEmpty) {
      return const RecoveryAutomationOutcome(
        matched: false,
        strainTargetCap: null,
        setSleepGoalMode: false,
      );
    }
    return RecoveryAutomationOutcome(
      matched: true,
      strainTargetCap: matches
          .map((rule) => rule.strainTargetCap)
          .reduce((a, b) => a < b ? a : b),
      setSleepGoalMode: matches.any((rule) => rule.setSleepGoalMode),
    );
  }

  Future<void> saveWakeUpActions({
    required String webhookUrl,
    required String shortcutName,
  }) async {
    final trimmedUrl = webhookUrl.trim();
    if (trimmedUrl.isNotEmpty) {
      final uri = Uri.tryParse(trimmedUrl);
      if (uri == null ||
          uri.scheme.toLowerCase() != 'https' ||
          uri.host.isEmpty ||
          uri.userInfo.isNotEmpty) {
        throw ArgumentError('Wake-up webhook must be a valid HTTPS URL');
      }
    }
    if (shortcutName.trim().contains(RegExp(r'[\r\n]'))) {
      throw ArgumentError('Shortcut name cannot contain line breaks');
    }
    final prefs = await _prefs;
    final urlSaved = await prefs.setString(_webhookKey, trimmedUrl);
    final shortcutSaved =
        await prefs.setString(_shortcutKey, shortcutName.trim());
    if (!urlSaved || !shortcutSaved) {
      throw StateError('Could not save wake-up actions locally');
    }
  }

  Future<WakeUpActionSettings> loadWakeUpActions() async {
    final prefs = await _prefs;
    return WakeUpActionSettings(
      webhookUrl: prefs.getString(_webhookKey) ?? '',
      shortcutName: prefs.getString(_shortcutKey) ?? '',
    );
  }

  Future<void> scheduleWakeUpAlarm(DateTime at) async {
    final saved = await (await _prefs).setString(
      _scheduledAlarmKey,
      at.toUtc().toIso8601String(),
    );
    if (!saved) throw StateError('Could not save the scheduled alarm time');
  }

  Future<DateTime?> scheduledWakeUpAlarm() async {
    final encoded = (await _prefs).getString(_scheduledAlarmKey);
    if (encoded == null) return null;
    final scheduled = DateTime.tryParse(encoded);
    if (scheduled == null) {
      throw const FormatException('Stored alarm time is invalid');
    }
    return scheduled.toUtc();
  }

  Future<void> cancelScheduledWakeUpAlarm() async {
    final removed = await (await _prefs).remove(_scheduledAlarmKey);
    if (!removed) throw StateError('Could not clear the scheduled alarm time');
  }

  Future<bool> checkScheduledAlarm({DateTime? now}) async {
    final scheduled = await scheduledWakeUpAlarm();
    if (scheduled == null) return false;
    final current = (now ?? DateTime.now()).toUtc();
    if (current.isBefore(scheduled)) return false;
    return triggerWakeUpOnceForAlarm(
      alarmAt: scheduled,
      occurredAt: current,
      event: WakeUpEvent.alarmFired,
    );
  }

  Future<bool> triggerWakeUpOnceForAlarm({
    required DateTime alarmAt,
    required DateTime occurredAt,
    required WakeUpEvent event,
  }) {
    if (event == WakeUpEvent.test) {
      throw ArgumentError.value(event, 'event', 'Alarm events only');
    }
    final cycle = alarmAt.toUtc().toIso8601String();
    final pending = _pendingAlarmActions[cycle];
    if (pending != null) return pending;
    final action = _triggerWakeUpOnceForAlarm(
      cycle: cycle,
      occurredAt: occurredAt,
      event: event,
    );
    _pendingAlarmActions[cycle] = action;
    return action.whenComplete(() => _pendingAlarmActions.remove(cycle));
  }

  Future<bool> _triggerWakeUpOnceForAlarm({
    required String cycle,
    required DateTime occurredAt,
    required WakeUpEvent event,
  }) async {
    final prefs = await _prefs;
    final handledCycles = prefs.getStringList(_handledWakeUpCyclesKey) ?? [];
    if (handledCycles.contains(cycle)) return false;
    final updatedCycles = [...handledCycles, cycle];
    if (updatedCycles.length > 64) {
      updatedCycles.removeRange(0, updatedCycles.length - 64);
    }
    final saved = await prefs.setStringList(
      _handledWakeUpCyclesKey,
      updatedCycles,
    );
    if (!saved) throw StateError('Could not record the alarm action cycle');
    await triggerWakeUp(occurredAt, event: event);
    return true;
  }

  Future<void> triggerWakeUp(
    DateTime at, {
    WakeUpEvent event = WakeUpEvent.test,
  }) async {
    final prefs = await _prefs;
    final webhook = prefs.getString(_webhookKey) ?? '';
    final shortcut = prefs.getString(_shortcutKey) ?? '';
    final failures = <String>[];
    if (webhook.isNotEmpty) {
      try {
        final response = await _client
            .post(
              Uri.parse(webhook),
              headers: const {'Content-Type': 'application/json'},
              body: jsonEncode({
                'event': event.wireName,
                'occurredAt': at.toUtc().toIso8601String(),
              }),
            )
            .timeout(const Duration(seconds: 10));
        if (response.statusCode < 200 || response.statusCode >= 300) {
          failures.add('Webhook returned HTTP ${response.statusCode}');
        }
      } catch (error) {
        failures.add('Webhook failed: $error');
      }
    }
    if (shortcut.isNotEmpty) {
      try {
        final uri = Uri(
          scheme: 'shortcuts',
          host: 'run-shortcut',
          queryParameters: {'name': shortcut},
        );
        if (!await _launchShortcut(uri)) {
          failures.add('Shortcuts did not open the configured shortcut');
        }
      } catch (error) {
        failures.add('Shortcut launch failed: $error');
      }
    }
    if (failures.isNotEmpty) {
      throw AutomationActionException(failures);
    }
  }

  void close() => _client.close();
}

class AutomationActionException implements Exception {
  const AutomationActionException(this.failures);
  final List<String> failures;
  @override
  String toString() => failures.join('; ');
}

class HomeWidgetExporter {
  const HomeWidgetExporter();

  static const appGroupId = 'group.com.example.whoopcompanion';
  static const dataKey = 'whoop_companion_snapshot';

  Future<void> publish({
    required int? recovery,
    required double? strain,
    required double? sleepHours,
    DateTime? updatedAt,
  }) async {
    final configured = await HomeWidget.setAppGroupId(appGroupId);
    if (configured == false) {
      throw StateError('Could not configure the iOS widget app group');
    }
    final data = jsonEncode({
      'recovery': recovery,
      'strain': strain,
      'sleepHours': sleepHours,
      'updatedAt': (updatedAt ?? DateTime.now()).toUtc().toIso8601String(),
    });
    final saved = await HomeWidget.saveWidgetData<String>(dataKey, data);
    if (saved == false) {
      throw StateError('Could not save wellness values to widget storage');
    }
    final updated =
        await HomeWidget.updateWidget(iOSName: 'WhoopCompanionWidget');
    if (updated == false) {
      throw StateError('Could not request an iOS widget refresh');
    }
  }
}
