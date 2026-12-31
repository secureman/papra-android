import 'package:flutter/services.dart';

/// Thin wrapper over the Android system DownloadManager (platform channel
/// `dev.secureman.papra/system_downloader`, see `MainActivity.kt`).
///
/// Downloads handed to the OS keep running when the app is backgrounded or
/// closed, surface a system progress/completion notification, and land the
/// file in the device's Downloads folder — none of which an in-process
/// dio download can offer.
class SystemDownloader {
  static const _channel = MethodChannel('dev.secureman.papra/system_downloader');

  /// Enqueues [url] for a background system download saved as [fileName] in
  /// the Downloads folder. Returns the system download id.
  ///
  /// Throws [PlatformException] (code `enqueue_failed`) when the download
  /// cannot be enqueued — unsupported platform, missing permission on
  /// legacy Android versions, or an invalid URL.
  static Future<int> enqueueDownload({
    required String url,
    required String fileName,
    String? title,
    String? description,
    Map<String, String> headers = const {},
  }) async {
    final id = await _channel.invokeMethod<int>('enqueueDownload', {
      'url': url,
      'fileName': fileName,
      'title': title ?? fileName,
      'description': description ?? '',
      'headers': headers,
    });
    if (id == null) {
      throw PlatformException(
        code: 'enqueue_failed',
        message: 'The system did not return a download id.',
      );
    }
    return id;
  }
}