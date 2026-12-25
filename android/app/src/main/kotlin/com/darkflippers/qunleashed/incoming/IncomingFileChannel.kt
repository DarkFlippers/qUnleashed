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
 * something to take. The name and the contents are another app's: the copy has
 * a name of this class's own, and Dart cleans theirs before it uses it.
 */
object IncomingFileChannel {
    private const val NAME = "qunleashed/incoming_file"
    private const val FOLDER = "qunleashed_incoming"

    /**
     * The most that is copied. The largest Flipper files are raw Sub-GHz
     * captures of a few megabytes, and the editor holds a file in memory.
     */
    private const val MAX_BYTES = 32L * 1024 * 1024

    /**
     * How long the other app has. A cloud drive may download the file only now,
     * and one that never answers would leave the user with nothing on screen.
     */
    private const val DEADLINE_MS = 60_000L

    private val main = Handler(Looper.getMainLooper())
    private val ready = ArrayDeque<Map<String, Any?>>()
    private var channel: MethodChannel? = null
    private var leftoversRemoved = false

    /** Does nothing after the first time: there is one engine per process. */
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
     * Copies [uri] and puts it in line for Dart. Call on the main thread; [done]
     * runs there too. A null [uri] is an intent that had no file in it.
     */
    fun receive(context: Context, uri: Uri?, done: () -> Unit = {}) {
        val appContext = context.applicationContext
        removeLeftovers(appContext)
        val folder = File(root(appContext), UUID.randomUUID().toString())
        var answered = false
        fun answer(file: Map<String, Any?>) {
            answered = true
            ready.addLast(file)
            channel?.invokeMethod("arrived", null)
            done()
        }
        val tooLate = Runnable { answer(unreadable(null, "Timeout")) }
        main.postDelayed(tooLate, DEADLINE_MS)
        thread(name = "incoming-file") {
            val file = copy(appContext, uri, folder)
            main.post {
                main.removeCallbacks(tooLate)
                // The user has been told by now, and is doing something else.
                if (answered) thread { folder.deleteRecursively() } else answer(file)
            }
        }
    }

    private fun unreadable(name: String?, cause: String) =
        mapOf("name" to name, "error" to "unreadable", "cause" to cause)

    private fun copy(context: Context, uri: Uri?, folder: File): Map<String, Any?> {
        if (uri == null) return unreadable(null, "NoFile")
        // Not `file://`: opened with this app's rights, it would reach this
        // app's private files.
        if (uri.scheme != ContentResolver.SCHEME_CONTENT) return unreadable(null, "NotContent")
        val name = nameOf(context, uri)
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
            unreadable(name, e.javaClass.simpleName)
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
     * Copies that an earlier process did not delete. Once per process, and the
     * list is read before this one has made any.
     */
    private fun removeLeftovers(context: Context) {
        if (leftoversRemoved) return
        leftoversRemoved = true
        val old = root(context).listFiles() ?: return
        thread(name = "incoming-leftovers") { old.forEach { it.deleteRecursively() } }
    }
}
