// ignore: deprecated_member_use
import 'package:flutter/material.dart';

import '../integrations/automation_engine.dart';
import 'widgets/premium_components.dart';

class AutomationPanel extends StatefulWidget {
  const AutomationPanel({
    required this.engine,
    required this.currentRecovery,
    required this.onApply,
    required this.onUpdateWidget,
    super.key,
  });

  final AutomationEngine engine;
  final int? currentRecovery;
  final ValueChanged<RecoveryAutomationOutcome> onApply;
  final Future<void> Function() onUpdateWidget;

  @override
  State<AutomationPanel> createState() => _AutomationPanelState();
}

class _AutomationPanelState extends State<AutomationPanel> {
  final _webhook = TextEditingController();
  final _shortcut = TextEditingController();
  int _recoveryBelow = 34;
  double _strainCap = 8;
  bool _enabled = false;
  bool _setSleepGoal = true;
  bool _loading = true;
  String? _status;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _webhook.dispose();
    _shortcut.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    try {
      final rules = await widget.engine.loadRules();
      final prefs = await widget.engine.loadWakeUpActions();
      if (!mounted) {
        return;
      }
      setState(() {
        if (rules.isNotEmpty) {
          final rule = rules.first;
          _enabled = rule.enabled;
          _recoveryBelow = rule.recoveryBelow;
          _strainCap = rule.strainTargetCap;
          _setSleepGoal = rule.setSleepGoalMode;
        }
        _webhook.text = prefs.webhookUrl;
        _shortcut.text = prefs.shortcutName;
        _loading = false;
      });
    } catch (error) {
      if (mounted) {
        setState(() {
          _status = 'Could not load automations: $error';
          _loading = false;
        });
      }
    }
  }

  RecoveryAutomationRule get _rule => RecoveryAutomationRule(
        enabled: _enabled,
        recoveryBelow: _recoveryBelow,
        strainTargetCap: _strainCap,
        setSleepGoalMode: _setSleepGoal,
      );

  Future<void> _saveRule() async {
    try {
      await widget.engine.saveRules([_rule]);
      if (mounted) setState(() => _status = 'Recovery rule saved locally.');
    } catch (error) {
      if (mounted) setState(() => _status = 'Could not save rule: $error');
    }
  }

  Future<void> _saveWakeUpActions() async {
    try {
      await widget.engine.saveWakeUpActions(
        webhookUrl: _webhook.text,
        shortcutName: _shortcut.text,
      );
      if (mounted) setState(() => _status = 'Wake-up actions saved locally.');
    } catch (error) {
      if (mounted) setState(() => _status = 'Could not save actions: $error');
    }
  }

  Future<void> _evaluate() async {
    try {
      final rules = await widget.engine.loadRules();
      final outcome = widget.engine.evaluateRecovery(
        recoveryScore: widget.currentRecovery,
        rules: rules,
      );
      widget.onApply(outcome);
      if (mounted) {
        setState(() {
          _status = widget.currentRecovery == null
              ? 'No recovery score is available yet.'
              : outcome.matched
                  ? 'Rule matched; actions applied.'
                  : 'No enabled rule matched recovery ${widget.currentRecovery}.';
        });
      }
    } catch (error) {
      if (mounted) setState(() => _status = 'Rule evaluation failed: $error');
    }
  }

  Future<void> _testWakeUpActions() async {
    try {
      await widget.engine.triggerWakeUp(DateTime.now());
      if (mounted) {
        setState(() => _status = 'Configured wake-up actions completed.');
      }
    } catch (error) {
      if (mounted) setState(() => _status = 'Wake-up action failed: $error');
    }
  }

  Future<void> _refreshWidget() async {
    try {
      await widget.onUpdateWidget();
      if (mounted) setState(() => _status = 'Widget data export requested.');
    } catch (error) {
      if (mounted) setState(() => _status = 'Widget update failed: $error');
    }
  }

  @override
  Widget build(BuildContext context) => ListView(
        padding: const EdgeInsets.all(16),
        children: [
          Text('Local automation',
              style: Theme.of(context).textTheme.headlineSmall),
          const Text(
            'Rules run on this device. Wake-up webhooks send only an event and timestamp; do not put private tokens in a URL unless your endpoint requires it.',
          ),
          if (_loading) const LinearProgressIndicator(),
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            title: const Text('Enable recovery rule'),
            subtitle: const Text(
              'IF recovery is below the threshold, cap strain and select Sleep Goal alarm mode.',
            ),
            value: _enabled,
            onChanged: (value) => setState(() => _enabled = value),
          ),
          Text('Recovery below · $_recoveryBelow%'),
          Slider(
            min: 10,
            max: 60,
            divisions: 10,
            value: _recoveryBelow.toDouble(),
            onChanged: (value) =>
                setState(() => _recoveryBelow = value.round()),
          ),
          Text('Maximum strain target · ${_strainCap.toStringAsFixed(1)}'),
          Slider(
            min: 1,
            max: 15,
            divisions: 28,
            value: _strainCap,
            onChanged: (value) => setState(() => _strainCap = value),
          ),
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            title: const Text('Set alarm to Sleep Goal mode'),
            value: _setSleepGoal,
            onChanged: (value) => setState(() => _setSleepGoal = value),
          ),
          HapticActionButton(
            label: 'Save recovery rule',
            icon: Icons.save_outlined,
            onPressed: _loading ? null : _saveRule,
          ),
          OutlinedButton(
            onPressed: _loading ? null : _evaluate,
            child: Text(
              'Evaluate current recovery (${widget.currentRecovery ?? 'unavailable'})',
            ),
          ),
          const Divider(height: 32),
          Text('Wake-up actions',
              style: Theme.of(context).textTheme.titleLarge),
          TextField(
            controller: _webhook,
            keyboardType: TextInputType.url,
            decoration: const InputDecoration(
              labelText: 'Optional HTTPS webhook URL',
            ),
          ),
          TextField(
            controller: _shortcut,
            decoration: const InputDecoration(
              labelText: 'Optional iOS Shortcut name',
              helperText: 'Launched with shortcuts://run-shortcut.',
            ),
          ),
          const Text(
            'Actions run once when the scheduled time is detected or the connected strap reports a double-tap dismissal. Background timers may be deferred by the mobile OS and are checked again when the app resumes.',
          ),
          HapticActionButton(
            label: 'Save wake-up actions',
            icon: Icons.save_outlined,
            onPressed: _saveWakeUpActions,
          ),
          OutlinedButton(
            onPressed: _testWakeUpActions,
            child: const Text('Test wake-up actions now'),
          ),
          const Divider(height: 32),
          Text('Home Screen widget bridge',
              style: Theme.of(context).textTheme.titleLarge),
          const Text(
            'Exports compact Recovery, Strain, and Sleep JSON to the configured iOS App Group and requests a widget refresh.',
          ),
          OutlinedButton(
            onPressed: _refreshWidget,
            child: const Text('Refresh widget data'),
          ),
          if (_status != null) SelectableText(_status!),
        ],
      );
}
