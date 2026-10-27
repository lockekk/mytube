package com.mytube.app

import android.content.Context
import android.media.MediaCodecInfo
import android.media.MediaCodecList
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.util.Log
import com.yausername.ffmpeg.FFmpeg
import com.yausername.youtubedl_android.YoutubeDL
import com.yausername.youtubedl_android.YoutubeDLException
import com.yausername.youtubedl_android.YoutubeDLRequest
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.util.concurrent.ExecutorService
import java.util.concurrent.Executors

/**
 * Runs yt-dlp on Android and bridges it to Dart.
 *
 * Android will not let an app exec an arbitrary downloaded binary, so the
 * desktop approach of fetching yt-dlp and spawning it does not carry over.
 * youtubedl-android instead ships a Python runtime and yt-dlp inside the
 * APK's native-library directory — the one place the platform does allow
 * execution — and this class drives it.
 *
 * yt-dlp calls block, so every request runs on a background executor and
 * posts progress back to the main looper, which is the only thread a
 * Flutter channel may be touched from.
 */
class YtdlpPlugin(private val context: Context, messenger: BinaryMessenger) {

    companion object {
        private const val TAG = "YtdlpPlugin"
        private const val METHOD_CHANNEL = "mytube/ytdlp"
        private const val EVENT_CHANNEL = "mytube/ytdlp/events"

        /**
         * Delimiter-prefixed marker so the metadata `--print` line can be
         * told apart from the filepath `--print` line and from ordinary
         * yt-dlp output, without depending on field order.
         */
        private const val META_PREFIX = "MYTUBE_META:"

        /** A bare absolute path, which is what `--print filepath` emits. */
        private val ABSOLUTE_PATH = Regex("""^/.+""")
        private val DESTINATION = Regex("""^\[download]\s+Destination:\s+(.+)$""")
        private val MERGER = Regex("""^\[Merger]\s+Merging formats into\s+"(.+)"$""")

        /**
         * Failure signatures that a newer yt-dlp typically resolves. Kept
         * narrow so an ordinary private or region-locked video is not
         * mislabeled as fixable.
         */
        private val UPGRADE_HINTS = listOf(
            "no such option",
            "ambiguous option",
            "unable to extract",
            "requested format is not available",
            "sign in to confirm",
            "not a bot",
            "nsig",
            "signature extraction failed",
            "http error 403",
        )
    }

    private val methodChannel = MethodChannel(messenger, METHOD_CHANNEL)
    private val eventChannel = EventChannel(messenger, EVENT_CHANNEL)
    private val main = Handler(Looper.getMainLooper())

    /**
     * Single-threaded on purpose: the Dart queue runs one download at a
     * time, and serialising here means a stray concurrent request queues
     * rather than competing for bandwidth and CPU on a phone.
     */
    private val executor = Executors.newSingleThreadExecutor()

    /**
     * Probes run here instead, because the whole point of a probe is to
     * get ahead of the download. Resolving a stream URL on [executor]
     * would put it behind the very download it is trying to beat, and a
     * "play now" that waits out a ten-minute fetch is not one.
     *
     * Two threads, not one: a probe and a cancel-and-requeue can overlap
     * when the user is quick, and neither is long-running.
     */
    private val probeExecutor = Executors.newFixedThreadPool(2)

    /** The hardware video decoders, read once: they do not change. */
    private val hardwareDecoders: List<MediaCodecInfo> by lazy {
        MediaCodecList(MediaCodecList.REGULAR_CODECS).codecInfos.filter { info ->
            !info.isEncoder && if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                info.isHardwareAccelerated
            } else {
                // Before Android 10 a decoder cannot say; the software
                // ones are the platform's own, and named for it.
                !info.name.startsWith("OMX.google.") && !info.name.startsWith("c2.android.")
            }
        }
    }

    private var events: EventChannel.EventSink? = null

    @Volatile
    private var initialized = false

    @Volatile
    private var initError: String? = null

    init {
        methodChannel.setMethodCallHandler { call, result -> onMethod(call.method, call.arguments, result) }
        eventChannel.setStreamHandler(object : EventChannel.StreamHandler {
            override fun onListen(arguments: Any?, sink: EventChannel.EventSink?) {
                events = sink
            }

            override fun onCancel(arguments: Any?) {
                events = null
            }
        })
        // Unpacking the Python runtime touches the filesystem, so it must
        // not happen on the main thread. Kicking it off at construction
        // means the runtime is usually warm by the time the user queues
        // anything.
        submit { ensureInitialized() }
    }

    fun dispose() {
        methodChannel.setMethodCallHandler(null)
        eventChannel.setStreamHandler(null)
        executor.shutdown()
        probeExecutor.shutdown()
    }

    @Synchronized
    private fun ensureInitialized(): Boolean {
        if (initialized) return true
        return try {
            YoutubeDL.getInstance().init(context)
            // Without ffmpeg, yt-dlp cannot mux the separate video and
            // audio streams YouTube serves at its higher resolutions.
            FFmpeg.getInstance().init(context)
            initialized = true
            initError = null
            true
        } catch (e: YoutubeDLException) {
            Log.e(TAG, "failed to initialize yt-dlp", e)
            initError = e.message ?: "initialization failed"
            false
        } catch (e: Throwable) {
            // Throwable, not Exception: init() loads native libraries
            // and unpacks a Python runtime, so UnsatisfiedLinkError and
            // friends are real possibilities — and they are Errors, so
            // `catch (e: Exception)` lets them through. Uncaught on a
            // background thread, that kills the process, which looks to
            // the user like the app closing the instant it opens.
            Log.e(TAG, "failed to initialize yt-dlp", e)
            initError = e.message ?: e.toString()
            false
        }
    }

    /**
     * Runs [body] on the worker, guaranteeing nothing escapes the
     * thread. An uncaught Throwable on a plain executor reaches the
     * default handler and terminates the app.
     */
    private fun submit(body: () -> Unit) {
        runOn(executor, body)
    }

    /** As [submit], but on the pool that must not wait for a download. */
    private fun submitProbe(body: () -> Unit) {
        runOn(probeExecutor, body)
    }

    private fun runOn(on: ExecutorService, body: () -> Unit) {
        on.execute {
            try {
                body()
            } catch (e: Throwable) {
                Log.e(TAG, "background task failed", e)
            }
        }
    }

    private fun onMethod(method: String, args: Any?, result: MethodChannel.Result) {
        @Suppress("UNCHECKED_CAST")
        val map = args as? Map<String, Any?> ?: emptyMap()
        when (method) {
            "isAvailable" -> submit {
                val ok = ensureInitialized()
                main.post { result.success(ok) }
            }

            "version" -> submit {
                val version = if (ensureInitialized()) YoutubeDL.getInstance().version(context) else null
                main.post { result.success(version) }
            }

            "update" -> submit { runUpdate(result) }

            "download" -> {
                val id = map["id"] as? String
                val url = map["url"] as? String
                val directory = map["directory"] as? String
                if (id == null || url == null || directory == null) {
                    result.error("bad_args", "id, url and directory are required", null)
                    return
                }
                val audioOnly = map["audioOnly"] as? Boolean ?: false
                // Dart owns the format sort so both platforms fetch the
                // same thing; fall back to the old spec if it is absent.
                val sort = map["sort"] as? String
                // A size the player asked for by name; null for the queue.
                val format = map["format"] as? String
                submit { runDownload(id, url, directory, audioOnly, sort, format, result) }
            }

            "streamUrl" -> {
                val url = map["url"] as? String
                val format = map["format"] as? String
                // A list, not one argument per template: Dart decides what
                // a preview asks for, and passing the whole set through
                // means this side cannot be short one the way it was when
                // it took each template by name.
                val prints = (map["prints"] as? List<*>)?.filterIsInstance<String>()
                if (url == null || format == null || prints.isNullOrEmpty()) {
                    result.error("bad_args", "url, format and prints are required", null)
                    return
                }
                submitProbe { runStreamUrl(url, format, prints, result) }
            }

            // Which of the formats a video is offered in this phone can
            // decode in hardware: one answer per format, in order.
            "decodable" -> {
                val formats = (map["formats"] as? List<*>)?.filterIsInstance<Map<*, *>>()
                if (formats == null) {
                    result.error("bad_args", "formats is required", null)
                    return
                }
                submitProbe {
                    val answers = formats.map { f ->
                        val mime = f["mime"] as? String
                        val width = (f["width"] as? Number)?.toInt()
                        val height = (f["height"] as? Number)?.toInt()
                        val fps = (f["fps"] as? Number)?.toDouble() ?: 30.0
                        mime != null && width != null && height != null &&
                            decodes(mime, width, height, fps)
                    }
                    main.post { result.success(answers) }
                }
            }

            "expand" -> {
                val url = map["url"] as? String
                val template = map["template"] as? String
                val limit = (map["limit"] as? Number)?.toInt()
                if (url == null || template == null || limit == null) {
                    result.error("bad_args", "url, template and limit are required", null)
                    return
                }
                submit { runExpand(url, template, limit, result) }
            }

            // Cancellation must not wait behind the running download on
            // the executor — that is the very thing it is trying to stop.
            "cancel" -> {
                val id = map["id"] as? String
                if (id == null) {
                    result.error("bad_args", "id is required", null)
                } else {
                    val stopped = try {
                        YoutubeDL.getInstance().destroyProcessById(id)
                    } catch (e: Throwable) {
                        Log.w(TAG, "cancel failed for $id", e)
                        false
                    }
                    result.success(stopped)
                }
            }

            else -> result.notImplemented()
        }
    }

    private fun runUpdate(result: MethodChannel.Result) {
        if (!ensureInitialized()) {
            main.post { result.error("unavailable", initError ?: "yt-dlp is not available", null) }
            return
        }
        try {
            val status = YoutubeDL.getInstance().updateYoutubeDL(context, YoutubeDL.UpdateChannel.STABLE)
            val version = YoutubeDL.getInstance().version(context)
            val message = when (status) {
                YoutubeDL.UpdateStatus.DONE -> "Updated yt-dlp to ${version ?: "the latest release"}."
                YoutubeDL.UpdateStatus.ALREADY_UP_TO_DATE -> "yt-dlp is already up to date (${version ?: "unknown"})."
                else -> "Update finished."
            }
            main.post { result.success(message) }
        } catch (e: Throwable) {
            Log.e(TAG, "update failed", e)
            main.post { result.error("update_failed", e.message ?: e.toString(), null) }
        }
    }

    /**
     * Resolves a URL the player can open right now, fetching no media.
     *
     * `--print` implies `--simulate`, so this is a metadata round trip of
     * about a second against a download measured in minutes. Dart owns
     * the format selector and the print templates, and parses the
     * output, for the same reason it owns them for a playlist: the two
     * platforms must not drift on what a preview is.
     */
    /**
     * Whether a hardware decoder plays [mime] at this size and rate,
     * either way up. mpv decodes anything else on the CPU, which is no
     * way to watch 4K.
     */
    private fun decodes(mime: String, width: Int, height: Int, fps: Double): Boolean =
        hardwareDecoders.any { info ->
            val type = info.supportedTypes.firstOrNull { it.equals(mime, ignoreCase = true) }
                ?: return@any false
            val video = try {
                info.getCapabilitiesForType(type).videoCapabilities
            } catch (e: IllegalArgumentException) {
                null
            } ?: return@any false
            video.areSizeAndRateSupported(width, height, fps) ||
                video.areSizeAndRateSupported(height, width, fps)
        }

    private fun runStreamUrl(
        url: String,
        format: String,
        prints: List<String>,
        result: MethodChannel.Result,
    ) {
        if (!ensureInitialized()) {
            main.post { result.error("unavailable", initError ?: "yt-dlp is not available", null) }
            return
        }
        try {
            val request = YoutubeDLRequest(url)
            request.addOption("--no-playlist")
            request.addOption("--no-warnings")
            request.addOption("-f", format)
            for (template in prints) request.addOption("--print", template)

            val response = YoutubeDL.getInstance().execute(request)
            main.post { result.success(response.out) }
        } catch (e: Throwable) {
            val detail = e.message ?: e.toString()
            val code = if (UPGRADE_HINTS.any { detail.lowercase().contains(it) }) {
                "upgrade_suggested"
            } else {
                "failed"
            }
            // Not logged as an error: failing to preview is routine and
            // costs the user nothing but the wait they would have had.
            Log.i(TAG, "streamUrl failed for $url: $detail")
            main.post { result.error(code, detail.takeLast(1000), null) }
        }
    }

    /**
     * Lists a playlist without downloading it.
     *
     * Dart owns the output template and does the parsing, exactly as it
     * owns the format sort for downloads — the two platforms must agree
     * on what a playlist entry looks like, and one parser is the only way
     * to be sure they do. This side just runs yt-dlp and hands back the
     * raw stdout.
     */
    private fun runExpand(url: String, template: String, limit: Int, result: MethodChannel.Result) {
        if (!ensureInitialized()) {
            main.post { result.error("unavailable", initError ?: "yt-dlp is not available", null) }
            return
        }
        try {
            val request = YoutubeDLRequest(url)
            request.addOption("--flat-playlist")
            request.addOption("--no-warnings")
            // One private entry must not cost the user the whole list.
            request.addOption("--ignore-errors")
            // One past the cap, so Dart can tell a full list from a
            // truncated one without counting the whole playlist.
            request.addOption("--playlist-end", limit + 1)
            request.addOption("--print", template)

            val response = YoutubeDL.getInstance().execute(request)
            main.post { result.success(response.out) }
        } catch (e: Throwable) {
            val detail = e.message ?: e.toString()
            val code = if (UPGRADE_HINTS.any { detail.lowercase().contains(it) }) {
                "upgrade_suggested"
            } else {
                "failed"
            }
            Log.e(TAG, "expand failed for $url", e)
            main.post { result.error(code, detail.takeLast(1000), null) }
        }
    }

    private fun runDownload(
        id: String,
        url: String,
        directory: String,
        audioOnly: Boolean,
        sort: String?,
        format: String?,
        result: MethodChannel.Result,
    ) {
        if (!ensureInitialized()) {
            main.post { result.error("unavailable", initError ?: "yt-dlp is not available", null) }
            return
        }
        try {
            File(directory).mkdirs()
            val request = buildRequest(url, directory, audioOnly, sort, format)

            val response = YoutubeDL.getInstance().execute(request, id) { progress, etaSeconds, line ->
                emit(
                    mapOf(
                        "id" to id,
                        "progress" to progress.toDouble(),
                        "eta" to etaSeconds,
                        "line" to line,
                    )
                )
            }

            val parsed = parseOutput(response.out)
            val file = parsed.filePath?.let { File(it) }
            if (file == null || !file.exists()) {
                main.post {
                    result.error(
                        "no_output",
                        "yt-dlp finished but produced no file.\n${response.err.takeLast(500)}",
                        null,
                    )
                }
                return
            }
            main.post {
                result.success(
                    mapOf(
                        "filePath" to file.absolutePath,
                        "title" to (parsed.title ?: file.nameWithoutExtension),
                        "videoId" to parsed.videoId,
                        "durationSeconds" to parsed.durationSeconds,
                        "fileSizeBytes" to file.length(),
                        "webpageUrl" to parsed.webpageUrl,
                    )
                )
            }
        } catch (e: YoutubeDL.CanceledException) {
            main.post { result.error("cancelled", "Download cancelled", null) }
        } catch (e: InterruptedException) {
            main.post { result.error("cancelled", "Download cancelled", null) }
        } catch (e: Throwable) {
            val detail = e.message ?: e.toString()
            val code = if (UPGRADE_HINTS.any { detail.lowercase().contains(it) }) {
                "upgrade_suggested"
            } else {
                "failed"
            }
            Log.e(TAG, "download failed for $url", e)
            main.post { result.error(code, detail.takeLast(1000), null) }
        }
    }

    /**
     * Mirrors the desktop backend's argument list so both platforms land
     * on the same file naming, the same stream choices, and the same
     * printed metadata contract.
     */
    private fun buildRequest(
        url: String,
        directory: String,
        audioOnly: Boolean,
        sort: String?,
        format: String?,
    ): YoutubeDLRequest {
        val request = YoutubeDLRequest(url)
        request.addOption("--no-playlist")
        request.addOption("--no-warnings")
        request.addOption("--no-mtime")
        request.addOption("--print", "after_move:filepath")
        // Title last, and everything before it positional: a tab is the
        // separator and a title is the one field that can contain one, so
        // anything after it would be shifted by a title that did. Must
        // match YtdlpProcessBackend's template exactly.
        request.addOption(
            "--print",
            "before_dl:$META_PREFIX%(id)s\t%(duration)s\t%(webpage_url)s\t%(title)s",
        )
        // `--print` implies --simulate and --quiet; both have to be undone
        // or nothing is downloaded and nothing is printed.
        request.addOption("--no-simulate")
        request.addOption("--no-quiet")
        request.addOption("-o", "$directory/%(title).200B [%(id)s].%(ext)s")
        if (audioOnly) {
            request.addOption("-f", "bestaudio/best")
            // `lang` leads the fallbacks for the same reason it leads
            // the specs Dart sends: without it a `-S` field outranks
            // yt-dlp's own language sort, and an AI dub wins over the
            // soundtrack the video was published with.
            request.addOption("-S", sort ?: "lang,ext:m4a:mp4,acodec:m4a")
        } else {
            request.addOption("-f", format ?: "bestvideo+bestaudio/best")
            request.addOption("-S", sort ?: "lang,ext:mp4:m4a,acodec:m4a")
            request.addOption("--merge-output-format", "mp4")
        }
        return request
    }

    private data class Parsed(
        val filePath: String?,
        val title: String?,
        val videoId: String?,
        val durationSeconds: Int?,
        val webpageUrl: String?,
    )

    /**
     * Pulls the result out of yt-dlp's stdout. The `after_move:filepath`
     * print is authoritative; the Merger and Destination lines are
     * fallbacks for versions that print differently.
     */
    private fun parseOutput(out: String): Parsed {
        var printed: String? = null
        var merger: String? = null
        var destination: String? = null
        var meta: String? = null

        for (raw in out.lineSequence()) {
            val line = raw.trim()
            if (line.isEmpty()) continue

            val mergerMatch = MERGER.find(line)
            val destinationMatch = DESTINATION.find(line)
            when {
                line.startsWith(META_PREFIX) -> meta = line.removePrefix(META_PREFIX)
                mergerMatch != null -> merger = mergerMatch.groupValues[1].trim()
                destinationMatch != null -> destination = destinationMatch.groupValues[1].trim()
                // Matching the absolute-path shape rather than "not a
                // bracketed status line" keeps yt-dlp's unbracketed
                // chatter out of the result.
                ABSOLUTE_PATH.matches(line) -> printed = line
            }
        }

        // yt-dlp renders absent fields as the literal "NA".
        val fields = meta?.split('\t').orEmpty()
        fun field(i: Int): String? =
            fields.getOrNull(i)?.trim()?.takeIf { it.isNotEmpty() && it != "NA" }

        // The title is whatever remains after the third tab, however many
        // tabs it holds.
        val title = fields.drop(3).joinToString("\t").trim()
        return Parsed(
            filePath = printed ?: merger ?: destination,
            videoId = field(0),
            durationSeconds = field(1)?.toDoubleOrNull()?.toInt(),
            webpageUrl = field(2),
            title = title.takeIf { it.isNotEmpty() && it != "NA" },
        )
    }

    private fun emit(event: Map<String, Any?>) {
        main.post { events?.success(event) }
    }
}
