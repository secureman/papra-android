import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:path_provider/path_provider.dart';

import '../../core/local/backup_writer.dart';
import '../../core/local/local_api_client.dart';
import '../auth/auth_controller.dart';
import '../offline/backup_decoder.dart';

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

  /// Implemented in MainActivity: copies a file to a location the user picks
  /// without loading it into memory.
  static const _files = MethodChannel('papra/files');

  final _importKey = TextEditingController();
  String? _backupKey;
  String? _status;
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    _loadKey();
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

  Future<void> _guard(Future<String?> Function() action) async {
    setState(() {
      _busy = true;
      _status = null;
    });
    String? status;
    try {
      status = await action();
    } on PlatformException catch (e) {
      status = e.message;
    } catch (e) {
      status = '$e';
    }
    if (mounted) {
      setState(() {
        _busy = false;
        _status = status;
      });
    }
  }

  Future<void> _export() => _guard(() async {
        final temp = await (await getTemporaryDirectory()).createTemp('backup');
        try {
          final date = DateTime.now().toIso8601String().substring(0, 10);
          final path = '${temp.path}/papra-$date.papra-backup';
          await _client.withLibrary((l) => l.exportBackup(_backupKey!, path));
          final saved = await _files.invokeMethod<bool>(
            'saveFile',
            {'path': path, 'name': 'papra-$date.papra-backup'},
          );
          return saved == true ? 'Backup saved. Keep the key somewhere safe too.' : null;
        } finally {
          await temp.delete(recursive: true);
        }
      });

  Future<void> _import() => _guard(() async {
        final path = await _files.invokeMethod<String>('pickFile');
        if (path == null) return null;
        final typed = _importKey.text.trim();
        final temp = await (await getTemporaryDirectory()).createTemp('restore');
        try {
          final target = Directory('${temp.path}/backup');
          final manifest = await extractBackupToDirectory(
            sourcePath: path,
            hexKek: typed.isEmpty ? _backupKey! : typed,
            targetDir: target.path,
          );
          final result =
              await _client.withLibrary((l) => l.importExtractedBackup(manifest, target));
          return 'Imported ${result.imported}, skipped ${result.skipped}. '
              'Text recognition continues in the background.';
        } finally {
          await temp.delete(recursive: true);
          await File(path).delete();
        }
      });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final key = _backupKey;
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
            onPressed: _busy || key == null ? null : _export,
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
            onPressed: _busy || key == null ? null : _import,
            child: const Text('Choose .papra-backup'),
          ),
          if (_busy) const Padding(
            padding: EdgeInsets.only(top: 16),
            child: LinearProgressIndicator(),
          ),
          if (_status != null)
            Padding(padding: const EdgeInsets.only(top: 16), child: Text(_status!)),
        ],
      ),
    );
  }
}
