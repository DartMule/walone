package dev.soyjanks.walone

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.graphics.drawable.Icon
import android.os.Build
import android.service.quicksettings.Tile
import android.service.quicksettings.TileService
import androidx.core.service.quicksettings.PendingIntentActivityWrapper
import androidx.core.service.quicksettings.TileServiceCompat
import androidx.core.content.edit
import org.json.JSONObject

// Одна модель для виджета, шторки и быстрых настроек. Отсчёт ведёт Android.
internal data class TimerSnapshot(
    val mode: String,
    val running: Boolean,
    val active: Boolean,
    val rest: Boolean,
    val anchor: Long,
    val seconds: Int,
) {
    constructor(state: JSONObject) : this(
        state.optString("mode", "pomodoro"), state.optBoolean("running"),
        state.optBoolean("active"), state.optBoolean("rest"),
        state.optLong("anchor"), state.optInt("seconds", 1500),
    )

    val watch get() = mode == "stopwatch"
    val sleep get() = mode == "sleep"
    val expired get() = running && !watch && anchor <= System.currentTimeMillis()
    val clock get() = "%02d:%02d".format(seconds / 60, seconds % 60)
    val title get() = when {
        sleep -> R.string.widget_sleep
        watch -> R.string.widget_watch
        rest -> R.string.widget_break
        else -> R.string.widget_focus
    }
    val action get() = when {
        sleep -> "sleep.cancel"
        running -> "$mode.pause"
        else -> "$mode.start"
    }
    val actionTitle get() = when {
        sleep -> R.string.widget_stop
        running -> R.string.widget_pause
        else -> R.string.widget_start
    }
}

internal object TimerControls {
    private const val CHANNEL = "dev.soyjanks.walone.timer"
    private const val ID = 4874
    private var last: TimerSnapshot? = null

    fun enabled(context: Context) =
        context.getSharedPreferences("controls", Context.MODE_PRIVATE).getBoolean("notify", false)

    fun allowed(context: Context): Boolean {
        val manager = context.getSystemService(NotificationManager::class.java)
        return manager.areNotificationsEnabled() &&
            manager.getNotificationChannel(CHANNEL)?.importance != NotificationManager.IMPORTANCE_NONE
    }

    fun enable(context: Context, enabled: Boolean) {
        context.getSharedPreferences("controls", Context.MODE_PRIVATE)
            .edit { putBoolean("notify", enabled) }
        update(context, last, force = true)
    }

    fun refresh(context: Context) {
        if (enabled(context)) update(context, last, force = true)
    }

    fun update(context: Context, timer: TimerSnapshot?, force: Boolean = false) {
        if (!force && timer == last && timer != null) return
        last = timer
        TileService.requestListeningState(context, ComponentName(context, TimerTile::class.java))
        val manager = context.getSystemService(NotificationManager::class.java)
        if (timer == null || !timer.active || timer.expired || !enabled(context) || !allowed(context)) {
            manager.cancel(ID)
            return
        }
        manager.createNotificationChannel(NotificationChannel(
            CHANNEL, context.getString(R.string.timer_channel), NotificationManager.IMPORTANCE_LOW))
        val builder = Notification.Builder(context, CHANNEL)
            .setSmallIcon(R.drawable.ic_timer)
            .setContentTitle(context.getString(timer.title))
            .setCategory(if (Build.VERSION.SDK_INT >= 31) Notification.CATEGORY_STOPWATCH
                else Notification.CATEGORY_STATUS)
            .setOnlyAlertOnce(true)
            .setOngoing(timer.running)
            .setContentIntent(PendingIntent.getActivity(context, ID,
                Intent(context, MainActivity::class.java), PendingIntent.FLAG_IMMUTABLE))
        if (timer.running) {
            builder.setWhen(timer.anchor).setUsesChronometer(true).setChronometerCountDown(!timer.watch)
            if (!timer.watch) builder.setTimeoutAfter((timer.anchor - System.currentTimeMillis()).coerceAtLeast(1))
        } else {
            builder.setShowWhen(false).setContentText(timer.clock)
        }
        fun action(command: String, label: Int) {
            val icon = Icon.createWithResource(context, R.drawable.ic_timer)
            builder.addAction(Notification.Action.Builder(icon, context.getString(label),
                WaloneWidget.actionIntent(context, command)).build())
        }
        action(timer.action, timer.actionTitle)
        if (!timer.sleep) action("${timer.mode}.reset", R.string.widget_stop)
        try {
            manager.notify(ID, builder.build())
        } catch (_: SecurityException) {
            // Разрешение могло измениться между проверкой и публикацией.
        }
    }

    fun current(): TimerSnapshot = last ?: TimerSnapshot(JSONObject())
}

class TimerTile : TileService() {
    override fun onStartListening() {
        super.onStartListening()
        val tile = qsTile ?: return
        val timer = TimerControls.current()
        tile.state = if (timer.running && !timer.expired) Tile.STATE_ACTIVE else Tile.STATE_INACTIVE
        tile.label = getString(R.string.timer_tile)
        tile.subtitle = getString(timer.title) + " · " + getString(timer.actionTitle)
        tile.updateTile()
    }

    override fun onClick() {
        super.onClick()
        val command = TimerControls.current().action
        if (WaloneWidget.sendIfReady(command)) return
        val intent = Intent(this, WidgetActionActivity::class.java).setAction(command)
        TileServiceCompat.startActivityAndCollapse(this, PendingIntentActivityWrapper(
            this, 0, intent, PendingIntent.FLAG_UPDATE_CURRENT, false))
    }
}
