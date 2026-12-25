package com.darkflippers.qunleashed.incoming

import android.app.Service
import android.content.Intent
import android.os.IBinder

/**
 * Holds the right to read a file another app sent, while it is copied.
 *
 * The right is lent to whatever the intent started and ends with it.
 * [OpenFileActivity] is gone at once, and MainActivity must not have the file
 * in its intent, so a service is what is left.
 */
class CopyFileService : Service() {
    private var copying = 0
    private var lastStart = 0

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        lastStart = startId
        copying++
        IncomingFileChannel.receive(applicationContext, intent?.data) {
            copying--
            // Not after each: stopping for one start gives up the files of the
            // earlier ones too. And with its number, so that a file that has
            // come since keeps the service up.
            if (copying == 0) stopSelf(lastStart)
        }
        return START_NOT_STICKY
    }
}
