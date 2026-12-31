
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';

import '../../core/local/backup_job.dart';
import '../../core/local/backup_writer.dart';
import '../../core/local/local_api_client.dart';
import '../auth/auth_controller.dart';

const _keyName = 'local_backup_key';

/// Saves the library to an encrypted `.papra-backup` file and merges one back
/// in (made by this app or by a Papra server).
class LibraryBackupScreen extends ConsumerStatefulWidget {
  const LibraryBackupScreen({super.key});

  @override
  ConsumerState<LibraryBackupScreen> createState() => _LibraryBackupScreenState();
}

class _LibraryBackupScreenState extends ConsumerState<LibraryBackupScreen> {
  static const _storage = FlutterSecureStorage();

  final _importKey = TextEditingController();
  String? _backupKey;

  @override
  void initState() {
    super.initState();
    _loadKey();
    // Asked here so the prompt doesn't collide with the file picker.
    filesChannel.invokeMethod('jobPermission').catchError((Object _) => null);
  }

  @override
  void dispose() {
    _importKey.dispose();
    super.dispose();
  }

  Future<void> _loadKey() async {
    var key = await _storage.read(key: _keyName);
    if (key == null) {
      key = generateBackupKey();
      await _storage.write(key: _keyName, value: key);
    }
    if (mounted) setState(() => _backupKey = key);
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

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final key = _backupKey;
    final job = ref.watch(backupJobProvider);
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
          FilledButton(
            onPressed: job.running || key == null ? null : _export,
            child: const Text('Create backup file'),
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
          if (job.running) ...[
            const SizedBox(height: 16),
            LinearProgressIndicator(value: job.fraction),
            const SizedBox(height: 8),
            Text('${job.label}'
                '${job.fraction == null ? '' : ' ${(job.fraction! * 100).floor()}%'}'),
            const Text('You can leave the app, but don\'t swipe it away.'),
          ],
          if (job.message != null)
            Padding(padding: const EdgeInsets.only(top: 16), child: Text(job.message!)),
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
