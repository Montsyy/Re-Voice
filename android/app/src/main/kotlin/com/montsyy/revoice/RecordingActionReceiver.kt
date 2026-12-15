package com.montsyy.revoice

import android.app.PendingIntent
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent

class RecordingActionReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
        val action = when (intent.action) {
            ACTION_PAUSE -> RevoiceHost.ACTION_PAUSE
            ACTION_RESUME -> RevoiceHost.ACTION_RESUME
            ACTION_STOP -> RevoiceHost.ACTION_STOP
            else -> return
        }
        RevoiceHost.dispatch(context, action)
    }

    companion object {
        const val ACTION_PAUSE = "com.montsyy.revoice.action.PAUSE"
        const val ACTION_RESUME = "com.montsyy.revoice.action.RESUME"
        const val ACTION_STOP = "com.montsyy.revoice.action.STOP"

        fun pendingIntent(context: Context, action: String): PendingIntent {
            val intent = Intent(context, RecordingActionReceiver::class.java).setAction(action)
            return PendingIntent.getBroadcast(
                context,
                action.hashCode(),
                intent,
                PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT,
            )
        }

        fun launchIntent(context: Context, action: String = Intent.ACTION_MAIN): PendingIntent {
            val intent = Intent(context, MainActivity::class.java)
                .setAction(action)
                .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_SINGLE_TOP)
            return PendingIntent.getActivity(
                context,
                action.hashCode(),
                intent,
                PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT,
            )
        }
    }
}
