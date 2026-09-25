package com.mytube.app

import android.Manifest
import android.app.Activity
import android.bluetooth.BluetoothClass
import android.bluetooth.BluetoothManager
import android.content.Context
import android.content.pm.PackageManager
import android.os.Build
import android.util.Log
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel

/**
 * The paired Bluetooth audio devices, so the settings screen can offer a
 * car stereo that is not switched on at the time.
 *
 * Android's audio framework only ever reports what is *connected*, which
 * is no use to someone sitting at home deciding that the car must not
 * start playback. The bonded list is the only place a disconnected
 * device exists, and it is reachable only through the Bluetooth adapter.
 *
 * That costs a permission. BLUETOOTH_CONNECT is asked for the first time
 * the list is opened and never at startup: an app that plays downloaded
 * video has no business asking about nearby devices before it is clear
 * what the answer is for. A refusal is not fatal — the caller falls back
 * to the devices it has seen connect.
 */
class BluetoothPlugin(
    private val activity: Activity,
    messenger: BinaryMessenger,
) {

    companion object {
        private const val TAG = "MyTubeBluetooth"
        private const val CHANNEL = "mytube/bluetooth"

        /** Any value; the result is matched by request code alone. */
        private const val PERMISSION_REQUEST = 1002

        /**
         * Only needed from Android 12. Before that the bonded list came
         * with the install-time BLUETOOTH permission.
         */
        private val NEEDS_PERMISSION = Build.VERSION.SDK_INT >= Build.VERSION_CODES.S
    }

    private val channel = MethodChannel(messenger, CHANNEL)

    /** The `list` call waiting on a permission dialog, if any. */
    private var pending: MethodChannel.Result? = null

    init {
        channel.setMethodCallHandler { call, result ->
            when (call.method) {
                "list" -> list(result)
                else -> result.notImplemented()
            }
        }
    }

    fun dispose() {
        channel.setMethodCallHandler(null)
        pending = null
    }

    private fun granted(): Boolean =
        !NEEDS_PERMISSION ||
            activity.checkSelfPermission(Manifest.permission.BLUETOOTH_CONNECT) ==
            PackageManager.PERMISSION_GRANTED

    private fun list(result: MethodChannel.Result) {
        if (granted()) {
            result.success(devices())
            return
        }
        // Only one dialog at a time. A second call while the first is up
        // is answered with what can be known without the permission,
        // rather than left hanging or stacking dialogs on the user.
        if (pending != null) {
            result.success(refused())
            return
        }
        pending = result
        activity.requestPermissions(
            arrayOf(Manifest.permission.BLUETOOTH_CONNECT),
            PERMISSION_REQUEST,
        )
    }

    /**
     * Called by the activity, which is the only thing Android tells.
     * Returns whether the result was this plugin's to handle.
     */
    fun onPermissionResult(requestCode: Int): Boolean {
        if (requestCode != PERMISSION_REQUEST) return false
        val waiting = pending ?: return true
        pending = null
        waiting.success(if (granted()) devices() else refused())
        return true
    }

    private fun refused(): Map<String, Any> =
        mapOf("granted" to false, "devices" to emptyList<Any>())

    /**
     * Bonded devices that are audio, by name and kind.
     *
     * Filtered to the audio/video major class so the list is the one the
     * user is choosing from — a watch, a keyboard and a phone are all
     * bonded too, and none of them can start playback.
     */
    private fun devices(): Map<String, Any> {
        val adapter = try {
            (activity.getSystemService(Context.BLUETOOTH_SERVICE) as? BluetoothManager)?.adapter
        } catch (e: Throwable) {
            Log.e(TAG, "no bluetooth adapter", e)
            null
        } ?: return mapOf("granted" to true, "devices" to emptyList<Any>())

        val devices = try {
            adapter.bondedDevices.orEmpty()
        } catch (e: SecurityException) {
            Log.e(TAG, "refused the bonded list", e)
            return refused()
        }

        val audio = devices.mapNotNull { device ->
            val deviceClass = device.bluetoothClass ?: return@mapNotNull null
            if (deviceClass.majorDeviceClass != BluetoothClass.Device.Major.AUDIO_VIDEO) {
                return@mapNotNull null
            }
            val name = try {
                device.name
            } catch (e: SecurityException) {
                null
            } ?: return@mapNotNull null
            mapOf("name" to name, "kind" to kindOf(deviceClass.deviceClass))
        }
        return mapOf("granted" to true, "devices" to audio)
    }

    /**
     * What the device says it is. Shown beside the name, because "which
     * of these is the car" is the only question being asked of the list
     * and the device itself already knows the answer.
     */
    private fun kindOf(deviceClass: Int): String = when (deviceClass) {
        BluetoothClass.Device.AUDIO_VIDEO_CAR_AUDIO -> "car"
        BluetoothClass.Device.AUDIO_VIDEO_HANDSFREE -> "handsfree"
        BluetoothClass.Device.AUDIO_VIDEO_HEADPHONES,
        BluetoothClass.Device.AUDIO_VIDEO_WEARABLE_HEADSET,
        -> "headphones"
        BluetoothClass.Device.AUDIO_VIDEO_LOUDSPEAKER,
        BluetoothClass.Device.AUDIO_VIDEO_HIFI_AUDIO,
        -> "speaker"
        else -> "other"
    }
}
