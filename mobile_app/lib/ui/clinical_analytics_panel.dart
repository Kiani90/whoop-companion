import 'dart:io';

import 'package:fl_chart/fl_chart.dart';
// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import '../biometrics/clinical_analytics.dart';

class ClinicalAnalyticsPanel extends StatefulWidget {
  const ClinicalAnalyticsPanel({
    required this.result,
    required this.rrIntervalsMs,
    required this.recordedAt,
    super.key,
  });

  final HrvExplorerResult result;
  final List<int> rrIntervalsMs;
  final DateTime recordedAt;

  @override
  State<ClinicalAnalyticsPanel> createState() => _ClinicalAnalyticsPanelState();
}

class _ClinicalAnalyticsPanelState extends State<ClinicalAnalyticsPanel> {
  final _analytics = const ClinicalAnalytics();
  String? _exportStatus;

  Future<void> _export({required bool fit, bool edf = false}) async {
    if (widget.rrIntervalsMs.isEmpty) {
      throw StateError('No R-R intervals are available to export');
    }
    final directory = await getApplicationDocumentsDirectory();
    final extension = edf
        ? 'edf'
        : fit
            ? 'fit'
            : 'csv';
    final stamp = DateTime.now().toUtc().toIso8601String().replaceAll(':', '-');
    final file = File(p.join(directory.path, 'whoop-rr-$stamp.$extension'));
    if (edf) {
      await file.writeAsBytes(
        _analytics.exportEdf(widget.recordedAt, widget.rrIntervalsMs),
        flush: true,
      );
    } else if (fit) {
      await file.writeAsBytes(
        _analytics.exportFit(widget.recordedAt, widget.rrIntervalsMs),
        flush: true,
      );
    } else {
      await file.writeAsString(
        _analytics.exportRawCsv(widget.rrIntervalsMs),
        flush: true,
      );
    }
    if (mounted) setState(() => _exportStatus = 'Saved ${file.path}');
  }

  @override
  Widget build(BuildContext context) {
    final result = widget.result;
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('Raw beat-to-beat HRV explorer',
                style: Theme.of(context).textTheme.titleLarge),
            const SizedBox(height: 8),
            Text(
              '${result.acceptedIntervals.length} accepted intervals · '
              '${result.ectopicCandidates} ectopic/outlier candidates',
            ),
            const SizedBox(height: 12),
            SizedBox(
              height: 220,
              child: result.poincarePoints.length < 2
                  ? const Center(
                      child: Text(
                          'Collect more R-R intervals for a Poincaré plot'),
                    )
                  : ScatterChart(
                      ScatterChartData(
                        scatterSpots: [
                          for (final point in result.poincarePoints)
                            ScatterSpot(
                              point.$1,
                              point.$2,
                              dotPainter: FlDotCirclePainter(
                                radius: 3,
                                color: Theme.of(context).colorScheme.primary,
                              ),
                            ),
                        ],
                        scatterTouchData: ScatterTouchData(
                          enabled: true,
                          handleBuiltInTouches: true,
                        ),
                        titlesData: const FlTitlesData(show: true),
                        borderData: FlBorderData(show: false),
                        gridData: const FlGridData(show: true),
                      ),
                    ),
            ),
            const Text('Poincaré: previous R-R (ms) vs next R-R (ms)'),
            _metric(
              'SD1 / SD2',
              result.sd1Ms == null || result.sd2Ms == null
                  ? 'Unavailable'
                  : '${result.sd1Ms!.toStringAsFixed(1)} / ${result.sd2Ms!.toStringAsFixed(1)} ms',
            ),
            _metric('SDNN', _format(result.sdnnMs, 'ms')),
            _metric('RMSSD', _format(result.rmssdMs, 'ms')),
            _metric('LF / HF', _format(result.lfHfRatio, '')),
            const SizedBox(height: 8),
            Wrap(
              spacing: 8,
              runSpacing: 4,
              children: [
                OutlinedButton.icon(
                  onPressed: widget.rrIntervalsMs.isEmpty
                      ? null
                      : () => _runExport(fit: false),
                  icon: const Icon(Icons.file_download_outlined),
                  label: const Text('Save raw CSV'),
                ),
                OutlinedButton.icon(
                  onPressed: widget.rrIntervalsMs.isEmpty
                      ? null
                      : () => _runExport(fit: true),
                  icon: const Icon(Icons.monitor_heart_outlined),
                  label: const Text('Save HRV FIT'),
                ),
                OutlinedButton.icon(
                  onPressed: widget.rrIntervalsMs.isEmpty
                      ? null
                      : () => _runExport(fit: false, edf: true),
                  icon: const Icon(Icons.monitor_heart_outlined),
                  label: const Text('Save RR EDF+'),
                ),
              ],
            ),
            if (_exportStatus != null)
              SelectableText(
                _exportStatus!,
                style: Theme.of(context).textTheme.bodySmall,
              ),
            const SizedBox(height: 6),
            Text(
              'EDF+ contains time-stamped R-R annotations; no raw ECG waveform is supplied by this data source. '
              'Ectopic/outlier candidates are signal-quality flags, not a medical finding. '
              'LF/HF is an experimental autonomic summary and should not be used to diagnose disease.',
              style: Theme.of(context).textTheme.bodySmall,
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _runExport({required bool fit, bool edf = false}) async {
    setState(() => _exportStatus = 'Writing export…');
    try {
      await _export(fit: fit, edf: edf);
    } catch (error) {
      if (mounted) setState(() => _exportStatus = 'Export failed: $error');
    }
  }

  Widget _metric(String label, String value) => ListTile(
        dense: true,
        contentPadding: EdgeInsets.zero,
        title: Text(label),
        trailing: Text(value),
      );

  String _format(double? value, String unit) =>
      value == null ? 'Unavailable' : '${value.toStringAsFixed(2)} $unit';
}

class CycleTrackingCard extends StatelessWidget {
  const CycleTrackingCard({
    required this.enabled,
    required this.cycleStart,
    required this.cycleLengthDays,
    required this.analysis,
    required this.onEnabledChanged,
    required this.onChooseStart,
    required this.onLengthChanged,
    super.key,
  });

  final bool enabled;
  final DateTime? cycleStart;
  final int cycleLengthDays;
  final CyclePhaseAnalysis? analysis;
  final ValueChanged<bool> onEnabledChanged;
  final VoidCallback onChooseStart;
  final ValueChanged<int> onLengthChanged;

  @override
  Widget build(BuildContext context) => Card(
        child: Padding(
          padding: const EdgeInsets.all(12),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                title: const Text('Optional cycle-aware baselines'),
                subtitle: const Text(
                  'Opt in to estimate phase from cycle dates and rolling HRV, RHR, and temperature.',
                ),
                value: enabled,
                onChanged: onEnabledChanged,
              ),
              if (enabled) ...[
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  title: const Text('Last cycle start'),
                  subtitle: Text(
                    cycleStart?.toLocal().toString().split(' ').first ??
                        'Choose the first day of your last period',
                  ),
                  trailing: TextButton(
                    onPressed: onChooseStart,
                    child: const Text('Choose'),
                  ),
                ),
                Row(
                  children: [
                    const Expanded(child: Text('Typical cycle length')),
                    DropdownButton<int>(
                      value: cycleLengthDays,
                      items: [
                        for (var days = 21; days <= 35; days++)
                          DropdownMenuItem(
                              value: days, child: Text('$days days')),
                      ],
                      onChanged: (value) {
                        if (value != null) onLengthChanged(value);
                      },
                    ),
                  ],
                ),
                if (analysis == null || cycleStart == null)
                  const Text(
                    'Select a cycle start date and collect baseline data to enable phase estimates.',
                  )
                else ...[
                  Text(
                    '${analysis!.phase.name} · cycle day ${analysis!.cycleDay}',
                    style: Theme.of(context).textTheme.titleMedium,
                  ),
                  Text(
                    'Expected HRV ${analysis!.expectedHrvMs.toStringAsFixed(1)} ms · '
                    'expected RHR ${analysis!.expectedRestingHrBpm.toStringAsFixed(1)} bpm',
                  ),
                  Text(
                    analysis!.physiologySupported
                        ? 'Phase estimate has support from recent physiology.'
                        : 'Calendar-based phase only; insufficient rolling physiological data.',
                    style: Theme.of(context).textTheme.bodySmall,
                  ),
                ],
                const SizedBox(height: 8),
                Text(
                  'Cycle dates and estimates remain local. Phase and baseline shifts are uncertain wellness estimates, not fertility predictions or medical advice.',
                  style: Theme.of(context).textTheme.bodySmall,
                ),
              ],
            ],
          ),
        ),
      );
}
