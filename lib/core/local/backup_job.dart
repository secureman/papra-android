import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path_provider/path_provider.dart';

import '../../features/offline/backup_decoder.dart';
import 'backup_settings.dart';
import 'backup_verify.dart';
import 'file_channel.dart';
import 'local_api_client.dart';

export 'file_channel.dart' show filesChannel;

class BackupJob {
  const BackupJob({this.label, this.fraction, this.message, this.readyPath});

  /// Set while a job is running.
  final String? label;
  final double? fraction;

  /// Outcome of the last job.
  final String? message;

  /// A finished backup waiting for the user to choose where to save it.
  final String? readyPath;

  bool get running => label != null;
}

final backupJobProvider = NotifierProvider<BackupJobController, BackupJob>(BackupJobController.new);

/// Runs backup and restore outside the screen, so leaving it (or the app)
/// doesn't stop them. A foreground service keeps the process alive.
class BackupJobController extends Notifier<BackupJob> {
  int? _lastPercent;
  String? _lastPhase;

  @override
  BackupJob build() {
    copyProgress.addListener(_onCopy);
    ref.onDispose(() => copyProgress.removeListener(_onCopy));
    return const BackupJob();
  }

  void _onCopy() {
    final value = copyProgress.value;
    if (value == null || !state.running) return;
    final phase = _lastPhase == null || _lastPhase == 'Choosing file…' ? 'Copying file…' : _lastPhase!;
    _progress(phase, value < 0 ? null : value);
  }

  void _progress(String phase, double? fraction) {
    final percent = fraction == null ? -1 : (fraction * 100).clamp(0, 100).floor();
    if (percent == _lastPercent && phase == _lastPhase) return;
    _lastPercent = percent;
    _lastPhase = phase;
    state = BackupJob(label: phase, fraction: fraction);
    filesChannel
        .invokeMethod('jobUpdate', {'text': phase, 'percent': percent})
        .catchError((Object _) => null);
  }

  Future<void> _run(String title, Future<BackupJob> Function(Directory temp) work) async {
    if (state.running) return;
    state = BackupJob(label: title);
    _lastPercent = null;
    _lastPhase = null;
    var outcome = const BackupJob();
    try {
      await filesChannel.invokeMethod('jobStart', {'text': title});
      final cache = await getTemporaryDirectory();
      // Leftovers from a job that was killed can be hundreds of megabytes.
      await for (final entry in cache.list()) {
        final name = entry.uri.pathSegments.where((s) => s.isNotEmpty).last;
        if (entry is Directory && RegExp('^(job|backup|restore)').hasMatch(name)) {
          await entry.delete(recursive: true);
        }
      }
      outcome = await work(await cache.createTemp('job'));
    } on BackupDecodingException catch (e) {
      outcome = BackupJob(message: e.message);
    } on PlatformException catch (e) {
      outcome = BackupJob(message: e.message);
    } catch (e) {
      outcome = BackupJob(message: '$e');
    } finally {
      state = outcome;
      // No message (e.g. the picker was cancelled) means no notification.
      await filesChannel.invokeMethod('jobStop', {
        'text': outcome.message ?? '',
      }).catchError((Object _) => null);
    }
  }

  /// Opens a finished backup exactly as a restore would and checks every
  /// file in it. Returns the damaged documents.
  Future<List<String>> _check(String path, String key, Directory temp) async {
    final target = Directory('${temp.path}/check');
    var phase = 'Checking backup…';
    _progress(phase, null);
    try {
      final manifest = await extractBackupToDirectory(
        sourcePath: path,
        hexKek: key,
        targetDir: target.path,
        onStage: (stage) => _progress(phase = 'Checking: $stage', null),
        onProgress: (f) => _progress(phase, f),
      );
      return await damagedDocuments(
        manifest,
        target,
        onProgress: (f) => _progress('Checking checksums…', f),
      );
    } finally {
      if (await target.exists()) await target.delete(recursive: true);
    }
  }

  static String _damagedText(List<String> names) =>
      '${names.length} damaged: ${names.take(5).join(', ')}${names.length > 5 ? '…' : ''}';

  Future<String> _sha256(String pathOrUri) async =>
      (await filesChannel.invokeMethod<String>('sha256', {'path': pathOrUri}))!;

  /// Checks a backup file without importing it.
  Future<void> verify(String key) => _run('Verifying…', (temp) async {
        String? picked;
        try {
          _progress('Choosing file…', null);
          picked = await filesChannel.invokeMethod<String>('pickFile');
          if (picked == null) return const BackupJob();
          _progress('Computing SHA-256…', null);
          final hash = await _sha256(picked);
          final damaged = await _check(picked, key, temp);
          return BackupJob(
            message: '${damaged.isEmpty ? 'Backup is intact.' : _damagedText(damaged)}'
                '\nSHA-256: $hash',
          );
        } finally {
          if (picked != null) await File(picked).delete();
        }
      });

  Future<void> createBackup(LocalApiClient client, String key) =>
      _run('Creating backup…', (temp) async {
        final date = DateTime.now().toIso8601String().substring(0, 10);
        final path = '${temp.path}/papra-$date.papra-backup';
        await client.withLibrary((l) => l.exportBackup(
              key,
              path,
              onProgress: (f) => _progress('Creating backup…', f),
            ));
        final damaged = await _check(path, key, temp);
        if (damaged.isNotEmpty) {
          return BackupJob(message: 'Backup not made. ${_damagedText(damaged)}');
        }
        // Android won't open the save dialog from the background.
        return BackupJob(readyPath: path, message: 'Backup ready. Open Papra to save it.');
      });

  /// Backs up over the chosen destination (a Drive or phone file).
  Future<void> backupToDestination(LocalApiClient client) =>
      _run('Creating backup…', (temp) async {
        const settings = BackupSettings.instance;
        final destination = await settings.destination();
        if (destination == null) return const BackupJob(message: 'Choose a destination first.');
        // Changes made while this runs belong to the next backup.
        final started = DateTime.now();
        await settings.setLastAttempt(started);
        try {
          final path = '${temp.path}/auto.papra-backup';
          final key = await settings.key();
          await client.withLibrary((l) => l.exportBackup(
                key,
                path,
                onProgress: (f) => _progress('Creating backup…', f),
              ));
          // Never overwrite the last good backup with a bad one.
          final damaged = await _check(path, key, temp);
          if (damaged.isNotEmpty) {
            return BackupJob(message: 'Backup not replaced. ${_damagedText(damaged)}');
          }
          _progress('Computing SHA-256…', null);
          final hash = await _sha256(path);
          _progress('Copying to ${destination.name}…', null);
          await filesChannel.invokeMethod('writeTo', {'path': path, 'uri': destination.uri});
          _progress('Checking the copy…', null);
          if (await _sha256(destination.uri) != hash) {
            return const BackupJob(
              message: 'The copy does not match the backup. Run it again.',
            );
          }
          await settings.setLastSuccess(started);
          return BackupJob(message: 'Backed up and verified: ${destination.name}\nSHA-256: $hash');
        } finally {
          if (await temp.exists()) await temp.delete(recursive: true);
        }
      });

  /// The automatic backup, if it is switched on and due.
  Future<void> backupIfDue(LocalApiClient client) async {
    // A finished manual backup waiting to be saved must not be cleared.
    if (state.running || state.readyPath != null) return;
    try {
      const settings = BackupSettings.instance;
      final interval = await settings.interval();
      if (interval == BackupInterval.off || await settings.destination() == null) return;
      final due = backupDue(
        interval: interval,
        now: DateTime.now(),
        lastSuccess: await settings.lastSuccess(),
        lastAttempt: await settings.lastAttempt(),
        libraryChanged: await client.withLibrary((l) => l.lastChanged()),
      );
      if (due) await backupToDestination(client);
    } catch (e) {
      debugPrint('Automatic backup check failed: $e');
    }
  }

  Future<void> saveReadyBackup() async {
    final path = state.readyPath;
    if (path == null || state.running) return;
    _lastPercent = null;
    _lastPhase = 'Saving backup…';
    state = const BackupJob(label: 'Saving backup…');
    try {
      final saved = await filesChannel.invokeMethod<String>(
        'saveFile',
        {'path': path, 'name': path.split('/').last},
      );
      if (saved == null) {
        state = BackupJob(readyPath: path);
        return;
      }
      _progress('Checking the copy…', null);
      final hash = await _sha256(path);
      if (await _sha256(saved) != hash) {
        state = BackupJob(readyPath: path, message: 'The saved copy does not match. Save it again.');
        return;
      }
      await File(path).delete();
      state = BackupJob(
        message: 'Saved and verified. Keep the key somewhere safe too.\nSHA-256: $hash',
      );
    } on PlatformException catch (e) {
      state = BackupJob(readyPath: path, message: e.message);
    }
  }

  /// The picker is opened from inside the job so that the service is already
  /// running while the chosen file is copied, even if the user switches away.
  Future<void> restore(LocalApiClient client, String key) =>
      _run('Restoring…', (temp) async {
        String? picked;
        try {
          _progress('Choosing file…', null);
          picked = await filesChannel.invokeMethod<String>('pickFile');
          if (picked == null) return const BackupJob();
          final target = Directory('${temp.path}/backup');
          var phase = 'Reading file…';
          final manifest = await extractBackupToDirectory(
            sourcePath: picked,
            hexKek: key,
            targetDir: target.path,
            onStage: (stage) {
              phase = stage;
              _progress(phase, null);
            },
            onProgress: (f) => _progress(phase, f),
          );
          await File(picked).delete();
          picked = null;
          final damaged = await damagedDocuments(
            manifest,
            target,
            onProgress: (f) => _progress('Checking checksums…', f),
          );
          final result = await client.withLibrary((l) => l.importExtractedBackup(
                manifest,
                target,
                onProgress: (f) => _progress('Adding documents…', f),
              ));
          return BackupJob(
            message: 'Imported ${result.imported}, skipped ${result.skipped}. '
                'Text recognition continues while the app is open.'
                '${damaged.isEmpty ? '' : '\nNot imported, ${_damagedText(damaged)}'}',
          );
        } finally {
          if (await temp.exists()) await temp.delete(recursive: true);
          if (picked != null) await File(picked).delete();
        }
      });
}
