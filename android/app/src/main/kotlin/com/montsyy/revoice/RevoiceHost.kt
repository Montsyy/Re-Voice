package com.montsyy.revoice

import android.Manifest
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.net.Uri
import android.provider.Settings
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.embedding.engine.FlutterEngineCache
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel

object RevoiceHost {
    const val ACTION_RECORD = "record"
    const val ACTION_PAUSE = "pause"
    const val ACTION_RESUME = "resume"
    const val ACTION_STOP = "stop"

    private const val ENGINE_ID = "revoice_main"
    private const val CHANNEL = "revoice/platform"

    private var appContext: Context? = null
    private var channel: MethodChannel? = null
    private var activity: MainActivity? = null
    private var dartReady = false
    private var pendingAction: String? = null

    fun engine(context: Context): FlutterEngine {
        val cache = FlutterEngineCache.getInstance()
        cache.get(ENGINE_ID)?.let { return it }
        val app = context.applicationContext
        appContext = app
        val engine = FlutterEngine(app)
        dartReady = false
        channel = MethodChannel(engine.dartExecutor.binaryMessenger, CHANNEL).also {
            it.setMethodCallHandler(::handle)
        }
        AudioRouting.watch(app) {
            if (dartReady) {
                channel?.invokeMethod("audioDevicesChanged", null)
            }
        }
        cache.put(ENGINE_ID, engine)
        return engine
    }

    fun attach(host: MainActivity) {
        activity = host
    }

    fun detach(host: MainActivity) {
        if (activity === host) {
            activity = null
        }
    }

    fun dispatch(context: Context, action: String) {
        val target = channel
        when {
            target != null && dartReady -> target.invokeMethod("remoteAction", action)
            target == null && action != ACTION_RECORD -> RecordingService.stop(context)
            else -> pendingAction = action
        }
    }

    private fun handle(call: MethodCall, result: MethodChannel.Result) {
        val context = appContext ?: run {
            result.error("unavailable", "Konteks aplikasi belum siap", null)
            return
        }
        when (call.method) {
            "micPermissionStatus" -> result.success(
                if (hasPermission(context, Manifest.permission.RECORD_AUDIO)) MainActivity.GRANTED else MainActivity.DENIED,
            )
            "requestMicPermission" -> {
                val host = activity
                if (host == null) {
                    result.success(
                        if (hasPermission(context, Manifest.permission.RECORD_AUDIO)) MainActivity.GRANTED else MainActivity.DENIED,
                    )
                } else {
                    host.requestMicPermission(result)
                }
            }
            "requestNotificationPermission" -> {
                val host = activity
                if (host == null) {
                    result.success(false)
                } else {
                    host.requestNotificationPermission(result)
                }
            }
            "openAppSettings" -> result.success(openAppSettings(context))
            "startRecordingService" -> {
                RecordingService.start(
                    context,
                    call.argument<String>("title") ?: "Revoice",
                    call.argument<String>("text") ?: "",
                )
                result.success(true)
            }
            "updateRecordingService" -> {
                RecordingService.update(
                    context,
                    call.argument<Boolean>("paused") ?: false,
                    (call.argument<Number>("elapsedMs") ?: 0).toLong(),
                )
                result.success(true)
            }
            "stopRecordingService" -> {
                RecordingService.stop(context)
                result.success(true)
            }
            "listAudioInputs" -> result.success(
                try {
                    AudioRouting.listInputs(context)
                } catch (error: Exception) {
                    emptyList<Map<String, Any>>()
                },
            )
            "hasHeadphoneOutput" -> result.success(
                try {
                    AudioRouting.hasHeadphoneOutput(context)
                } catch (error: Exception) {
                    false
                },
            )
            "prepareAudioInput" -> result.success(
                AudioRouting.prepareInput(context, (call.argument<Number>("id") ?: 0).toInt()),
            )
            "releaseAudioInput" -> {
                AudioRouting.release(context)
                result.success(true)
            }
            "takePendingAction" -> {
                dartReady = true
                val action = pendingAction
                pendingAction = null
                result.success(action)
            }
            else -> result.notImplemented()
        }
    }

    fun hasPermission(context: Context, permission: String): Boolean =
        context.checkSelfPermission(permission) == PackageManager.PERMISSION_GRANTED

    private fun openAppSettings(context: Context): Boolean = try {
        context.startActivity(
            Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS, Uri.fromParts("package", context.packageName, null))
                .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK),
        )
        true
    } catch (error: Exception) {
        false
    }
}
