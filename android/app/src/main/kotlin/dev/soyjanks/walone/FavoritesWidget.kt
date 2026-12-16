package dev.soyjanks.walone

import android.app.PendingIntent
import android.appwidget.AppWidgetManager
import android.appwidget.AppWidgetProvider
import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.view.View
import android.widget.RemoteViews
import org.json.JSONArray

class FavoritesWidget : AppWidgetProvider() {
    override fun onUpdate(context: Context, manager: AppWidgetManager, ids: IntArray) {
        render(context)
    }

    companion object {
        fun render(context: Context) {
            val manager = AppWidgetManager.getInstance(context)
            val ids = manager.getAppWidgetIds(ComponentName(context, FavoritesWidget::class.java))
            if (ids.isEmpty()) return
            val prefs = context.getSharedPreferences("widget", Context.MODE_PRIVATE)
            val items = JSONArray(prefs.getString("favorites", "[]") ?: "[]")
            val views = RemoteViews(context.packageName, R.layout.walone_favorites)
            views.setOnClickPendingIntent(R.id.favorites_root, PendingIntent.getActivity(
                context, 0, Intent(context, MainActivity::class.java), PendingIntent.FLAG_IMMUTABLE))
            views.setViewVisibility(R.id.favorites_hint, if (items.length() == 0) View.VISIBLE else View.GONE)
            val buttons = intArrayOf(R.id.favorite_one, R.id.favorite_two, R.id.favorite_three, R.id.favorite_four)
            buttons.forEachIndexed { index, id ->
                val item = items.optJSONObject(index)
                views.setViewVisibility(id, if (item == null) View.GONE else View.VISIBLE)
                if (item != null) {
                    val key = item.getString("key")
                    val icon = if (key.startsWith("playlist:")) "♫" else "≋"
                    views.setTextViewText(id, "$icon  ${item.getString("name")}")
                    views.setOnClickPendingIntent(id, WaloneWidget.actionIntent(context, "favorite:$key"))
                }
            }
            manager.updateAppWidget(ids, views)
        }
    }
}
