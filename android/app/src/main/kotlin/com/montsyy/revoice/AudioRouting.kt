package com.montsyy.revoice

import android.content.Context
import android.media.AudioDeviceCallback
import android.media.AudioDeviceInfo
import android.media.AudioManager
import android.os.Build
import android.os.Handler
import android.os.Looper

object AudioRouting {
    private var callback: AudioDeviceCallback? = null
    private var scoActive = false
    private var communicationDeviceSet = false

    private fun manager(context: Context): AudioManager =
        context.getSystemService(Context.AUDIO_SERVICE) as AudioManager

    private fun inputKind(type: Int): String? = when (type) {
        AudioDeviceInfo.TYPE_BUILTIN_MIC -> "builtIn"
        AudioDeviceInfo.TYPE_WIRED_HEADSET -> "wired"
        AudioDeviceInfo.TYPE_USB_DEVICE, AudioDeviceInfo.TYPE_USB_ACCESSORY -> "usb"
        AudioDeviceInfo.TYPE_BLUETOOTH_SCO -> "bluetooth"
        else -> when {
            Build.VERSION.SDK_INT >= Build.VERSION_CODES.O && type == AudioDeviceInfo.TYPE_USB_HEADSET -> "usb"
            Build.VERSION.SDK_INT >= Build.VERSION_CODES.S && type == AudioDeviceInfo.TYPE_BLE_HEADSET -> "bluetooth"
            else -> null
        }
    }

    private fun kindLabel(kind: String): String = when (kind) {
        "builtIn" -> "Mikrofon internal"
        "wired" -> "Headset kabel"
        "usb" -> "Mikrofon USB"
        "bluetooth" -> "Bluetooth"
        else -> "Mikrofon"
    }

    fun listInputs(context: Context): List<Map<String, Any>> {
        if (Build.VERSION.SDK_INT < 27) {
            return emptyList()
        }
        val devices = manager(context).getDevices(AudioManager.GET_DEVICES_INPUTS)
        val counts = mutableMapOf<String, Int>()
        val result = mutableListOf<Map<String, Any>>()
        for (device in devices) {
            val kind = inputKind(device.type) ?: continue
            val index = (counts[kind] ?: 0) + 1
            counts[kind] = index
            val product = device.productName?.toString()?.trim().orEmpty()
            val base = kindLabel(kind)
            val name = when {
                kind == "builtIn" -> if (index > 1) "$base $index" else base
                product.isNotEmpty() && !product.equals(Build.MODEL, ignoreCase = true) -> "$base: $product"
                index > 1 -> "$base $index"
                else -> base
            }
            result.add(mapOf("id" to device.id, "kind" to kind, "name" to name))
        }
        return result
    }

    fun hasHeadphoneOutput(context: Context): Boolean {
        val devices = manager(context).getDevices(AudioManager.GET_DEVICES_OUTPUTS)
        return devices.any { device ->
            when (device.type) {
                AudioDeviceInfo.TYPE_WIRED_HEADSET,
                AudioDeviceInfo.TYPE_WIRED_HEADPHONES,
                AudioDeviceInfo.TYPE_BLUETOOTH_A2DP,
                AudioDeviceInfo.TYPE_BLUETOOTH_SCO,
                AudioDeviceInfo.TYPE_USB_DEVICE,
                AudioDeviceInfo.TYPE_USB_ACCESSORY -> true
                else -> when {
                    Build.VERSION.SDK_INT >= Build.VERSION_CODES.O && device.type == AudioDeviceInfo.TYPE_USB_HEADSET -> true
                    Build.VERSION.SDK_INT >= Build.VERSION_CODES.P && device.type == AudioDeviceInfo.TYPE_HEARING_AID -> true
                    Build.VERSION.SDK_INT >= Build.VERSION_CODES.S && device.type == AudioDeviceInfo.TYPE_BLE_HEADSET -> true
                    else -> false
                }
            }
        }
    }

    fun prepareInput(context: Context, id: Int): Boolean {
        val audio = manager(context)
        val device = audio.getDevices(AudioManager.GET_DEVICES_INPUTS).firstOrNull { it.id == id } ?: return false
        if (inputKind(device.type) != "bluetooth") {
            release(context)
            return true
        }
        return try {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
                val target = audio.availableCommunicationDevices.firstOrNull { candidate ->
                    candidate.type == AudioDeviceInfo.TYPE_BLUETOOTH_SCO ||
                        candidate.type == AudioDeviceInfo.TYPE_BLE_HEADSET
                }
                communicationDeviceSet = target != null && audio.setCommunicationDevice(target)
                communicationDeviceSet
            } else {
                @Suppress("DEPRECATION")
                audio.startBluetoothSco()
                @Suppress("DEPRECATION")
                audio.isBluetoothScoOn = true
                scoActive = true
                true
            }
        } catch (error: Exception) {
            false
        }
    }

    fun release(context: Context) {
        val audio = manager(context)
        try {
            if (communicationDeviceSet && Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
                audio.clearCommunicationDevice()
            }
            if (scoActive) {
                @Suppress("DEPRECATION")
                audio.isBluetoothScoOn = false
                @Suppress("DEPRECATION")
                audio.stopBluetoothSco()
            }
        } catch (error: Exception) {
        }
        communicationDeviceSet = false
        scoActive = false
    }

    fun watch(context: Context, onChanged: () -> Unit) {
        if (callback != null) {
            return
        }
        val handler = Handler(Looper.getMainLooper())
        val listener = object : AudioDeviceCallback() {
            override fun onAudioDevicesAdded(addedDevices: Array<out AudioDeviceInfo>?) {
                onChanged()
            }

            override fun onAudioDevicesRemoved(removedDevices: Array<out AudioDeviceInfo>?) {
                onChanged()
            }
        }
        manager(context).registerAudioDeviceCallback(listener, handler)
        callback = listener
    }
}
