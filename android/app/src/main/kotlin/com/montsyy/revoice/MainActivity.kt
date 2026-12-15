package com.montsyy.revoice

import android.Manifest
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.os.Build
import android.os.Bundle
import androidx.core.content.edit
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

class MainActivity : FlutterActivity() {
    private var pendingMicResult: MethodChannel.Result? = null
    private var pendingNotificationResult: MethodChannel.Result? = null

    override fun provideFlutterEngine(context: Context): FlutterEngine = RevoiceHost.engine(context)

    override fun shouldDestroyEngineWithHost(): Boolean = false

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        RevoiceHost.attach(this)
        if (savedInstanceState == null) {
            handleLaunchIntent(intent)
        }
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        setIntent(intent)
        handleLaunchIntent(intent)
    }

    private fun handleLaunchIntent(intent: Intent?) {
        if (intent?.action == ACTION_RECORD) {
            intent.action = Intent.ACTION_MAIN
            RevoiceHost.dispatch(this, RevoiceHost.ACTION_RECORD)
        }
    }

    fun requestMicPermission(result: MethodChannel.Result) {
        if (RevoiceHost.hasPermission(this, Manifest.permission.RECORD_AUDIO)) {
            result.success(GRANTED)
            return
        }
        if (pendingMicResult != null || pendingNotificationResult != null) {
            result.error("busy", "Permintaan izin sedang berlangsung", null)
            return
        }
        pendingMicResult = result
        requestPermissions(arrayOf(Manifest.permission.RECORD_AUDIO), REQUEST_RECORD_AUDIO)
    }

    fun requestNotificationPermission(result: MethodChannel.Result) {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.TIRAMISU) {
            result.success(true)
            return
        }
        if (RevoiceHost.hasPermission(this, Manifest.permission.POST_NOTIFICATIONS)) {
            result.success(true)
            return
        }
        val prefs = getSharedPreferences(PREFS, MODE_PRIVATE)
        if (prefs.getBoolean(KEY_NOTIFICATION_ASKED, false) || pendingMicResult != null || pendingNotificationResult != null) {
            result.success(false)
            return
        }
        prefs.edit { putBoolean(KEY_NOTIFICATION_ASKED, true) }
        pendingNotificationResult = result
        requestPermissions(arrayOf(Manifest.permission.POST_NOTIFICATIONS), REQUEST_NOTIFICATIONS)
    }

    override fun onRequestPermissionsResult(requestCode: Int, permissions: Array<out String>, grantResults: IntArray) {
        super.onRequestPermissionsResult(requestCode, permissions, grantResults)
        val granted = grantResults.isNotEmpty() && grantResults[0] == PackageManager.PERMISSION_GRANTED
        when (requestCode) {
            REQUEST_RECORD_AUDIO -> {
                val result = pendingMicResult ?: return
                pendingMicResult = null
                val status = when {
                    granted -> GRANTED
                    grantResults.isEmpty() -> DENIED
                    shouldShowRequestPermissionRationale(Manifest.permission.RECORD_AUDIO) -> DENIED
                    else -> PERMANENTLY_DENIED
                }
                result.success(status)
            }
            REQUEST_NOTIFICATIONS -> {
                val result = pendingNotificationResult ?: return
                pendingNotificationResult = null
                result.success(granted)
            }
        }
    }

    override fun onDestroy() {
        pendingMicResult?.success(
            if (RevoiceHost.hasPermission(this, Manifest.permission.RECORD_AUDIO)) GRANTED else DENIED,
        )
        pendingMicResult = null
        pendingNotificationResult?.success(false)
        pendingNotificationResult = null
        RevoiceHost.detach(this)
        super.onDestroy()
    }

    companion object {
        const val ACTION_RECORD = "com.montsyy.revoice.action.RECORD"
        const val GRANTED = "granted"
        const val DENIED = "denied"
        const val PERMANENTLY_DENIED = "permanentlyDenied"
        private const val REQUEST_RECORD_AUDIO = 4107
        private const val REQUEST_NOTIFICATIONS = 4108
        private const val PREFS = "revoice_platform"
        private const val KEY_NOTIFICATION_ASKED = "notification_asked"
    }
}
