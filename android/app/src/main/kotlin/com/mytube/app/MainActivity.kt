package com.mytube.app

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
    }

    private var ytdlp: YtdlpPlugin? = null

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
    }

    override fun cleanUpFlutterEngine(flutterEngine: FlutterEngine) {
        ytdlp?.dispose()
        ytdlp = null
        super.cleanUpFlutterEngine(flutterEngine)
    }
}
