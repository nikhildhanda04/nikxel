package com.nikxel.app

import android.util.Log
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job as CoJob
import kotlinx.coroutines.delay
import kotlinx.coroutines.isActive
import kotlinx.coroutines.launch
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import kotlinx.coroutines.withContext
import org.json.JSONArray
import org.json.JSONObject
import java.io.File
import java.security.MessageDigest
import java.time.Instant
import java.time.LocalDate
import java.time.LocalDateTime
import java.time.ZoneId

/**
 * One library on every device: meetings, notes, day reviews and to-dos go to the user's Nikxel
 * account (GET/POST /api/device/library) and come back on the Mac, Windows, iPhone and here.
 * A port of the iPhone's LibrarySync. Only while signed in; never the transcript or the audio.
 *
 * What is what here:
 * - meetings/<name> <stamp>.md = kind "meeting", notes/… = kind "note", meta { mode }
 * - daily/<yyyy-MM-dd>.md = kind "day", id android-day-<date>, meta { date }
 * - a meeting's "## Action Items" line = kind "todo", id <meeting id>.t<hash>, meta { done, due, meeting, owner }
 *   (only for this phone's own meetings: the Mac sends the to-dos of its own)
 * - a Today reminder = kind "todo" with no meeting; a pulled to-do with no meeting here becomes one.
 * Items from other devices are written into those same files, so every screen just shows them.
 *
 * Local bookkeeping in support/: sync-ids.json (local key → item id, kept on sign-out so a
 * Mac meeting keeps its id) and sync-state.json (cursor, last updated_at and content hash per id,
 * forgotten on sign-out).
 */
object LibrarySync {
    private const val TAG = "NikxelSync"
    private const val EVERY = 5 * 60_000L

    private val mutex = Mutex()
    private var soon: CoJob? = null
    private var timer: CoJob? = null
    /** True while pulled items are being written, so those writes don't count as edits. */
    @Volatile private var applying = false
    /** Local key → item id, for the "From Mac" labels (read on the UI thread, so kept in memory). */
    @Volatile private var origins: Map<String, String>? = null

    private val zone get() = ZoneId.systemDefault()
    private val idsFile get() = File(Paths.support, "sync-ids.json")
    private val stateFile get() = File(Paths.support, "sync-state.json")

    data class Result(val pushed: Int, val pulled: Int, val removed: Int, val error: String? = null) {
        override fun toString() = "pushed $pushed, pulled $pulled, removed $removed" + (error?.let { ", error: $it" } ?: "")
    }

    // When to sync

    /** Something changed in the library: sync a few seconds later (edits come in bursts). */
    fun changed() {
        if (applying || !Account.signedIn) return
        soon?.cancel()
        soon = AppModel.scope.launch { delay(3_000); sync() }
    }

    /** The app came to the front: sync now, then every 5 minutes until it goes. */
    fun foreground() {
        timer?.cancel()
        if (!Account.signedIn) return
        timer = AppModel.scope.launch { while (isActive) { sync(); delay(EVERY) } }
    }

    fun background() { timer?.cancel(); timer = null }

    /** Signed out, or signed in to another account: stop, and forget the cursor (the files stay). */
    fun reset() {
        soon?.cancel(); background()
        runCatching { stateFile.delete() }
    }

    /** "From Mac" for a note another device made; null for this phone's own. */
    fun from(n: Note): String? {
        val all = origins ?: ids().let { o -> o.keys().asSequence().associateWith { o.optJSONObject(it)?.optString("i").orEmpty() } }.also { origins = it }
        val id = all[key(n)].orEmpty()
        return when (id.substringBefore("-")) {
            "mac" -> "From Mac"; "windows" -> "From Windows"; "ios" -> "From iPhone"
            else -> null
        }
    }

    // The sync

    /** One round: push what changed here, then pull what changed elsewhere. Never throws. */
    suspend fun sync(): Result = mutex.withLock {
        if (!Account.signedIn) return Result(0, 0, 0, "signed out")
        withContext(Dispatchers.IO) {
            runCatching { round() }.getOrElse {
                Log.w(TAG, "sync", it); Result(0, 0, 0, it.message ?: it.toString())
            }
        }
    }

    private suspend fun round(): Result {
        val ids = ids()
        val state = state()
        val items = state.optJSONObject("items") ?: JSONObject().also { state.put("items", it) }
        var pushed = 0; var pulled = 0; var removed = 0
        val applied = mutableSetOf<String>()

        // Push: everything whose content differs from what was last pushed or pulled.
        val snap = snapshot(ids)
        val out = mutableListOf<JSONObject>()
        for (l in snap.values) {
            val id = ids.getJSONObject(l.key).getString("i")
            val last = items.optJSONObject(id)
            if (last?.optString("h") == l.hash) continue
            val u = maxOf(l.mtime, (last?.optLong("u") ?: 0L) + 1)
            out += JSONObject().put("id", id).put("kind", l.kind).put("title", l.title.take(300)).put("at", l.at)
                .put("source", source(id)).put("body", l.body).put("meta", l.meta).put("deleted", false).put("updated_at", u)
                .put("_h", l.hash)
        }
        // Gone from this phone since the last sync: deleted everywhere.
        for (key in ids.keys().asSequence().toList()) {
            if (key in snap) continue
            val id = ids.getJSONObject(key).getString("i")
            ids.remove(key)
            val last = items.optJSONObject(id) ?: continue
            if (last.optString("h") == "deleted") continue
            out += JSONObject().put("id", id).put("kind", last.optString("k", "note")).put("title", "").put("at", 0)
                .put("source", source(id)).put("body", "").put("meta", JSONObject()).put("deleted", true)
                .put("updated_at", maxOf(System.currentTimeMillis(), last.optLong("u") + 1)).put("_h", "deleted")
        }
        for (batch in batches(out)) {
            val sent = batch.associateBy { it.getString("id") }
            val body = JSONObject().put("items", JSONArray(batch.map { o -> JSONObject(o.toString()).also { it.remove("_h") } }))
            val r = Account.call("POST", "/api/device/library", body) ?: return Result(pushed, pulled, removed, "unreachable")
            if (r.status == 401) { Account.signOut(); return Result(pushed, pulled, removed, "signed out by the server") }
            if (!r.ok) return Result(pushed, pulled, removed, "push ${r.status}").also { save(ids, state) }
            val back = r.obj?.optJSONArray("items") ?: JSONArray()
            for (i in 0 until back.length()) {
                val s = back.getJSONObject(i)
                val mine = sent[s.optString("id")] ?: continue
                if (s.optLong("updated_at") > mine.getLong("updated_at")) {
                    // The server had a newer copy: take it.
                    if (apply(s, ids, items)) { applied += s.getString("id"); pulled++ }
                } else {
                    items.put(mine.getString("id"), JSONObject().put("u", mine.getLong("updated_at")).put("h", mine.getString("_h")).put("k", mine.getString("kind")))
                    pushed++
                }
            }
            save(ids, state)
        }

        // Pull: what changed on the server since the cursor (5000 at most per call).
        while (true) {
            val since = state.optLong("since", 0)
            val r = Account.call("GET", "/api/device/library?since=$since") ?: return Result(pushed, pulled, removed, "unreachable")
            if (r.status == 401) { Account.signOut(); return Result(pushed, pulled, removed, "signed out by the server") }
            if (!r.ok) return Result(pushed, pulled, removed, "pull ${r.status}")
            val list = r.obj?.optJSONArray("items") ?: JSONArray()
            val got = (0 until list.length()).map { list.getJSONObject(it) }
                .sortedBy { listOf("meeting", "note", "day", "todo").indexOf(it.optString("kind")) }
            for (s in got) {
                val id = s.optString("id")
                if ((items.optJSONObject(id)?.optLong("u") ?: -1) >= s.optLong("updated_at")) continue   // our own, or already here
                if (apply(s, ids, items)) { applied += id; if (s.optBoolean("deleted")) removed++ else pulled++ }
            }
            state.put("since", r.obj?.optLong("now") ?: since)
            save(ids, state)
            if (got.size < 5000) break
        }

        // What was just written here counts as in step: remember its hash so it isn't pushed back.
        if (applied.isNotEmpty()) {
            val fresh = snapshot(ids)
            for (l in fresh.values) {
                val id = ids.getJSONObject(l.key).getString("i")
                if (id in applied) items.optJSONObject(id)?.put("h", l.hash)
            }
            save(ids, state)
            withContext(Dispatchers.Main) { applying = true; try { Library.reload(); DayReview.touch() } finally { applying = false } }
        }
        return Result(pushed, pulled, removed)
    }

    /** Writes one server item into this phone's library. True when something here changed. */
    private fun apply(s: JSONObject, ids: JSONObject, items: JSONObject): Boolean {
        val id = s.optString("id")
        val kind = s.optString("kind")
        val deleted = s.optBoolean("deleted")
        val meta = s.optJSONObject("meta") ?: JSONObject()
        val key = keyOf(ids, id)
        applying = true
        try {
            items.put(id, JSONObject().put("u", s.optLong("updated_at")).put("h", if (deleted) "deleted" else "").put("k", kind))
            // The avatar made on the desktop: this phone draws the same one. Never pushed from here.
            if (kind == "avatar") { SpriteSheet.setCustom(if (deleted) null else s.optString("body")); return true }
            if (deleted) {
                if (key != null) { removeLocal(key); ids.remove(key) }
                return key != null
            }
            when (kind) {
                "meeting", "note" -> {
                    val mode = if (kind == "note") CaptureMode.notes else CaptureMode.meeting
                    val k = key ?: freeKey(mode, s.optLong("at"))
                    writeNote(k, s.optString("title"), s.optString("body"))
                    ids.put(k, JSONObject().put("i", id).put("m", meta))
                }
                "day" -> {
                    val date = meta.optString("date").takeIf { Paths.parseDay(it) != null }
                        ?: Regex("""\d{4}-\d{2}-\d{2}""").find(id)?.value
                        ?: LocalDateTime.ofInstant(Instant.ofEpochMilli(s.optLong("at")), zone).toLocalDate().format(Paths.day)
                    val k = key ?: "daily/$date"
                    val owner = ids.optJSONObject(k)?.optString("i")
                    // This phone already has its own review of that day: keep it, don't overwrite.
                    if (owner != null && owner != id) { Log.d(TAG, "day $id skipped: ${k} is $owner"); return false }
                    File(Paths.root, "$k.md").apply { parentFile?.mkdirs() }.writeText(s.optString("body").trimEnd() + "\n")
                    ids.put(k, JSONObject().put("i", id).put("m", meta))
                }
                "todo" -> {
                    val text = s.optString("body").ifBlank { s.optString("title") }.trim()
                    val done = meta.optBoolean("done")
                    val meetingKey = meta.optString("meeting").takeIf { it.isNotEmpty() }?.let { keyOf(ids, it) }
                    if (meetingKey != null) {
                        // Part of a meeting that's here: its tick lives in that meeting's Action Items.
                        if (key != null && key != "link/$id") removeLocal(key)
                        ids.remove(key ?: ""); ids.put("link/$id", JSONObject().put("i", id).put("m", meta).put("t", text))
                        noteFile(meetingKey)?.let { f ->
                            val md = f.readText()
                            val item = ActionItem.parse(md).firstOrNull { same(it.task, text) }
                            if (item != null && item.done != done) Tasks.toggle(md, item.task, done)?.let { f.writeText(it) }
                        }
                    } else {
                        // On its own: a Today reminder while it's open.
                        val rid = key?.removePrefix("rem/") ?: id
                        if (done) { Today.remove(rid); ids.remove("rem/$rid"); return true }
                        val due = meta.optString("due").let { Paths.parseDay(it) }?.atTime(9, 0)
                        Today.put(Today.Reminder(rid, text, due))
                        ids.put("rem/$rid", JSONObject().put("i", id).put("m", meta).put("a", s.optLong("at")))
                    }
                }
                else -> return false
            }
            return true
        } catch (e: Exception) {
            Log.w(TAG, "apply $id", e); return false
        } finally { applying = false }
    }

    // What this phone has, as library items

    private class Local(val key: String, val kind: String, val title: String, val at: Long, val body: String, val meta: JSONObject, val mtime: Long) {
        val hash: String = sha("$kind\n$title\n$at\n$meta\n$body")
    }

    private fun key(n: Note) = "${n.mode.folder}/${NoteName.stamp(n.stem)}"

    /** Every syncable thing here by key; gives new ones an id in `ids`. */
    private fun snapshot(ids: JSONObject): Map<String, Local> {
        val out = linkedMapOf<String, Local>()
        fun add(l: Local, newId: () -> String) {
            if (!ids.has(l.key)) ids.put(l.key, JSONObject().put("i", newId()))
            out[l.key] = l
        }
        fun metaOf(key: String) = ids.optJSONObject(key)?.optJSONObject("m")?.let { JSONObject(it.toString()) } ?: JSONObject()

        val notes = CaptureMode.entries.flatMap { mode ->
            (Paths.folder(mode).listFiles { f -> f.extension == "md" } ?: emptyArray()).mapNotNull { Note.from(it, mode) }
        }
        for (n in notes) {
            val k = key(n)
            val md = n.markdown
            val heading = md.lineSequence().firstOrNull { it.startsWith("# ") }?.drop(2)?.trim()
            val title = if (NoteName.isUnnamed(n.stem) && !heading.isNullOrEmpty()) heading else n.title
            val kind = if (n.mode == CaptureMode.meeting) "meeting" else "note"
            add(Local(k, kind, title, ms(n.date), md, metaOf(k).put("mode", if (kind == "note") "notes" else "meeting"), n.file.lastModified())) {
                "android-" + NoteName.stamp(n.stem)
            }
            // This phone's own meetings send their action items as to-dos too.
            val meetingId = ids.getJSONObject(k).getString("i")
            if (n.mode != CaptureMode.meeting || !meetingId.startsWith("android-")) continue
            for (a in n.actionItems) {
                val tid = "$meetingId.t" + fnv(a.task).take(8)   // the iPhone's scheme
                val m = JSONObject().put("done", a.done).put("meeting", meetingId).put("owner", a.owner)
                a.due?.let { m.put("due", it) }
                add(Local("todo/$tid", "todo", a.task, ms(n.date), a.task, m, n.file.lastModified())) { tid }
            }
        }
        // To-dos from other devices that sit in a meeting here: there while the meeting is.
        for (key in ids.keys().asSequence().filter { it.startsWith("link/") }.toList()) {
            val e = ids.getJSONObject(key)
            val m = JSONObject(e.optJSONObject("m")?.toString() ?: "{}")
            val meetingKey = keyOf(ids, m.optString("meeting")) ?: continue
            val f = noteFile(meetingKey) ?: continue
            val text = e.optString("t")
            ActionItem.parse(f.readText()).firstOrNull { same(it.task, text) }?.let { m.put("done", it.done) }
            out[key] = Local(key, "todo", text, e.optLong("a"), text, m, f.lastModified())
        }
        for ((day, f) in DayReview.all()) {
            val k = "daily/${day.format(Paths.day)}"
            val md = runCatching { f.readText() }.getOrDefault("")
            val title = md.lineSequence().firstOrNull { it.startsWith("# ") }?.drop(2)?.trim() ?: "${day.format(Paths.day)} — Day in review"
            add(Local(k, "day", title, ms(day.atStartOfDay()), md, metaOf(k).put("date", day.format(Paths.day)), f.lastModified())) { "android-day-${day.format(Paths.day)}" }
        }
        for (r in Today.reminders) {
            val k = "rem/${r.id}"
            val first = ids.optJSONObject(k)?.optLong("a")?.takeIf { it > 0 } ?: r.due?.let { ms(it) } ?: System.currentTimeMillis()
            val m = metaOf(k).put("done", r.done)
            r.due?.let { m.put("due", it.toLocalDate().format(Paths.day)) }
            add(Local(k, "todo", r.title, first, r.title, m, 0)) { "android-r-${r.id}" }
            ids.getJSONObject(k).put("a", first)
        }
        return out
    }

    // Local files

    private fun keyOf(ids: JSONObject, id: String): String? =
        if (id.isEmpty()) null else ids.keys().asSequence().firstOrNull { ids.optJSONObject(it)?.optString("i") == id }

    /** "meetings/2026-12-11-153012" → its .md file, whatever it's named now. */
    private fun noteFile(key: String): File? {
        val folder = key.substringBefore("/"); val stamp = key.substringAfter("/")
        val mode = CaptureMode.entries.firstOrNull { it.folder == folder } ?: return null
        return Paths.folder(mode).listFiles { f -> f.extension == "md" && NoteName.stamp(f.nameWithoutExtension) == stamp }?.firstOrNull()
    }

    /** A key for a pulled meeting or note: its time as a file stamp, a second later if that one's taken. */
    private fun freeKey(mode: CaptureMode, at: Long): String {
        var t = LocalDateTime.ofInstant(Instant.ofEpochMilli(at), zone)
        while (noteFile("${mode.folder}/${t.format(Paths.stamp)}") != null) t = t.plusSeconds(1)
        return "${mode.folder}/${t.format(Paths.stamp)}"
    }

    private fun writeNote(key: String, title: String, body: String) {
        val folder = key.substringBefore("/"); val stamp = key.substringAfter("/")
        val mode = CaptureMode.entries.first { it.folder == folder }
        var file = noteFile(key) ?: File(Paths.folder(mode), "$stamp.md")
        file.writeText(body.trimEnd() + "\n")
        // Named like this phone's own: "<title> <stamp>.md".
        if (NoteName.clean(title).any { it.isLetterOrDigit() }) runCatching { file = NoteName.rename(file, title) }
    }

    private fun removeLocal(key: String) {
        when {
            key.startsWith("daily/") -> File(Paths.root, "$key.md").delete()
            key.startsWith("rem/") -> Today.remove(key.removePrefix("rem/"))
            key.startsWith("link/") || key.startsWith("todo/") -> {}
            else -> noteFile(key)?.let { f ->
                val stem = f.nameWithoutExtension
                f.parentFile?.listFiles { x -> x.name.startsWith("$stem.") }?.forEach { it.delete() }
            }
        }
    }

    // Bookkeeping

    private fun ids(): JSONObject = runCatching { JSONObject(idsFile.readText()) }.getOrDefault(JSONObject())
    private fun state(): JSONObject = runCatching { JSONObject(stateFile.readText()) }.getOrDefault(JSONObject())

    private fun save(ids: JSONObject, state: JSONObject) {
        idsFile.writeText(ids.toString())
        origins = ids.keys().asSequence().associateWith { ids.optJSONObject(it)?.optString("i").orEmpty() }
        stateFile.writeText(state.toString())
    }

    /** What made an item: the start of its id ("mac-…"), this phone for its own. */
    private fun source(id: String) = id.substringBefore("-").takeIf { it in setOf("mac", "windows", "ios", "android") } ?: "android"

    /** At most 200 items and about 4 MB per call. */
    private fun batches(all: List<JSONObject>): List<List<JSONObject>> {
        val out = mutableListOf<MutableList<JSONObject>>()
        var size = 0
        for (o in all) {
            val n = o.toString().length
            if (out.isEmpty() || out.last().size >= 200 || size + n > 4_000_000) { out += mutableListOf<JSONObject>(); size = 0 }
            out.last() += o; size += n
        }
        return out
    }

    private fun same(a: String, b: String) = a.replace("**", "").trim().equals(b.replace("**", "").trim(), ignoreCase = true)
    private fun ms(t: LocalDateTime) = t.atZone(zone).toInstant().toEpochMilli()
    /** FNV-1a 64-bit as 16 hex digits, as the iPhone's LibrarySync.fnv. */
    private fun fnv(s: String): String {
        var h = -0x340d631b7bdddcdbL   // 0xcbf29ce484222325
        for (b in s.toByteArray()) { h = h xor (b.toLong() and 0xff); h *= 0x100000001b3L }
        return "%016x".format(h)
    }
    private fun sha(s: String) = MessageDigest.getInstance("SHA-256").digest(s.toByteArray()).joinToString("") { "%02x".format(it) }.take(32)
}
