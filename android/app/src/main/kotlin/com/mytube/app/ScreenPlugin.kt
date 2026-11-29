package com.mytube.app

import android.content.Context
import android.os.PowerManager
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel

/**
 * Whether the screen is on.
 *
 * Flutter reports the app leaving the screen the same way for the
 * screen going off and for another app coming in front. Only the second
 * should hold back a link that was about to start by itself, so Dart
 * asks this when the app goes.
 */
object ScreenPlugin {
    private const val CHANNEL = "mytube/screen"

    fun attach(context: Context, messenger: BinaryMessenger) {
        val power = context.getSystemService(PowerManager::class.java)
        MethodChannel(messenger, CHANNEL).setMethodCallHandler { call, result ->
            when (call.method) {
                "isOn" -> result.success(power?.isInteractive ?: true)
                else -> result.notImplemented()
            }
        }
    }
}
