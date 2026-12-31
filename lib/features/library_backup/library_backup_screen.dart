
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/local/backup_job.dart';
import '../../core/local/backup_settings.dart';
import '../../core/local/backup_writer.dart';
import '../../core/local/local_api_client.dart';
import '../auth/auth_controller.dart';

/// Saves the library to an encrypted `.papra-backup` file and merges one back
/// in (made by this app or by a Papra server).
class LibraryBackupScreen extends ConsumerStatefulWidget {
  const LibraryBackupScreen({super.key});

  @override
  ConsumerState<LibraryBackupScreen> createState() => _LibraryBackupScreenState();
}

class _LibraryBackupScreenState extends ConsumerState<LibraryBackupScreen> {
  static const _settings = BackupSettings.instance;

  final _importKey = TextEditingController();
  String? _backupKey;
  ({String uri, String name})? _destination;
  BackupInterval _interval = BackupInterval.off;
  DateTime? _lastSuccess;

  @override
  void initState() {
    super.initState();
    _load();
    // Asked here so the prompt doesn't collide with the file picker.
    filesChannel.invokeMethod('jobPermission').catchError((Object _) => null);
  }

  @override
  void dispose() {
    _importKey.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    final key = await _settings.key();
    final destination = await _settings.destination();
    final interval = await _settings.interval();
    final lastSuccess = await _settings.lastSuccess();
    if (!mounted) return;
    setState(() {
      _backupKey = key;
      _destination = destination;
      _interval = interval;
      _lastSuccess = lastSuccess;
    });
  }

  Future<void> _chooseDestination() async {
    try {
      final chosen = await filesChannel.invokeMapMethod<String, String>(
        'chooseDestination',
        {'name': 'papra-auto.papra-backup'},
      );
      if (chosen == null) return;
      await _settings.setDestination(chosen['uri']!, chosen['name']!);
      await _load();
    } on PlatformException catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text(e.message ?? 'Could not use that location.')));
      }
    }
  }

  Future<void> _setInterval(BackupInterval interval) async {
    await _settings.setInterval(interval);
    await _load();
  }

  Future<void> _changeKey() async {
    final key = await showDialog<String>(
      context: context,
      builder: (context) => const _ChangeKeyDialog(),
    );
    if (key == null) return;
    await _settings.setKey(key);
    await _load();
  }

  LocalApiClient get _client => ref.read(apiClientProvider)! as LocalApiClient;

  Future<void> _export() =>
      ref.read(backupJobProvider.notifier).createBackup(_client, _backupKey!);

  Future<void> _import() {
    final typed = _importKey.text.trim();
    return ref
        .read(backupJobProvider.notifier)
        .restore(_client, typed.isEmpty ? _backupKey! : typed);
  }

  Future<void> _verify() {
    final typed = _importKey.text.trim();
    return ref
        .read(backupJobProvider.notifier)
        .verify(typed.isEmpty ? _backupKey! : typed);
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final key = _backupKey;
    final job = ref.watch(backupJobProvider);
    ref.listen(backupJobProvider, (previous, next) {
      if (previous?.running == true && !next.running) _load();
    });
    final destination = _destination;
    final last = _lastSuccess;
    return Scaffold(
      appBar: AppBar(title: const Text('Backup & restore')),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          Text('Back up', style: theme.textTheme.titleMedium),
          const SizedBox(height: 8),
          const Text('Your backup is encrypted with this key. Copy it somewhere '
              'outside this phone: without it the backup cannot be opened.'),
          const SizedBox(height: 8),
          SelectableText(key ?? '…', style: const TextStyle(fontFamily: 'monospace')),
          TextButton.icon(
            onPressed: key == null
                ? null
                : () => Clipboard.setData(ClipboardData(text: key)),
            icon: const Icon(Icons.copy),
            label: const Text('Copy key'),
          ),
          TextButton.icon(
            onPressed: job.running || key == null ? null : _changeKey,
            icon: const Icon(Icons.key),
            label: const Text('Change key'),
          ),
          FilledButton(
            onPressed: job.running || key == null ? null : _export,
            child: const Text('Create backup file'),
          ),
          const Divider(height: 32),
          Text('Automatic backup', style: theme.textTheme.titleMedium),
          const SizedBox(height: 8),
          const Text('Pick a file once, in Google Drive or on the phone, and it is '
              'overwritten each time. A due backup runs when you open the app.'),
          ListTile(
            contentPadding: EdgeInsets.zero,
            title: Text(destination?.name ?? 'No destination'),
            subtitle: Text(last == null
                ? 'Not backed up yet'
                : 'Last backup: ${last.toString().substring(0, 16)}'),
            trailing: TextButton(
              onPressed: job.running ? null : _chooseDestination,
              child: Text(destination == null ? 'Choose' : 'Change'),
            ),
          ),
          SegmentedButton<BackupInterval>(
            segments: const [
              ButtonSegment(value: BackupInterval.off, label: Text('Off')),
              ButtonSegment(value: BackupInterval.daily, label: Text('Daily')),
              ButtonSegment(value: BackupInterval.weekly, label: Text('Weekly')),
            ],
            selected: {_interval},
            onSelectionChanged: (value) => _setInterval(value.first),
          ),
          const SizedBox(height: 8),
          OutlinedButton(
            onPressed: job.running || destination == null
                ? null
                : () => ref.read(backupJobProvider.notifier).backupToDestination(_client),
            child: const Text('Back up there now'),
          ),
          const Divider(height: 32),
          Text('Import', style: theme.textTheme.titleMedium),
          const SizedBox(height: 8),
          TextField(
            controller: _importKey,
            autocorrect: false,
            decoration: const InputDecoration(
              labelText: 'Key of the backup',
              helperText: 'Server backups: BACKUPS_KEK. Empty: this phone’s key.',
            ),
          ),
          const SizedBox(height: 12),
          OutlinedButton(
            onPressed: job.running || key == null ? null : _import,
            child: const Text('Choose .papra-backup'),
          ),
          TextButton.icon(
            onPressed: job.running || key == null ? null : _verify,
            icon: const Icon(Icons.verified_outlined),
            label: const Text('Verify a backup without importing'),
          ),
          if (job.running) ...[
            const SizedBox(height: 16),
            LinearProgressIndicator(value: job.fraction),
            const SizedBox(height: 8),
            Text('${job.label}'
                '${job.fraction == null ? '' : ' ${(job.fraction! * 100).floor()}%'}'),
            const Text('You can leave the app, but don\'t swipe it away.'),
          ],
          if (job.message != null)
            Padding(padding: const EdgeInsets.only(top: 16), child: SelectableText(job.message!)),
          if (job.readyPath != null)
            FilledButton(
              onPressed: () => ref.read(backupJobProvider.notifier).saveReadyBackup(),
              child: const Text('Save backup file'),
            ),
        ],
      ),
    );
  }
}

/// Returns the new key, or null if cancelled. Empty input makes a random one.
class _ChangeKeyDialog extends StatefulWidget {
  const _ChangeKeyDialog();

  @override
  State<_ChangeKeyDialog> createState() => _ChangeKeyDialogState();
}

class _ChangeKeyDialogState extends State<_ChangeKeyDialog> {
  final _input = TextEditingController();
  String? _error;

  @override
  void dispose() {
    _input.dispose();
    super.dispose();
  }

  void _submit() {
    final typed = _input.text.trim().toLowerCase();
    if (typed.isNotEmpty && !RegExp(r'^[0-9a-f]{64}$').hasMatch(typed)) {
      setState(() => _error = 'Needs 64 characters, 0-9 and a-f.');
      return;
    }
    Navigator.pop(context, typed.isEmpty ? generateBackupKey() : typed);
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
        title: const Text('Change key'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Text('Backups already made still need the old key, so keep it.'),
            TextField(
              controller: _input,
              autocorrect: false,
              decoration: InputDecoration(
                labelText: 'New key',
                helperText: 'Leave empty for a random one.',
                errorText: _error,
              ),
            ),
          ],
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancel')),
          FilledButton(onPressed: _submit, child: const Text('Change')),
        ],
      );
}
