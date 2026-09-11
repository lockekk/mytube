package com.mytube.app

import com.ryanheise.audioservice.AudioServiceActivity
import io.flutter.embedding.engine.FlutterEngine

/**
 * Extends [AudioServiceActivity] rather than `FlutterActivity` because
 * audio_service needs the activity to cooperate with its foreground
 * service — that is what keeps playback alive once the screen goes off.
 */
class MainActivity : AudioServiceActivity() {

    private var ytdlp: YtdlpPlugin? = null

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        // Registered by hand: YtdlpPlugin is part of this app, not a
        // published Flutter plugin, so it is not in the generated
        // registrant.
        ytdlp = YtdlpPlugin(applicationContext, flutterEngine.dartExecutor.binaryMessenger)
    }

    override fun cleanUpFlutterEngine(flutterEngine: FlutterEngine) {
        ytdlp?.dispose()
        ytdlp = null
        super.cleanUpFlutterEngine(flutterEngine)
    }
}
