import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path_provider/path_provider.dart';

import '../../features/offline/backup_decoder.dart';
import 'local_api_client.dart';

/// Implemented natively: streaming file pick/save and the foreground service.
const filesChannel = MethodChannel('papra/files');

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
  BackupJob build() => const BackupJob();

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

  Future<void> createBackup(LocalApiClient client, String key) =>
      _run('Creating backup…', (temp) async {
        final date = DateTime.now().toIso8601String().substring(0, 10);
        final path = '${temp.path}/papra-$date.papra-backup';
        await client.withLibrary((l) => l.exportBackup(
              key,
              path,
              onProgress: (f) => _progress('Creating backup…', f),
            ));
        // Android won't open the save dialog from the background.
        return BackupJob(readyPath: path, message: 'Backup ready. Open Papra to save it.');
      });

  Future<void> saveReadyBackup() async {
    final path = state.readyPath;
    if (path == null) return;
    try {
      final saved = await filesChannel.invokeMethod<bool>(
        'saveFile',
        {'path': path, 'name': path.split('/').last},
      );
      if (saved != true) return;
      await File(path).delete();
      state = const BackupJob(message: 'Backup saved. Keep the key somewhere safe too.');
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
          final result = await client.withLibrary((l) => l.importExtractedBackup(
                manifest,
                target,
                onProgress: (f) => _progress('Adding documents…', f),
              ));
          return BackupJob(
            message: 'Imported ${result.imported}, skipped ${result.skipped}. '
                'Text recognition continues while the app is open.',
          );
        } finally {
          if (await temp.exists()) await temp.delete(recursive: true);
          if (picked != null) await File(picked).delete();
        }
      });
}
