package com.mytube.app

import android.Manifest
import android.content.pm.PackageManager
import android.os.Build
import android.os.Bundle
import android.util.Log
import com.ryanheise.audioservice.AudioServiceActivity
import io.flutter.embedding.engine.FlutterEngine

/**
 * Extends [AudioServiceActivity] rather than `FlutterActivity` because
 * audio_service needs the activity to cooperate with its foreground
 * service — that is what keeps playback alive once the screen goes off.
 */
class MainActivity : AudioServiceActivity() {

    private companion object {
        const val TAG = "MyTubeMain"

        /** Any value; the result is read back from the system, not from here. */
        const val NOTIFICATION_REQUEST = 1001
    }

    private var ytdlp: YtdlpPlugin? = null
    private var bluetooth: BluetoothPlugin? = null

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        askForNotifications()
    }

    /**
     * Asks for POST_NOTIFICATIONS, which since Android 13 is a runtime
     * permission an app has to request rather than merely declare.
     *
     * Without it the media notification is dropped on the floor: the
     * foreground service still runs and audio still plays, but the
     * notification carrying the transport controls is never shown, so
     * once the app is off screen there is no way to pause it. The
     * manifest entry alone is not enough, and the denial is silent --
     * nothing fails, the controls are simply not there.
     *
     * Asked for on every launch until it is granted or the user has
     * refused twice, at which point Android stops showing the dialog and
     * this becomes a no-op.
     */
    private fun askForNotifications() {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.TIRAMISU) return
        if (checkSelfPermission(Manifest.permission.POST_NOTIFICATIONS) ==
            PackageManager.PERMISSION_GRANTED
        ) {
            return
        }
        Log.i(TAG, "asking for notification permission")
        requestPermissions(
            arrayOf(Manifest.permission.POST_NOTIFICATIONS),
            NOTIFICATION_REQUEST,
        )
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        // Registered by hand: YtdlpPlugin is part of this app, not a
        // published Flutter plugin, so it is not in the generated
        // registrant.
        //
        // Guarded because a throw here happens before any Dart runs, so
        // it would close the app instantly with nothing on screen. A
        // missing downloader is worth reporting from inside a running
        // app; it is not worth refusing to start.
        ytdlp = try {
            YtdlpPlugin(applicationContext, flutterEngine.dartExecutor.binaryMessenger)
        } catch (e: Throwable) {
            Log.e(TAG, "failed to register the yt-dlp bridge", e)
            null
        }
        // Takes the activity, not the application context: it has a
        // permission to ask for, and only an activity can ask.
        bluetooth = try {
            BluetoothPlugin(this, flutterEngine.dartExecutor.binaryMessenger)
        } catch (e: Throwable) {
            Log.e(TAG, "failed to register the bluetooth bridge", e)
            null
        }
    }

    /**
     * Android reports a permission answer to the activity that asked,
     * which is this one however deep the asking was. Forwarded so the
     * plugin holding the waiting call can finish it; without this its
     * `list` would never return and the dialog would spin for ever.
     */
    override fun onRequestPermissionsResult(
        requestCode: Int,
        permissions: Array<out String>,
        grantResults: IntArray,
    ) {
        super.onRequestPermissionsResult(requestCode, permissions, grantResults)
        bluetooth?.onPermissionResult(requestCode)
    }

    override fun cleanUpFlutterEngine(flutterEngine: FlutterEngine) {
        ytdlp?.dispose()
        ytdlp = null
        bluetooth?.dispose()
        bluetooth = null
        super.cleanUpFlutterEngine(flutterEngine)
    }
}
