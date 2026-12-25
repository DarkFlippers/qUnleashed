package com.darkflippers.qunleashed.incoming

import android.app.Activity
import android.content.ComponentName
import android.content.Intent
import android.net.Uri
import android.os.Build
import android.os.Bundle
import android.util.Log
import com.darkflippers.qunleashed.MainActivity

/**
 * Where "Open with" and "Share" arrive. It shows nothing: it gives the file to
 * [CopyFileService], brings up [MainActivity] in the app's own task and ends.
 *
 * Not filters on [MainActivity] itself, because an app may start us inside its
 * own task. That would be a second MainActivity on the one cached engine, and
 * the first would be left blank.
 */
class OpenFileActivity : Activity() {
    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        if (savedInstanceState == null) {
            copy(fileIn(intent))
            showApp()
        }
        finish()
    }

    /** Without a file too: the app is what says that there was none to open. */
    private fun copy(file: Uri?) {
        val copy = Intent(this, CopyFileService::class.java)
            .setData(file)
            .addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
        try {
            startService(copy)
        } catch (e: RuntimeException) {
            // The app that sent the file gave no right to read it, or Android
            // starts no service now. The copy is tried all the same, and most
            // likely ends in the message that the file could not be read.
            Log.w(TAG, "no service for the copy: ${e.javaClass.simpleName}")
            IncomingFileChannel.receive(applicationContext, file)
        }
    }

    /**
     * Exactly as a launcher starts it, and with nothing about the file. Android
     * keeps this intent for the task: a launcher tap that did not match it would
     * open a second MainActivity over whatever is on top, and one that lent a
     * file would make the app's card in Recents do nothing once the right to
     * that file had ended.
     */
    private fun showApp() = startActivity(
        Intent.makeMainActivity(ComponentName(this, MainActivity::class.java)).addFlags(
            Intent.FLAG_ACTIVITY_NEW_TASK or
                Intent.FLAG_ACTIVITY_CLEAR_TOP or
                Intent.FLAG_ACTIVITY_SINGLE_TOP,
        ),
    )

    /** The file [intent] is about, or null. What is in it is another app's. */
    private fun fileIn(intent: Intent?): Uri? = try {
        when (intent?.action) {
            Intent.ACTION_VIEW -> intent.data
            Intent.ACTION_SEND ->
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                    intent.getParcelableExtra(Intent.EXTRA_STREAM, Uri::class.java)
                } else {
                    @Suppress("DEPRECATION")
                    intent.getParcelableExtra(Intent.EXTRA_STREAM)
                }
            else -> null
        }
    } catch (e: RuntimeException) {
        // Extras that do not unpack, or an EXTRA_STREAM that is no Uri.
        Log.w(TAG, "unreadable intent: ${e.javaClass.simpleName}")
        null
    }

    private companion object {
        const val TAG = "OpenFileActivity"
    }
}
