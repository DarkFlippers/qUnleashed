package com.darkflippers.qunleashed

import android.appwidget.AppWidgetManager
import android.content.Context
import android.content.Intent
import android.hardware.usb.UsbDevice
import android.hardware.usb.UsbManager
import android.location.GnssStatus
import android.location.LocationManager
import android.os.Build
import com.darkflippers.qunleashed.incoming.IncomingFileChannel
import com.darkflippers.qunleashed.widget.FlutterEngineHolder
import com.darkflippers.qunleashed.widget.HomeWidgetChannel
import com.darkflippers.qunleashed.widget.KeyWidgetReceiver
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

class MainActivity : FlutterActivity() {
    private val gnssChannel = "qunleashed/gnss"
    private var gnssMethodChannel: MethodChannel? = null
    private var usbMethodChannel: MethodChannel? = null
    private var locationManager: LocationManager? = null
    private var gnssCallback: GnssStatus.Callback? = null
    private var satellitesInUse: Int = -1

    override fun getCachedEngineId(): String {
        FlutterEngineHolder.getOrCreate(this, FlutterEngineHolder.ENTRYPOINT_MAIN)
        return FlutterEngineHolder.ENGINE_ID
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        // The engine may have been started cold by a widget tap: bring it up
        // to the full app now that there is a screen.
        HomeWidgetChannel.attach(this, flutterEngine)
        HomeWidgetChannel.activity = this
        HomeWidgetChannel.promote(flutterEngine)
        handleWidgetIntent(intent)
        IncomingFileChannel.attach(this, flutterEngine)
        usbMethodChannel = MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "qunleashed/usb")
        handleUsbIntent(intent)
        val channel = MethodChannel(flutterEngine.dartExecutor.binaryMessenger, gnssChannel)
        gnssMethodChannel = channel
        channel.setMethodCallHandler { call, result ->
                when (call.method) {
                    "start" -> {
                        startGnss()
                        result.success(null)
                    }
                    "stop" -> {
                        stopGnss()
                        result.success(null)
                    }
                    "count" -> result.success(
                        if (satellitesInUse >= 0) satellitesInUse else null,
                    )
                    else -> result.notImplemented()
                }
            }
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        handleWidgetIntent(intent)
        handleUsbIntent(intent)
    }

    // Android starts the activity with this intent once the user confirms its
    // "Open qUnleashed?" dialog for a cable, or straight away if they made the
    // app the default for it; either way the app now holds the USB permission.
    // A dial still waiting on its own request sees that grant (flipperlib's
    // permission gate). One that already ended left the port claimed, so
    // `LinkService.usbHandedOver` lets auto-connect try that cable again.
    //
    // Consumed once forwarded, like the widget extra below: a recreated
    // activity reads the same intent again, and a relaunch from Recents carries
    // the one the task started with, and neither is the user confirming
    // anything.
    private fun handleUsbIntent(intent: Intent?) {
        if (intent?.action != UsbManager.ACTION_USB_DEVICE_ATTACHED) return
        if (intent.flags and Intent.FLAG_ACTIVITY_LAUNCHED_FROM_HISTORY != 0) return
        val device = usbDeviceExtra(intent) ?: return
        intent.removeExtra(UsbManager.EXTRA_DEVICE)
        usbMethodChannel?.invokeMethod("attached", device.deviceName)
    }

    private fun usbDeviceExtra(intent: Intent): UsbDevice? =
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            intent.getParcelableExtra(UsbManager.EXTRA_DEVICE, UsbDevice::class.java)
        } else {
            @Suppress("DEPRECATION")
            intent.getParcelableExtra(UsbManager.EXTRA_DEVICE)
        }

    private fun handleWidgetIntent(intent: Intent?) {
        if (intent == null) return
        val widgetId = intent.getIntExtra(
            KeyWidgetReceiver.EXTRA_PICK_WIDGET,
            AppWidgetManager.INVALID_APPWIDGET_ID,
        )
        if (widgetId == AppWidgetManager.INVALID_APPWIDGET_ID) return
        intent.removeExtra(KeyWidgetReceiver.EXTRA_PICK_WIDGET)
        FlutterEngineHolder.existing()?.let { HomeWidgetChannel.pick(it, widgetId) }
    }

    override fun cleanUpFlutterEngine(flutterEngine: FlutterEngine) {
        if (HomeWidgetChannel.activity === this) HomeWidgetChannel.activity = null
        gnssMethodChannel?.setMethodCallHandler(null)
        gnssMethodChannel = null
        usbMethodChannel = null
        super.cleanUpFlutterEngine(flutterEngine)
    }

    private fun startGnss() {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.N || gnssCallback != null) return
        val manager =
            getSystemService(Context.LOCATION_SERVICE) as? LocationManager ?: return
        val callback = object : GnssStatus.Callback() {
            override fun onSatelliteStatusChanged(status: GnssStatus) {
                var used = 0
                for (i in 0 until status.satelliteCount) {
                    if (status.usedInFix(i)) used++
                }
                satellitesInUse = used
            }
        }
        try {
            manager.registerGnssStatusCallback(callback, null)
            locationManager = manager
            gnssCallback = callback
        } catch (_: SecurityException) {
            satellitesInUse = -1
        }
    }

    private fun stopGnss() {
        val callback = gnssCallback
        if (callback != null && Build.VERSION.SDK_INT >= Build.VERSION_CODES.N) {
            locationManager?.unregisterGnssStatusCallback(callback)
        }
        locationManager = null
        gnssCallback = null
        satellitesInUse = -1
    }

    override fun onDestroy() {
        stopGnss()
        super.onDestroy()
    }
}
