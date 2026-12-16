package dev.soyjanks.walone

import android.app.AlarmManager
import android.app.PendingIntent
import android.appwidget.AppWidgetManager
import android.appwidget.AppWidgetProvider
import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.os.SystemClock
import android.view.View
import android.widget.RemoteViews
import java.time.LocalDate
import java.time.ZoneId
import org.json.JSONObject

class FocusWidget : AppWidgetProvider() {
    override fun onUpdate(context: Context, manager: AppWidgetManager, ids: IntArray) {
        render(context)
    }

    override fun onReceive(context: Context, intent: Intent) {
        when (intent.action) {
            REFRESH, Intent.ACTION_TIME_CHANGED, Intent.ACTION_TIMEZONE_CHANGED -> render(context)
            else -> super.onReceive(context, intent)
        }
    }

    override fun onDisabled(context: Context) {
        context.getSystemService(AlarmManager::class.java).cancel(refresh(context))
    }

    companion object {
        private const val REFRESH = "dev.soyjanks.walone.focus.REFRESH"

        private fun refresh(context: Context) = PendingIntent.getBroadcast(
            context, 0, Intent(context, FocusWidget::class.java).setAction(REFRESH),
            PendingIntent.FLAG_IMMUTABLE)

        fun render(context: Context) {
            val manager = AppWidgetManager.getInstance(context)
            val ids = manager.getAppWidgetIds(ComponentName(context, FocusWidget::class.java))
            if (ids.isEmpty()) return
            val prefs = context.getSharedPreferences("widget", Context.MODE_PRIVATE)
            val data = JSONObject(prefs.getString("focus", "{}") ?: "{}")
            val views = RemoteViews(context.packageName, R.layout.walone_focus)
            views.setOnClickPendingIntent(R.id.focus_root, PendingIntent.getActivity(
                context, 0, Intent(context, MainActivity::class.java), PendingIntent.FLAG_IMMUTABLE))
            val today = LocalDate.now()
            val minutes = if (data.optString("day") == today.toString()) data.optInt("minutes") else 0
            val goal = data.optInt("goal", 60)
            views.setTextViewText(R.id.focus_minutes, context.getString(R.string.stats_minutes, minutes, goal))
            views.setProgressBar(R.id.focus_bar, goal, minOf(minutes, goal), false)
            views.setTextViewText(R.id.focus_left, if (minutes >= goal) context.getString(R.string.focus_reached)
                else context.getString(R.string.focus_left, goal - minutes))

            val now = System.currentTimeMillis()
            var anchor = data.optLong("anchor")
            var phase = data.optInt("phase")
            val limit = data.optInt("repeats", 2) * 2
            while (anchor in 1..now) {
                phase++
                val duration = if (phase % 2 == 0) data.optInt("work", 25) else data.optInt("rest", 5)
                anchor = if (phase >= limit) 0L else anchor + duration * 60000L
            }
            val running = anchor > 0
            val finished = phase >= limit
            val seconds = if (finished) 0 else data.optInt("seconds", 1500)
            views.setTextViewText(R.id.focus_phase, context.getString(when {
                finished -> R.string.focus_finished
                phase % 2 == 1 -> R.string.widget_break
                else -> R.string.widget_focus
            }))
            views.setViewVisibility(R.id.focus_clock, if (running) View.VISIBLE else View.GONE)
            views.setViewVisibility(R.id.focus_time, if (running) View.GONE else View.VISIBLE)
            views.setChronometerCountDown(R.id.focus_clock, true)
            views.setChronometer(R.id.focus_clock, SystemClock.elapsedRealtime() + (anchor - now), null, running)
            views.setTextViewText(R.id.focus_time, "%02d:%02d".format(seconds / 60, seconds % 60))
            views.setImageViewResource(R.id.focus_toggle,
                if (running) android.R.drawable.ic_media_pause else android.R.drawable.ic_media_play)
            views.setContentDescription(R.id.focus_toggle, context.getString(
                if (running) R.string.widget_pause else R.string.widget_start))
            fun button(id: Int, action: String) {
                views.setOnClickPendingIntent(id, WaloneWidget.actionIntent(context, "pomodoro.$action"))
            }
            button(R.id.focus_reset, "reset")
            button(R.id.focus_toggle, if (running) "pause" else "start")
            button(R.id.focus_skip, "skip")
            views.setViewVisibility(R.id.focus_skip, if (finished) View.INVISIBLE else View.VISIBLE)
            manager.updateAppWidget(ids, views)
            val midnight = today.plusDays(1).atStartOfDay(ZoneId.systemDefault()).toInstant().toEpochMilli()
            context.getSystemService(AlarmManager::class.java).set(
                AlarmManager.RTC, if (running) minOf(anchor, midnight) else midnight, refresh(context))
        }
    }
}
