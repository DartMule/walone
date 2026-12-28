package dev.soyjanks.walone

import android.Manifest.permission.ACCESS_COARSE_LOCATION
import android.Manifest.permission.ACCESS_FINE_LOCATION
import android.app.StatusBarManager
import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.graphics.drawable.Icon
import android.os.Build
import android.os.StatFs
import android.provider.Settings
import android.content.pm.PackageManager
import android.net.wifi.WifiManager
import com.ryanheise.audioservice.AudioServiceActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.io.File

class MainActivity : AudioServiceActivity() {
    private var notifyResult: MethodChannel.Result? = null

    private lateinit var share: MethodChannel

    override fun onCreate(savedInstanceState: android.os.Bundle?) {
        super.onCreate(savedInstanceState)
        if (savedInstanceState == null && intent.flags and Intent.FLAG_ACTIVITY_LAUNCHED_FROM_HISTORY == 0) {
            receive(intent)
        }
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        receive(intent)
    }

    private fun receive(intent: Intent) {
        SharedAudio.receive(applicationContext, intent) { success ->
            runOnUiThread {
                if (!isDestroyed) share.invokeMethod(if (success) "changed" else "failed", null)
            }
        }
    }

    override fun onDestroy() {
        SiteWindows.closeDialogs()
        super.onDestroy()
    }

    override fun onResume() {
        super.onResume()
        TimerControls.refresh(this)
    }

    private fun notificationState() = when {
        !TimerControls.enabled(this) -> "off"
        TimerControls.allowed(this) -> "on"
        else -> "blocked"
    }

    private fun configureNotifications(enabled: Boolean, result: MethodChannel.Result) {
        if (notifyResult != null) {
            result.error("busy", null, null)
            return
        }
        if (enabled && Build.VERSION.SDK_INT >= 33 &&
            checkSelfPermission(android.Manifest.permission.POST_NOTIFICATIONS) != PackageManager.PERMISSION_GRANTED) {
            notifyResult = result
            requestPermissions(arrayOf(android.Manifest.permission.POST_NOTIFICATIONS), 4874)
            return
        }
        TimerControls.enable(this, enabled)
        result.success(notificationState())
    }

    private fun addTile(result: MethodChannel.Result) {
        if (Build.VERSION.SDK_INT < 33) {
            result.success("manual")
            return
        }
        getSystemService(StatusBarManager::class.java).requestAddTileService(
            ComponentName(this, TimerTile::class.java), getString(R.string.timer_tile),
            Icon.createWithResource(this, R.drawable.ic_timer), mainExecutor
        ) { code ->
            result.success(when (code) {
                StatusBarManager.TILE_ADD_REQUEST_RESULT_TILE_ADDED,
                StatusBarManager.TILE_ADD_REQUEST_RESULT_TILE_ALREADY_ADDED -> "added"
                else -> "manual"
            })
        }
    }

    private var wifiResult: MethodChannel.Result? = null

    @Suppress("DEPRECATION")
    private fun ssid(): String? {
        if (checkSelfPermission(ACCESS_FINE_LOCATION) != PackageManager.PERMISSION_GRANTED) return null
        val wifi = applicationContext.getSystemService(Context.WIFI_SERVICE) as WifiManager
        return runCatching { wifi.connectionInfo?.ssid?.removeSurrounding("\"") }.getOrNull()
    }

    override fun onRequestPermissionsResult(code: Int, permissions: Array<out String>, results: IntArray) {
        super.onRequestPermissionsResult(code, permissions, results)
        if (code == 4874) {
            val result = notifyResult ?: return
            notifyResult = null
            val granted = results.firstOrNull() == PackageManager.PERMISSION_GRANTED
            TimerControls.enable(this, true)
            result.success(if (granted) notificationState() else "blocked")
        }
        if (code == 4873) {
            wifiResult?.success(ssid())
            wifiResult = null
        }
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        if (!flutterEngine.plugins.has(VkRouteBridge::class.java)) {
            flutterEngine.plugins.add(VkRouteBridge())
        }
        share = MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "dev.soyjanks.walone/share")
        share.setMethodCallHandler { call, result ->
            if (call.method == "directory") result.success(SharedAudio.directory(this).path)
            else result.notImplemented()
        }
        WaloneWidget.connect(applicationContext, flutterEngine.dartExecutor.binaryMessenger)
        SiteWindows.connect(this, flutterEngine.dartExecutor.binaryMessenger)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "dev.soyjanks.walone/timer")
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "state" -> result.success(notificationState())
                    "notify" -> configureNotifications(call.arguments == true, result)
                    "addTile" -> addTile(result)
                    "settings" -> {
                        startActivity(Intent(Settings.ACTION_APP_NOTIFICATION_SETTINGS)
                            .putExtra(Settings.EXTRA_APP_PACKAGE, packageName))
                        result.success(null)
                    }
                    else -> result.notImplemented()
                }
            }
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "dev.soyjanks.walone/wifi")
            .setMethodCallHandler { call, result ->
                if (call.method != "ssid") {
                    result.notImplemented()
                } else if (call.arguments == true && wifiResult == null &&
                    checkSelfPermission(ACCESS_FINE_LOCATION) != PackageManager.PERMISSION_GRANTED) {
                    wifiResult = result
                    requestPermissions(arrayOf(ACCESS_COARSE_LOCATION, ACCESS_FINE_LOCATION), 4873)
                } else {
                    result.success(ssid())
                }
            }
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "dev.soyjanks.walone/storage")
            .setMethodCallHandler { call, result ->
                val path = call.arguments as? String
                if (call.method != "availableBytes" || path == null) {
                    result.notImplemented()
                } else {
                    val directory = File(path)
                    // Не рассчитываем на вытеснение чужих кешей при докачке.
                    result.success(if (directory.isDirectory) {
                        runCatching { StatFs(directory.path).availableBytes }.getOrNull()
                    } else null)
                }
            }
    }
}
