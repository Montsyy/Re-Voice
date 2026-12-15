package com.montsyy.revoice

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.Service
import android.content.Context
import android.content.Intent
import android.content.pm.ServiceInfo
import android.graphics.drawable.Icon
import android.os.Build
import android.os.IBinder
import android.os.PowerManager

class RecordingService : Service() {
    private var wakeLock: PowerManager.WakeLock? = null
    private var title = "Revoice"
    private var text = ""
    private var startedAt = 0L
    var paused = false
        private set

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onCreate() {
        super.onCreate()
        instance = this
    }

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        title = intent?.getStringExtra(EXTRA_TITLE) ?: "Revoice"
        text = intent?.getStringExtra(EXTRA_TEXT) ?: ""
        paused = false
        startedAt = System.currentTimeMillis()
        try {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
                startForeground(NOTIFICATION_ID, buildNotification(), ServiceInfo.FOREGROUND_SERVICE_TYPE_MICROPHONE)
            } else {
                startForeground(NOTIFICATION_ID, buildNotification())
            }
        } catch (error: Exception) {
            stopSelf()
            return START_NOT_STICKY
        }
        acquireWakeLock()
        RecorderWidget.refresh(this)
        return START_NOT_STICKY
    }

    fun applyState(isPaused: Boolean, elapsedMs: Long) {
        paused = isPaused
        startedAt = System.currentTimeMillis() - elapsedMs.coerceAtLeast(0)
        try {
            notificationManager().notify(NOTIFICATION_ID, buildNotification())
        } catch (error: Exception) {
            return
        } finally {
            RecorderWidget.refresh(this)
        }
    }

    override fun onDestroy() {
        instance = null
        releaseWakeLock()
        RecorderWidget.refresh(this)
        super.onDestroy()
    }

    private fun acquireWakeLock() {
        if (wakeLock?.isHeld == true) {
            return
        }
        val power = getSystemService(Context.POWER_SERVICE) as PowerManager
        wakeLock = power.newWakeLock(PowerManager.PARTIAL_WAKE_LOCK, "Revoice:Recording").apply {
            setReferenceCounted(false)
            acquire(WAKE_LOCK_TIMEOUT_MS)
        }
    }

    private fun releaseWakeLock() {
        wakeLock?.let {
            if (it.isHeld) {
                it.release()
            }
        }
        wakeLock = null
    }

    private fun notificationManager(): NotificationManager =
        getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager

    private fun buildNotification(): Notification {
        val manager = notificationManager()
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            val channel = NotificationChannel(CHANNEL_ID, "Perekaman", NotificationManager.IMPORTANCE_LOW)
            channel.description = "Notifikasi saat Revoice sedang merekam"
            channel.setShowBadge(false)
            manager.createNotificationChannel(channel)
        }
        val builder = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            Notification.Builder(this, CHANNEL_ID)
        } else {
            @Suppress("DEPRECATION")
            Notification.Builder(this)
        }
        val toggle = if (paused) {
            action(R.drawable.ic_action_play, "Lanjut", RecordingActionReceiver.ACTION_RESUME)
        } else {
            action(R.drawable.ic_action_pause, "Jeda", RecordingActionReceiver.ACTION_PAUSE)
        }
        builder
            .setContentTitle(if (paused) "Rekaman dijeda" else title)
            .setContentText(text)
            .setSmallIcon(R.drawable.ic_stat_mic)
            .setOngoing(true)
            .setOnlyAlertOnce(true)
            .setCategory(Notification.CATEGORY_SERVICE)
            .setVisibility(Notification.VISIBILITY_PUBLIC)
            .setContentIntent(RecordingActionReceiver.launchIntent(this))
            .addAction(toggle)
            .addAction(action(R.drawable.ic_action_stop, "Stop", RecordingActionReceiver.ACTION_STOP))
        if (paused) {
            builder.setShowWhen(false).setUsesChronometer(false)
        } else {
            builder.setShowWhen(true).setWhen(startedAt).setUsesChronometer(true)
        }
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
            builder.setForegroundServiceBehavior(Notification.FOREGROUND_SERVICE_IMMEDIATE)
        }
        return builder.build()
    }

    private fun action(icon: Int, label: String, action: String): Notification.Action =
        Notification.Action.Builder(
            Icon.createWithResource(this, icon),
            label,
            RecordingActionReceiver.pendingIntent(this, action),
        ).build()

    companion object {
        private const val CHANNEL_ID = "revoice_recording"
        private const val NOTIFICATION_ID = 7341
        private const val EXTRA_TITLE = "title"
        private const val EXTRA_TEXT = "text"
        private const val WAKE_LOCK_TIMEOUT_MS = 12L * 60 * 60 * 1000

        var instance: RecordingService? = null
            private set

        fun start(context: Context, title: String, text: String) {
            val intent = Intent(context, RecordingService::class.java)
                .putExtra(EXTRA_TITLE, title)
                .putExtra(EXTRA_TEXT, text)
            try {
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                    context.startForegroundService(intent)
                } else {
                    context.startService(intent)
                }
            } catch (error: Exception) {
                return
            }
        }

        fun update(context: Context, paused: Boolean, elapsedMs: Long) {
            instance?.applyState(paused, elapsedMs) ?: RecorderWidget.refresh(context)
        }

        fun stop(context: Context) {
            context.stopService(Intent(context, RecordingService::class.java))
            RecorderWidget.refresh(context)
        }
    }
}
