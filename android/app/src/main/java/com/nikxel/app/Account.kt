package com.nikxel.app

import android.content.Context
import android.content.Intent
import android.net.Uri
import android.util.Base64
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.currentCoroutineContext
import kotlinx.coroutines.withContext
import kotlinx.coroutines.withTimeout
import org.json.JSONArray
import org.json.JSONObject
import org.json.JSONTokener
import java.net.HttpURLConnection
import java.net.InetAddress
import java.net.ServerSocket
import java.net.URL
import java.net.URLDecoder
import java.security.MessageDigest
import java.security.SecureRandom
import java.time.format.DateTimeFormatter

/**
 * The user's Nikxel account: the same one as the desktop app, on the same server. Sign in
 * with Google, or with a pairing code from the dashboard; either gives this phone a device
 * token. Mirrors cloudSync.ts (Windows) and CloudSync.swift (Mac).
 *
 * DATA BOUNDARY, same as the desktop: what leaves the phone is Google's ID token at sign-in,
 * and a meeting's minutes minus its Client Summary when the user picks Share to project.
 * Never the transcript or the audio.
 */
object Account {
    const val SERVER = "https://api.nikxel.ai"
    val server: String get() = Settings.accountServer.ifBlank { SERVER }.trimEnd('/')
    val signedIn: Boolean get() = Settings.accountToken.isNotEmpty()

    data class Project(val id: String, val name: String)
    class Reply(val status: Int, val body: Any?) {
        val ok get() = status in 200..299
        val obj get() = body as? JSONObject
    }

    private const val UNREACHABLE = "Couldn't reach the Nikxel server. Check your internet, then try again."

    /** One call to the server; null when it can't be reached. */
    suspend fun call(method: String, path: String, body: JSONObject? = null, bearer: String? = Settings.accountToken.ifEmpty { null }): Reply? =
        withContext(Dispatchers.IO) {
            runCatching {
                val c = (URL(server + path).openConnection() as HttpURLConnection).apply {
                    requestMethod = method; connectTimeout = 15_000; readTimeout = 20_000
                    setRequestProperty("Accept", "application/json")
                    bearer?.let { setRequestProperty("Authorization", "Bearer $it") }
                    if (body != null) { doOutput = true; setRequestProperty("Content-Type", "application/json") }
                }
                if (body != null) c.outputStream.use { it.write(body.toString().toByteArray()) }
                val status = c.responseCode
                val text = runCatching { (if (status in 200..299) c.inputStream else c.errorStream)?.bufferedReader()?.readText() }.getOrNull().orEmpty()
                c.disconnect()
                Reply(status, runCatching { JSONTokener(text).nextValue() }.getOrNull())
            }.onFailure { android.util.Log.w("Nikxel", "account $method $path", it) }.getOrNull()
        }

    /**
     * Google's ID token for a device token. null when signed in, else what to tell the user.
     * `extra` starts an organization ({org_name}) or joins one ({invite}) when the account isn't in one.
     */
    suspend fun signIn(idToken: String, extra: Map<String, String> = emptyMap()): String? {
        val body = JSONObject(extra).put("id_token", idToken)
        val r = call("POST", "/api/auth/app", body, bearer = null) ?: return UNREACHABLE
        when (r.status) {
            401 -> return "Google couldn't confirm who you are. Try signing in again."
            403 -> return NOT_IN_ORG
            404 -> return "That invite link doesn't work any more. Ask your admin for a new one."
            503 -> return "Your organization's server isn't set up for Google sign-in yet. Use a pairing code for now."
        }
        val token = r.obj?.optString("deviceToken").orEmpty()
        if (!r.ok || token.isEmpty()) return "Sign-in didn't work${r.obj?.optString("error")?.takeIf { it.isNotEmpty() }?.let { " ($it)" } ?: ""}. Try again."
        save(token, r.obj?.optString("org").orEmpty())
        GoogleLogin.profile(idToken)?.let { (email, name) ->
            Settings.accountEmail = email
            if (Settings.userName.isBlank() && name.isNotBlank()) Settings.userName = name
        }
        fillOrg()
        LibrarySync.foreground()
        return null
    }
    const val NOT_IN_ORG = "Your Google account isn't in an organization yet. Start one, or paste the invite link your admin sent you."

    /** A pairing code from the dashboard for a device token. null when connected, else what to tell the user. */
    suspend fun pair(code: String): String? {
        val c = code.trim()
        if (c.isEmpty()) return "Type the 6-digit code from Nikxel on your computer."
        val r = call("POST", "/api/pair", JSONObject().put("code", c), bearer = null) ?: return UNREACHABLE
        val token = r.obj?.optString("deviceToken").orEmpty()
        if (!r.ok || token.isEmpty()) return "That code didn't work. Each code works once, for 10 minutes: on your computer, Organization › Connect your phone › New code, then type the new one."
        save(token, "")
        fillOrg()
        LibrarySync.foreground()
        return null
    }

    /** The invite code out of an invite link (…?join=<hex>), or what was pasted. */
    fun inviteCode(pasted: String): String = Regex("join=([0-9a-f]+)").find(pasted)?.groupValues?.get(1) ?: pasted.trim()

    private fun save(token: String, org: String) {
        Settings.accountToken = token
        Settings.orgId = ""
        Settings.orgName = org
        Settings.accountProjects = ""
        LibrarySync.reset()   // a new account starts its library sync from scratch
    }

    /** The organization's id and name, from GET /api/org. */
    suspend fun fillOrg() {
        val o = call("GET", "/api/org")?.obj?.optJSONObject("org") ?: return
        o.optString("id").takeIf { it.isNotEmpty() }?.let { Settings.orgId = it }
        o.optString("name").takeIf { it.isNotEmpty() }?.let { Settings.orgName = it }
    }

    /** The user's projects in the dashboard; the last good list when the server can't be reached. */
    suspend fun projects(): List<Project> {
        if (!signedIn) return emptyList()
        val r = call("GET", "/api/device/projects")
        if (r?.status == 401) { signOut(); throw AppError(DISCONNECTED) }
        (r?.body as? JSONArray)?.let { fresh ->
            Settings.accountProjects = fresh.toString()
            return parse(fresh)
        }
        return runCatching { parse(JSONArray(Settings.accountProjects)) }.getOrDefault(emptyList())
    }

    private fun parse(a: JSONArray): List<Project> = (0 until a.length()).mapNotNull { i ->
        val o = a.optJSONObject(i) ?: return@mapNotNull null
        val id = o.optString("id"); val name = o.optString("name")
        if (id.isEmpty() || name.isEmpty()) null else Project(id, name)
    }

    private const val DISCONNECTED = "This phone was disconnected from your organization. Sign in again in Settings."

    /** The minutes as shared to a project: everything but "## Client Summary", capped at 20000 characters. Never the transcript. */
    fun shareBody(md: String): String {
        var skipping = false
        return md.lines().filter { line ->
            if (line.startsWith("## ")) skipping = line.drop(3).trim().lowercase() == "client summary"
            !skipping
        }.joinToString("\n").take(20_000)
    }

    /** Sends a note's minutes to a project; sharing the same note again replaces it. null when sent, else what to tell the user. */
    suspend fun share(note: Note, project: Project): String? {
        // The note's time stamp, which survives a rename (its path doesn't, and would show the phone's folders).
        val id = "android-" + NoteName.stamp(note.file.nameWithoutExtension)
        val md = note.markdown
        // An unnamed note's title is only "Meeting"; its "# " heading says what it was about.
        val heading = md.lineSequence().firstOrNull { it.startsWith("# ") }?.drop(2)?.trim()
        val title = if (NoteName.isUnnamed(note.file.nameWithoutExtension) && !heading.isNullOrEmpty()) heading else note.title
        val body = JSONObject().put("meeting_id", id).put("title", title)
            .put("date", note.date.format(DateTimeFormatter.ISO_LOCAL_DATE)).put("body", shareBody(md))
        val r = call("POST", "/api/projects/${Uri.encode(project.id)}/meetings", body) ?: return UNREACHABLE
        if (r.status == 401) { signOut(); return DISCONNECTED }
        if (r.status == 404) return "You're not on ${project.name} any more. Ask your admin to add you."
        return if (r.ok) null else "It didn't send (error ${r.status}). Try again."
    }

    /** Sign out: the server drops this phone's token (the membership stays), then this phone forgets it. Offline, it only forgets. */
    suspend fun logOut() {
        if (signedIn) call("POST", "/api/device/logout", JSONObject())
        signOut()
    }

    /** Forgets the device token and the organization on this phone; the notes stay. */
    fun signOut() {
        Settings.accountToken = ""; Settings.accountEmail = ""; Settings.orgId = ""; Settings.orgName = ""; Settings.accountProjects = ""
        LibrarySync.reset()
    }
}

/**
 * Google sign-in with the same published "Desktop app" client as the Mac, Windows and
 * iPhone apps. Its secret lives only on the Nikxel server, which swaps the code for tokens,
 * so nothing secret ships in the app. A Desktop client only redirects to a loopback
 * address, so while the browser is open the app listens on 127.0.0.1 for the code.
 * Only who the user is (openid, email, profile) is asked for.
 */
object GoogleLogin {
    const val CLIENT_ID = "565089263477-94ghbjslgfp64b7pvgh69vcascqob8os.apps.googleusercontent.com"

    /** Opens Google in the browser and returns its ID token once the user has picked an account. */
    suspend fun idToken(context: Context): String {
        val verifier = random(64)
        val state = random(24)
        val socket = withContext(Dispatchers.IO) { ServerSocket(0, 1, InetAddress.getByName("127.0.0.1")) }
        currentCoroutineContext()[Job]?.invokeOnCompletion { runCatching { socket.close() } }
        try {
            val redirect = "http://127.0.0.1:${socket.localPort}"
            val auth = Uri.parse("https://accounts.google.com/o/oauth2/v2/auth").buildUpon()
                .appendQueryParameter("client_id", CLIENT_ID).appendQueryParameter("redirect_uri", redirect)
                .appendQueryParameter("response_type", "code").appendQueryParameter("scope", "openid email profile")
                .appendQueryParameter("prompt", "select_account").appendQueryParameter("state", state)
                .appendQueryParameter("code_challenge", challenge(verifier)).appendQueryParameter("code_challenge_method", "S256")
                .build()
            // Debug builds log where Google will come back to, so the return path can be tested from adb.
            if (BuildConfig.DEBUG) android.util.Log.d("Nikxel", "google sign-in waiting: $redirect/?state=$state")
            context.startActivity(Intent(Intent.ACTION_VIEW, auth).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK))
            val code = withTimeout(10 * 60_000L) { withContext(Dispatchers.IO) { catchCode(socket, state) } }
            // Back to Nikxel from the browser (the page also has a button for phones that block this).
            runCatching {
                context.startActivity(Intent(context, MainActivity::class.java)
                    .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_REORDER_TO_FRONT))
            }
            val r = Account.call("POST", "/api/google/token",
                JSONObject().put("code", code).put("redirect_uri", redirect).put("code_verifier", verifier), bearer = null)
                ?: throw AppError("Couldn't reach the Nikxel server. Check your internet, then try again.")
            return r.obj?.optString("id_token")?.takeIf { it.isNotEmpty() }
                ?: throw AppError("Google sign-in didn't finish${r.obj?.optString("error_description")?.takeIf { it.isNotEmpty() }?.let { ": $it" } ?: ""}. Try again.")
        } finally {
            runCatching { socket.close() }
        }
    }

    /** Waits for the browser to come back to the loopback address; answers with a page, returns the code. */
    private fun catchCode(socket: ServerSocket, state: String): String {
        while (true) {
            val s = socket.accept()
            s.use { conn ->
                val first = conn.getInputStream().bufferedReader().readLine().orEmpty()   // GET /?code=…&state=… HTTP/1.1
                val query = first.split(" ").getOrNull(1)?.substringAfter("?", "").orEmpty()
                val params = query.split("&").filter { "=" in it }.associate {
                    it.substringBefore("=") to URLDecoder.decode(it.substringAfter("="), "UTF-8")
                }
                val code = params["code"]
                val ok = code != null && params["state"] == state
                val back = "intent://signin#Intent;scheme=nikxel;package=com.nikxel.app;end"
                val html = """<html><head><meta name="viewport" content="width=device-width,initial-scale=1"></head>
                    |<body style="font-family:sans-serif;text-align:center;padding:60px 24px">
                    |<h2>${if (ok) "Signed in to Nikxel &#10003;" else if (params.containsKey("error")) "Sign-in was cancelled" else "Sign-in didn't work"}</h2>
                    |<p><a href="$back" style="display:inline-block;padding:14px 22px;border-radius:12px;background:#222;color:#fff;text-decoration:none">Back to Nikxel</a></p>
                    |</body></html>""".trimMargin()
                val bytes = html.toByteArray()
                conn.getOutputStream().apply {
                    write("HTTP/1.1 200 OK\r\nContent-Type: text/html; charset=utf-8\r\nContent-Length: ${bytes.size}\r\nConnection: close\r\n\r\n".toByteArray())
                    write(bytes); flush()
                }
                if (ok) return code
                if (params.containsKey("error")) throw AppError("Google sign-in was cancelled.")
                // Anything else (a favicon request) is ignored: keep waiting.
            }
        }
    }

    /** The email and name inside an ID token (its middle part is base64 JSON). */
    fun profile(idToken: String): Pair<String, String>? = runCatching {
        val o = JSONObject(String(Base64.decode(idToken.split(".")[1], Base64.URL_SAFE or Base64.NO_PADDING or Base64.NO_WRAP)))
        o.optString("email") to o.optString("name")
    }.getOrNull()

    private fun random(n: Int): String {
        val b = ByteArray(n).also { SecureRandom().nextBytes(it) }
        return Base64.encodeToString(b, Base64.URL_SAFE or Base64.NO_PADDING or Base64.NO_WRAP)
    }

    private fun challenge(verifier: String): String =
        Base64.encodeToString(MessageDigest.getInstance("SHA-256").digest(verifier.toByteArray()), Base64.URL_SAFE or Base64.NO_PADDING or Base64.NO_WRAP)
}
