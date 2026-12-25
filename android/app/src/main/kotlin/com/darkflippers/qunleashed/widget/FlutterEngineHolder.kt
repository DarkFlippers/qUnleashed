package com.darkflippers.qunleashed.widget

import android.content.Context
import com.darkflippers.qunleashed.MediaRemoteChannel
import com.darkflippers.qunleashed.incoming.IncomingFileChannel
import io.flutter.FlutterInjector
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.embedding.engine.FlutterEngineCache
import io.flutter.embedding.engine.dart.DartExecutor

/**
 * The one Dart isolate of the process. The activity and the home-screen
 * widgets share it: whoever comes first creates it — the activity on `main`,
 * a widget tap on `widgetMain` — and the other side attaches to the same
 * engine, so a link brought up by a widget carries over into the app.
 *
 * Process-scoped Android bridges which must outlive MainActivity belong here.
 */
object FlutterEngineHolder {
    const val ENGINE_ID = "qunleashed_main"
    const val ENTRYPOINT_MAIN = "main"
    const val ENTRYPOINT_WIDGET = "widgetMain"

    private var mediaRemoteChannel: MediaRemoteChannel? = null

    fun existing(): FlutterEngine? = FlutterEngineCache.getInstance().get(ENGINE_ID)

    fun getOrCreate(context: Context, entrypoint: String): FlutterEngine {
        existing()?.let { engine ->
            ensureProcessBridges(context, engine)
            return engine
        }

        val appContext = context.applicationContext
        val engine = FlutterEngine(appContext)
        val bundle = FlutterInjector.instance().flutterLoader().findAppBundlePath()
        engine.dartExecutor.executeDartEntrypoint(
            DartExecutor.DartEntrypoint(bundle, entrypoint),
        )
        FlutterEngineCache.getInstance().put(ENGINE_ID, engine)
        HomeWidgetChannel.attach(appContext, engine)
        ensureProcessBridges(appContext, engine)
        return engine
    }

    // Keyed on the bridge being absent rather than on the engine having
    // changed, which is only sound because the cached engine outlives the
    // process's use of it: MainActivity attaches by id through
    // getCachedEngineId, so shouldDestroyEngineWithHost stays false, nothing
    // calls FlutterEngineCache.remove or engine.destroy, and the manifest
    // declares no android:process. Break any of those and this needs to
    // compare identity and rebuild, because a bridge left bound to a retired
    // engine keeps a live MediaSession wired to a dead binaryMessenger.
    private fun ensureProcessBridges(context: Context, engine: FlutterEngine) {
        if (mediaRemoteChannel == null) {
            mediaRemoteChannel = MediaRemoteChannel(context.applicationContext, engine)
        }
        IncomingFileChannel.attach(context, engine)
    }
}
