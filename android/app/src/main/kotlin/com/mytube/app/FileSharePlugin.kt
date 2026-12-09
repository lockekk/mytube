package com.mytube.app

import android.content.Context
import android.content.Intent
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
                else -> result.notImplemented()
            }
        }
    }
}
