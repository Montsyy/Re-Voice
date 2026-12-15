package com.montsyy.revoice

import android.Manifest
import android.content.Intent
import android.content.pm.PackageManager
import android.net.Uri
import android.provider.Settings
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel

class MainActivity : FlutterActivity() {
    private var pendingPermissionResult: MethodChannel.Result? = null

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, CHANNEL).setMethodCallHandler(::handle)
    }

    private fun handle(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "micPermissionStatus" -> result.success(if (hasMicPermission()) GRANTED else DENIED)
            "requestMicPermission" -> requestMicPermission(result)
            "openAppSettings" -> result.success(openAppSettings())
            "startRecordingService" -> {
                RecordingService.start(
                    this,
                    call.argument<String>("title") ?: "Re-Voice",
                    call.argument<String>("text") ?: "",
                )
                result.success(true)
            }
            "stopRecordingService" -> {
                RecordingService.stop(this)
                result.success(true)
            }
            else -> result.notImplemented()
        }
    }

    private fun hasMicPermission(): Boolean =
        checkSelfPermission(Manifest.permission.RECORD_AUDIO) == PackageManager.PERMISSION_GRANTED

    private fun requestMicPermission(result: MethodChannel.Result) {
        if (hasMicPermission()) {
            result.success(GRANTED)
            return
        }
        if (pendingPermissionResult != null) {
            result.error("busy", "Permintaan izin mikrofon sedang berlangsung", null)
            return
        }
        pendingPermissionResult = result
        requestPermissions(arrayOf(Manifest.permission.RECORD_AUDIO), REQUEST_RECORD_AUDIO)
    }

    override fun onRequestPermissionsResult(requestCode: Int, permissions: Array<out String>, grantResults: IntArray) {
        super.onRequestPermissionsResult(requestCode, permissions, grantResults)
        if (requestCode != REQUEST_RECORD_AUDIO) {
            return
        }
        val result = pendingPermissionResult ?: return
        pendingPermissionResult = null
        val granted = grantResults.isNotEmpty() && grantResults[0] == PackageManager.PERMISSION_GRANTED
        val status = when {
            granted -> GRANTED
            grantResults.isEmpty() -> DENIED
            shouldShowRequestPermissionRationale(Manifest.permission.RECORD_AUDIO) -> DENIED
            else -> PERMANENTLY_DENIED
        }
        result.success(status)
    }

    private fun openAppSettings(): Boolean = try {
        startActivity(
            Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS, Uri.fromParts("package", packageName, null))
                .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK),
        )
        true
    } catch (error: Exception) {
        false
    }

    override fun onDestroy() {
        if (isFinishing) {
            RecordingService.stop(this)
        }
        super.onDestroy()
    }

    companion object {
        private const val CHANNEL = "re_voice/platform"
        private const val REQUEST_RECORD_AUDIO = 4107
        private const val GRANTED = "granted"
        private const val DENIED = "denied"
        private const val PERMANENTLY_DENIED = "permanentlyDenied"
    }
}
