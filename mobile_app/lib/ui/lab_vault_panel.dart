// ignore: deprecated_member_use
import 'package:flutter/material.dart';

import '../storage/app_database.dart';
import 'widgets/premium_components.dart';
import '../storage/lab_vault.dart';

class LabVaultPanel extends StatefulWidget {
  const LabVaultPanel({required this.database, super.key});

  final AppDatabase database;

  @override
  State<LabVaultPanel> createState() => _LabVaultPanelState();
}

class _LabVaultPanelState extends State<LabVaultPanel> {
  final _value = TextEditingController();
  final _note = TextEditingController();
  final _stackName = TextEditingController();
  final _dose = TextEditingController();
  BloodBiomarker _biomarker = BloodBiomarker.vitaminD;
  DateTime _interventionAt = DateTime.now();
  String? _status;

  LabVault get _vault => LabVault(widget.database);

  @override
  void dispose() {
    _value.dispose();
    _note.dispose();
    _stackName.dispose();
    _dose.dispose();
    super.dispose();
  }

  Future<void> _recordBiomarker() async {
    final value = double.tryParse(_value.text.trim());
    if (value == null || !value.isFinite) {
      setState(() => _status = 'Enter a finite lab result.');
      return;
    }
    try {
      await _vault.logBiomarker(
        biomarker: _biomarker,
        value: value,
        measuredAt: _interventionAt,
        note: _note.text.trim(),
      );
      if (mounted) {
        setState(() {
          _status = 'Saved ${_biomarker.label} result locally.';
          _value.clear();
          _note.clear();
        });
      }
    } catch (error) {
      if (mounted) setState(() => _status = 'Save failed: $error');
    }
  }

  Future<void> _recordStack() async {
    try {
      await _vault.logSupplementStack(
        name: _stackName.text,
        dose: _dose.text,
        startedAt: _interventionAt,
        notes: _note.text,
      );
      if (mounted) {
        setState(() {
          _status = 'Saved supplement stack start locally.';
          _stackName.clear();
          _dose.clear();
          _note.clear();
        });
      }
    } catch (error) {
      if (mounted) setState(() => _status = 'Save failed: $error');
    }
  }

  Future<void> _pickInterventionDate() async {
    final picked = await showDatePicker(
      context: context,
      initialDate: _interventionAt,
      firstDate: DateTime.now().subtract(const Duration(days: 365 * 5)),
      lastDate: DateTime.now(),
    );
    if (picked != null && mounted) {
      setState(() {
        _interventionAt = DateTime(
          picked.year,
          picked.month,
          picked.day,
          _interventionAt.hour,
          _interventionAt.minute,
        );
      });
    }
  }

  @override
  Widget build(BuildContext context) => ListView(
        padding: const EdgeInsets.all(16),
        children: [
          Text('Bloodwork & supplement vault',
              style: Theme.of(context).textTheme.headlineSmall),
          const SizedBox(height: 8),
          const Text(
            'Stored on this device. Correlation windows are descriptive and cannot establish that a lab result or supplement caused a change.',
          ),
          ListTile(
            contentPadding: EdgeInsets.zero,
            title: const Text('Comparison / measurement date'),
            subtitle: Text(_interventionAt.toLocal().toString()),
            trailing: IconButton(
              tooltip: 'Choose date',
              onPressed: _pickInterventionDate,
              icon: const Icon(Icons.calendar_month),
            ),
          ),
          DropdownButtonFormField<BloodBiomarker>(
            initialValue: _biomarker,
            decoration: const InputDecoration(labelText: 'Blood biomarker'),
            items: [
              for (final item in BloodBiomarker.values)
                DropdownMenuItem(
                  value: item,
                  child: Text('${item.label} (${item.unit})'),
                ),
            ],
            onChanged: (value) {
              if (value != null) setState(() => _biomarker = value);
            },
          ),
          TextField(
            controller: _value,
            keyboardType: const TextInputType.numberWithOptions(
                decimal: true, signed: true),
            decoration: InputDecoration(
              labelText: 'Result (${_biomarker.unit})',
            ),
          ),
          TextField(
            controller: _note,
            decoration: const InputDecoration(labelText: 'Optional note'),
          ),
          HapticActionButton(
            label: 'Save lab result',
            icon: Icons.add_chart,
            onPressed: _recordBiomarker,
          ),
          const Divider(height: 32),
          Text('Supplement stack',
              style: Theme.of(context).textTheme.titleLarge),
          TextField(
            controller: _stackName,
            decoration: const InputDecoration(
              labelText: 'Supplement or stack name',
            ),
          ),
          TextField(
            controller: _dose,
            decoration: const InputDecoration(
              labelText: 'Dose and schedule as entered',
              hintText: 'For example: 1 capsule, daily',
            ),
          ),
          HapticActionButton(
            label: 'Record stack start',
            icon: Icons.medication_outlined,
            onPressed: _recordStack,
          ),
          if (_status != null) SelectableText(_status!),
          const Divider(height: 32),
          Text('30-day before / after comparison',
              style: Theme.of(context).textTheme.titleLarge),
          const Text(
            'Daily HRV, estimated RHR and deep sleep use locally recorded samples; VO₂ requires a saved outdoor-run estimate. Missing samples remain unavailable.',
          ),
          FutureBuilder<List<LabMetricComparison>>(
            future: _vault.compareAround(_interventionAt),
            builder: (context, snapshot) {
              if (snapshot.hasError) {
                return Text('Comparison failed: ${snapshot.error}');
              }
              if (!snapshot.hasData) {
                return const LinearProgressIndicator();
              }
              return Column(
                children: [
                  for (final comparison in snapshot.data!)
                    _comparisonTile(comparison),
                ],
              );
            },
          ),
          const Divider(height: 32),
          Text('Recent lab results',
              style: Theme.of(context).textTheme.titleLarge),
          FutureBuilder<List<Map<String, Object?>>>(
            future: _vault.recentBiomarkers(limit: 30),
            builder: (context, snapshot) {
              if (snapshot.hasError) {
                return Text('Could not load labs: ${snapshot.error}');
              }
              final entries = snapshot.data ?? const [];
              if (entries.isEmpty) return const Text('No lab results saved.');
              return Column(
                children: [
                  for (final entry in entries)
                    ListTile(
                      contentPadding: EdgeInsets.zero,
                      title: Text(
                        '${entry['biomarker']} · ${entry['value']} ${entry['unit']}',
                      ),
                      subtitle: Text(
                        DateTime.fromMillisecondsSinceEpoch(
                          entry['measured_at_ms'] as int,
                          isUtc: true,
                        ).toLocal().toString(),
                      ),
                    ),
                ],
              );
            },
          ),
          Text('Supplement starts',
              style: Theme.of(context).textTheme.titleLarge),
          FutureBuilder<List<Map<String, Object?>>>(
            future: _vault.recentSupplementStacks(limit: 30),
            builder: (context, snapshot) {
              if (snapshot.hasError) {
                return Text('Could not load stacks: ${snapshot.error}');
              }
              final entries = snapshot.data ?? const [];
              if (entries.isEmpty) {
                return const Text('No supplement stacks saved.');
              }
              return Column(
                children: [
                  for (final entry in entries)
                    ListTile(
                      contentPadding: EdgeInsets.zero,
                      title: Text('${entry['stack_name']} · ${entry['dose']}'),
                      subtitle: Text(
                        DateTime.fromMillisecondsSinceEpoch(
                          entry['started_at_ms'] as int,
                          isUtc: true,
                        ).toLocal().toString(),
                      ),
                    ),
                ],
              );
            },
          ),
        ],
      );

  Widget _comparisonTile(LabMetricComparison metric) {
    String format(double? value) => value == null
        ? 'Unavailable'
        : '${value.toStringAsFixed(1)} ${metric.unit}';
    return ListTile(
      contentPadding: EdgeInsets.zero,
      title: Text(metric.label),
      subtitle: Text(
        '30 days before (${metric.beforeSampleDays} days): '
        '${format(metric.beforeAverage)}\n'
        '30 days after (${metric.afterSampleDays} days): '
        '${format(metric.afterAverage)}',
      ),
    );
  }
}
