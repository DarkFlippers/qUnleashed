package com.darkflippers.qunleashed.incoming

import android.content.ContentResolver
import android.content.Context
import android.net.Uri
import android.os.Handler
import android.os.Looper
import android.provider.OpenableColumns
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.io.IOException
import java.util.UUID
import kotlin.concurrent.thread

/**
 * Files other apps open or share with this one, on their way to Dart.
 *
 * A file is copied into the app's cache first: the right to read it is lent for
 * a moment (see [CopyFileService]), and Dart opens paths, not `content://` URIs.
 *
 * What is copied waits here until Dart calls `take`. On a cold start that is
 * long after the file came, and `arrived` is only the word that there is
 * something to take. The name, the size and the contents are another app's:
 * the copy has a name of this class's own, and Dart cleans the one it shows.
 */
object IncomingFileChannel {
    private const val NAME = "qunleashed/incoming_file"
    private const val FOLDER = "qunleashed_incoming"

    /**
     * The most that is copied. The largest Flipper files are raw Sub-GHz
     * captures of a few megabytes, and the editor holds a file in memory.
     */
    private const val MAX_BYTES = 32L * 1024 * 1024

    private val main = Handler(Looper.getMainLooper())
    private val ready = ArrayDeque<Map<String, Any?>>()
    private var channel: MethodChannel? = null
    private var leftoversRemoved = false

    /** Once per process: the engine it is on outlives every activity. */
    fun attach(context: Context, engine: FlutterEngine) {
        if (channel != null) return
        channel = MethodChannel(engine.dartExecutor.binaryMessenger, NAME).apply {
            setMethodCallHandler { call, result ->
                when (call.method) {
                    "take" -> result.success(ready.removeFirstOrNull())
                    else -> result.notImplemented()
                }
            }
        }
        removeLeftovers(context.applicationContext)
    }

    /**
     * Copies [uri] and puts it in line for Dart, then calls [done] on the main
     * thread, where this is called too. Null is a file that was not there.
     */
    fun receive(context: Context, uri: Uri?, done: () -> Unit = {}) {
        val appContext = context.applicationContext
        removeLeftovers(appContext)
        thread(name = "incoming-file") {
            val file = copy(appContext, uri)
            main.post {
                ready.addLast(file)
                channel?.invokeMethod("arrived", null)
                done()
            }
        }
    }

    private fun copy(context: Context, uri: Uri?): Map<String, Any?> {
        // Not `file://`: opened with this app's rights, it would reach this
        // app's private files.
        if (uri == null || uri.scheme != ContentResolver.SCHEME_CONTENT) {
            return mapOf("error" to "unreadable", "cause" to "NotContent")
        }
        val name = nameOf(context, uri)
        val folder = File(root(context), UUID.randomUUID().toString())
        return try {
            if (!folder.mkdirs()) throw IOException("no folder")
            val target = File(folder, "content")
            val input = context.contentResolver.openInputStream(uri)
                ?: throw IOException("no stream")
            val whole = input.use { from ->
                target.outputStream().use { to ->
                    val buffer = ByteArray(64 * 1024)
                    var total = 0L
                    while (true) {
                        val read = from.read(buffer)
                        if (read < 0) break
                        total += read
                        if (total > MAX_BYTES) break
                        to.write(buffer, 0, read)
                    }
                    total <= MAX_BYTES
                }
            }
            if (whole) {
                mapOf("name" to name, "path" to target.path)
            } else {
                folder.deleteRecursively()
                mapOf("name" to name, "error" to "tooLarge", "maxBytes" to MAX_BYTES)
            }
        } catch (e: Exception) {
            // Whatever the other app's provider throws, by type alone: its
            // message can hold the file's name.
            folder.deleteRecursively()
            mapOf("name" to name, "error" to "unreadable", "cause" to e.javaClass.simpleName)
        }
    }

    private fun nameOf(context: Context, uri: Uri): String? = try {
        context.contentResolver
            .query(uri, arrayOf(OpenableColumns.DISPLAY_NAME), null, null, null)
            ?.use { if (it.moveToFirst() && !it.isNull(0)) it.getString(0) else null }
    } catch (_: Exception) {
        null
    } ?: uri.lastPathSegment

    private fun root(context: Context) = File(context.cacheDir, FOLDER)

    /**
     * Copies whose editor never closed, because the process ended first. Once
     * per process, and the list is read before it has made one of its own.
     */
    private fun removeLeftovers(context: Context) {
        if (leftoversRemoved) return
        leftoversRemoved = true
        val old = root(context).listFiles() ?: return
        thread(name = "incoming-leftovers") { old.forEach { it.deleteRecursively() } }
    }
}
