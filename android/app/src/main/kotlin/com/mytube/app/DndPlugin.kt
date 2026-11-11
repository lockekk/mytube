package com.mytube.app

import android.app.AutomaticZenRule
import android.app.KeyguardManager
import android.app.NotificationManager
import android.content.BroadcastReceiver
import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.net.Uri
import android.os.Build
import android.os.PowerManager
import android.os.SystemClock
import android.provider.Settings
import android.service.notification.Condition
import android.service.notification.ZenPolicy
import android.util.Log
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel

/**
 * Do Not Disturb while the user is asleep or listening with the screen
 * off.
 *
 * Dart decides *whether* the phone should go quiet -- a sleep timer is
 * set, or something is playing -- and says so through [arm]. This decides
 * *when*: the screen going off starts it and the phone being unlocked
 * ends it. Not the screen coming on. A screen lights for a lifted phone,
 * a look at the clock at 3am, a call that was let through; ending there
 * would deliver the whole night's notifications at the first of them.
 *
 * It is a mode of the app's own, not the system's switch. Android lets an
 * app register a rule that shows up in the Do Not Disturb settings under
 * its name; turning that off ends only that rule, so a phone that was
 * already quiet for the user's own reasons stays quiet. Alarms, media and
 * repeat callers get through: a sleeper has to be woken by their alarm,
 * the app has to be heard, and someone calling twice means it.
 *
 * Lives as long as the process rather than the activity. Playback goes
 * on after the activity is swiped away, and the screen going off then
 * still has to count. Needs Android 10, where a rule can carry a policy
 * of its own; before that it would borrow whatever the user's priority
 * mode allows, which may not include media.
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

        /**
         * Longest the mode is left on with the phone still locked. Past
         * this a lit screen ends it: a night is over by then, and a rule
         * nobody is going to unlock their way out of should not hold the
         * day's notifications too.
         */
        private const val LIMIT_MS = 12L * 60 * 60 * 1000

        private val SUPPORTED = Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q

        private var instance: DndPlugin? = null
        private var boundTo: BinaryMessenger? = null

        /**
         * Called for every activity that attaches to the shared engine;
         * only the first does anything. Never undone: the engine outlives
         * the activity, and the process ends with the engine.
         */
        fun attach(context: Context, messenger: BinaryMessenger) {
            if (boundTo === messenger) return
            boundTo = messenger
            instance = DndPlugin(context.applicationContext, messenger)
        }
    }

    private val channel = MethodChannel(messenger, CHANNEL)
    private val notifications =
        context.getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager

    /** Dart wants the phone quiet for as long as this holds. */
    private var armed = false

    /**
     * Quiet is owed once, at the next screen-off. A sleep timer that
     * stops a video leaves the screen on behind it -- the app was holding
     * it awake -- so by the time the screen goes off nothing is [armed]
     * any more, and that is exactly the night this is for.
     */
    private var pending = false

    /** When this process turned the mode on, or null if it has not. */
    private var activeSince: Long? = null

    private val receiver = object : BroadcastReceiver() {
        override fun onReceive(context: Context, intent: Intent) {
            when (intent.action) {
                Intent.ACTION_SCREEN_OFF -> {
                    if (armed || pending) setActive(true)
                    pending = false
                }

                Intent.ACTION_USER_PRESENT -> awake()

                Intent.ACTION_SCREEN_ON -> {
                    // A phone with no lock screen never says the user is
                    // present; its screen coming on is all there is.
                    if (!locked()) {
                        awake()
                    } else if (expired()) {
                        Log.i(TAG, "on for too long; ending")
                        setActive(false)
                    }
                }
            }
        }
    }

    init {
        channel.setMethodCallHandler { call, result ->
            when (call.method) {
                "supported" -> result.success(SUPPORTED)
                "granted" -> result.success(granted())
                "requestAccess" -> result.success(requestAccess())
                "arm" -> {
                    arm(call.arguments == true)
                    result.success(null)
                }

                "armOnce" -> {
                    armOnce()
                    result.success(null)
                }

                else -> result.notImplemented()
            }
        }
        if (SUPPORTED) {
            val filter = IntentFilter().apply {
                addAction(Intent.ACTION_SCREEN_OFF)
                addAction(Intent.ACTION_SCREEN_ON)
                addAction(Intent.ACTION_USER_PRESENT)
            }
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                context.registerReceiver(receiver, filter, Context.RECEIVER_NOT_EXPORTED)
            } else {
                context.registerReceiver(receiver, filter)
            }
            // A process killed overnight never saw the phone unlocked, and
            // would otherwise leave the mode on all day. This one is new,
            // so whatever is on was left by the last.
            setActive(false, stale = true)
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

    private fun arm(value: Boolean) {
        armed = value
        // Started with the screen already off: a headset's key, or a car.
        if (value && !interactive()) setActive(true)
    }

    private fun armOnce() {
        if (interactive()) pending = true else setActive(true)
    }

    private fun awake() {
        pending = false
        setActive(false)
    }

    private fun interactive(): Boolean =
        (context.getSystemService(Context.POWER_SERVICE) as PowerManager).isInteractive

    private fun locked(): Boolean =
        (context.getSystemService(Context.KEYGUARD_SERVICE) as KeyguardManager).isKeyguardLocked

    private fun expired(): Boolean {
        val since = activeSince ?: return false
        return SystemClock.elapsedRealtime() - since > LIMIT_MS
    }

    /**
     * Turns the app's own mode on or off. Every failure is swallowed:
     * access can be taken back in system settings at any time, and a
     * phone that stays loud is not worth a crash at bedtime.
     *
     * Turning off is skipped when this process never turned it on, so an
     * ordinary unlock costs nothing; [stale] is the one exception, for
     * what an earlier process left behind.
     */
    private fun setActive(active: Boolean, stale: Boolean = false) {
        if (!SUPPORTED) return
        if (!active && activeSince == null && !stale) return
        try {
            if (!notifications.isNotificationPolicyAccessGranted) {
                activeSince = null
                return
            }
            // Not made just to be switched off.
            val id = ruleId(create = active) ?: return
            notifications.setAutomaticZenRuleState(
                id,
                Condition(
                    CONDITION,
                    RULE_NAME,
                    if (active) Condition.STATE_TRUE else Condition.STATE_FALSE,
                ),
            )
            if (active) {
                if (activeSince == null) activeSince = SystemClock.elapsedRealtime()
            } else {
                activeSince = null
            }
            Log.i(TAG, if (active) "quiet" else "quiet over")
        } catch (e: Throwable) {
            Log.e(TAG, "could not change Do Not Disturb", e)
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
            // Held notifications stay in the list for the morning; they
            // just may not light the screen or drop down over it.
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
