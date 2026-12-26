package dev.soyjanks.walone

import android.app.Activity
import android.app.AlarmManager
import android.app.PendingIntent
import android.appwidget.AppWidgetManager
import android.appwidget.AppWidgetProvider
import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.graphics.Canvas
import android.graphics.Paint
import android.graphics.PorterDuff
import android.graphics.PorterDuffXfermode
import android.graphics.Rect
import android.os.Bundle
import android.os.SystemClock
import android.view.View
import android.widget.RemoteViews
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel
import androidx.core.content.edit
import androidx.core.graphics.createBitmap
import org.json.JSONObject

class WaloneWidget : AppWidgetProvider() {
    override fun onUpdate(context: Context, manager: AppWidgetManager, ids: IntArray) {
        render(context)
    }

    override fun onReceive(context: Context, intent: Intent) {
        if (intent.action == REFRESH) render(context) else super.onReceive(context, intent)
    }

    companion object {
        private const val REFRESH = "dev.soyjanks.walone.widget.REFRESH"
        private const val FLAGS = PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT
        private var channel: MethodChannel? = null
        private var pending: String? = null

        fun connect(context: Context, messenger: BinaryMessenger) {
            val bridge = MethodChannel(messenger, "dev.soyjanks.walone/widgets")
            bridge.setMethodCallHandler { call, result ->
                val prefs = context.getSharedPreferences("widget", Context.MODE_PRIVATE)
                when (call.method) {
                    "focus" -> {
                        val focus = JSONObject(call.arguments as Map<*, *>)
                        prefs.edit { putString("focus", focus.toString()) }
                        FocusWidget.render(context)
                        result.success(null)
                    }
                    "statistics" -> {
                        val stats = JSONObject(call.arguments as Map<*, *>)
                        prefs.edit { putString("statistics", stats.toString()) }
                        StatisticsWidget.render(context)
                        result.success(null)
                    }
                    "favorites" -> {
                        val items = JSONObject(call.arguments as Map<*, *>).getJSONArray("items")
                        prefs.edit { putString("favorites", items.toString()) }
                        FavoritesWidget.render(context)
                        result.success(null)
                    }
                    "publish" -> {
                        val state = JSONObject(call.arguments as Map<*, *>)
                        prefs.edit { putString("state", state.toString()) }
                        channel = bridge
                        TimerControls.update(context, TimerSnapshot(state))
                        render(context)
                        result.success(null)
                        val action = pending
                        pending = null
                        if (action != null) bridge.invokeMethod("command", action)
                    }
                    "clear" -> {
                        channel = null
                        pending = null
                        prefs.edit { clear() }
                        FocusWidget.render(context)
                        StatisticsWidget.render(context)
                        FavoritesWidget.render(context)
                        TimerControls.update(context, null)
                        render(context)
                        result.success(null)
                    }
                    "snapshot" -> result.success(mapOf(
                        "saved" to prefs.contains("state"),
                        "focus" to prefs.contains("focus"),
                        "focusRunning" to (JSONObject(prefs.getString("focus", "{}") ?: "{}").optLong("anchor") > 0),
                        "statistics" to prefs.contains("statistics"),
                        "favorites" to (prefs.getString("favorites", "[]") != "[]")
                    ))
                    else -> result.notImplemented()
                }
            }
        }

        fun actionIntent(context: Context, command: String): PendingIntent =
            PendingIntent.getActivity(context, 0,
                Intent(context, WidgetActionActivity::class.java).setAction(command), FLAGS)

        fun sendIfReady(command: String): Boolean {
            val bridge = channel ?: return false
            bridge.invokeMethod("command", command)
            return true
        }

        fun dispatch(context: Context, command: String) {
            if (!sendIfReady(command)) {
                pending = command
                context.startActivity(Intent(context, MainActivity::class.java)
                    .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_SINGLE_TOP))
            }
        }

        // Небольшой размер: RemoteViews целиком проходит через Binder.
        private fun cover(path: String): Bitmap? {
            val source = (if (path.isEmpty()) null else BitmapFactory.decodeFile(path)) ?: return null
            val side = minOf(source.width, source.height)
            val image = createBitmap(144, 144)
            val canvas = Canvas(image)
            val paint = Paint(Paint.ANTI_ALIAS_FLAG or Paint.FILTER_BITMAP_FLAG)
            canvas.drawRoundRect(0f, 0f, 144f, 144f, 26f, 26f, paint)
            paint.xfermode = PorterDuffXfermode(PorterDuff.Mode.SRC_IN)
            val left = (source.width - side) / 2
            val top = (source.height - side) / 2
            canvas.drawBitmap(source, Rect(left, top, left + side, top + side), Rect(0, 0, 144, 144), paint)
            return image
        }

        private fun render(context: Context) {
            val manager = AppWidgetManager.getInstance(context)
            val ids = manager.getAppWidgetIds(ComponentName(context, WaloneWidget::class.java))
            if (ids.isEmpty()) return
            val prefs = context.getSharedPreferences("widget", Context.MODE_PRIVATE)
            val s = JSONObject(prefs.getString("state", "{}") ?: "{}")
            val timer = TimerSnapshot(s)
            val playing = s.optBoolean("playing")
            val anchor = timer.anchor
            val delta = anchor - System.currentTimeMillis()
            val ticking = timer.running && !timer.expired
            val views = RemoteViews(context.packageName, R.layout.walone_widget)
            fun button(id: Int, action: String) {
                views.setOnClickPendingIntent(id, actionIntent(context, action))
            }
            fun show(id: Int, visible: Boolean) =
                views.setViewVisibility(id, if (visible) View.VISIBLE else View.GONE)
            views.setOnClickPendingIntent(R.id.widget_root, PendingIntent.getActivity(
                context, 0, Intent(context, MainActivity::class.java), FLAGS))
            views.setTextViewText(R.id.widget_title, s.optString("title", "Walone"))
            views.setTextViewText(R.id.widget_artist, s.optString("artist"))
            show(R.id.widget_artist, s.optString("artist").isNotBlank())
            val cover = cover(s.optString("cover"))
            show(R.id.widget_cover, cover != null)
            if (cover != null) views.setImageViewBitmap(R.id.widget_cover, cover)
            views.setTextViewText(R.id.widget_mode, context.getString(timer.title))
            show(R.id.widget_clock, ticking)
            show(R.id.widget_time, !ticking)
            views.setChronometerCountDown(R.id.widget_clock, !timer.watch)
            views.setChronometer(R.id.widget_clock, SystemClock.elapsedRealtime() + delta, null, ticking)
            views.setTextViewText(R.id.widget_time, timer.clock)
            show(R.id.widget_previous, s.optBoolean("skip"))
            show(R.id.widget_next, s.optBoolean("skip"))
            views.setImageViewResource(R.id.widget_play,
                if (playing) R.drawable.widget_pause else R.drawable.widget_play)
            views.setContentDescription(R.id.widget_play, context.getString(
                if (playing) R.string.widget_pause else R.string.widget_play))
            button(R.id.widget_play, if (playing) "pause" else "play")
            button(R.id.widget_previous, "previous")
            button(R.id.widget_next, "next")
            button(R.id.widget_timer, timer.action)
            views.setTextViewText(R.id.widget_timer, context.getString(timer.actionTitle))
            show(R.id.widget_reset, !timer.sleep && timer.active)
            button(R.id.widget_reset, "${timer.mode}.reset")
            manager.updateAppWidget(ids, views)
            val alarm = context.getSystemService(AlarmManager::class.java)
            val refresh = PendingIntent.getBroadcast(context, 0,
                Intent(context, WaloneWidget::class.java).setAction(REFRESH), FLAGS)
            if (ticking && !timer.watch) alarm.set(AlarmManager.RTC, anchor, refresh) else alarm.cancel(refresh)
        }
    }
}

// Отдельная закрытая Activity не принимает команды из внешних ссылок.
class WidgetActionActivity : Activity() {
    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        if (savedInstanceState == null) intent.action?.let { WaloneWidget.dispatch(this, it) }
        finish()
    }
}
