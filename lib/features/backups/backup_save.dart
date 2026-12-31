import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:path_provider/path_provider.dart';

import '../../core/network/api_exception.dart';
import '../documents/open_document.dart'
    show DeviceDownloadResult, deleteFileIfExists;

/// Step 1 of "download a backup copy": stream the archive into the app cache.
/// Raw writes to SAF-picked directories fail under Android scoped storage, so
/// the file is prepared here first and saved out in a second step through the
/// native save-file dialog (see [savePreparedFileToDevice]).
Future<({String? path, String? error})> prepareBackupFile({
  required String fileName,
  required Future<void> Function(String tempPath) download,
}) async {
  try {
    final temp = await getTemporaryDirectory();
    final tempPath = '${temp.path}/$fileName';
    await download(tempPath);
    return (path: tempPath, error: null);
  } on PapraApiException catch (e) {
    return (path: null, error: e.message);
  } catch (_) {
    return (path: null, error: 'Could not prepare the backup file.');
  }
}

/// Step 2: hands the prepared file's bytes to the native save-file dialog,
/// which writes through the Android content resolver and therefore works
/// under scoped storage (e.g. saving into Downloads). The temp file is left
/// in place when the dialog is dismissed so the save can be retried; callers
/// remove it with [deleteFileIfExists] once they are done with it.
Future<DeviceDownloadResult> savePreparedFileToDevice({
  required String tempPath,
  required String fileName,
}) async {
  try {
    final bytes = await File(tempPath).readAsBytes();
    final uri = await FilePicker.saveFile(
      dialogTitle: 'Save “$fileName”',
      fileName: fileName,
      bytes: bytes,
      type: FileType.any,
    );
    if (uri == null) return const DeviceDownloadResult(cancelled: true);
    return DeviceDownloadResult(path: uri.toString());
  } catch (_) {
    return const DeviceDownloadResult(error: 'Could not save the backup file.');
  }
}

/// One-shot variant for ready backup runs (legacy local destinations):
/// prepare, save, then always clean up the temp file.
Future<DeviceDownloadResult> saveReadyBackupToDevice({
  required String fileName,
  required Future<void> Function(String tempPath) download,
}) async {
  final prepared = await prepareBackupFile(fileName: fileName, download: download);
  if (prepared.path == null) return DeviceDownloadResult(error: prepared.error);
  final result =
      await savePreparedFileToDevice(tempPath: prepared.path!, fileName: fileName);
  await deleteFileIfExists(prepared.path!);
  return result;
}