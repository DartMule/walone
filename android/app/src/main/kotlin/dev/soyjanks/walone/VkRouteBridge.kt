package dev.soyjanks.walone

import android.content.Context
import android.content.pm.ApplicationInfo
import android.net.ConnectivityManager
import android.net.LinkProperties
import android.net.Network
import android.net.NetworkCapabilities
import android.os.Handler
import android.os.Looper
import android.webkit.WebView
import androidx.webkit.ProxyConfig
import androidx.webkit.ProxyController
import androidx.webkit.WebViewFeature
import io.flutter.embedding.engine.plugins.FlutterPlugin
import io.flutter.plugin.common.MethodChannel

internal class VkRouteBridge : FlutterPlugin {
    private companion object {
        // ProxyController действует на все WebView процесса.
        var active: VkRouteBridge? = null
        val library by lazy { System.loadLibrary("walone_route") }
    }

    private lateinit var context: Context
    private lateinit var channel: MethodChannel
    private val manager get() = context.getSystemService(ConnectivityManager::class.java)
    private val debug get() = context.applicationInfo.flags and ApplicationInfo.FLAG_DEBUGGABLE != 0
    private var view: WebView? = null
    private var port = 0
    private var attached = false
    private var afterDetach: (() -> Unit)? = null
    private var clearing = false
    private var watcher: ConnectivityManager.NetworkCallback? = null
    private external fun relay(port: Int, network: Long, address: String, confirm: Boolean, testPort: Int): Int

    @Suppress("DEPRECATION")
    private fun networks(): List<Long> = manager.allNetworks.filter { network ->
        val caps = manager.getNetworkCapabilities(network) ?: return@filter false
        caps.hasCapability(NetworkCapabilities.NET_CAPABILITY_NOT_VPN) &&
            caps.hasCapability(NetworkCapabilities.NET_CAPABILITY_INTERNET) &&
            (caps.hasTransport(NetworkCapabilities.TRANSPORT_WIFI) ||
                caps.hasTransport(NetworkCapabilities.TRANSPORT_ETHERNET) ||
                caps.hasTransport(NetworkCapabilities.TRANSPORT_CELLULAR))
    }.map { it.networkHandle }

    private fun changed() {
        if (attached && active === this && !clearing) channel.invokeMethod("vkNetworkChanged", port)
    }

    private fun watch() {
        val original = manager.activeNetwork
        val callback = object : ConnectivityManager.NetworkCallback() {
            private var links: LinkProperties? = null
            override fun onAvailable(network: Network) {
                if (watcher === this && network != original) changed()
            }
            override fun onLost(network: Network) {
                if (watcher === this) changed()
            }
            override fun onLinkPropertiesChanged(network: Network, properties: LinkProperties) {
                if (watcher === this && links != null && links != properties) changed()
                links = properties
            }
        }
        manager.registerDefaultNetworkCallback(callback, Handler(Looper.getMainLooper()))
        watcher = callback
    }

    private fun release(done: () -> Unit) {
        if (active !== this || clearing) return done()
        clearing = true
        watcher?.let { manager.unregisterNetworkCallback(it) }
        watcher = null
        SiteWindows.closeAll()
        view?.destroy()
        view = null
        ProxyController.getInstance().clearProxyOverride(context.mainExecutor) {
            active = null
            port = 0
            clearing = false
            done()
        }
    }

    override fun onDetachedFromEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        attached = false
        channel.setMethodCallHandler(null)
        release { afterDetach?.invoke() }
    }

    override fun onAttachedToEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        attached = true
        context = binding.applicationContext
        channel = MethodChannel(binding.binaryMessenger, "dev.soyjanks.walone/vk_route")
        channel.setMethodCallHandler { call, result ->
            try {
                when (call.method) {
                    "vkInterfaces" -> result.success(networks())
                    "vkRelay" -> {
                        val handle = call.argument<Number>("index")!!.toLong()
                        val testPort = call.argument<Int>("testPort") ?: 0
                        if (handle !in networks() || (testPort != 0 && !debug)) {
                            result.success(0)
                        } else {
                            library
                            result.success(relay(call.argument<Int>("port")!!, handle,
                                call.argument<String>("address")!!, call.argument<Boolean>("confirm")!!, testPort))
                        }
                    }
                    "vkProxy" -> {
                        val requested = call.arguments as Int
                        if (active != null || requested !in 1..65535 ||
                            !WebViewFeature.isFeatureSupported(WebViewFeature.PROXY_OVERRIDE)) {
                            result.success(false)
                            return@setMethodCallHandler
                        }
                        val config = ProxyConfig.Builder()
                            .addProxyRule("http://127.0.0.1:$requested").removeImplicitRules().build()
                        active = this
                        port = requested
                        watch()
                        ProxyController.getInstance().setProxyOverride(config, context.mainExecutor) {
                            if (attached) result.success(active === this && !clearing && port == requested)
                        }
                    }
                    "vkProbe" -> {
                        val url = call.argument<String>("url")!!
                        require(active === this && !clearing && port == call.argument<Int>("port"))
                        val suffix = if (debug) "(?:route-test[.])?" else ""
                        require(Regex("https://[a-f0-9-]{36}[.]${suffix}invalid/").matches(url))
                        val browser = view ?: WebView(context).also { view = it }
                        browser.loadUrl(url)
                        result.success(null)
                    }
                    "vkClose" -> {
                        if (port != call.arguments) result.success(null)
                        else release { if (attached) result.success(null) }
                    }
                    "vkTestDetach" -> if (debug && active === this && !clearing) {
                        // Тест реально отключает плагин, сохраняя движок тестов.
                        @Suppress("DEPRECATION")
                        val registry = binding.flutterEngine.plugins
                        afterDetach = {
                            registry.add(VkRouteBridge())
                            result.success(null)
                        }
                        registry.remove(VkRouteBridge::class.java)
                    } else result.notImplemented()
                    "vkTestTitle" -> if (debug) result.success(view?.title) else result.notImplemented()
                    "vkTestChange" -> if (debug) {
                        changed()
                        result.success(null)
                    } else result.notImplemented()
                    else -> result.notImplemented()
                }
            } catch (_: Exception) {
                if (call.method == "vkProxy" && active === this) release { result.success(false) }
                else result.error("vk_route", "Direct connection unavailable", null)
            }
        }
    }
}
