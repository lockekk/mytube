package com.mytube.app

import android.bluetooth.BluetoothDevice
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.os.Build
import com.ryanheise.audioservice.AudioServicePlugin
import io.flutter.embedding.engine.FlutterEngineCache
import io.flutter.plugin.common.MethodChannel

/**
 * Tells Dart that a Bluetooth device has connected or gone.
 *
 * The audio framework already reports devices, but not to an app Android
 * has frozen: a paused app loses its foreground service after ten minutes,
 * and a car connecting after that went unreported until it drove away.
 * The car's screen reads the media session straight from the system, so
 * the frozen app would go on showing it the last title as well. Declared
 * in the manifest because that is what wakes the process for this; a
 * receiver registered at runtime would wait for the app to thaw.
 *
 * The link is the earliest news there is, about ten seconds ahead of the
 * car becoming the audio output, which leaves time to clear the session
 * before the car asks what is playing.
 *
 * With no engine there is nothing loaded and nothing to hide, so this does
 * nothing. If the car's key then starts the app, the audio route reads what
 * is connected as it comes up.
 */
class BluetoothLinkReceiver : BroadcastReceiver() {

    private companion object {
        const val CHANNEL = "mytube/bluetooth_links"
    }

    override fun onReceive(context: Context, intent: Intent) {
        val connected = when (intent.action) {
            BluetoothDevice.ACTION_ACL_CONNECTED -> true
            BluetoothDevice.ACTION_ACL_DISCONNECTED -> false
            else -> return
        }
        val engine = FlutterEngineCache.getInstance()
            .get(AudioServicePlugin.getFlutterEngineId()) ?: return
        val name = nameOf(intent) ?: return
        MethodChannel(engine.dartExecutor.binaryMessenger, CHANNEL)
            .invokeMethod("link", mapOf("name" to name, "connected" to connected))
    }

    private fun nameOf(intent: Intent): String? {
        val device = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            intent.getParcelableExtra(BluetoothDevice.EXTRA_DEVICE, BluetoothDevice::class.java)
        } else {
            @Suppress("DEPRECATION")
            intent.getParcelableExtra<BluetoothDevice>(BluetoothDevice.EXTRA_DEVICE)
        }
        return try {
            device?.name
        } catch (e: SecurityException) {
            null
        }
    }
}
