package dev.secureman.papra

import android.Manifest
import android.app.Activity
import android.content.Intent
import android.net.Uri
import android.os.Build
import android.provider.OpenableColumns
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
                if (call.method.startsWith("job")) {
                    handleJob(call.method, call.argument<String>("text") ?: "", call.argument<Int>("percent"))
                    result.success(null)
                } else if (call.method == "writeTo") {
                    writeTo(call.argument<String>("path")!!, call.argument<String>("uri")!!, result)
                } else if (call.method !in listOf("saveFile", "pickFile", "chooseDestination")) {
                    result.notImplemented()
                } else if (pending != null) {
                    result.error("busy", "Another file dialog is already open.", null)
                } else if (call.method == "pickFile") {
                    pending = result
                    val intent = Intent(Intent.ACTION_OPEN_DOCUMENT)
                        .addCategory(Intent.CATEGORY_OPENABLE)
                        .setType("*/*")
                    startActivityForResult(intent, PICK_REQUEST)
                } else if (call.method == "chooseDestination") {
                    pending = result
                    val intent = Intent(Intent.ACTION_CREATE_DOCUMENT)
                        .addCategory(Intent.CATEGORY_OPENABLE)
                        .setType("application/octet-stream")
                        .putExtra(Intent.EXTRA_TITLE, call.argument<String>("name"))
                        .addFlags(
                            Intent.FLAG_GRANT_READ_URI_PERMISSION or
                                Intent.FLAG_GRANT_WRITE_URI_PERMISSION or
                                Intent.FLAG_GRANT_PERSISTABLE_URI_PERMISSION
                        )
                    startActivityForResult(intent, DESTINATION_REQUEST)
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

    override fun onDestroy() {
        // The work runs in this activity's engine; don't leave a stale notification.
        if (isFinishing) stopService(Intent(this, BackupService::class.java))
        super.onDestroy()
    }

    private fun handleJob(method: String, text: String, percent: Int?) {
        when (method) {
            "jobPermission" -> {
                if (Build.VERSION.SDK_INT >= 33) {
                    requestPermissions(arrayOf(Manifest.permission.POST_NOTIFICATIONS), 4713)
                }
            }
            "jobStart" -> {
                startForegroundService(
                    Intent(this, BackupService::class.java).putExtra("text", text)
                )
            }
            "jobUpdate" -> BackupService.update(this, text, percent ?: -1)
            "jobStop" -> BackupService.finish(this, text)
        }
    }

    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        if (requestCode == PICK_REQUEST) {
            copyPicked(if (resultCode == Activity.RESULT_OK) data?.data else null)
            return
        }
        if (requestCode == DESTINATION_REQUEST) {
            keepDestination(if (resultCode == Activity.RESULT_OK) data?.data else null)
            return
        }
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

    /** Keeps write access to the chosen file across restarts. */
    private fun keepDestination(uri: Uri?) {
        val result = pending ?: return
        pending = null
        if (uri == null) {
            result.success(null)
            return
        }
        try {
            contentResolver.takePersistableUriPermission(
                uri,
                Intent.FLAG_GRANT_READ_URI_PERMISSION or Intent.FLAG_GRANT_WRITE_URI_PERMISSION,
            )
        } catch (e: SecurityException) {
            result.error("no_access", "That location can't be written to again later.", null)
            return
        }
        val name = runCatching {
            contentResolver.query(uri, arrayOf(OpenableColumns.DISPLAY_NAME), null, null, null)
                ?.use { if (it.moveToFirst()) it.getString(0) else null }
        }.getOrNull()
        result.success(mapOf("uri" to uri.toString(), "name" to (name ?: "backup file")))
    }

    /** Overwrites the destination with a finished backup. */
    private fun writeTo(path: String, uri: String, result: MethodChannel.Result) {
        thread {
            val error = runCatching {
                contentResolver.openOutputStream(Uri.parse(uri), "wt")!!.use { out ->
                    File(path).inputStream().use { it.copyTo(out) }
                }
            }.exceptionOrNull()
            runOnUiThread {
                if (error == null) result.success(true)
                else result.error(
                    "write_failed",
                    "Could not write to the backup destination. Choose it again. (${error.message})",
                    null,
                )
            }
        }
    }

    /** Streams the chosen document into the cache and returns its path. */
    private fun copyPicked(uri: Uri?) {
        val result = pending ?: return
        if (uri == null) {
            pending = null
            result.success(null)
            return
        }
        thread {
            val copy = runCatching {
                // Copies left by a killed restore can be hundreds of megabytes.
                cacheDir.listFiles()?.filter { it.name.startsWith("picked") }?.forEach { it.delete() }
                val target = File.createTempFile("picked", ".papra-backup", cacheDir)
                try {
                    contentResolver.openInputStream(uri)!!.use { input ->
                        target.outputStream().use { input.copyTo(it) }
                    }
                } catch (e: Exception) {
                    target.delete()
                    throw e
                }
                target.absolutePath
            }
            runOnUiThread {
                pending = null
                copy.onSuccess { result.success(it) }
                copy.onFailure {
                    result.error("read_failed", "Could not read that file: ${it.message}", null)
                }
            }
        }
    }

    private companion object {
        const val PICK_REQUEST = 4712
        const val SAVE_REQUEST = 4711
        const val DESTINATION_REQUEST = 4714
    }
}
