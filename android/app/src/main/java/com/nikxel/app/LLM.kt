package com.nikxel.app

import android.content.Context
import android.net.nsd.NsdManager
import android.net.nsd.NsdServiceInfo
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import com.google.mlkit.genai.common.DownloadStatus
import com.google.mlkit.genai.common.FeatureStatus
import com.google.mlkit.genai.prompt.Generation
import kotlinx.coroutines.CancellableContinuation
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.currentCoroutineContext
import kotlinx.coroutines.ensureActive
import kotlinx.coroutines.suspendCancellableCoroutine
import kotlinx.coroutines.withContext
import kotlinx.coroutines.withTimeoutOrNull
import org.json.JSONArray
import org.json.JSONObject
import java.net.HttpURLConnection
import java.net.URL
import kotlin.coroutines.resume

/** One turn of a chat, for any engine. */
data class ChatTurn(
    val role: String,
    val text: String,
    /** When it was said (epoch ms); 0 for turns saved before this was kept. Mac and Gemini see it, so an old answer isn't read as today's. */
    val at: Long = System.currentTimeMillis(),
) {
    val isUser: Boolean get() = role == "user"
    /** "[Fri 11 Dec 10:02] User: ..." for the one-shot engines. */
    fun stamped(max: Int = Int.MAX_VALUE): String {
        val whenSaid = if (at > 0) java.text.SimpleDateFormat("EEE d MMM HH:mm", java.util.Locale.US).format(java.util.Date(at)) else "earlier"
        return "[$whenSaid] " + (if (isUser) "User: " else "Nikxel: ") + text.take(max)
    }
}

/**
 * Claude through the Messages API with the user's own key: plain HTTP +
 * server-sent events, the same request the iPhone app makes.
 */
object Claude {
    private const val ENDPOINT = "https://api.anthropic.com/v1/messages"

    private fun open(key: String, model: String, body: JSONObject): HttpURLConnection {
        if (key.isEmpty()) throw AppError("Add your Claude API key in Settings first.")
        val c = URL(ENDPOINT).openConnection() as HttpURLConnection
        c.requestMethod = "POST"
        c.connectTimeout = 30_000
        c.readTimeout = 600_000
        c.doOutput = true
        c.setRequestProperty("content-type", "application/json")
        c.setRequestProperty("x-api-key", key)
        c.setRequestProperty("anthropic-version", "2026-10-21")
        // If a safety classifier declines, the API re-runs the request on a fallback
        // model inside the same call. Haiku has no server-side fallback.
        if (!model.contains("haiku")) {
            c.setRequestProperty("anthropic-beta", "server-side-fallback-2026-07-01")
            body.put("fallbacks", "default")
        }
        c.outputStream.use { it.write(body.toString().toByteArray()) }
        if (c.responseCode != 200) {
            val raw = runCatching { c.errorStream?.bufferedReader()?.readText() }.getOrNull() ?: ""
            throw AppError(errorMessage(c.responseCode, raw))
        }
        return c
    }

    /** Streams the reply, calling `onText` with the whole text so far each time it grows. */
    suspend fun stream(key: String, model: String, system: String, turns: List<ChatTurn>, effort: String = "medium",
                       maxTokens: Int = 64_000, onText: (String) -> Unit = {}): String = withContext(Dispatchers.IO) {
        val body = JSONObject().put("model", model).put("max_tokens", maxTokens).put("stream", true).put("system", system)
            .put("messages", JSONArray(turns.map { JSONObject().put("role", it.role).put("content", it.text) }))
            .put("output_config", JSONObject().put("effort", effort))
        val c = open(key, model, body)
        val text = StringBuilder()
        try {
            c.inputStream.bufferedReader().useLines { lines ->
                for (line in lines) {
                    currentCoroutineContext().ensureActive()
                    if (!line.startsWith("data:")) continue
                    val obj = runCatching { JSONObject(line.drop(5).trim()) }.getOrNull() ?: continue
                    when (obj.optString("type")) {
                        "content_block_delta" -> {
                            val d = obj.optJSONObject("delta")
                            if (d?.optString("type") == "text_delta") {
                                text.append(d.optString("text"))
                                onText(text.toString())
                            }
                        }
                        "message_delta" -> if (obj.optJSONObject("delta")?.optString("stop_reason") == "refusal") {
                            throw AppError("Claude declined to answer this one.")
                        }
                        "error" -> throw AppError("Claude: ${obj.optJSONObject("error")?.optString("message") ?: "the stream failed"}.")
                    }
                }
            }
        } finally { c.disconnect() }
        text.toString()
    }

    suspend fun complete(key: String, model: String, system: String, prompt: String, effort: String = "medium"): String =
        stream(key, model, system, listOf(ChatTurn("user", prompt)), effort)

    /**
     * A chat turn that may call tools: streams text as it comes, runs the tools the
     * model asks for, feeds the results back, and repeats (at most ten rounds).
     */
    suspend fun agent(key: String, model: String, system: String, turns: List<ChatTurn>, tools: JSONArray,
                      onText: (String) -> Unit, onTool: (String) -> Unit): String = withContext(Dispatchers.IO) {
        val messages = JSONArray(turns.map { JSONObject().put("role", it.role).put("content", it.text) })
        var shown = ""
        repeat(10) {
            val body = JSONObject().put("model", model).put("max_tokens", 16_000).put("stream", true).put("system", system)
                .put("messages", messages).put("tools", tools).put("output_config", JSONObject().put("effort", "low"))
            val c = open(key, model, body)
            // Blocks in order: text, or tool_use with its JSON arriving in pieces.
            val blocks = mutableListOf<JSONObject>()
            val json = mutableMapOf<Int, StringBuilder>()
            var stop = ""
            val prefix = if (shown.isEmpty()) "" else shown + "\n\n"
            val roundText = StringBuilder()
            try {
                c.inputStream.bufferedReader().useLines { lines ->
                    for (line in lines) {
                        currentCoroutineContext().ensureActive()
                        if (!line.startsWith("data:")) continue
                        val obj = runCatching { JSONObject(line.drop(5).trim()) }.getOrNull() ?: continue
                        when (obj.optString("type")) {
                            "content_block_start" -> {
                                val i = obj.optInt("index", blocks.size)
                                val b = obj.optJSONObject("content_block") ?: JSONObject()
                                if (b.optString("type") == "tool_use") { json[i] = StringBuilder(); onTool(b.optString("name")) }
                                if (b.optString("type") == "text") b.put("text", "")
                                while (blocks.size <= i) blocks += JSONObject()
                                blocks[i] = b
                            }
                            "content_block_delta" -> {
                                val i = obj.optInt("index", 0)
                                val d = obj.optJSONObject("delta") ?: continue
                                if (i >= blocks.size) continue
                                when {
                                    d.optString("type") == "text_delta" -> {
                                        blocks[i].put("text", blocks[i].optString("text") + d.optString("text"))
                                        roundText.append(d.optString("text"))
                                        onText(prefix + roundText)
                                    }
                                    d.optString("type") == "input_json_delta" -> json.getOrPut(i) { StringBuilder() }.append(d.optString("partial_json"))
                                    d.has("signature") -> blocks[i].put("signature", d.optString("signature"))
                                    d.has("thinking") -> blocks[i].put("thinking", blocks[i].optString("thinking") + d.optString("thinking"))
                                }
                            }
                            "message_delta" -> obj.optJSONObject("delta")?.optString("stop_reason")?.takeIf { it.isNotEmpty() && it != "null" }?.let { stop = it }
                            "error" -> throw AppError("Claude: ${obj.optJSONObject("error")?.optString("message") ?: "the stream failed"}.")
                        }
                    }
                }
            } finally { c.disconnect() }
            for ((i, raw) in json) if (i < blocks.size) {
                blocks[i].put("input", runCatching { JSONObject(raw.toString().ifEmpty { "{}" }) }.getOrDefault(JSONObject()))
            }
            val kept = blocks.filter { it.length() > 0 && !(it.optString("type") == "text" && it.optString("text").isEmpty()) }
            if (roundText.isNotBlank()) shown = prefix + roundText
            if (stop == "refusal") throw AppError("Claude declined to answer this one.")
            if (stop != "tool_use") return@withContext shown

            messages.put(JSONObject().put("role", "assistant").put("content", JSONArray(kept)))
            val results = JSONArray()
            for (b in kept.filter { it.optString("type") == "tool_use" }) {
                val name = b.optString("name")
                onTool(name)
                val out = ChatTools.run(name, b.optJSONObject("input") ?: JSONObject())
                results.put(JSONObject().put("type", "tool_result").put("tool_use_id", b.optString("id"))
                    .put("content", out).put("is_error", out.startsWith("Error:")))
            }
            onTool("")
            messages.put(JSONObject().put("role", "user").put("content", results))
        }
        shown
    }

    fun errorMessage(status: Int, body: String): String {
        val msg = runCatching { JSONObject(body).optJSONObject("error")?.optString("message") }.getOrNull()
        return when (status) {
            401 -> "Claude didn't accept the API key. Check it in Settings."
            403 -> "This API key isn't allowed to use that model."
            429 -> "Claude is rate-limiting this key. Try again in a minute."
            in 500..599 -> "Claude is overloaded right now. Try again shortly."
            else -> "Claude error $status${msg?.let { ": $it" } ?: ""}."
        }
    }
}

/**
 * "Use my Mac": the AI work goes to the user's own Mac, where Nikxel runs it through
 * Claude Code (no API key, no server). The Mac advertises itself on the Wi-Fi as
 * _nikxel._tcp (src/PhoneBridge.swift); the phone pairs once with the 6-digit code
 * the Mac shows, and keeps the token it gets back.
 */
object MacBridge {
    private const val TYPE = "_nikxel._tcp"
    private const val PORT = 47121

    /** Names of the Macs running Nikxel seen on the Wi-Fi. */
    var macs by mutableStateOf(listOf<String>())
        private set
    var searching by mutableStateOf(false)
        private set
    var lastError by mutableStateOf<String?>(null)

    private val found = mutableMapOf<String, NsdServiceInfo>()
    private var listener: NsdManager.DiscoveryListener? = null
    private val nsd get() = Paths.app.getSystemService(Context.NSD_SERVICE) as NsdManager

    val isPaired: Boolean get() = Settings.macToken.isNotEmpty() && Settings.macName.isNotEmpty()

    fun forget() { Settings.macToken = ""; Settings.macName = ""; Settings.macHost = "" }

    /** Looks for Macs running Nikxel on this Wi-Fi. */
    fun search() {
        stopSearching()
        searching = true
        val l = object : NsdManager.DiscoveryListener {
            override fun onDiscoveryStarted(type: String) {}
            override fun onDiscoveryStopped(type: String) {}
            override fun onStartDiscoveryFailed(type: String, code: Int) { searching = false }
            override fun onStopDiscoveryFailed(type: String, code: Int) {}
            override fun onServiceFound(info: NsdServiceInfo) {
                synchronized(found) { found[info.serviceName] = info }
                macs = synchronized(found) { found.keys.sorted() }
            }
            override fun onServiceLost(info: NsdServiceInfo) {
                synchronized(found) { found.remove(info.serviceName) }
                macs = synchronized(found) { found.keys.sorted() }
            }
        }
        listener = l
        runCatching { nsd.discoverServices(TYPE, NsdManager.PROTOCOL_DNS_SD, l) }.onFailure { searching = false }
    }

    fun stopSearching() {
        listener?.let { runCatching { nsd.stopServiceDiscovery(it) } }
        listener = null
        searching = false
    }

    private fun isAddress(s: String) = s.contains(".") && s.all { it.isDigit() || it == '.' || it == ':' }

    /** A Bonjour name to "host:port"; an address typed from the Mac's pairing window as it is. */
    @Suppress("DEPRECATION")
    private suspend fun resolve(mac: String): String? {
        if (isAddress(mac)) return if (mac.contains(":")) mac else "$mac:$PORT"
        if (synchronized(found) { found[mac] } == null) {
            if (listener == null) search()
            withTimeoutOrNull(4_000) { while (synchronized(found) { found[mac] } == null) kotlinx.coroutines.delay(150) }
        }
        val info = synchronized(found) { found[mac] } ?: return null
        return withTimeoutOrNull(5_000) {
            suspendCancellableCoroutine { cont: CancellableContinuation<String?> ->
                runCatching {
                    nsd.resolveService(info, object : NsdManager.ResolveListener {
                        override fun onResolveFailed(i: NsdServiceInfo, code: Int) { if (cont.isActive) cont.resume(null) }
                        override fun onServiceResolved(i: NsdServiceInfo) {
                            val host = i.host?.hostAddress
                            if (cont.isActive) cont.resume(host?.let { "${if (it.contains(":")) "[$it]" else it}:${i.port}" })
                        }
                    })
                }.onFailure { if (cont.isActive) cont.resume(null) }
            }
        }
    }

    suspend fun pair(mac: String, code: String): Boolean {
        lastError = null
        return try {
            val host = resolve(mac) ?: throw AppError(notFound(mac))
            val r = post(host, "/pair", JSONObject().put("code", code), 15_000, mac)
            val t = r.optString("token").ifEmpty { throw AppError(r.optString("error").ifEmpty { "Pairing failed." }) }
            Settings.macToken = t
            Settings.macName = if (isAddress(mac)) r.optString("name").ifEmpty { mac } else mac
            Settings.macHost = host
            // The same code also signs the phone in to the Mac's Nikxel account, when the Mac is in one.
            r.optString("accountCode").takeIf { it.isNotEmpty() && !Account.signedIn }?.let { Account.pair(it) }
            true
        } catch (e: Exception) {
            lastError = e.userMessage()
            false
        }
    }

    /** A code from the computer typed where an account code goes: pair with the first Mac on the
     *  Wi-Fi (which signs in too). null when that worked, else what to tell the user. */
    suspend fun pairAny(code: String): String? {
        if (macs.isEmpty()) {
            search()
            withTimeoutOrNull(3_000) { while (macs.isEmpty()) kotlinx.coroutines.delay(150) }
        }
        val m = macs.firstOrNull() ?: return null
        return if (pair(m, code)) null else lastError
    }

    /** Is the paired Mac on this Wi-Fi with Nikxel open right now? */
    suspend fun reachable(): Boolean {
        if (!isPaired) return false
        return runCatching { call("/ping", JSONObject().put("token", Settings.macToken), 4_000).optBoolean("ok") }.getOrDefault(false)
    }

    suspend fun complete(system: String, prompt: String, kind: String = "phone"): String {
        if (!isPaired) throw AppError("Pair your Mac first: Settings › Who writes the notes › Use my Mac.")
        val r = call("/complete", JSONObject().put("token", Settings.macToken).put("system", system)
            .put("prompt", prompt).put("kind", kind), 600_000)
        if (r.has("text")) return r.optString("text").trim()
        throw AppError(r.optString("error").ifEmpty { "The Mac didn't answer." })
    }

    private fun notFound(mac: String) = "Can't reach $mac. Check that the Mac is awake, on the same Wi-Fi, and Nikxel is open on it."

    /** Tries the address the Mac had last time; when that fails, finds it on the Wi-Fi again. */
    private suspend fun call(path: String, body: JSONObject, timeout: Int): JSONObject {
        val name = Settings.macName
        val known = Settings.macHost
        if (known.isNotEmpty()) {
            try { return post(known, path, body, timeout, name) } catch (e: AppError) {
                if (e.message?.startsWith("Can't reach") != true) throw e
            }
        }
        val host = resolve(name)?.takeIf { it != known } ?: throw AppError(notFound(name))
        Settings.macHost = host
        return post(host, path, body, timeout, name)
    }

    private suspend fun post(host: String, path: String, body: JSONObject, timeout: Int, name: String): JSONObject =
        withContext(Dispatchers.IO) {
            val bytes = body.toString().toByteArray()
            val c = try {
                (URL("http://$host$path").openConnection() as HttpURLConnection).apply {
                    requestMethod = "POST"
                    connectTimeout = 4_000
                    readTimeout = timeout
                    doOutput = true
                    setRequestProperty("Content-Type", "application/json")
                    setFixedLengthStreamingMode(bytes.size)
                    outputStream.use { it.write(bytes) }
                }
            } catch (e: Exception) { throw AppError(notFound(name)) }
            try {
                JSONObject(c.inputStream.bufferedReader().readText())
            } catch (e: java.net.SocketTimeoutException) {
                throw AppError(if (timeout > 30_000) "The Mac took too long to answer." else notFound(name))
            } catch (e: org.json.JSONException) {
                throw AppError("The Mac sent back something Nikxel didn't understand. Update Nikxel on the Mac.")
            } catch (e: Exception) {
                throw AppError(notFound(name))
            } finally { c.disconnect() }
        }
}

/**
 * Gemini Nano through ML Kit's Prompt API: on the phone, free and private, but a
 * small model with a small window, so summaries go through Summarizer's
 * read-it-in-parts path. Only some phones have it (recent Pixels and flagships).
 */
object GeminiNano {
    /** A FeatureStatus, or -1 before the first check. */
    var status by mutableStateOf(-1)
        private set
    var downloading by mutableStateOf<String?>(null)
        private set

    private val client by lazy { Generation.getClient() }

    val isAvailable: Boolean get() = status == FeatureStatus.AVAILABLE
    /** This phone can run it (now, or once its model is downloaded). */
    val isSupported: Boolean get() = status == FeatureStatus.AVAILABLE || status == FeatureStatus.DOWNLOADABLE || status == FeatureStatus.DOWNLOADING

    suspend fun refresh(): Int {
        status = runCatching { client.checkStatus() }.getOrDefault(FeatureStatus.UNAVAILABLE)
        return status
    }

    /** Why it can't be used, in the user's words; null when it can. */
    val unavailableReason: String?
        get() = when (status) {
            FeatureStatus.AVAILABLE -> null
            FeatureStatus.DOWNLOADABLE -> "Gemini Nano needs to download its model first. Open Settings › Who writes the notes."
            FeatureStatus.DOWNLOADING -> "Gemini Nano is still downloading its model."
            else -> "This phone doesn't have Gemini Nano. Use your Mac or Claude instead."
        }

    /** Downloads the model; `status` is AVAILABLE when it returns true. */
    suspend fun download(): Boolean {
        downloading = "Starting…"
        var total = 0L
        val ok = runCatching {
            client.download().collect { s ->
                when (s) {
                    is DownloadStatus.DownloadStarted -> { total = s.bytesToDownload; downloading = "Downloading…" }
                    is DownloadStatus.DownloadProgress ->
                        downloading = if (total > 0) "Downloading… ${s.totalBytesDownloaded * 100 / total}%" else "Downloading…"
                    is DownloadStatus.DownloadFailed -> throw s.e
                    is DownloadStatus.DownloadCompleted -> {}
                }
            }
        }.isSuccess
        downloading = null
        refresh()
        return ok && isAvailable
    }

    suspend fun complete(system: String, prompt: String): String {
        if (status == -1) refresh()
        unavailableReason?.let { throw AppError(it) }
        val reply = try {
            client.generateContent(if (system.isEmpty()) prompt else "$system\n\n$prompt")
        } catch (e: Exception) {
            throw AppError("Gemini Nano couldn't finish (${e.message ?: e.javaClass.simpleName}). Try again, or switch to your Mac or Claude in Settings.")
        }
        return reply.candidates.firstOrNull()?.text?.trim().orEmpty()
    }
}

/** Picks the engine from Settings, so callers don't care which one runs. */
object LLM {
    val ready: Boolean get() = notReadyReason == null

    val notReadyReason: String?
        get() = when (Settings.engine) {
            Engine.gemini -> GeminiNano.unavailableReason
            Engine.mac -> if (MacBridge.isPaired) null else "Pair your Mac in Settings › Who writes the notes."
            Engine.claude -> if (Settings.claudeKey.isEmpty()) "Add your Claude API key in Settings, or choose Use my Mac." else null
        }

    suspend fun complete(system: String, prompt: String, kind: String = "phone"): String = when (Settings.engine) {
        Engine.gemini -> GeminiNano.complete(system, prompt)
        Engine.claude -> Claude.complete(Settings.claudeKey, Settings.claudeModel, system, prompt)
        Engine.mac -> MacBridge.complete(system, prompt, kind)
    }
}
