package com.mytube.app

import android.content.Context
import android.content.Intent
import android.os.Handler
import android.os.Looper
import androidx.core.content.FileProvider
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel
import java.io.File

/**
 * Hands a downloaded file to Android's share sheet.
 *
 * The file stays where it is: [FileProvider] gives the receiving app a
 * temporary read grant on it, so a large video is not copied first.
 */
object FileSharePlugin {
    private const val CHANNEL = "mytube/file_share"

    fun attach(context: Context, messenger: BinaryMessenger) {
        MethodChannel(messenger, CHANNEL).setMethodCallHandler { call, result ->
            when (call.method) {
                "share" -> {
                    val path = call.argument<String>("path")
                    val mime = call.argument<String>("mime") ?: "*/*"
                    if (path == null) {
                        result.error("bad_args", "a path is required", null)
                        return@setMethodCallHandler
                    }
                    try {
                        val uri = FileProvider.getUriForFile(
                            context, "${context.packageName}.files", File(path))
                        val send = Intent(Intent.ACTION_SEND).apply {
                            type = mime
                            putExtra(Intent.EXTRA_STREAM, uri)
                            addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
                        }
                        val chooser = Intent.createChooser(send, null)
                            .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                        context.startActivity(chooser)
                        result.success(true)
                    } catch (e: Throwable) {
                        result.error("failed", e.message, null)
                    }
                }
                "extractAudio" -> {
                    val src = call.argument<String>("src")
                    val out = call.argument<String>("out")
                    if (src == null || out == null) {
                        result.error("bad_args", "src and out are required", null)
                        return@setMethodCallHandler
                    }
                    // ffmpeg can run for a while on a long video, so not on the
                    // main thread; the reply goes back on it.
                    val main = Handler(Looper.getMainLooper())
                    Thread {
                        try {
                            extractAudio(context, src, out)
                            main.post { result.success(true) }
                        } catch (e: Throwable) {
                            main.post { result.error("failed", e.message, null) }
                        }
                    }.start()
                }
                else -> result.notImplemented()
            }
        }
    }

    /**
     * Writes the sound of [src] to [out] as an .mp3, with the ffmpeg that
     * ships inside the app for yt-dlp (youtubedl-android). It is a program
     * in the native library folder; the libraries it loads were unpacked
     * next to yt-dlp's own when that was set up, so it is pointed at them.
     */
    private fun extractAudio(context: Context, src: String, out: String) {
        val ffmpeg = File(context.applicationInfo.nativeLibraryDir, "libffmpeg.so")
        // ffmpeg's own libraries, and libc++_shared, which only the Python
        // package carries.
        val packages = File(context.noBackupFilesDir, "youtubedl-android/packages")
        val libs = listOf("ffmpeg", "python")
            .joinToString(":") { File(packages, "$it/usr/lib").absolutePath }
        val builder = ProcessBuilder(
            ffmpeg.absolutePath, "-y", "-nostdin", "-loglevel", "error",
            "-i", src, "-vn", "-map", "0:a:0",
            "-c:a", "libmp3lame", "-q:a", "2",
            "-map_metadata", "0", "-id3v2_version", "3",
            "-f", "mp3", out)
        builder.redirectErrorStream(true)
        builder.environment()["LD_LIBRARY_PATH"] = libs
        val process = builder.start()
        val said = process.inputStream.bufferedReader().readText()
        val code = process.waitFor()
        if (code != 0) {
            File(out).delete()
            throw RuntimeException("ffmpeg exit $code: ${said.takeLast(300)}")
        }
    }
}
