package com.mytube.app

import android.app.AutomaticZenRule
import android.app.NotificationManager
import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.net.Uri
import android.os.Build
import android.provider.Settings
import android.service.notification.Condition
import android.service.notification.ZenPolicy
import android.util.Log
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel

/**
 * Do Not Disturb, switched on and off from the button on the main
 * screen.
 *
 * It is a mode of the app's own, not the system's switch. Android lets an
 * app register a rule that shows up in the Do Not Disturb settings under
 * its name; turning that off ends only that rule, so a phone that was
 * already quiet for the user's own reasons stays quiet. Alarms, media and
 * repeat callers get through: a sleeper has to be woken by their alarm,
 * the app has to be heard, and someone calling twice means it.
 *
 * Stays on until the user turns it off, here or in system settings: it
 * is theirs, and a process killed overnight is no reason to end it.
 * Needs Android 10, where a rule can carry a policy of its own; before
 * that it would borrow whatever the user's priority mode allows, which
 * may not include media.
 */
class DndPlugin private constructor(
    private val context: Context,
    messenger: BinaryMessenger,
) {

    companion object {
        private const val TAG = "MyTubeDnd"
        private const val CHANNEL = "mytube/dnd"
        private const val RULE_NAME = "MyTube"

        /** Names the rule's condition; never opened. */
        private val CONDITION: Uri = Uri.parse("condition://com.mytube.app/asleep")

        /** Where [KEY_ON] is kept. */
        private const val PREFS = "mytube_dnd"

        /**
         * This app turned the mode on and has not turned it off since.
         * Before Android 15 a rule's state cannot be read back, so this
         * is half of how [active] is told.
         */
        private const val KEY_ON = "on"

        private val SUPPORTED = Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q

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
    private val prefs = context.getSharedPreferences(PREFS, Context.MODE_PRIVATE)

    init {
        channel.setMethodCallHandler { call, result ->
            when (call.method) {
                "supported" -> result.success(SUPPORTED)
                "granted" -> result.success(granted())
                "requestAccess" -> result.success(requestAccess())
                "active" -> result.success(active())
                "setActive" -> result.success(setActive(call.arguments == true))
                else -> result.notImplemented()
            }
        }
    }

    private fun granted(): Boolean =
        SUPPORTED && notifications.isNotificationPolicyAccessGranted

    /**
     * Opens the system page where Do Not Disturb access is given. It is
     * not a permission a dialog can grant. False when there is no such
     * page to open, so the caller does not wait for a return from it.
     */
    private fun requestAccess(): Boolean {
        if (!SUPPORTED) return false
        return try {
            context.startActivity(
                Intent(Settings.ACTION_NOTIFICATION_POLICY_ACCESS_SETTINGS)
                    .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK),
            )
            true
        } catch (e: Throwable) {
            Log.e(TAG, "no Do Not Disturb access page", e)
            false
        }
    }

    /**
     * Whether the app's mode is on now. The user can end it from system
     * settings or the quick settings tile without the app hearing of it,
     * so this is asked again each time the app comes to the front.
     */
    private fun active(): Boolean {
        if (!granted()) return false
        return try {
            val id = ruleId(create = false) ?: return false
            val on = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.VANILLA_ICE_CREAM) {
                notifications.getAutomaticZenRuleState(id) == Condition.STATE_TRUE
            } else {
                // Nothing reads a rule's state back here. The phone being
                // quiet at all, with this app having turned it on, is the
                // nearest there is; it is wrong only while the user's own
                // mode is on too.
                prefs.getBoolean(KEY_ON, false) &&
                    notifications.currentInterruptionFilter !=
                    NotificationManager.INTERRUPTION_FILTER_ALL
            }
            if (!on) prefs.edit().putBoolean(KEY_ON, false).apply()
            on
        } catch (e: Throwable) {
            Log.e(TAG, "could not read Do Not Disturb", e)
            false
        }
    }

    /**
     * Turns the app's own mode on or off, and says whether it is now as
     * asked. Failures are logged rather than thrown: access can be taken
     * back in system settings at any time.
     */
    private fun setActive(active: Boolean): Boolean {
        if (!granted()) return !active
        return try {
            // Not made just to be switched off.
            val id = ruleId(create = active)
            if (id != null) {
                notifications.setAutomaticZenRuleState(
                    id,
                    Condition(
                        CONDITION,
                        RULE_NAME,
                        if (active) Condition.STATE_TRUE else Condition.STATE_FALSE,
                    ),
                )
            }
            prefs.edit().putBoolean(KEY_ON, active).apply()
            Log.i(TAG, if (active) "quiet" else "quiet over")
            id != null || !active
        } catch (e: Throwable) {
            Log.e(TAG, "could not change Do Not Disturb", e)
            false
        }
    }

    /**
     * The rule's id, registering the rule the first time it is wanted.
     * Looked up rather than remembered: the user can delete the rule in
     * system settings, and a stored id would then point at nothing.
     */
    private fun ruleId(create: Boolean): String? {
        for ((id, rule) in notifications.automaticZenRules) {
            if (rule.conditionId == CONDITION) return id
        }
        if (!create) return null
        val policy = ZenPolicy.Builder()
            .disallowAllSounds()
            // Total silence would mute the app itself, and an alarm.
            .allowAlarms(true)
            .allowMedia(true)
            .allowRepeatCallers(true)
            // Held notifications stay in the list for later; they just
            // may not light the screen or drop down over it.
            .showAllVisualEffects()
            .showPeeking(false)
            .showLights(false)
            .showInAmbientDisplay(false)
            .build()
        return notifications.addAutomaticZenRule(
            AutomaticZenRule(
                RULE_NAME,
                null,
                ComponentName(context, MainActivity::class.java),
                CONDITION,
                policy,
                NotificationManager.INTERRUPTION_FILTER_PRIORITY,
                true,
            ),
        )
    }
}
