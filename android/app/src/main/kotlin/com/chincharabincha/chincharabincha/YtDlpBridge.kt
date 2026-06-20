package com.chincharabincha.chincharabincha

import android.app.Application
import android.content.Context
import android.os.Handler
import android.os.Looper
import com.yausername.youtubedl_android.YoutubeDL
import com.yausername.youtubedl_android.YoutubeDLException
import com.yausername.youtubedl_android.YoutubeDLRequest
import com.yausername.youtubedl_android.YoutubeDLResponse
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodChannel
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import java.io.File
import java.util.UUID
import java.util.concurrent.ConcurrentHashMap

/**
 * Bridges Flutter calls to the yt-dlp runtime bundled by
 * `io.github.junkfood02.youtubedl-android`.
 *
 * MethodChannel  `chinchararabincha/ytdlp`
 *   - init            : Extracts and initialises yt-dlp on first run (idempotent).
 *   - version         : Returns current yt-dlp version string.
 *   - update          : Downloads the latest yt-dlp Python source (via library's
 *                       own updater). Returns the new version.
 *   - search          : `ytsearchN:query` → JSON list of video metadata.
 *   - resolveAudio    : Returns best-audio direct stream URL + metadata for a
 *                       video ID.
 *   - downloadAudio   : Downloads the best-audio stream to a provided output
 *                       file; progress is streamed through the EventChannel.
 *   - cancelDownload  : Cancels an in-flight download by id.
 *
 * EventChannel `chinchararabincha/ytdlp_progress`
 *   Streams maps of the form:
 *     { "id": "<process id>", "progress": 0..1 (nullable), "etaSeconds": int? }
 */
class YtDlpBridge(
    private val appContext: Context,
    messenger: BinaryMessenger,
) : MethodChannel.MethodCallHandler, EventChannel.StreamHandler {

    companion object {
        private const val METHOD_CHANNEL = "chinchararabincha/ytdlp"
        private const val EVENT_CHANNEL = "chinchararabincha/ytdlp_progress"

        /**
         * Player-client sets tried in order when YouTube blocks us with the
         * "Sign in to confirm you're not a bot" wall. The first entry is
         * `null` = yt-dlp's built-in default pool (web,web_safari,ios,...).
         * Subsequent entries force alternate clients that don't need a PO
         * token and don't serve DRM streams.
         *   - mweb      : mobile web, low scrutiny by YouTube's antibot.
         *   - tv_simply : newer TV client that still returns HLS progressive.
         *   - ios       : iOS client, occasional throttling but non-DRM.
         */
        private val BOT_RECOVERY_CLIENTS: List<String?> = listOf(
            null,
            "mweb,tv_simply",
            "ios,mweb",
        )

        private fun isBotWall(message: String?): Boolean {
            val msg = (message ?: "").lowercase()
            return msg.contains("sign in to confirm") ||
                msg.contains("not a bot") ||
                msg.contains("confirm you") ||
                msg.contains("http error 403") ||
                msg.contains("http error 429") ||
                msg.contains("too many requests")
        }
    }

    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.IO)
    private val main = Handler(Looper.getMainLooper())
    private val methodChannel = MethodChannel(messenger, METHOD_CHANNEL).also {
        it.setMethodCallHandler(this)
    }
    private val eventChannel = EventChannel(messenger, EVENT_CHANNEL).also {
        it.setStreamHandler(this)
    }

    @Volatile private var initialized = false
    private var initJob: Job? = null

    private var events: EventChannel.EventSink? = null
    private val inflightProcessIds = ConcurrentHashMap<String, String>() // ourId -> ytdlpProcessId

    override fun onListen(arguments: Any?, sink: EventChannel.EventSink?) {
        events = sink
    }

    override fun onCancel(arguments: Any?) {
        events = null
    }

    private fun sendEvent(map: Map<String, Any?>) {
        main.post { events?.success(map) }
    }

    fun startEagerInit() {
        // Kick off yt-dlp init ASAP on a background thread so the first user
        // call finishes quickly. Safe to call multiple times.
        if (initJob == null || initJob?.isCompleted == true) {
            initJob = scope.launch { ensureInitialized() }
        }
    }

    private suspend fun ensureInitialized() {
        if (initialized) return
        withContext(Dispatchers.IO) {
            if (!initialized) {
                val app = (appContext.applicationContext as Application)
                YoutubeDL.getInstance().init(app)
                initialized = true
            }
        }
    }

    override fun onMethodCall(call: io.flutter.plugin.common.MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "init" -> launchAndReply(result) {
                ensureInitialized()
                mapOf("version" to safeVersion())
            }
            "version" -> launchAndReply(result) {
                ensureInitialized()
                mapOf("version" to safeVersion())
            }
            "update" -> launchAndReply(result) {
                ensureInitialized()
                YoutubeDL.getInstance().updateYoutubeDL(
                    appContext,
                    YoutubeDL.UpdateChannel._STABLE,
                )
                mapOf("version" to safeVersion())
            }
            "restart" -> launchAndReply(result) {
                forceReinitAndUpdate()
                mapOf("version" to safeVersion())
            }
            "search" -> {
                val query = call.argument<String>("query")
                val limit = call.argument<Int>("limit") ?: 20
                if (query.isNullOrBlank()) {
                    result.success(emptyList<Any>())
                    return
                }
                launchAndReply(result) { searchVideos(query, limit) }
            }
            "fetchMix" -> {
                val videoId = call.argument<String>("videoId")
                val limit = call.argument<Int>("limit") ?: 25
                if (videoId.isNullOrBlank()) {
                    result.error("ARG", "videoId is required", null)
                    return
                }
                launchAndReply(result) { fetchMix(videoId, limit) }
            }
            "resolveAudio" -> {
                val videoId = call.argument<String>("videoId")
                if (videoId.isNullOrBlank()) {
                    result.error("ARG", "videoId is required", null)
                    return
                }
                launchAndReply(result) { resolveAudio(videoId) }
            }
            "downloadAudio" -> {
                val videoId = call.argument<String>("videoId")
                val outputPath = call.argument<String>("outputPath")
                if (videoId.isNullOrBlank() || outputPath.isNullOrBlank()) {
                    result.error("ARG", "videoId and outputPath are required", null)
                    return
                }
                val id = call.argument<String>("id") ?: UUID.randomUUID().toString()
                launchAndReply(result) { downloadAudio(id, videoId, outputPath) }
            }
            "cancelDownload" -> {
                val id = call.argument<String>("id")
                if (id != null) {
                    inflightProcessIds[id]?.let { procId ->
                        try {
                            YoutubeDL.getInstance().destroyProcessById(procId)
                        } catch (_: Throwable) { /* best effort */ }
                    }
                    inflightProcessIds.remove(id)
                }
                result.success(true)
            }
            else -> result.notImplemented()
        }
    }

    private fun safeVersion(): String {
        return try {
            YoutubeDL.getInstance().version(appContext) ?: "unknown"
        } catch (e: Throwable) {
            "unknown"
        }
    }

    /**
     * Hard "restart" of the yt-dlp runtime: re-runs the native init (idempotent)
     * and forces a fresh pull of the latest yt-dlp Python source. This is the
     * recovery path the app triggers after a playback/download error, since a
     * stale yt-dlp is the most common cause of sudden extraction failures and
     * an update usually fixes them without needing to relaunch the app.
     */
    private suspend fun forceReinitAndUpdate() {
        withContext(Dispatchers.IO) {
            val app = (appContext.applicationContext as Application)
            try {
                YoutubeDL.getInstance().init(app)
                initialized = true
            } catch (e: Throwable) {
                android.util.Log.w("YtDlpBridge", "restart re-init failed: ${e.message}")
            }
            YoutubeDL.getInstance().updateYoutubeDL(
                appContext,
                YoutubeDL.UpdateChannel._STABLE,
            )
        }
    }

    /**
     * Builds a fresh yt-dlp request and runs it, retrying with successive
     * `youtube:player_client=` overrides whenever YouTube blocks us with the
     * antibot wall. Returns the first response with a zero exit code, or
     * rethrows the last error.
     */
    private fun executeWithClientRotation(
        tag: String,
        buildRequest: (clientOverride: String?) -> YoutubeDLRequest,
    ): YoutubeDLResponse {
        var lastError: Throwable? = null
        for ((idx, client) in BOT_RECOVERY_CLIENTS.withIndex()) {
            val req = buildRequest(client)
            try {
                val resp = YoutubeDL.getInstance().execute(req)
                if (resp.exitCode == 0) {
                    if (idx > 0) {
                        android.util.Log.i(
                            "YtDlpBridge",
                            "$tag succeeded on attempt ${idx + 1} with client='${client}'",
                        )
                    }
                    return resp
                }
                // yt-dlp returned non-zero but didn't throw; inspect stderr.
                val err = resp.err.orEmpty()
                if (!isBotWall(err)) {
                    return resp
                }
                android.util.Log.w(
                    "YtDlpBridge",
                    "$tag attempt ${idx + 1} (client=${client ?: "default"}) hit bot-wall; retrying. " +
                        "stderrHead=${err.take(200).replace('\n', ' ')}",
                )
                lastError = YoutubeDLException(err.ifBlank { "Non-zero exit: ${resp.exitCode}" })
            } catch (e: Throwable) {
                lastError = e
                if (!isBotWall(e.message)) throw e
                android.util.Log.w(
                    "YtDlpBridge",
                    "$tag attempt ${idx + 1} (client=${client ?: "default"}) threw bot-wall; retrying. " +
                        "msg=${e.message?.take(200)?.replace('\n', ' ')}",
                )
            }
        }
        throw lastError ?: YoutubeDLException("$tag: all client rotations failed")
    }

    /**
     * As [executeWithClientRotation] but for the ProgressCallback overload
     * used by [downloadAudio]. We rebuild the request per attempt so that the
     * --extractor-args option is set correctly each time.
     */
    private fun executeWithClientRotationProgress(
        tag: String,
        processId: String,
        callback: (Float, Long, String) -> Unit,
        buildRequest: (clientOverride: String?) -> YoutubeDLRequest,
    ): YoutubeDLResponse {
        var lastError: Throwable? = null
        for ((idx, client) in BOT_RECOVERY_CLIENTS.withIndex()) {
            val req = buildRequest(client)
            try {
                val resp = YoutubeDL.getInstance().execute(req, processId, callback)
                if (resp.exitCode == 0) return resp
                val err = resp.err.orEmpty()
                if (!isBotWall(err)) return resp
                android.util.Log.w(
                    "YtDlpBridge",
                    "$tag download attempt ${idx + 1} hit bot-wall; retrying.",
                )
                lastError = YoutubeDLException(err.ifBlank { "Non-zero exit: ${resp.exitCode}" })
            } catch (e: Throwable) {
                lastError = e
                if (!isBotWall(e.message)) throw e
                android.util.Log.w(
                    "YtDlpBridge",
                    "$tag download attempt ${idx + 1} threw bot-wall; retrying.",
                )
            }
        }
        throw lastError ?: YoutubeDLException("$tag: all client rotations failed")
    }

    /**
     * Applies common hardening flags (retries, request spacing, and optional
     * player_client override) to every yt-dlp call.
     */
    private fun applyCommonOptions(req: YoutubeDLRequest, clientOverride: String?) {
        if (clientOverride != null) {
            req.addOption("--extractor-args", "youtube:player_client=$clientOverride")
        }
        req.addOption("--retries", "3")
        req.addOption("--sleep-requests", "1")
    }

    private suspend fun searchVideos(query: String, limit: Int): List<Map<String, Any?>> {
        ensureInitialized()
        val response = executeWithClientRotation("search") { client ->
            val req = YoutubeDLRequest("ytsearch$limit:$query")
            req.addOption("--flat-playlist")
            req.addOption("--dump-json")
            req.addOption("--no-warnings")
            req.addOption("--skip-download")
            applyCommonOptions(req, client)
            req
        }
        val out = response.out.orEmpty()
        val results = mutableListOf<Map<String, Any?>>()
        for (line in out.lineSequence()) {
            val trimmed = line.trim()
            if (trimmed.isEmpty() || !trimmed.startsWith("{")) continue
            try {
                val json = org.json.JSONObject(trimmed)
                results.add(videoJsonToMap(json))
                if (results.size >= limit) break
            } catch (_: Throwable) {
                // Skip malformed lines.
            }
        }
        return results
    }

    /**
     * Fetches the "YouTube Mix" (radio / autoplay playlist) seeded by the
     * given video id. The playlist URL pattern `list=RD<video_id>` is what the
     * official YouTube clients use for autoplay, so yt-dlp can extract it
     * reliably with a flat-playlist call.
     */
    private suspend fun fetchMix(videoId: String, limit: Int): List<Map<String, Any?>> {
        android.util.Log.i("YtDlpBridge", "fetchMix ENTER videoId=$videoId limit=$limit")
        ensureInitialized()

        // Try a few URL shapes in order; YouTube is fickle and sometimes one
        // or another gets rejected. We return the first one that produces
        // entries.
        val urlCandidates = listOf(
            "https://www.youtube.com/watch?v=$videoId&list=RD$videoId",
            "https://music.youtube.com/watch?v=$videoId&list=RDAMVM$videoId",
            "https://www.youtube.com/playlist?list=RD$videoId",
        )

        var lastStderr = ""
        for ((idx, url) in urlCandidates.withIndex()) {
            android.util.Log.i(
                "YtDlpBridge",
                "fetchMix attempt ${idx + 1}/${urlCandidates.size} url=$url"
            )
            val response = try {
                executeWithClientRotation("fetchMix[${idx + 1}]") { client ->
                    val req = YoutubeDLRequest(url)
                    req.addOption("--yes-playlist")
                    req.addOption("--flat-playlist")
                    req.addOption("--dump-json")
                    req.addOption("--no-warnings")
                    req.addOption("--skip-download")
                    req.addOption("--playlist-end", (limit + 5).toString())
                    applyCommonOptions(req, client)
                    req
                }
            } catch (e: Throwable) {
                android.util.Log.w("YtDlpBridge", "fetchMix exec threw: ${e.message}")
                lastStderr = e.message.orEmpty()
                continue
            }
            val out = response.out.orEmpty()
            val err = response.err.orEmpty()
            lastStderr = err
            android.util.Log.i(
                "YtDlpBridge",
                "fetchMix url#${idx + 1} exit=${response.exitCode} " +
                    "stdoutLines=${out.lines().size} stderrHead=${err.take(240).replace('\n', ' ')}"
            )

            val parsed = parseMixEntries(out, videoId, limit)
            if (parsed.isNotEmpty()) {
                android.util.Log.i(
                    "YtDlpBridge",
                    "fetchMix url#${idx + 1} produced ${parsed.size} entries (DONE)"
                )
                return parsed
            } else {
                android.util.Log.w(
                    "YtDlpBridge",
                    "fetchMix url#${idx + 1} produced 0 entries; trying next"
                )
            }
        }

        android.util.Log.w(
            "YtDlpBridge",
            "fetchMix exhausted all URL candidates for $videoId; lastStderr='${lastStderr.take(240).replace('\n', ' ')}'"
        )
        return emptyList()
    }

    private fun parseMixEntries(
        stdout: String,
        seedVideoId: String,
        limit: Int,
    ): List<Map<String, Any?>> {
        val results = mutableListOf<Map<String, Any?>>()
        for (line in stdout.lineSequence()) {
            val trimmed = line.trim()
            if (trimmed.isEmpty() || !trimmed.startsWith("{")) continue
            try {
                val json = org.json.JSONObject(trimmed)
                val entryType = json.optString("_type", "")
                if (entryType == "playlist") continue
                val mapped = videoJsonToMap(json)
                val mappedId = mapped["id"] as? String
                if (mappedId.isNullOrBlank()) continue
                if (mappedId == seedVideoId) continue
                results.add(mapped)
                if (results.size >= limit) break
            } catch (_: Throwable) {
                // skip malformed line
            }
        }
        return results
    }

    private suspend fun resolveAudio(videoId: String): Map<String, Any?> {
        ensureInitialized()
        val url = "https://www.youtube.com/watch?v=$videoId"

        var lastError: Throwable? = null
        var info: com.yausername.youtubedl_android.mapper.VideoInfo? = null
        for ((idx, client) in BOT_RECOVERY_CLIENTS.withIndex()) {
            val req = YoutubeDLRequest(url)
            req.addOption(
                "-f",
                "bestaudio[protocol^=http][ext=m4a]/bestaudio[protocol^=http]/bestaudio",
            )
            req.addOption("--no-playlist")
            req.addOption("--skip-download")
            req.addOption("--no-warnings")
            applyCommonOptions(req, client)
            try {
                info = YoutubeDL.getInstance().getInfo(req)
                if (idx > 0) {
                    android.util.Log.i(
                        "YtDlpBridge",
                        "resolveAudio succeeded on attempt ${idx + 1} with client='${client}'",
                    )
                }
                break
            } catch (e: Throwable) {
                lastError = e
                if (!isBotWall(e.message)) throw e
                android.util.Log.w(
                    "YtDlpBridge",
                    "resolveAudio attempt ${idx + 1} (client=${client ?: "default"}) hit bot-wall; retrying.",
                )
            }
        }
        if (info == null) {
            throw lastError ?: YoutubeDLException("resolveAudio: all client rotations failed")
        }
        // Prefer the concrete selected format (requestedFormats[0]) to surface
        // accurate filesize / bitrate; fall back to the top-level fields.
        val selected = info.requestedFormats?.firstOrNull()
            ?: info.formats?.lastOrNull { !it.acodec.isNullOrEmpty() && it.acodec != "none" }

        val filesize: Long? = when {
            selected != null && selected.fileSize > 0L -> selected.fileSize
            selected != null && selected.fileSizeApproximate > 0L -> selected.fileSizeApproximate
            info.fileSize > 0L -> info.fileSize
            info.fileSizeApproximate > 0L -> info.fileSizeApproximate
            else -> null
        }
        val bitrate: Int? = when {
            selected != null && selected.abr > 0 -> selected.abr
            selected != null && selected.tbr > 0 -> selected.tbr
            else -> null
        }

        val resolvedId = info.id ?: videoId
        val thumb = info.thumbnail.takeUnless { it.isNullOrBlank() }
            ?: "https://i.ytimg.com/vi/$resolvedId/hqdefault.jpg"

        val map = mutableMapOf<String, Any?>()
        map["id"] = resolvedId
        map["title"] = info.title
        map["artist"] = info.uploader
        map["thumbnail"] = thumb
        map["durationMs"] = info.duration.toLong() * 1000L
        map["url"] = info.url
        map["ext"] = info.ext ?: selected?.ext ?: "m4a"
        map["filesize"] = filesize
        map["bitrateKbps"] = bitrate
        return map
    }

    private suspend fun downloadAudio(id: String, videoId: String, outputPath: String): Map<String, Any?> {
        ensureInitialized()
        val outFile = File(outputPath)
        outFile.parentFile?.mkdirs()
        if (outFile.exists()) {
            outFile.delete()
        }

        val url = "https://www.youtube.com/watch?v=$videoId"

        inflightProcessIds[id] = id
        try {
            val response = executeWithClientRotationProgress(
                tag = "downloadAudio",
                processId = id,
                callback = { progress, etaSeconds, _ ->
                    val pct = if (progress >= 0f) (progress / 100f).coerceIn(0f, 1f) else -1f
                    sendEvent(
                        mapOf(
                            "id" to id,
                            "progress" to if (pct < 0f) null else pct,
                            "etaSeconds" to etaSeconds,
                        )
                    )
                },
            ) { client ->
                val req = YoutubeDLRequest(url)
                req.addOption(
                    "-f",
                    "bestaudio[protocol^=http][ext=m4a]/bestaudio[protocol^=http]/bestaudio",
                )
                req.addOption("--no-playlist")
                req.addOption("--no-warnings")
                req.addOption("--no-part")
                req.addOption("-o", outputPath)
                applyCommonOptions(req, client)
                req
            }
            val exitCode = response.exitCode
            if (exitCode != 0) {
                throw YoutubeDLException("yt-dlp exited with code $exitCode\n${response.err}")
            }
        } finally {
            inflightProcessIds.remove(id)
        }

        val resolved = File(outputPath)
        if (!resolved.exists()) {
            // yt-dlp sometimes substitutes the extension (eg. webm vs m4a).
            // Try to locate the real output file in the same directory by stem.
            val parent = resolved.parentFile
            val stem = resolved.nameWithoutExtension
            val candidate = parent?.listFiles()?.firstOrNull { it.nameWithoutExtension == stem }
            if (candidate != null && candidate.exists()) {
                candidate.renameTo(resolved)
            }
        }
        if (!resolved.exists()) {
            throw YoutubeDLException("Output file not produced for $videoId at $outputPath")
        }
        return mapOf(
            "id" to videoId,
            "filePath" to resolved.absolutePath,
            "fileSizeBytes" to resolved.length(),
        )
    }

    private fun videoJsonToMap(json: org.json.JSONObject): Map<String, Any?> {
        val id = json.optString("id", "")
        val title = json.optString("title", "")
        val durationSecs = if (json.has("duration")) json.opt("duration") else null
        val durationMs = when (durationSecs) {
            is Number -> (durationSecs.toDouble() * 1000).toLong()
            else -> null
        }
        val rawThumb = json.optString("thumbnail", "")
        // --flat-playlist output rarely includes a thumbnail URL. YouTube's
        // "hqdefault" endpoint is stable for any public video id and gives us
        // a 480x360 JPG that renders nicely on the cards.
        val thumbnail = if (rawThumb.isNotBlank() && rawThumb != "null") {
            rawThumb
        } else if (id.isNotBlank()) {
            "https://i.ytimg.com/vi/$id/hqdefault.jpg"
        } else {
            null
        }
        val rawChannel = json.optString("uploader", json.optString("channel", ""))
        val channel = if (rawChannel.isNotBlank() && rawChannel != "null") rawChannel else null
        return mapOf(
            "id" to id,
            "title" to title,
            "artist" to channel,
            "thumbnail" to thumbnail,
            "durationMs" to durationMs,
        )
    }

    private fun <T> launchAndReply(result: MethodChannel.Result, block: suspend () -> T) {
        scope.launch {
            val reply: Any? = try {
                block()
            } catch (e: Throwable) {
                main.post { result.error(e.javaClass.simpleName, e.message ?: e.toString(), null) }
                return@launch
            }
            main.post { result.success(reply) }
        }
    }
}
