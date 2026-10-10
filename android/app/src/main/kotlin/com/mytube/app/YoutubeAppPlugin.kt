package com.mytube.app

import android.content.ActivityNotFoundException
import android.content.Context
import android.content.Intent
import android.net.Uri
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel

/**
 * Opens a video in the YouTube app.
 *
 * By package, not by link. MyTube claims youtube.com links itself, so a
 * link tapped in another app can be queued here, and a plain VIEW of one
 * can land right back in this app, or stop at a chooser, depending on
 * which app the user has let open those links. Naming the package is the
 * only way to be sure it reaches YouTube.
 */
class YoutubeAppPlugin(
    private val context: Context,
    messenger: BinaryMessenger,
) : MethodChannel.MethodCallHandler {

    private companion object {
        const val CHANNEL = "com.mytube.app/youtube"
        const val YOUTUBE = "com.google.android.youtube"
    }

    private val channel = MethodChannel(messenger, CHANNEL)

    init {
        channel.setMethodCallHandler(this)
    }

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "open" -> result.success(open(call.argument<String>("url")))
            else -> result.notImplemented()
        }
    }

    /** False when there is no YouTube app to open [url] in. */
    private fun open(url: String?): Boolean {
        if (url == null) return false
        val intent = Intent(Intent.ACTION_VIEW, Uri.parse(url)).setPackage(YOUTUBE)
        return try {
            context.startActivity(intent)
            true
        } catch (e: ActivityNotFoundException) {
            false
        }
    }

    fun dispose() {
        channel.setMethodCallHandler(null)
    }
}
