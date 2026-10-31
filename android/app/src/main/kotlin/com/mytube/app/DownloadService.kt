package com.mytube.app

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.Context
import android.content.Intent
import android.content.pm.ServiceInfo
import android.os.Build
import android.os.IBinder
import android.os.PowerManager
import android.util.Log
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel

/**
 * Keeps the app running while the queue has something to fetch, so a
 * download carries on with the screen off.
 *
 * The media service only does this while something plays. With nothing
 * playing, an app off screen is cached, and Android freezes a cached
 * app's process within seconds -- a link shared in and left to download
 * stopped the moment the screen went dark. Even playing is not enough
 * once paused: the media service lets go of its wake lock on a pause
 * (see third_party/audio_service/VENDORED.md), and the CPU then sleeps
 * under the download.
 *
 * So for as long as Dart says the queue is busy, this runs as a
 * `dataSync` foreground service with a quiet notification showing what
 * is being fetched, and holds a partial wake lock. Dart stops it the
 * moment the queue is idle (lib/services/queue/download_keep_alive.dart).
 */
class DownloadService : Service() {

    companion object {
        private const val TAG = "MyTubeDownloads"
        private const val CHANNEL_ID = "com.mytube.app.downloads"
        private const val NOTIFICATION_ID = 2001
        private const val EXTRA_TITLE = "title"
        private const val EXTRA_TEXT = "text"
        private const val EXTRA_PROGRESS = "progress"

        /**
         * How long the wake lock lasts unless renewed. Every update from
         * Dart renews it, and Dart sends one at least once a minute while
         * the download is moving (DownloadKeepAlive.heartbeat). A download
         * that hangs, or a Dart that stops answering, lets the phone sleep
         * again within five minutes, whether or not stop() ever comes.
         */
        private const val WAKE_LOCK_MS = 5 * 60 * 1000L

        /**
         * Whether the service is in the foreground. Read before starting
         * it: once it is, the notification is updated in place, because
         * a second startForegroundService() from an app that has since
         * left the screen is refused.
         */
        private var running = false

        /**
         * What Dart last asked for. A stop can arrive between
         * startForegroundService() and the service coming up, and stopping
         * a service before it has called startForeground() is a crash on
         * some versions. So the stop is noted here, and the service, once
         * up, goes straight back down. Everything here runs on the main
         * thread.
         */
        private var wanted = false

        /**
         * The running service's wake lock. Not reference counted, so each
         * acquire() pushes the timeout back rather than stacking another
         * hold that release() would leave behind.
         */
        private var wakeLock: PowerManager.WakeLock? = null

        /**
         * A start was refused and logged. Dart asks again with every
         * change while the download runs, and each refusal is the same
         * story; one line of it is enough until a start goes through.
         */
        private var refusalLogged = false

        /**
         * Shows [title] and [text], with [progress] 0..1 or null for a
         * moving bar. False when Android refused to start the service.
         */
        fun show(context: Context, title: String, text: String, progress: Double?): Boolean {
            wanted = true
            if (running) {
                val manager = context.getSystemService(NotificationManager::class.java)
                manager?.notify(NOTIFICATION_ID, build(context, title, text, progress))
                wakeLock?.acquire(WAKE_LOCK_MS)
                return true
            }
            val intent = Intent(context, DownloadService::class.java)
                .putExtra(EXTRA_TITLE, title)
                .putExtra(EXTRA_TEXT, text)
                .putExtra(EXTRA_PROGRESS, progress ?: -1.0)
            return try {
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                    context.startForegroundService(intent)
                } else {
                    context.startService(intent)
                }
                refusalLogged = false
                true
            } catch (e: Exception) {
                // ForegroundServiceStartNotAllowedException, from an app
                // that is no longer on screen. The download goes on for as
                // long as Android leaves the process alone.
                if (!refusalLogged) {
                    refusalLogged = true
                    Log.w(TAG, "could not start the download service: $e")
                }
                false
            }
        }

        fun stop(context: Context) {
            wanted = false
            if (running) context.stopService(Intent(context, DownloadService::class.java))
        }

        private fun build(context: Context, title: String, text: String, progress: Double?): Notification {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                val manager = context.getSystemService(NotificationManager::class.java)
                if (manager?.getNotificationChannel(CHANNEL_ID) == null) {
                    // Low: in the shade, no sound, no pop-up. It is there to
                    // say the download is still going, not to interrupt.
                    manager?.createNotificationChannel(
                        NotificationChannel(
                            CHANNEL_ID,
                            context.getString(R.string.downloads_channel),
                            NotificationManager.IMPORTANCE_LOW,
                        ),
                    )
                }
            }
            val builder = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                Notification.Builder(context, CHANNEL_ID)
            } else {
                @Suppress("DEPRECATION")
                Notification.Builder(context).setPriority(Notification.PRIORITY_LOW)
            }
            val percent = progress?.let { (it.coerceIn(0.0, 1.0) * 100).toInt() }
            builder
                .setSmallIcon(R.drawable.ic_stat_mytube)
                .setContentTitle(title)
                .setContentText(text)
                .setProgress(100, percent ?: 0, percent == null)
                .setOngoing(true)
                .setOnlyAlertOnce(true)
                .setShowWhen(false)
            context.packageManager.getLaunchIntentForPackage(context.packageName)?.let {
                builder.setContentIntent(
                    PendingIntent.getActivity(context, 0, it, PendingIntent.FLAG_IMMUTABLE),
                )
            }
            return builder.build()
        }
    }

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        val progress = intent?.getDoubleExtra(EXTRA_PROGRESS, -1.0)?.takeIf { it >= 0 }
        val notification = build(
            this,
            intent?.getStringExtra(EXTRA_TITLE) ?: "MyTube",
            intent?.getStringExtra(EXTRA_TEXT) ?: "",
            progress,
        )
        try {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                startForeground(NOTIFICATION_ID, notification, ServiceInfo.FOREGROUND_SERVICE_TYPE_DATA_SYNC)
            } else {
                startForeground(NOTIFICATION_ID, notification)
            }
        } catch (e: Exception) {
            // Refused here rather than at startForegroundService(): on
            // Android 15, once the day's dataSync time is spent. Uncaught,
            // that is a crash; caught, it is a download without cover.
            Log.w(TAG, "could not go into the foreground: $e")
            stopSelf()
            return START_NOT_STICKY
        }
        running = true
        if (!wanted) {
            stopSelf()
            return START_NOT_STICKY
        }
        if (wakeLock == null) {
            wakeLock = getSystemService(PowerManager::class.java)
                ?.newWakeLock(PowerManager.PARTIAL_WAKE_LOCK, "mytube:downloads")
                ?.also {
                    it.setReferenceCounted(false)
                    it.acquire(WAKE_LOCK_MS)
                }
        }
        // Not sticky: a restarted service with no Dart behind it would
        // hold the phone awake for a queue nobody is running.
        return START_NOT_STICKY
    }

    /**
     * Android 15's daily allowance for `dataSync` has run out. The service
     * has a few seconds to stop before the app is treated as having
     * crashed; the download then carries on as best it can.
     */
    override fun onTimeout(startId: Int, fgsType: Int) {
        Log.w(TAG, "out of foreground time for today; stopping")
        stopSelf()
    }

    override fun onDestroy() {
        running = false
        wakeLock?.let { if (it.isHeld) it.release() }
        wakeLock = null
        super.onDestroy()
    }
}

/**
 * Dart's side of [DownloadService].
 *
 * Disposing it stops the service. The yt-dlp bridge goes with the
 * activity (see [MainActivity.cleanUpFlutterEngine]), and a download
 * whose bridge is gone never reports back -- the service would hold the
 * phone awake for hours over a queue that can no longer finish.
 */
class DownloadServicePlugin(
    private val context: Context,
    messenger: BinaryMessenger,
) : MethodChannel.MethodCallHandler {

    private companion object {
        const val CHANNEL = "com.mytube.app/downloads"
    }

    private val channel = MethodChannel(messenger, CHANNEL)

    init {
        channel.setMethodCallHandler(this)
    }

    fun dispose() {
        channel.setMethodCallHandler(null)
        DownloadService.stop(context)
    }

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "show" -> result.success(
                DownloadService.show(
                    context,
                    call.argument<String>("title") ?: "",
                    call.argument<String>("text") ?: "",
                    call.argument<Double>("progress"),
                ),
            )
            "stop" -> {
                DownloadService.stop(context)
                result.success(null)
            }
            else -> result.notImplemented()
        }
    }
}
