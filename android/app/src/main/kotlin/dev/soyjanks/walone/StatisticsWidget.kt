package dev.soyjanks.walone

import android.app.AlarmManager
import android.app.PendingIntent
import android.appwidget.AppWidgetManager
import android.appwidget.AppWidgetProvider
import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.graphics.Bitmap
import androidx.core.graphics.createBitmap
import android.graphics.Canvas
import android.graphics.Color
import android.graphics.Paint
import android.graphics.PorterDuff
import android.graphics.PorterDuffXfermode
import android.view.View
import android.widget.RemoteViews
import java.time.LocalDate
import java.time.ZoneId
import java.time.temporal.ChronoUnit
import org.json.JSONObject

class StatisticsWidget : AppWidgetProvider() {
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
        private const val REFRESH = "dev.soyjanks.walone.statistics.REFRESH"

        private fun refresh(context: Context) = PendingIntent.getBroadcast(
            context, 0, Intent(context, StatisticsWidget::class.java).setAction(REFRESH),
            PendingIntent.FLAG_IMMUTABLE)

        fun render(context: Context) {
            val manager = AppWidgetManager.getInstance(context)
            val ids = manager.getAppWidgetIds(ComponentName(context, StatisticsWidget::class.java))
            if (ids.isEmpty()) return
            val prefs = context.getSharedPreferences("widget", Context.MODE_PRIVATE)
            val data = prefs.getString("statistics", null)?.let { JSONObject(it) }
            val views = RemoteViews(context.packageName, R.layout.walone_statistics)
            views.setOnClickPendingIntent(R.id.stats_root, PendingIntent.getActivity(
                context, 0, Intent(context, MainActivity::class.java), PendingIntent.FLAG_IMMUTABLE))
            views.setViewVisibility(R.id.stats_hint, if (data == null) View.VISIBLE else View.GONE)
            views.setViewVisibility(R.id.stats_body, if (data == null) View.GONE else View.VISIBLE)
            val alarm = context.getSystemService(AlarmManager::class.java)
            if (data != null) {
                val today = LocalDate.now()
                val shift = ChronoUnit.DAYS.between(LocalDate.parse(data.getString("day")), today).toInt()
                val cells = data.getString("cells")
                val goal = data.getInt("goal")
                val minutes = if (shift == 0) data.getInt("minutes") else 0
                val streak = if (shift == 0 || (shift == 1 && cells.endsWith("2"))) data.getInt("streak") else 0
                views.setTextViewText(R.id.stats_metric, context.getString(
                    if (data.getBoolean("focus")) R.string.widget_focus else R.string.stats_listening))
                views.setTextViewText(R.id.stats_minutes, context.getString(R.string.stats_minutes, minutes, goal))
                views.setProgressBar(R.id.stats_bar, goal, minOf(minutes, goal), false)
                views.setTextViewText(R.id.stats_streak, context.getString(R.string.stats_streak, streak))
                views.setImageViewBitmap(R.id.stats_calendar, calendar(today, cells, shift))
                val midnight = today.plusDays(1).atStartOfDay(ZoneId.systemDefault()).toInstant()
                alarm.set(AlarmManager.RTC, midnight.toEpochMilli(), refresh(context))
            } else {
                alarm.cancel(refresh(context))
            }
            manager.updateAppWidget(ids, views)
        }

        // A single bitmap keeps the RemoteViews payload independent of screen density.
        // Only alpha matters: the layout tints it with the theme's text colour.
        private fun calendar(today: LocalDate, cells: String, shift: Int): Bitmap {
            val image = createBitmap(420, 288)
            val canvas = Canvas(image)
            val paint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
                textAlign = Paint.Align.CENTER
                textSize = 31f
                isFakeBoldText = true
            }
            for (i in 0..27) {
                val x = (i % 7) * 60f
                val y = (i / 7) * 72f
                val level = cells.getOrNull(i + shift)
                paint.color = when (level) {
                    '2' -> 0xE0FFFFFF.toInt()
                    '1' -> 0x48FFFFFF
                    else -> 0x14FFFFFF
                }
                canvas.drawRoundRect(x + 4, y + 5, x + 56, y + 67, 12f, 12f, paint)
                paint.color = Color.WHITE
                // Digits are cut out of a full key.
                if (level == '2') paint.xfermode = PorterDuffXfermode(PorterDuff.Mode.CLEAR)
                val day = today.minusDays(27L - i).dayOfMonth
                canvas.drawText(day.toString(), x + 30, y + 36 - (paint.ascent() + paint.descent()) / 2, paint)
                paint.xfermode = null
                if (i == 27) {
                    paint.style = Paint.Style.STROKE
                    paint.strokeWidth = 3f
                    paint.color = Color.WHITE
                    canvas.drawRoundRect(x + 4, y + 5, x + 56, y + 67, 12f, 12f, paint)
                }
            }
            return image
        }
    }
}
