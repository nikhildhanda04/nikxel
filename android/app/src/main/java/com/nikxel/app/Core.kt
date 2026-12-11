package com.nikxel.app

import android.content.Context
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import org.json.JSONArray
import org.json.JSONObject
import java.io.File
import java.time.LocalDate
import java.time.LocalDateTime
import java.time.format.DateTimeFormatter
import java.util.Locale

/** What a recording is for. Same two modes as the Mac's Capture Mode. */
enum class CaptureMode(val title: String, val folder: String, val blurb: String) {
    meeting("Meeting", "meetings", "Minutes with speakers, decisions and action items."),
    notes("Notes", "notes", "For talks, lectures, videos: summary, key points, quotes.");

    companion object {
        fun of(raw: String?) = entries.firstOrNull { it.name == raw } ?: meeting
    }
}

/** An error whose message is already written for the user. */
class AppError(message: String) : Exception(message)

fun Throwable.userMessage(): String = when (this) {
    is AppError -> message ?: "Something went wrong."
    is java.net.UnknownHostException, is java.net.ConnectException -> "No internet connection."
    is java.net.SocketTimeoutException -> "That took too long. Check the connection and try again."
    else -> message ?: toString()
}

/**
 * Where things live: <app files>/nikxel, laid out like the Mac's ~/Documents/nikxel
 * (meetings, notes, daily, templates), so the two read the same. Shown in the Files
 * app under "Nikxel" (NikxelDocuments).
 */
object Paths {
    lateinit var app: Context
        private set

    fun init(context: Context) { app = context.applicationContext }

    val root: File get() = ensure(File(app.getExternalFilesDir(null) ?: app.filesDir, "nikxel"))
    fun folder(mode: CaptureMode): File = ensure(File(root, mode.folder))
    /** Raw recordings, kept until their summary is written (the Mac's ~/.nikxel/recordings). */
    val recordings: File get() = ensure(File(root, "recordings"))
    val support: File get() = ensure(File(app.filesDir, "support"))
    val models: File get() = ensure(File(app.filesDir, "models"))

    fun ensure(dir: File): File { dir.mkdirs(); return dir }

    val stamp: DateTimeFormatter = DateTimeFormatter.ofPattern("yyyy-MM-dd-HHmmss", Locale.US)
    val day: DateTimeFormatter = DateTimeFormatter.ofPattern("yyyy-MM-dd", Locale.US)
    val minute: DateTimeFormatter = DateTimeFormatter.ofPattern("yyyy-MM-dd HH:mm", Locale.US)

    fun parseDay(s: String): LocalDate? = runCatching { LocalDate.parse(s.trim(), day) }.getOrNull()
    fun parseMinute(s: String): LocalDateTime? = runCatching { LocalDateTime.parse(s.trim(), minute) }.getOrNull()
}

/**
 * Ported from NoteName.swift: "2026-11-24-153012.md", renamed to
 * "Q3 Budget Review 2026-11-24-153012.md" once it has a title.
 */
object NoteName {
    private val unnamed = Regex("""^\d{4}-\d{2}-\d{2}-\d{6}$""")
    private val stampAtEnd = Regex("""\d{4}-\d{2}-\d{2}-\d{4}(\d{2})?$""")

    fun isUnnamed(stem: String) = unnamed.matches(stem)
    fun stamp(stem: String) = stampAtEnd.find(stem)?.value ?: stem

    fun clean(raw: String): String {
        val line = raw.lineSequence().firstOrNull { it.isNotBlank() } ?: ""
        val kept = line.filter { it !in "/\\:*?\"<>|`#" && !it.isISOControl() }
            .replace(Regex("""\s+"""), " ").trim(' ', '.', '\'', '-')
        return kept.take(60).trim()
    }

    fun prompt(summary: String) = """
        |Suggest a file name for this summary: 3 to 6 words, Title Case, naming what it was about (the client, project or main decision). No date, no quotes, no file extension. Reply with the name only.
        |
        |{{summary}}
    """.trimMargin().replace("{{summary}}", summary.take(6000))

    /** Renames every "<stem>.*" beside `page` to "<name> <stamp>.*", even a named one. */
    fun rename(page: File, raw: String): File {
        val name = clean(raw)
        val dir = page.parentFile!!
        val stem = page.nameWithoutExtension
        val newStem = "$name ${stamp(stem)}"
        if (!name.any { it.isLetterOrDigit() }) throw AppError("Give it a name with at least one letter or number.")
        if (newStem == stem) return page
        val files = dir.listFiles { f -> f.name.startsWith("$stem.") } ?: emptyArray()
        val moves = files.map { it to File(dir, newStem + it.name.drop(stem.length)) }
        if (moves.any { it.second.exists() }) throw AppError("A summary with that name already exists.")
        moves.forEach { (from, to) -> from.renameTo(to) }
        return File(dir, "$newStem.${page.extension}")
    }
}

/** One meeting minutes or notes file, plus whatever sits beside it. */
data class Note(val file: File, val mode: CaptureMode, val date: LocalDateTime, val title: String, val headline: String) {
    val id: String get() = file.path
    val stem: String get() = file.nameWithoutExtension
    private fun sibling(ext: String) = File(file.parentFile, "$stem.$ext")
    val transcriptFile: File get() = sibling("transcript.txt")
    val audioFile: File get() = sibling("m4a")
    val hasTranscript: Boolean get() = transcriptFile.exists()
    val hasAudio: Boolean get() = audioFile.exists()
    val markdown: String get() = runCatching { file.readText() }.getOrDefault("")
    val actionItems: List<ActionItem> get() = ActionItem.parse(markdown)
    val followUps: List<FollowUp> get() = FollowUp.parse(markdown)

    companion object {
        fun from(file: File, mode: CaptureMode): Note? {
            val stem = file.nameWithoutExtension
            val date = runCatching { LocalDateTime.parse(NoteName.stamp(stem), Paths.stamp) }.getOrNull() ?: return null
            val text = runCatching { file.readText() }.getOrDefault("")
            val title = if (NoteName.isUnnamed(stem)) mode.title else stem.dropLast(NoteName.stamp(stem).length).trim()
            return Note(file, mode, date, title, headline(text))
        }

        /** The bold first sentence under "## Summary" (both prompts ask for one). */
        fun headline(md: String): String {
            var inSummary = false
            for (raw in md.lineSequence()) {
                val line = raw.trim()
                if (line.startsWith("## ")) { inSummary = line.lowercase().startsWith("## summary"); continue }
                if (!inSummary || line.isEmpty()) continue
                return line.replace("**", "")
            }
            return ""
        }
    }
}

/**
 * A recording on its way to becoming a note. Persisted, so a recording is never
 * lost to a crash or a closed app: it shows under Unfinished with a Retry.
 */
data class Job(
    val stamp: String, val mode: CaptureMode, val startedAt: LocalDateTime,
    val duration: Double, val stage: Stage, val error: String? = null,
) {
    enum class Stage { transcribing, summarizing, failed }

    val id: String get() = stamp
    val audioFile: File get() = File(Paths.recordings, "$stamp.m4a")
    /** Written before the summary is attempted, like the Mac: a failed summary never costs the transcript. */
    val transcriptFile: File get() = File(Paths.recordings, "$stamp.transcript.txt")
    val hasTranscript: Boolean get() = transcriptFile.exists()

    fun json() = JSONObject().put("stamp", stamp).put("mode", mode.name).put("startedAt", startedAt.format(Paths.stamp))
        .put("duration", duration).put("stage", stage.name).put("error", error ?: JSONObject.NULL)

    companion object {
        fun from(o: JSONObject): Job? = runCatching {
            Job(o.getString("stamp"), CaptureMode.of(o.optString("mode")),
                LocalDateTime.parse(o.getString("startedAt"), Paths.stamp), o.optDouble("duration", 0.0),
                Stage.valueOf(o.optString("stage", "failed")), if (o.isNull("error")) null else o.optString("error"))
        }.getOrNull()
    }
}

object Library {
    var notes by mutableStateOf(listOf<Note>())
        private set
    var jobs by mutableStateOf(listOf<Job>())
        private set

    private val jobsFile get() = File(Paths.support, "jobs.json")

    fun init() { reload(); loadJobs() }

    fun reload() {
        val all = CaptureMode.entries.flatMap { mode ->
            (Paths.folder(mode).listFiles { f -> f.extension == "md" } ?: emptyArray()).mapNotNull { Note.from(it, mode) }
        }
        notes = all.sortedByDescending { it.date }
        NikxelWidget.refresh()
        LibrarySync.changed()
    }

    fun delete(note: Note) {
        note.file.parentFile?.listFiles { f -> f.name.startsWith(note.stem + ".") }?.forEach { it.delete() }
        reload()
    }

    fun rename(note: Note, name: String): Note? {
        val file = NoteName.rename(note.file, name)
        reload()
        return note(file)
    }

    fun note(file: File): Note? = notes.firstOrNull { it.file.absolutePath == file.absolutePath }

    // Unfinished work

    private fun loadJobs() {
        val list = runCatching { JSONArray(jobsFile.readText()) }.getOrNull() ?: return
        // Anything that was mid-flight when the app died is unfinished now.
        jobs = (0 until list.length()).mapNotNull { Job.from(list.getJSONObject(it)) }.map {
            if (it.stage != Job.Stage.failed) it.copy(stage = Job.Stage.failed,
                error = "The phone stopped Nikxel before it finished. The recording is saved: tap Try again.") else it
        }
        saveJobs()
    }

    private fun saveJobs() {
        runCatching { jobsFile.writeText(JSONArray(jobs.map { it.json() }).toString()) }
    }

    fun upsert(job: Job) {
        jobs = if (jobs.any { it.id == job.id }) jobs.map { if (it.id == job.id) job else it } else listOf(job) + jobs
        saveJobs()
    }

    fun finish(job: Job) {
        jobs = jobs.filter { it.id != job.id }
        saveJobs()
    }

    fun discard(job: Job) {
        job.audioFile.delete(); job.transcriptFile.delete()
        finish(job)
    }
}

/**
 * Parses the Markdown the summary already wrote rather than making a second model
 * call: that's why Action Items and Follow-Up Meetings have a fixed line format in
 * the prompt.
 */
data class ActionItem(val task: String, val owner: String, val due: String?, val done: Boolean) {
    val id: String get() = task + owner + (due ?: "")
    val dueDate: LocalDate? get() = due?.let { Paths.parseDay(it) }

    companion object {
        private val box = Regex("""^[-*]\s*\[( |x|X)]\s*(.+)$""")
        private val dayRx = Regex("""\d{4}-\d{2}-\d{2}""")

        fun parse(md: String): List<ActionItem> = section("Action Items", md).mapNotNull { line ->
            val m = box.find(line) ?: return@mapNotNull null
            val done = m.groupValues[1] != " "
            var rest = m.groupValues[2]
            if (rest.lowercase().startsWith("none")) return@mapNotNull null
            var owner = "Unassigned"
            var due: String? = null
            val parts = rest.split(" — ")
            if (parts.size > 1) {
                rest = parts[0]
                for (p in parts.drop(1)) {
                    val t = p.trim()
                    if (t.lowercase().startsWith("owner:")) owner = t.drop(6).trim()
                    if (t.lowercase().startsWith("due:")) due = dayRx.find(t.drop(4))?.value
                }
            }
            val task = rest.replace("**", "").trim()
            if (task.isEmpty()) null else ActionItem(task, owner, due, done)
        }

        /** The non-empty lines under "## <title>", up to the next "## ". */
        fun section(title: String, md: String): List<String> {
            val out = mutableListOf<String>()
            var inside = false
            for (raw in md.lineSequence()) {
                val line = raw.trim()
                if (line.startsWith("## ")) { inside = line.drop(3).lowercase().startsWith(title.lowercase()); continue }
                if (inside && line.isNotEmpty()) out += line
            }
            return out
        }
    }
}

data class FollowUp(val title: String, val whenAt: LocalDateTime?, val minutes: Int, val with: String) {
    val id: String get() = title + (whenAt?.toString() ?: "")

    companion object {
        private val whenRx = Regex("""\d{4}-\d{2}-\d{2} \d{2}:\d{2}""")

        fun parse(md: String): List<FollowUp> = ActionItem.section("Follow-Up Meetings", md).mapNotNull { line ->
            if (!line.startsWith("-") && !line.startsWith("*")) return@mapNotNull null
            val body = line.drop(1).trim()
            if (body.lowercase().startsWith("none")) return@mapNotNull null
            val parts = body.split(" — ")
            val title = parts[0].replace("**", "").trim()
            var whenAt: LocalDateTime? = null
            var minutes = 30
            var with = ""
            for (p in parts.drop(1)) {
                val t = p.trim()
                when {
                    t.startsWith("When:") -> whenAt = whenRx.find(t)?.value?.let { Paths.parseMinute(it) }
                    t.startsWith("Duration:") -> minutes = Regex("""\d+""").find(t)?.value?.toIntOrNull() ?: 30
                    t.startsWith("With:") -> {
                        with = t.drop(5).trim()
                        if (with.lowercase().startsWith("not specified")) with = ""
                    }
                }
            }
            if (title.isEmpty()) null else FollowUp(title, whenAt, minutes, with)
        }
    }
}

/**
 * Every action item across the meeting minutes (the Mac's Tasks tab). The Markdown
 * is the source of truth: ticking one rewrites its "- [ ]" to "- [x]" in the note.
 */
data class TaskEntry(val item: ActionItem, val note: Note) {
    val id: String get() = note.id + "|" + item.id

    /** Owned by the user: their name, "Me", or a first-name match. */
    val isMine: Boolean
        get() {
            val owner = item.owner.lowercase()
            val name = Settings.userName.lowercase().trim()
            if (owner == "me") return true
            if (name.isEmpty()) return false
            val first = name.split(" ").first()
            return owner == name || owner.split(" ").first() == first
        }
}

object Tasks {
    /** Meeting action items from the last `days`, open first, then by due date. */
    fun all(days: Long = 60): List<TaskEntry> {
        val since = LocalDateTime.now().minusDays(days)
        return Library.notes.filter { it.mode == CaptureMode.meeting && it.date >= since }
            .flatMap { n -> n.actionItems.map { TaskEntry(it, n) } }
            .sortedWith(compareBy<TaskEntry> { it.item.done }.thenBy { it.item.dueDate ?: LocalDate.MAX }.thenByDescending { it.note.date })
    }

    fun setDone(t: TaskEntry, done: Boolean) {
        val updated = toggle(t.note.markdown, t.item.task, done) ?: return
        t.note.file.writeText(updated)
        Library.reload()
    }

    private val box = Regex("""\[( |x|X)]""")
    private val boxLine = Regex("""^[-*]\s*\[( |x|X)]""")

    /** `md` with the matching Action Items checkbox set; null when it isn't found. */
    fun toggle(md: String, task: String, done: Boolean): String? {
        val lines = md.split("\n").toMutableList()
        var inside = false
        for (i in lines.indices) {
            val line = lines[i].trim()
            if (line.startsWith("## ")) { inside = line.drop(3).lowercase().startsWith("action items"); continue }
            if (!inside || boxLine.find(line) == null) continue
            if (!line.replace("**", "").contains(task)) continue
            lines[i] = box.replaceFirst(lines[i], if (done) "[x]" else "[ ]")
            return lines.joinToString("\n")
        }
        return null
    }
}

/**
 * Words the speech model keeps getting wrong, and what they should be. Applied to
 * every transcript before the summary is written (the Mac's learned corrections).
 */
object Corrections {
    data class Fix(val wrong: String, val right: String)

    private val file get() = File(Paths.support, "corrections.json")

    fun load(): List<Fix> = runCatching {
        val a = JSONArray(file.readText())
        (0 until a.length()).map { a.getJSONObject(it) }.map { Fix(it.getString("wrong"), it.getString("right")) }
    }.getOrDefault(emptyList())

    fun save(list: List<Fix>) {
        val clean = list.map { Fix(it.wrong.trim(), it.right.trim()) }
            .filter { it.wrong.isNotEmpty() && it.right.isNotEmpty() && it.wrong != it.right }
        file.writeText(JSONArray(clean.map { JSONObject().put("wrong", it.wrong).put("right", it.right) }).toString())
    }

    fun add(wrong: String, right: String) = save(load().filter { !it.wrong.equals(wrong, true) } + Fix(wrong, right))

    /** Each fix, case-insensitive, on word boundaries. */
    fun apply(text: String, fixes: List<Fix> = load()): String = fixes.fold(text) { t, f ->
        val rx = Regex("(?<![\\p{L}\\p{N}])" + Regex.escape(f.wrong) + "(?![\\p{L}\\p{N}])", RegexOption.IGNORE_CASE)
        rx.replace(t) { f.right }
    }
}
