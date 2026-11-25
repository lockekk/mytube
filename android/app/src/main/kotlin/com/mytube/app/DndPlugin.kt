package com.mytube.app

import android.app.NotificationManager
import android.content.Context
import android.content.Intent
import android.os.Build
import android.provider.Settings
import android.util.Log
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel

/**
 * The phone's own Do Not Disturb, as shown in the sleep timer sheet.
 *
 * The app reads it and opens the system page where it is switched; it
 * never switches it itself. From Android 15 an app targeting it cannot:
 * `setInterruptionFilter` no longer touches the system's Do Not Disturb
 * but makes a mode of the app's own, named after it, and that is a
 * second Do Not Disturb the user did not ask for. Reading needs no
 * permission, and neither does opening the page.
 */
class DndPlugin private constructor(
    private val context: Context,
    messenger: BinaryMessenger,
) {

    companion object {
        private const val TAG = "MyTubeDnd"
        private const val CHANNEL = "mytube/dnd"

        /** Not in the SDK, but answered by Settings since Android 6. */
        private const val ZEN_MODE_SETTINGS = "android.settings.ZEN_MODE_SETTINGS"

        /**
         * The system's own Do Not Disturb, as a mode. ZenModeConfig's
         * MANUAL_RULE_ID, hidden from the SDK; Settings opens its page
         * for it like any other mode's.
         */
        private const val MANUAL_RULE_ID = "MANUAL_RULE"

        private var boundTo: BinaryMessenger? = null

        /**
         * Called for every activity that attaches to the shared engine;
         * only the first does anything. Never undone: the engine outlives
         * the activity, and the process ends with the engine.
         */
        fun attach(context: Context, messenger: BinaryMessenger) {
            if (boundTo === messenger) return
            boundTo = messenger
            DndPlugin(context.applicationContext, messenger)
        }
    }

    private val channel = MethodChannel(messenger, CHANNEL)
    private val notifications =
        context.getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager

    init {
        channel.setMethodCallHandler { call, result ->
            when (call.method) {
                "active" -> result.success(active())
                "openSettings" -> result.success(openSettings())
                else -> result.notImplemented()
            }
        }
    }

    /**
     * Whether the phone is quiet now. Any mode the user has on counts,
     * a bedtime schedule as much as the Do Not Disturb tile: either way
     * the night's notifications are being held.
     */
    private fun active(): Boolean = try {
        when (notifications.currentInterruptionFilter) {
            NotificationManager.INTERRUPTION_FILTER_ALL,
            NotificationManager.INTERRUPTION_FILTER_UNKNOWN -> false
            else -> true
        }
    } catch (e: Throwable) {
        Log.e(TAG, "could not read Do Not Disturb", e)
        false
    }

    /**
     * Opens the system's Do Not Disturb page, where its own switch is.
     *
     * From Android 15 Do Not Disturb is one mode among several, and the
     * older pages open the list of them, a tap short of the switch; the
     * mode's own page is asked for by its id. Before that, the priority
     * page is the one with the switch on most phones, and some builds
     * answer only the general one. False when none opens.
     */
    private fun openSettings(): Boolean {
        val pages = mutableListOf<Intent>()
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.VANILLA_ICE_CREAM) {
            pages += Intent(Settings.ACTION_AUTOMATIC_ZEN_RULE_SETTINGS)
                .putExtra(Settings.EXTRA_AUTOMATIC_ZEN_RULE_ID, MANUAL_RULE_ID)
        }
        pages += Intent(Settings.ACTION_ZEN_MODE_PRIORITY_SETTINGS)
        pages += Intent(ZEN_MODE_SETTINGS)
        for (page in pages) {
            try {
                context.startActivity(page.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK))
                return true
            } catch (e: Throwable) {
                Log.w(TAG, "no ${page.action}", e)
            }
        }
        return false
    }
}
