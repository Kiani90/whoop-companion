import 'dart:io';

import 'package:file_picker/file_picker.dart';
// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:share_plus/share_plus.dart';

import '../integrations/report_and_backup.dart';
import '../storage/app_database.dart';
import 'widgets/premium_components.dart';

class ReportBackupPanel extends StatefulWidget {
  const ReportBackupPanel({required this.database, super.key});

  final AppDatabase database;

  @override
  State<ReportBackupPanel> createState() => _ReportBackupPanelState();
}

class _ReportBackupPanelState extends State<ReportBackupPanel> {
  final _backupPassword = TextEditingController();
  final _challengePassword = TextEditingController();
  final _streakDays = TextEditingController(text: '7');
  final _greenDays = TextEditingController(text: '5');
  final _challengeCode = TextEditingController();
  late final _reports = ReportAndBackup(widget.database);
  String? _status;
  bool _working = false;

  @override
  void dispose() {
    _backupPassword.dispose();
    _challengePassword.dispose();
    _streakDays.dispose();
    _greenDays.dispose();
    _challengeCode.dispose();
    super.dispose();
  }

  Future<void> _run(Future<void> Function() action) async {
    setState(() {
      _working = true;
      _status = null;
    });
    try {
      await action();
    } catch (error) {
      if (mounted) setState(() => _status = 'Action failed: $error');
    } finally {
      if (mounted) setState(() => _working = false);
    }
  }

  Future<void> _shareReport() => _run(() async {
        final shared = await _reports.shareThirtyDayPdf();
        if (mounted) {
          setState(() => _status =
              shared ? 'PDF report shared.' : 'PDF share sheet was dismissed.');
        }
      });

  Future<void> _shareBackup() => _run(() async {
        final file =
            await _reports.exportEncryptedBackupFile(_backupPassword.text);
        final result = await Share.shareXFiles(
          [XFile(file.path)],
          text: 'Password-encrypted WHOOP Companion backup (.whoopbackup)',
        );
        if (mounted) {
          setState(() => _status =
              'Encrypted backup saved at ${file.path} · ${result.status.name}');
        }
      });

  Future<void> _importBackup() => _run(() async {
        final selected = await FilePicker.platform.pickFiles(
          type: FileType.custom,
          allowedExtensions: const ['whoopbackup'],
          withData: true,
        );
        if (selected == null || selected.files.isEmpty) return;
        final chosen = selected.files.single;
        File? temporary;
        final String path;
        if (chosen.path != null) {
          path = chosen.path!;
        } else if (chosen.bytes != null) {
          final directory = await getTemporaryDirectory();
          temporary = File(p.join(directory.path, 'selected.whoopbackup'));
          await temporary.writeAsBytes(chosen.bytes!, flush: true);
          path = temporary.path;
        } else {
          throw StateError('The selected backup could not be read');
        }
        try {
          await _reports.importEncryptedBackupFile(
            File(path),
            _backupPassword.text,
          );
        } finally {
          if (temporary != null && await temporary.exists()) {
            await temporary.delete();
          }
        }
        if (mounted) {
          setState(() => _status =
              'Encrypted backup restored. Existing local database was replaced.');
        }
      });

  Future<void> _createChallengeCode() => _run(() async {
        final streak = int.tryParse(_streakDays.text.trim());
        final green = int.tryParse(_greenDays.text.trim());
        if (streak == null || green == null) {
          throw ArgumentError('Enter whole-number streak totals');
        }
        final code = await _reports.createChallengeCode(
          streakDays: streak,
          recoveryGreenDays: green,
          password: _challengePassword.text,
        );
        if (mounted) {
          setState(() {
            _challengeCode.text = code;
            _status =
                'Encrypted challenge summary created. Share the code and password separately.';
          });
        }
      });

  Future<void> _openChallengeCode() => _run(() async {
        final payload = await _reports.openChallengeCode(
          _challengeCode.text.trim(),
          password: _challengePassword.text,
        );
        if (mounted) {
          setState(() {
            _status =
                'Challenge summary: ${payload['streakDays']} streak days, '
                '${payload['recoveryGreenDays']} green-recovery days.';
          });
        }
      });

  @override
  Widget build(BuildContext context) => ListView(
        padding: const EdgeInsets.all(16),
        children: [
          Text('Reports & encrypted backup',
              style: Theme.of(context).textTheme.headlineSmall),
          const Text(
            'Health reports and backups contain sensitive information. Review recipients before sharing and keep your backup password safe.',
          ),
          const SizedBox(height: 12),
          HapticActionButton(
            label: 'Generate and share 30-day PDF report',
            icon: Icons.picture_as_pdf,
            onPressed: _working ? null : _shareReport,
          ),
          const Divider(height: 32),
          Text('Password-encrypted local database',
              style: Theme.of(context).textTheme.titleLarge),
          TextField(
            controller: _backupPassword,
            obscureText: true,
            decoration: const InputDecoration(
              labelText: 'Backup password (10+ characters)',
            ),
          ),
          HapticActionButton(
            label: 'Export and share .whoopbackup',
            icon: Icons.lock_outline,
            onPressed: _working ? null : _shareBackup,
          ),
          OutlinedButton(
            onPressed: _working ? null : _importBackup,
            child: const Text('Import .whoopbackup'),
          ),
          const Text(
            'The encrypted export uses PBKDF2-HMAC-SHA256 and AES-256-GCM. Import validates the encrypted data and SQLite integrity before replacing the local database.',
          ),
          const Divider(height: 32),
          Text('Encrypted peer-to-peer challenge',
              style: Theme.of(context).textTheme.titleLarge),
          Row(
            children: [
              Expanded(
                child: TextField(
                  controller: _streakDays,
                  keyboardType: TextInputType.number,
                  decoration: const InputDecoration(labelText: 'Streak days'),
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: TextField(
                  controller: _greenDays,
                  keyboardType: TextInputType.number,
                  decoration:
                      const InputDecoration(labelText: 'Green-recovery days'),
                ),
              ),
            ],
          ),
          TextField(
            controller: _challengePassword,
            obscureText: true,
            decoration: const InputDecoration(
              labelText: 'Challenge password (10+ characters)',
            ),
          ),
          HapticActionButton(
            label: 'Create encrypted summary code',
            icon: Icons.verified_user_outlined,
            onPressed: _working ? null : _createChallengeCode,
          ),
          TextField(
            controller: _challengeCode,
            minLines: 2,
            maxLines: 5,
            decoration: const InputDecoration(
              labelText: 'Challenge code to decrypt or share',
            ),
          ),
          OutlinedButton(
            onPressed: _working ? null : _openChallengeCode,
            child: const Text('Decrypt challenge code'),
          ),
          if (_working) const LinearProgressIndicator(),
          if (_status != null) SelectableText(_status!),
        ],
      );
}
