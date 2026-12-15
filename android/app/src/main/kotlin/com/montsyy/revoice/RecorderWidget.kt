package com.montsyy.revoice

import android.appwidget.AppWidgetManager
import android.appwidget.AppWidgetProvider
import android.content.ComponentName
import android.content.Context
import android.view.View
import android.widget.RemoteViews

class RecorderWidget : AppWidgetProvider() {
    override fun onUpdate(context: Context, appWidgetManager: AppWidgetManager, appWidgetIds: IntArray) {
        val views = render(context)
        appWidgetIds.forEach { appWidgetManager.updateAppWidget(it, views) }
    }

    companion object {
        fun refresh(context: Context) {
            try {
                val manager = AppWidgetManager.getInstance(context) ?: return
                val component = ComponentName(context, RecorderWidget::class.java)
                if (manager.getAppWidgetIds(component).isEmpty()) {
                    return
                }
                manager.updateAppWidget(component, render(context))
            } catch (error: Exception) {
                return
            }
        }

        private fun render(context: Context): RemoteViews {
            val service = RecordingService.instance
            val recording = service != null
            val paused = service?.paused == true
            val views = RemoteViews(context.packageName, R.layout.widget_recorder)
            views.setTextViewText(
                R.id.widget_status,
                when {
                    paused -> context.getString(R.string.widget_status_paused)
                    recording -> context.getString(R.string.widget_status_recording)
                    else -> context.getString(R.string.widget_status_idle)
                },
            )
            views.setOnClickPendingIntent(R.id.widget_root, RecordingActionReceiver.launchIntent(context))
            views.setViewVisibility(R.id.widget_record, if (recording) View.GONE else View.VISIBLE)
            views.setViewVisibility(R.id.widget_toggle, if (recording) View.VISIBLE else View.GONE)
            views.setViewVisibility(R.id.widget_stop, if (recording) View.VISIBLE else View.GONE)
            views.setOnClickPendingIntent(
                R.id.widget_record,
                RecordingActionReceiver.launchIntent(context, MainActivity.ACTION_RECORD),
            )
            views.setImageViewResource(R.id.widget_toggle, if (paused) R.drawable.ic_action_play else R.drawable.ic_action_pause)
            views.setContentDescription(R.id.widget_toggle, if (paused) "Lanjutkan rekaman" else "Jeda rekaman")
            views.setOnClickPendingIntent(
                R.id.widget_toggle,
                RecordingActionReceiver.pendingIntent(
                    context,
                    if (paused) RecordingActionReceiver.ACTION_RESUME else RecordingActionReceiver.ACTION_PAUSE,
                ),
            )
            views.setOnClickPendingIntent(
                R.id.widget_stop,
                RecordingActionReceiver.pendingIntent(context, RecordingActionReceiver.ACTION_STOP),
            )
            return views
        }
    }
}
