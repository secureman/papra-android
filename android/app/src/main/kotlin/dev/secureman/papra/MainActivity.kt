package dev.secureman.papra

import android.app.Activity
import android.content.Intent
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.io.File
import kotlin.concurrent.thread

class MainActivity : FlutterActivity() {
    private var pending: MethodChannel.Result? = null
    private var source: String? = null

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "papra/files")
            .setMethodCallHandler { call, result ->
                if (call.method != "saveFile") {
                    result.notImplemented()
                } else if (pending != null) {
                    result.error("busy", "Another file is being saved.", null)
                } else {
                    pending = result
                    source = call.argument<String>("path")
                    val intent = Intent(Intent.ACTION_CREATE_DOCUMENT)
                        .addCategory(Intent.CATEGORY_OPENABLE)
                        .setType("application/octet-stream")
                        .putExtra(Intent.EXTRA_TITLE, call.argument<String>("name"))
                    startActivityForResult(intent, SAVE_REQUEST)
                }
            }
    }

    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        if (requestCode != SAVE_REQUEST) {
            super.onActivityResult(requestCode, resultCode, data)
            return
        }
        val result = pending ?: return
        val path = source
        val uri = data?.data
        if (resultCode != Activity.RESULT_OK || uri == null || path == null) {
            pending = null
            result.success(false)
            return
        }
        // Stream the copy off the main thread.
        thread {
            val error = runCatching {
                contentResolver.openOutputStream(uri, "wt")!!.use { out ->
                    File(path).inputStream().use { it.copyTo(out) }
                }
            }.exceptionOrNull()
            runOnUiThread {
                pending = null
                if (error == null) result.success(true)
                else result.error("save_failed", "Could not save the file.", null)
            }
        }
    }

    private companion object {
        const val SAVE_REQUEST = 4711
    }
}
