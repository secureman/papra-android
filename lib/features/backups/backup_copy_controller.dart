import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/network/api_client.dart';
import '../documents/open_document.dart' show deleteFileIfExists, safeFileName;
import 'backup_save.dart';

/// Outcome of saving a prepared copy through the native save dialog.
enum BackupCopySaveOutcome { saved, cancelled, failed }

/// App-scope state for the in-app "prepare a backup copy" fallback.
///
/// Lives outside the screen (provided via [backupCopyPreparationProvider]) so
/// a prepared copy — and the dio download feeding it — survive navigating
/// between tabs. It cannot survive the app process being killed; that is what
/// the system DownloadManager path (SystemDownloader.enqueueDownload) is for.
class BackupCopyPreparation extends ChangeNotifier {
  bool _preparing = false;
  bool _saving = false;
  String? _preparedPath;
  String? _preparedName;
  int? _preparedSizeBytes;

  bool get preparing => _preparing;
  bool get saving => _saving;
  String? get preparedName => _preparedName;
  int? get preparedSizeBytes => _preparedSizeBytes;
  bool get hasPreparedCopy => _preparedPath != null;

  void _update(void Function() fn) {
    fn();
    notifyListeners();
  }

  /// Step 1: fetch the whole-organization `.papra-backup` archive into the
  /// app cache. Returns null on success, or a user-facing error message.
  Future<String?> prepare(ApiClient client) async {
    if (_preparing) return null;
    await discard(silent: true);
    _update(() => _preparing = true);
    final fileName = safeFileName(
      'papra-backup-${DateTime.now().toIso8601String().replaceAll(':', '-')}.papra-backup',
    );
    final prepared = await prepareBackupFile(
      fileName: fileName,
      download: (tempPath) => client.downloadBackupCopy(savePath: tempPath),
    );
    if (prepared.path == null) {
      _update(() => _preparing = false);
      return prepared.error;
    }
    _update(() {
      _preparing = false;
      _preparedPath = prepared.path;
      _preparedName = fileName;
      _preparedSizeBytes = _sizeOf(prepared.path!);
    });
    return null;
  }

  /// Step 2: write the prepared copy wherever the user picks via the native
  /// save dialog (works under Android scoped storage). Dismissing the dialog
  /// keeps the prepared copy around so the save can be retried.
  Future<BackupCopySaveOutcome> savePrepared() async {
    final path = _preparedPath;
    final name = _preparedName;
    if (path == null || name == null || _saving) return BackupCopySaveOutcome.failed;
    _update(() => _saving = true);
    final result = await savePreparedFileToDevice(tempPath: path, fileName: name);
    _update(() => _saving = false);
    if (result.cancelled) return BackupCopySaveOutcome.cancelled;
    if (result.error != null) return BackupCopySaveOutcome.failed;
    await discard(silent: true);
    return BackupCopySaveOutcome.saved;
  }

  /// Deletes the prepared temp file (best effort) and clears the state.
  Future<void> discard({bool silent = false}) async {
    final path = _preparedPath;
    if (path == null) return;
    await deleteFileIfExists(path);
    _update(() {
      _preparedPath = null;
      _preparedName = null;
      _preparedSizeBytes = null;
    });
  }

  static int? _sizeOf(String path) {
    try {
      return File(path).lengthSync();
    } catch (_) {
      return null;
    }
  }
}

/// App-scope provider — tab switches must not dispose the preparation state.
final backupCopyPreparationProvider =
    ChangeNotifierProvider<BackupCopyPreparation>((ref) => BackupCopyPreparation());