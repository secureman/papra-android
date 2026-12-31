package dev.secureman.papra

import android.app.DownloadManager
import android.content.Context
import android.net.Uri
import android.os.Environment
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

class MainActivity : FlutterActivity() {
    /// Hands large downloads (e.g. whole-organization backup copies) to the
    /// system DownloadManager: they run in the OS background — surviving tab
    /// changes, backgrounding and even closing the app — and land in the
    /// device's Downloads folder with a system progress notification.
    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, CHANNEL)
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "enqueueDownload" -> {
                        try {
                            val url = call.argument<String>("url")
                                ?: throw IllegalArgumentException("url is required")
                            val fileName = call.argument<String>("fileName")
                                ?: throw IllegalArgumentException("fileName is required")
                            val title = call.argument<String>("title") ?: fileName
                            val description = call.argument<String>("description") ?: ""
                            val headers =
                                call.argument<Map<String, String>>("headers") ?: emptyMap()

                            val request = DownloadManager.Request(Uri.parse(url))
                                .setTitle(title)
                                .setDescription(description)
                                .setMimeType("application/octet-stream")
                                .setNotificationVisibility(
                                    DownloadManager.Request.VISIBILITY_VISIBLE_NOTIFY_COMPLETED,
                                )
                                .setDestinationInExternalPublicDir(
                                    Environment.DIRECTORY_DOWNLOADS,
                                    fileName,
                                )
                                .setAllowedOverMetered(true)
                                .setAllowedOverRoaming(true)
                            for ((name, value) in headers) {
                                request.addRequestHeader(name, value)
                            }

                            val manager =
                                getSystemService(Context.DOWNLOAD_SERVICE) as DownloadManager
                            result.success(manager.enqueue(request))
                        } catch (e: Exception) {
                            result.error(
                                "enqueue_failed",
                                e.message ?: "Could not start the download",
                                null,
                            )
                        }
                    }
                    else -> result.notImplemented()
                }
            }
    }

    private companion object {
        const val CHANNEL = "dev.secureman.papra/system_downloader"
    }
}
