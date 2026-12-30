package dev.soyjanks.walone

import android.annotation.SuppressLint
import android.app.Activity
import android.app.Dialog
import android.content.ActivityNotFoundException
import android.content.Intent
import android.graphics.Bitmap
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
import androidx.webkit.Profile
import androidx.webkit.ProfileStore
import androidx.webkit.WebViewCompat
import androidx.webkit.WebViewFeature
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel

/** Сайт музыкального сервиса: скрытая страница или окно входа на весь экран. */
internal object SiteWindows {
    private class Page(val view: WebView, val profile: Profile?, var dialog: Dialog? = null)

    private const val VK_APP = "com.vkontakte.android"
    private val pages = HashMap<Int, Page>()
    private var last = 0
    private var channel: MethodChannel? = null

    fun connect(activity: Activity, messenger: BinaryMessenger) {
        channel = MethodChannel(messenger, "dev.soyjanks.walone/site").apply {
            setMethodCallHandler { call, result ->
                val page = call.argument<Int>("id")?.let(pages::get)
                when (call.method) {
                    "open" -> runCatching {
                        open(activity, call.argument("script")!!, call.argument("origins")!!, call.argument("visible")!!,
                            call.argument("desktop")!!, call.argument("profile"))
                    }.fold(result::success) { result.error("unavailable", it.message, null) }
                    "load" -> { page?.view?.loadUrl(call.argument("url")!!); result.success(null) }
                    "run" -> if (page == null) result.success(null)
                        else page.view.evaluateJavascript(call.argument("code")!!, result::success)
                    "hide" -> { page?.let(::hide); result.success(null) }
                    "close" -> { call.argument<Int>("id")?.let(::close); result.success(null) }
                    "clear" -> runCatching {
                        val profile = profile(call.argument("profile"))
                        pages.filterValues { it.profile?.name == profile?.name }.keys.toList().forEach(::close)
                        (profile?.webStorage ?: WebStorage.getInstance()).deleteAllData()
                        cookies(profile).removeAllCookies {
                            cookies(profile).flush()
                            result.success(null)
                        }
                    }.onFailure { result.error("unavailable", it.message, null) }
                    else -> result.notImplemented()
                }
            }
        }
    }

    /** Окно входа не переживает экран, на котором открыто. */
    fun closeAll() = pages.keys.toList().forEach(::closed)

    fun closeDialogs() = pages.filterValues { it.dialog != null }.keys.toList().forEach(::closed)

    /** Без имени страница остаётся в общем профиле: он есть и в старых WebView. */
    private fun profile(name: String?): Profile? {
        if (name == null) return null
        check(WebViewFeature.isFeatureSupported(WebViewFeature.MULTI_PROFILE)) { "outdated" }
        return ProfileStore.getInstance().getOrCreateProfile(name)
    }

    private fun cookies(profile: Profile?) = profile?.cookieManager ?: CookieManager.getInstance()

    @SuppressLint("SetJavaScriptEnabled")
    private fun open(
        activity: Activity, script: String, origins: List<String>, visible: Boolean,
        desktop: Boolean, profileName: String?,
    ): Int {
        // Скрипт должен начать раньше страницы, иначе он пропустит её запросы.
        check(WebViewFeature.isFeatureSupported(WebViewFeature.DOCUMENT_START_SCRIPT)) { "outdated" }
        val profile = profile(profileName)
        val id = ++last
        // Скрытая страница живёт вместе с музыкой, дольше экрана приложения.
        val view = WebView(if (visible) activity else activity.applicationContext)
        // Профиль задаётся до любого другого обращения к странице.
        if (profile != null) WebViewCompat.setProfile(view, profile.name)
        view.settings.apply {
            javaScriptEnabled = true
            domStorageEnabled = true
            allowFileAccess = false
            allowContentAccess = false
            // Обычная мобильная страница вместо версии для встроенных окон.
            userAgentString = userAgentString.replace("; wv", "").replace(Regex("Version/\\S+ "), "")
            if (desktop) {
                userAgentString = userAgentString.replace(Regex("\\(Linux;[^)]*\\)"), "(X11; Linux x86_64)")
                    .replace(" Mobile ", " ")
                useWideViewPort = true
            }
        }
        cookies(profile).setAcceptThirdPartyCookies(view, true)
        view.webViewClient = object : WebViewClient() {
            // Из других приложений открываем только VK и только по нажатию:
            // вход подтверждают там, а эта страница ждёт ответа.
            override fun shouldOverrideUrlLoading(view: WebView, request: WebResourceRequest): Boolean {
                if (request.url.scheme == "https") return false
                if (visible && request.hasGesture()) openVk(activity, request.url.toString())
                return true
            }

            override fun onPageStarted(view: WebView, url: String, favicon: Bitmap?) {
                if (!url.contains("spotify.com/") || !url.contains("/why-not-available")) return
                channel?.invokeMethod("blocked", id)
                // Страницу нельзя уничтожить внутри её собственного вызова.
                view.post { closed(id) }
            }

            override fun onRenderProcessGone(view: WebView, detail: RenderProcessGoneDetail): Boolean {
                closed(id)
                return true
            }
        }
        WebViewCompat.addDocumentStartJavaScript(view, script, origins.toSet())
        // Общий профиль не трогаем: в нём страницы VK.
        if (visible && profile != null) view.clearCache(true)
        val page = Page(view, profile)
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

    private fun openVk(activity: Activity, url: String) {
        val link = runCatching { Intent.parseUri(url, Intent.URI_INTENT_SCHEME) }.getOrNull() ?: return
        val data = link.data ?: return
        if (link.`package` != VK_APP || data.scheme != "https" || data.host != "qr.vk.ru") return
        // Из ссылки берём только адрес: остальное в ней задаёт сайт.
        try {
            activity.startActivity(Intent(Intent.ACTION_VIEW, data).setPackage(VK_APP))
        } catch (_: ActivityNotFoundException) {
            // Приложения нет: на странице остаётся вход по телефону.
        }
    }

    private fun hide(page: Page) {
        page.dialog?.dismiss()
        page.dialog = null
        cookies(page.profile).flush()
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
