package com.mytube.app

import android.Manifest
import android.content.Intent
import android.content.pm.PackageManager
import android.os.Build
import android.os.Bundle
import android.util.Log
import com.ryanheise.audioservice.AudioServiceActivity
import io.flutter.embedding.engine.FlutterEngine
import kotlin.system.exitProcess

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

        /**
         * The engine [endProcessWithEngine] has already hooked. Static
         * because the engine is shared across activities and outlives any
         * one of them.
         */
        var guardedEngine: FlutterEngine? = null
    }

    private var ytdlp: YtdlpPlugin? = null
    private var bluetooth: BluetoothPlugin? = null
    private var share: SharePlugin? = null
    private var youtube: YoutubeAppPlugin? = null
    private var downloads: DownloadServicePlugin? = null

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
        endProcessWithEngine(flutterEngine)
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
        // Registered before the launch intent is offered to it, which is
        // the whole point: a share that arrives this early has nothing in
        // Dart to hand it to yet, so SharePlugin holds it instead.
        share = try {
            SharePlugin(flutterEngine.dartExecutor.binaryMessenger).also {
                it.offer(intent)
            }
        } catch (e: Throwable) {
            Log.e(TAG, "failed to register the share bridge", e)
            null
        }
        // The activity, not the application context: it starts YouTube's
        // activity, and an activity can do that without a new task.
        youtube = try {
            YoutubeAppPlugin(this, flutterEngine.dartExecutor.binaryMessenger)
        } catch (e: Throwable) {
            Log.e(TAG, "failed to register the youtube bridge", e)
            null
        }
        downloads = try {
            DownloadServicePlugin(applicationContext, flutterEngine.dartExecutor.binaryMessenger)
        } catch (e: Throwable) {
            Log.e(TAG, "failed to register the download service bridge", e)
            null
        }
        // Not kept, and not torn down with the activity: the engine it
        // answers outlives the activity.
        try {
            DndPlugin.attach(applicationContext, flutterEngine.dartExecutor.binaryMessenger)
        } catch (e: Throwable) {
            Log.e(TAG, "failed to register the do-not-disturb bridge", e)
        }
        try {
            FileSharePlugin.attach(applicationContext, flutterEngine.dartExecutor.binaryMessenger)
        } catch (e: Throwable) {
            Log.e(TAG, "failed to register the file share bridge", e)
        }
    }

    /**
     * A share arriving while this activity already exists.
     *
     * Two of them reach here that Dart cannot be listening for yet. The
     * launchMode is singleTask, so a share into a running app comes
     * through here rather than starting a second activity -- and so does
     * a share into an app whose process Android has reclaimed but whose
     * ActivityRecord it kept, where this runs during `onCreate` with no
     * Dart alive at all. [SharePlugin] holds the link for both.
     *
     * setIntent so getIntent() answers with the share that actually
     * brought the app up, rather than whatever the record was carrying.
     */
    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        setIntent(intent)
        share?.offer(intent)
    }

    /**
     * Ends the process when the Flutter engine is destroyed, instead of
     * leaving a husk behind for the next launch to start up inside.
     *
     * This engine is not the activity's own. AudioServiceActivity hands
     * out a cached one shared with the media service, and audio_service
     * destroys it from AudioService.onDestroy() once the service is gone
     * and no activity is attached. Destroying a FlutterEngine shuts down
     * its Dart isolate, and that deletes every FFI callback the isolate
     * created -- including the wakeup callback libmpv holds, which
     * media_kit registers with mpv_set_wakeup_callback.
     *
     * Nothing stops libmpv when that happens: the Player is owned by Dart
     * and there is no Dart left to dispose it, so mpv's threads carry on
     * with a pointer into a trampoline the VM has freed. The next event
     * mpv raises calls it, and the Dart VM aborts the whole process:
     *
     *     F/libc: Fatal signal 6 (SIGABRT) in tid NNNN (mpv/worker)
     *     Abort message: runtime_entry.cc: 5122:
     *       error: Callback invoked after it has been deleted.
     *
     * The process outlives the engine, so that abort does not land on the
     * app that left mpv behind -- it lands on the next one to use the
     * process. Sharing a link is exactly that: the share starts
     * MainActivity, audio_service builds a second engine inside the same
     * process, the app comes up, and a few seconds later the *old* mpv
     * wakes and takes it down. On screen the app opens and vanishes, and
     * whether the shared link survives is a race between the queue's
     * debounced write and the abort.
     *
     * So the process goes when the engine does. There is nothing left to
     * keep it for at that point -- no window, no media service -- and a
     * cold start afterwards is clean.
     */
    private fun endProcessWithEngine(flutterEngine: FlutterEngine) {
        // configureFlutterEngine runs for every activity that attaches to
        // the shared engine, and each call would otherwise add a listener
        // of its own.
        if (guardedEngine === flutterEngine) return
        guardedEngine = flutterEngine
        flutterEngine.addEngineLifecycleListener(
            object : FlutterEngine.EngineLifecycleListener {
                override fun onPreEngineRestart() = Unit

                override fun onEngineWillDestroy() {
                    Log.i(TAG, "engine going; ending the process with it")
                    exitProcess(0)
                }
            },
        )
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
        share?.dispose()
        share = null
        youtube?.dispose()
        youtube = null
        downloads?.dispose()
        downloads = null
        super.cleanUpFlutterEngine(flutterEngine)
    }
}
