package dev.soyjanks.walone

import android.Manifest.permission.ACCESS_COARSE_LOCATION
import android.Manifest.permission.ACCESS_FINE_LOCATION
import android.content.Context
import android.content.pm.PackageManager
import android.net.wifi.WifiManager
import com.ryanheise.audioservice.AudioServiceActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.io.File

class MainActivity : AudioServiceActivity() {
    private var wifiResult: MethodChannel.Result? = null

    @Suppress("DEPRECATION")
    private fun ssid(): String? {
        if (checkSelfPermission(ACCESS_FINE_LOCATION) != PackageManager.PERMISSION_GRANTED) return null
        val wifi = applicationContext.getSystemService(Context.WIFI_SERVICE) as WifiManager
        return runCatching { wifi.connectionInfo?.ssid?.removeSurrounding("\"") }.getOrNull()
    }

    override fun onRequestPermissionsResult(code: Int, permissions: Array<out String>, results: IntArray) {
        super.onRequestPermissionsResult(code, permissions, results)
        if (code == 4873) {
            wifiResult?.success(ssid())
            wifiResult = null
        }
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        WaloneWidget.connect(applicationContext, flutterEngine.dartExecutor.binaryMessenger)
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
                    result.success(if (directory.isDirectory) directory.usableSpace else null)
                }
            }
    }
}
