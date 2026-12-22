package dev.ensemble.ensemble_client

import android.app.Activity
import android.content.Intent
import android.net.Uri
import android.os.Handler
import android.os.Looper
import android.provider.DocumentsContract
import android.webkit.MimeTypeMap
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.io.File

/** Copies a staged file to a document the user picks, so no storage permission is needed. */
object FileSaver {
    const val CHANNEL = "dev.ensemble.ensemble_client/files"
    private const val REQUEST_CREATE_DOCUMENT = 9105

    // Static so a recreated activity can still answer the pending call.
    private var pending: Pair<File, MethodChannel.Result>? = null

    fun handle(activity: Activity, call: MethodCall, result: MethodChannel.Result) {
        if (call.method != "saveFile") {
            result.notImplemented()
            return
        }
        val source = call.argument<String>("path")?.let { File(it).canonicalFile }
        val cacheDir = activity.cacheDir.canonicalPath + File.separator
        if (source == null || !source.path.startsWith(cacheDir) || !source.isFile) {
            result.error("invalid", "Nothing to save.", null)
            return
        }
        if (pending != null) {
            result.error("busy", "Another file is being saved.", null)
            return
        }
        val intent = Intent(Intent.ACTION_CREATE_DOCUMENT).apply {
            addCategory(Intent.CATEGORY_OPENABLE)
            // A type that disagrees with the extension makes the picker append another one.
            type = MimeTypeMap.getSingleton()
                .getMimeTypeFromExtension(source.extension.lowercase())
                ?: "application/octet-stream"
            putExtra(Intent.EXTRA_TITLE, source.name)
        }
        pending = source to result
        try {
            @Suppress("DEPRECATION")
            activity.startActivityForResult(intent, REQUEST_CREATE_DOCUMENT)
        } catch (e: Exception) {
            pending = null
            result.error("unavailable", "No file picker available.", null)
        }
    }

    fun onActivityResult(activity: Activity, requestCode: Int, resultCode: Int, data: Intent?): Boolean {
        if (requestCode != REQUEST_CREATE_DOCUMENT) return false
        val (source, result) = pending ?: return true
        pending = null
        val uri = data?.data
        if (resultCode != Activity.RESULT_OK || uri == null) {
            result.success(false)
            return true
        }
        copy(activity, source, uri, result)
        return true
    }

    private fun copy(activity: Activity, source: File, uri: Uri, result: MethodChannel.Result) {
        val resolver = activity.applicationContext.contentResolver
        val main = Handler(Looper.getMainLooper())
        Thread {
            try {
                resolver.openOutputStream(uri, "wt").use { out ->
                    requireNotNull(out)
                    source.inputStream().use { it.copyTo(out) }
                }
                main.post { result.success(true) }
            } catch (e: Exception) {
                try {
                    DocumentsContract.deleteDocument(resolver, uri)
                } catch (_: Exception) {
                }
                main.post { result.error("write_failed", "Could not write the file.", null) }
            }
        }.start()
    }
}
