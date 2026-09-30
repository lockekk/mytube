package com.mytube.app

import android.content.Intent
import android.util.Log
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel

/**
 * Hands links shared in from other apps over to Dart.
 *
 * This is deliberately a **pull**. Dart asks for the waiting link when it
 * is ready for one; Kotlin holds it until then. Every push design loses
 * shares, because the moment a share arrives and the moment Dart is able
 * to receive one are not the same moment and cannot be made to be.
 *
 * The case that proves it: Android reclaims the app's process but keeps
 * the ActivityRecord for its task. A share then relaunches that record,
 * and the payload is delivered to [MainActivity.onNewIntent] during
 * `onCreate`, long before Dart's `main()` has run -- let alone reached
 * the point where it subscribes to anything. A listener registered from
 * Dart is registered minutes of CPU time too late, and a payload pushed
 * at one is simply dropped.
 *
 * Worse, the intent the relaunched activity starts life with is the
 * record's saved one, and Android does not keep the extras across the
 * process death: it is an ACTION_SEND of type text/plain carrying no text
 * at all. Anything that reads the launch intent and assumes a share
 * intent holds a share gets a null where the link should be. [linkIn]
 * returns null for that intent instead, so a payload-less share is
 * nothing rather than an empty one.
 */
class SharePlugin(messenger: BinaryMessenger) : MethodChannel.MethodCallHandler {

    private companion object {
        const val TAG = "MyTubeShare"
        const val CHANNEL = "com.mytube.app/share"
    }

    private val channel = MethodChannel(messenger, CHANNEL)

    /**
     * The newest shared link that Dart has not taken yet.
     *
     * Only ever touched from the main thread -- intents arrive there and
     * so do method calls -- so it needs no synchronisation.
     *
     * Holds one link, not a list. Two shares landing in the window before
     * Dart is ready means the user shared twice while the app was
     * starting; the second is the one they are waiting to see.
     */
    private var pending: String? = null

    init {
        channel.setMethodCallHandler(this)
    }

    /**
     * Offers [intent] as a share. Ignored unless it actually carries a
     * link, so the launch intent can be passed in without checking.
     */
    fun offer(intent: Intent?) {
        val link = linkIn(intent) ?: return
        Log.i(TAG, "holding a shared link for Dart")
        pending = link
        // A nudge, not the payload: Dart answers it by calling
        // takePending. If Dart is not up yet nothing receives this, which
        // costs nothing -- the link is already held, and the drain Dart
        // does on startup collects it.
        channel.invokeMethod("shareArrived", null)
    }

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "takePending" -> {
                val link = pending
                pending = null
                result.success(link)
            }

            else -> result.notImplemented()
        }
    }

    fun dispose() {
        channel.setMethodCallHandler(null)
    }

    /**
     * The link in [intent], or null if it holds none.
     *
     * Two entry points arrive shaped differently. The share sheet sends
     * ACTION_SEND, and YouTube fills it with a caption plus the watch URL
     * as plain text -- the whole payload is passed on and Dart pulls the
     * first http(s) link out of it. "Open with" sends ACTION_VIEW, where
     * the link is the intent's data and there is no text.
     *
     * EXTRA_TEXT is checked before the clip data because that is where
     * the share sheet puts it; the clip is the fallback for senders that
     * only fill that in.
     */
    private fun linkIn(intent: Intent?): String? {
        if (intent == null) return null
        val raw = when (intent.action) {
            Intent.ACTION_SEND ->
                intent.getStringExtra(Intent.EXTRA_TEXT)
                    ?: intent.clipData
                        ?.takeIf { it.itemCount > 0 }
                        ?.getItemAt(0)
                        ?.text
                        ?.toString()

            Intent.ACTION_VIEW -> intent.dataString

            else -> null
        }
        return raw?.trim()?.takeIf { it.isNotEmpty() }
    }
}
