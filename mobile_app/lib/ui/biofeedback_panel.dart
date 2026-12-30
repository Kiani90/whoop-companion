import 'dart:async';

// ignore: deprecated_member_use
import 'package:flutter/material.dart';

import '../ble/biofeedback_service.dart';
import 'widgets/premium_components.dart';

class BiofeedbackPanel extends StatefulWidget {
  const BiofeedbackPanel({
    required this.service,
    required this.connected,
    required this.settings,
    required this.onSettingsChanged,
    super.key,
  });

  final BiofeedbackService service;
  final bool connected;
  final BiofeedbackSettings settings;
  final ValueChanged<BiofeedbackSettings> onSettingsChanged;

  @override
  State<BiofeedbackPanel> createState() => _BiofeedbackPanelState();
}

class _BiofeedbackPanelState extends State<BiofeedbackPanel> {
  StreamSubscription<BiofeedbackState>? _stateSubscription;
  BiofeedbackState? _state;
  late BiofeedbackSettings _settings;

  @override
  void initState() {
    super.initState();
    _settings = widget.settings;
    _bindService(widget.service);
  }

  @override
  void didUpdateWidget(covariant BiofeedbackPanel oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.service != widget.service) {
      _stateSubscription?.cancel();
      _bindService(widget.service);
    }
    if (oldWidget.settings != widget.settings) {
      _settings = widget.settings;
      widget.service.settings = widget.settings;
    }
  }

  void _bindService(BiofeedbackService service) {
    _stateSubscription = service.states.listen((state) {
      if (mounted) setState(() => _state = state);
    });
  }

  @override
  void dispose() {
    _stateSubscription?.cancel();
    super.dispose();
  }

  void _updateSettings(BiofeedbackSettings settings) {
    setState(() {
      _settings = settings;
      widget.service.settings = settings;
    });
    widget.onSettingsChanged(settings);
  }

  @override
  Widget build(BuildContext context) {
    final active = widget.service.breathing;
    final phase = _state?.phase;
    final phaseLabel = phase == BreathPhase.inhale
        ? 'Breathe in'
        : phase == BreathPhase.exhale
            ? 'Breathe out'
            : 'Ready';
    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        Text('Biofeedback & haptic reset',
            style: Theme.of(context).textTheme.headlineSmall),
        const SizedBox(height: 8),
        const Text(
          'Resonant breathing guide · 5.5 seconds inhale, 5.5 seconds exhale. '
          'R-R coherence is a live signal-alignment estimate, not a medical measure.',
        ),
        const SizedBox(height: 16),
        Card(
          child: Padding(
            padding: const EdgeInsets.all(20),
            child: Column(
              children: [
                Icon(
                  phase == BreathPhase.inhale
                      ? Icons.arrow_upward
                      : Icons.arrow_downward,
                  size: 44,
                  color: Theme.of(context).colorScheme.primary,
                ),
                Text(phaseLabel,
                    style: Theme.of(context).textTheme.headlineSmall),
                Text(
                  active
                      ? '${(_state?.phaseSecondsRemaining ?? 5.5).ceil()} seconds'
                      : '5.5 seconds each phase · about 5.5 breaths/min',
                ),
                const SizedBox(height: 8),
                Text(
                  _state?.coherencePercent == null
                      ? 'R-R coherence: waiting for enough intervals'
                      : 'R-R coherence: ${_state!.coherencePercent!.round()}%',
                ),
                if (_state?.error != null)
                  Text(
                    _state!.error!,
                    style:
                        TextStyle(color: Theme.of(context).colorScheme.error),
                  ),
                const SizedBox(height: 12),
                HapticActionButton(
                  label: active ? 'Stop breathing session' : 'Start session',
                  icon: active ? Icons.stop : Icons.play_arrow,
                  onPressed: !widget.connected
                      ? null
                      : () async {
                          if (active) {
                            widget.service.stopBreathing();
                          } else {
                            try {
                              await widget.service.startBreathing();
                            } catch (error) {
                              if (mounted) {
                                setState(() {
                                  _state = BiofeedbackState(
                                    phase: BreathPhase.stopped,
                                    phaseSecondsRemaining: 0,
                                    coherencePercent: null,
                                    error: '$error',
                                  );
                                });
                              }
                            }
                          }
                        },
                ),
                if (!widget.connected)
                  const Text('Connect WHOOP to synchronize the wrist pulses.'),
              ],
            ),
          ),
        ),
        const SizedBox(height: 12),
        Text('Single-pulse nudges',
            style: Theme.of(context).textTheme.titleLarge),
        SwitchListTile(
          contentPadding: EdgeInsets.zero,
          title: const Text('Sedentary reminder'),
          subtitle: Text(
            'One wrist pulse after ${_settings.sedentaryMinutes} min of low movement variance. '
            'Requires current accelerometer samples.',
          ),
          value: _settings.sedentaryNudgesEnabled,
          onChanged: !widget.connected
              ? null
              : (enabled) => _updateSettings(
                    _settings.copyWith(sedentaryNudgesEnabled: enabled),
                  ),
        ),
        Slider(
          min: 30,
          max: 120,
          divisions: 9,
          value: _settings.sedentaryMinutes.toDouble(),
          label: '${_settings.sedentaryMinutes} min',
          onChanged: (value) => _updateSettings(
            _settings.copyWith(sedentaryMinutes: value.round()),
          ),
        ),
        SwitchListTile(
          contentPadding: EdgeInsets.zero,
          title: const Text('High-stress reminder'),
          subtitle: Text(
            'One wrist pulse after ${_settings.stressDuration.inMinutes} min above '
            '${_settings.stressThreshold.round()} / 100 estimated R-R stress.',
          ),
          value: _settings.highStressNudgesEnabled,
          onChanged: !widget.connected
              ? null
              : (enabled) => _updateSettings(
                    _settings.copyWith(highStressNudgesEnabled: enabled),
                  ),
        ),
        Slider(
          min: 60,
          max: 95,
          divisions: 7,
          value: _settings.stressThreshold,
          label: _settings.stressThreshold.round().toString(),
          onChanged: (value) => _updateSettings(
            _settings.copyWith(stressThreshold: value),
          ),
        ),
        const Text(
          'Nudges are disabled until enabled. R-R stress scoring is experimental; movement nudges depend on available recent accelerometer samples.',
        ),
      ],
    );
  }
}
