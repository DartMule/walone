package dev.soyjanks.walone

import android.annotation.SuppressLint
import android.app.Activity
import android.app.Dialog
import android.graphics.Color
import android.view.View
import android.view.WindowManager
import android.webkit.CookieManager
import android.webkit.RenderProcessGoneDetail
import android.webkit.WebResourceRequest
import android.webkit.WebStorage
import android.webkit.WebView
import android.webkit.WebViewClient
import android.widget.FrameLayout
import androidx.webkit.WebViewCompat
import androidx.webkit.WebViewFeature
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel

/** Сайт музыкального сервиса: скрытая страница или окно входа на весь экран. */
internal object SiteWindows {
    private class Page(val view: WebView, var dialog: Dialog? = null)

    private val pages = HashMap<Int, Page>()
    private var last = 0
    private var channel: MethodChannel? = null

    fun connect(activity: Activity, messenger: BinaryMessenger) {
        channel = MethodChannel(messenger, "dev.soyjanks.walone/site").apply {
            setMethodCallHandler { call, result ->
                val page = call.argument<Int>("id")?.let(pages::get)
                when (call.method) {
                    "open" -> runCatching {
                        open(activity, call.argument("script")!!, call.argument("origins")!!, call.argument("visible")!!)
                    }.fold(result::success) { result.error("unavailable", it.message, null) }
                    "load" -> { page?.view?.loadUrl(call.argument("url")!!); result.success(null) }
                    "run" -> if (page == null) result.success(null)
                        else page.view.evaluateJavascript(call.argument("code")!!, result::success)
                    "hide" -> { page?.let(::hide); result.success(null) }
                    "close" -> { call.argument<Int>("id")?.let(::close); result.success(null) }
                    "clear" -> {
                        pages.keys.toList().forEach(::close)
                        WebStorage.getInstance().deleteAllData()
                        CookieManager.getInstance().removeAllCookies {
                            CookieManager.getInstance().flush()
                            result.success(null)
                        }
                    }
                    else -> result.notImplemented()
                }
            }
        }
    }

    /** Окно входа не переживает экран, на котором открыто. */
    fun closeAll() = pages.keys.toList().forEach(::closed)

    fun closeDialogs() = pages.filterValues { it.dialog != null }.keys.toList().forEach(::closed)

    @SuppressLint("SetJavaScriptEnabled")
    private fun open(activity: Activity, script: String, origins: List<String>, visible: Boolean): Int {
        // Скрипт должен начать раньше страницы, иначе он пропустит её запросы.
        check(WebViewFeature.isFeatureSupported(WebViewFeature.DOCUMENT_START_SCRIPT)) { "outdated" }
        val id = ++last
        // Скрытая страница живёт вместе с музыкой, дольше экрана приложения.
        val view = WebView(if (visible) activity else activity.applicationContext)
        view.settings.apply {
            javaScriptEnabled = true
            domStorageEnabled = true
            allowFileAccess = false
            allowContentAccess = false
            // Обычная мобильная страница вместо версии для встроенных окон.
            userAgentString = userAgentString.replace("; wv", "").replace(Regex("Version/\\S+ "), "")
        }
        CookieManager.getInstance().setAcceptThirdPartyCookies(view, true)
        view.webViewClient = object : WebViewClient() {
            // Ссылки в другие приложения не открываем.
            override fun shouldOverrideUrlLoading(view: WebView, request: WebResourceRequest) =
                request.url.scheme != "https"

            override fun onRenderProcessGone(view: WebView, detail: RenderProcessGoneDetail): Boolean {
                closed(id)
                return true
            }
        }
        WebViewCompat.addDocumentStartJavaScript(view, script, origins.toSet())
        val page = Page(view)
        pages[id] = page
        if (visible) runCatching {
            val frame = FrameLayout(activity).apply {
                fitsSystemWindows = true
                setBackgroundColor(Color.WHITE)
                addView(view)
            }
            page.dialog = Dialog(activity, android.R.style.Theme_DeviceDefault_Light_NoActionBar).apply {
                setContentView(frame)
                @Suppress("DEPRECATION")
                window?.setSoftInputMode(WindowManager.LayoutParams.SOFT_INPUT_ADJUST_RESIZE)
                setOnCancelListener { closed(id) }
                show()
            }
        }.onFailure {
            close(id)
            throw it
        } else {
            // Без размера страница не раскладывается и не догружает списки.
            val exact = { size: Int -> View.MeasureSpec.makeMeasureSpec(size, View.MeasureSpec.EXACTLY) }
            view.measure(exact(1080), exact(2400))
            view.layout(0, 0, 1080, 2400)
        }
        return id
    }

    private fun hide(page: Page) {
        page.dialog?.dismiss()
        page.dialog = null
        CookieManager.getInstance().flush()
    }

    private fun close(id: Int) {
        val page = pages.remove(id) ?: return
        hide(page)
        (page.view.parent as? FrameLayout)?.removeView(page.view)
        page.view.destroy()
    }

    /** Страница закрылась сама: об этом узнаёт Dart. */
    private fun closed(id: Int) {
        close(id)
        channel?.invokeMethod("closed", id)
    }
}
