package com.nikxel.app

import android.content.ComponentName
import android.content.Intent
import android.net.Uri
import android.service.notification.NotificationListenerService
import android.service.notification.StatusBarNotification
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job as CoJob
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import org.json.JSONArray
import org.json.JSONObject
import java.io.File
import java.time.LocalDate
import java.time.LocalDateTime
import java.time.LocalTime
import java.time.format.DateTimeFormatter
import java.util.Locale
import java.util.UUID

/**
 * Talking to the avatar. It answers from what Nikxel knows about your day: the
 * calendar, reminders, and your recent minutes and notes.
 */
object ChatModel {
    var turns by mutableStateOf(listOf<ChatTurn>())
        private set
    var streaming by mutableStateOf<String?>(null)
        private set
    /** What a tool is doing right now ("Looking at your calendar…"), or null. */
    var toolStatus by mutableStateOf<String?>(null)
        private set
    var error by mutableStateOf<String?>(null)
    private var job: CoJob? = null

    private val file get() = File(Paths.support, "chat.json")
    val isStreaming: Boolean get() = streaming != null

    fun init() {
        turns = runCatching {
            val a = JSONArray(file.readText())
            (0 until a.length()).map { a.getJSONObject(it) }.map { ChatTurn(it.getString("role"), it.getString("text"), it.optLong("at", 0)) }
        }.getOrDefault(emptyList())
    }

    fun clear() {
        job?.cancel()
        turns = emptyList(); streaming = null; error = null
        save()
    }

    fun stop() { job?.cancel() }

    /**
     * The Mac answers in one shot and can't reach this phone, so it asks for the phone's tools
     * in <tool> lines; the phone runs them and asks again with the results.
     */
    private suspend fun macChat(convo: String): String {
        val defs = ChatTools.definitions()
        val tools = (0 until defs.length()).joinToString("\n") { i ->
            val d = defs.getJSONObject(i)
            val props = d.optJSONObject("input_schema")?.optJSONObject("properties")?.keys()?.asSequence()?.sorted()?.joinToString(", ") ?: ""
            "- ${d.optString("name")}: ${d.optString("description")} Input: {$props}"
        }
        val sys = system(full = true) + """


You are answering from the user's Mac, but you live on their Android phone, and only the phone can change their notes, tasks, reminders, calendar and mail. Never run commands on the Mac to do it instead. To use one of the phone's tools, reply with only lines like
<tool name="add_reminder">{"title": "Call Riya", "due": "2026-12-11 17:00"}</tool>
and nothing else. The phone runs them and sends you the results; then answer the user. Say something was done only when a tool result says so. The phone's tools:
$tools"""
        var prompt = "$convo\n\nReply to the user's last message as Nikxel."
        val pattern = Regex("""<tool name="([a-z_]+)">([\s\S]*?)</tool>""")
        repeat(4) {
            val reply = MacBridge.complete(sys, prompt, "chat")
            val calls = pattern.findAll(reply).toList()
            if (calls.isEmpty()) return reply
            val results = calls.take(6).map { c ->
                val name = c.groupValues[1]
                toolStatus = ChatTools.label(name)
                val input = runCatching { JSONObject(c.groupValues[2]) }.getOrElse { JSONObject() }
                "<result name=\"$name\">\n${ChatTools.run(name, input).take(6_000)}\n</result>"
            }
            toolStatus = "Asking your Mac…"
            prompt += "\n\nYou asked the phone for:\n" + calls.joinToString("\n") { it.value } +
                "\n\nThe phone's results:\n" + results.joinToString("\n") +
                "\n\nUse more tools the same way if you need to, or answer the user now."
        }
        return "I couldn't finish that. Try asking again in fewer steps."
    }

    fun send(raw: String) {
        val text = raw.trim()
        if (text.isEmpty() || isStreaming) return
        error = null
        turns = turns + ChatTurn("user", text)
        streaming = ""
        AppModel.flash(AvatarPose.thinking, 1.5)
        job = AppModel.scope.launch {
            try {
                Org.refreshForChat()
                when (Settings.engine) {
                    Engine.claude -> {
                        if (Settings.claudeKey.isEmpty()) throw AppError("Add your Claude API key in Settings first.")
                        Claude.agent(Settings.claudeKey, Settings.claudeModel, system(full = true), turns.takeLast(30), ChatTools.definitions(),
                            onText = { t -> AppModel.scope.launch { if (isStreaming) streaming = t } },
                            onTool = { n -> AppModel.scope.launch { toolStatus = if (n.isEmpty()) null else ChatTools.label(n) } })
                            .let { streaming = it }
                    }
                    Engine.mac -> {
                        // Claude Code on the Mac: one shot with the briefing and the conversation so far.
                        toolStatus = "Asking your Mac…"
                        val convo = turns.takeLast(20).joinToString("\n\n") { it.stamped() }
                        streaming = macChat(convo)
                    }
                    Engine.gemini -> {
                        toolStatus = "Thinking…"
                        val convo = turns.takeLast(6).joinToString("\n\n") { it.stamped(600) }
                        streaming = GeminiNano.complete(system(full = false), "$convo\n\nReply to the user's last message as Nikxel.")
                    }
                }
                val reply = (streaming ?: "").trim()
                if (reply.isNotEmpty()) turns = turns + ChatTurn("assistant", reply)
            } catch (e: CancellationException) {
                streaming?.takeIf { it.isNotEmpty() }?.let { turns = turns + ChatTurn("assistant", it) }
            } catch (e: Throwable) {
                error = e.userMessage()
            }
            streaming = null
            toolStatus = null
            save()
        }
    }

    private fun save() {
        runCatching { file.writeText(JSONArray(turns.takeLast(200).map { JSONObject().put("role", it.role).put("text", it.text).put("at", it.at) }).toString()) }
    }

    /**
     * The briefing. A big model gets the recent notes in full; the on-device model's
     * window is small, so it gets their headlines and open tasks.
     */
    fun system(full: Boolean): String {
        val now = LocalDateTime.now()
        val tf = DateTimeFormatter.ofPattern("EEE HH:mm", Locale.US)
        val parts = mutableListOf<String>()
        parts += "You are Nikxel, a tiny pixel-art companion who lives on ${Settings.userName.ifEmpty { "the user" }}'s Android phone. " +
            "You record their meetings and talks and write the notes, and you keep an eye on their day. " +
            "Answer briefly and plainly, like a helpful friend; use short Markdown lists when listing things. " +
            "Only state facts that are in the briefing below, the conversation, or what your tools return; " +
            "look things up with the tools instead of asking the user to paste them, and if you still don't know, say so. " +
            "Dates for tools are local time. Never claim you did something a tool didn't confirm. " +
            "It is now ${now.format(DateTimeFormatter.ofPattern("EEEE d MMMM yyyy, HH:mm", Locale.US))}."
        Settings.userContext.trim().takeIf { it.isNotEmpty() }?.let { parts += "About the user:\n$it" }

        if (Today.events.isNotEmpty()) {
            parts += "Calendar (today and tomorrow):\n" + Today.events.take(20).joinToString("\n") {
                "- ${if (it.allDay) "all day " + it.start.format(tf).take(3) else it.start.format(tf)}: ${it.title}${if (it.link != null) " (video call)" else ""}"
            }
        }
        val reminders = Today.openReminders
        if (reminders.isNotEmpty()) {
            parts += "Open reminders:\n" + reminders.take(15).joinToString("\n") { "- ${it.title}${it.due?.let { d -> " (due ${d.format(Paths.minute)})" } ?: ""}" }
        }

        Org.chatBlock(if (full) 30_000 else 1_500).takeIf { it.isNotEmpty() }?.let { parts += it }

        val notes = Library.notes
        if (notes.isEmpty()) {
            parts += "There are no recorded meetings or notes yet."
        } else if (full) {
            var budget = 60_000
            val blocks = mutableListOf<String>()
            for (n in notes.take(15)) {
                if (budget <= 0) break
                val body = n.markdown.take(budget)
                budget -= body.length
                blocks += "=== ${n.mode.title}: ${n.title} (${n.date.format(tf)}, ${Summarizer.titleDate(n.date)}) ===\n$body"
            }
            parts += "Recent minutes and notes, newest first:\n\n" + blocks.joinToString("\n\n")
        } else {
            val lines = mutableListOf<String>()
            for (n in notes.take(6)) {
                lines += "- ${Summarizer.titleDate(n.date)} ${n.mode.title} \"${n.title}\": ${n.headline}"
                for (a in n.actionItems.filter { !it.done }.take(4)) lines += "  - task: ${a.task} (owner ${a.owner}${a.due?.let { ", due $it" } ?: ""})"
            }
            parts += "Recent minutes and notes:\n" + lines.joinToString("\n").take(2_500)
        }
        return parts.joinToString("\n\n")
    }
}

/**
 * What the chat can look up and do by itself: search and read your notes and
 * transcripts, your tasks, the calendar, reminders, the day's messages and app
 * usage, and the day review; add a reminder or a calendar event, tick a task,
 * edit a note, open a mail draft. It never deletes anything and never sends anything.
 */
object ChatTools {
    /** Status shown under the chat while a tool runs. */
    fun label(name: String) = when (name) {
        "search_notes" -> "Searching your notes…"
        "read_note" -> "Reading the note…"
        "list_tasks" -> "Checking your tasks…"
        "set_task_done" -> "Ticking it off…"
        "calendar" -> "Looking at your calendar…"
        "create_event" -> "Adding it to your calendar…"
        "list_reminders" -> "Checking your reminders…"
        "add_reminder" -> "Adding a reminder…"
        "messages" -> "Looking through today's messages…"
        "app_usage" -> "Checking what the phone was used for…"
        "mail_draft" -> "Drafting the mail…"
        "day_review" -> "Summing up the day…"
        "edit_note" -> "Editing the note…"
        else -> "Working…"
    }

    fun definitions(): JSONArray {
        fun props(vararg p: Pair<String, JSONObject>) = JSONObject().apply { p.forEach { put(it.first, it.second) } }
        fun tool(name: String, description: String, props: JSONObject, vararg required: String) = JSONObject()
            .put("name", name).put("description", description)
            .put("input_schema", JSONObject().put("type", "object").put("properties", props).put("required", JSONArray(required.toList())))
        fun s(d: String = "") = JSONObject().put("type", "string").apply { if (d.isNotEmpty()) put("description", d) }
        fun i(d: String = "") = JSONObject().put("type", "integer").apply { if (d.isNotEmpty()) put("description", d) }
        fun b(d: String = "") = JSONObject().put("type", "boolean").apply { if (d.isNotEmpty()) put("description", d) }
        val out = mutableListOf(
            tool("search_notes", "Search the user's recorded meeting minutes and notes (summaries and transcripts). Returns matching notes with id, date, title, headline and a snippet. An empty query lists the most recent ones.",
                props("query" to s("Words to look for; empty for the latest."), "limit" to i("At most this many, default 10."))),
            tool("read_note", "Read one note's full Markdown summary, or its transcript.",
                props("id" to s("The note id from search_notes."), "transcript" to b("true for the raw transcript instead of the summary.")), "id"),
            tool("list_tasks", "Action items from the user's meetings (last 60 days), with owner, due date, done/open, the meeting they came from, and a task_id.",
                props("mine_only" to b(), "include_done" to b())),
            tool("set_task_done", "Tick (or untick) a meeting action item. Only when the user says it's done.",
                props("task_id" to s("From list_tasks."), "done" to b()), "task_id", "done"),
            tool("calendar", "Events from the calendars on the user's phone (Google and any other account synced to it).",
                props("from" to s("yyyy-MM-dd, default today."), "days" to i("How many days, default 1, at most 14."))),
            tool("create_event", "Put an event on the user's calendar. Only when the user asks for it.",
                props("title" to s(), "start" to s("yyyy-MM-dd HH:mm, 24-hour, local time."), "minutes" to i(), "with" to s("Who, optional.")), "title", "start"),
            tool("list_reminders", "The user's open reminders in Nikxel.", props()),
            tool("add_reminder", "Add a reminder, which alerts the user at its due time. Use for \"remind me…\".",
                props("title" to s(), "due" to s("yyyy-MM-dd HH:mm, optional.")), "title"),
            tool("mail_draft", "Open a ready-to-send draft in the user's mail app (never sends). Tell the user it's open for them to check and send.",
                props("to" to s("Addresses, comma separated; may be empty."), "subject" to s(), "body" to s()), "subject", "body"),
            tool("day_review", "The end-of-day review for a date: meetings, what got done, open tasks, tomorrow. Writes it if it doesn't exist yet.",
                props("date" to s("yyyy-MM-dd, default today."), "rewrite" to b())),
            tool("edit_note", "Change a note's summary from an instruction, e.g. rename Speaker 2 to Rahul, or fix an action item. Only when the user asks to change a note.",
                props("id" to s(), "instruction" to s()), "id", "instruction"),
        )
        if (NotifLog.enabled) {
            out += tool("messages", "Messages that arrived on the phone (WhatsApp, Slack, Telegram, Teams, SMS, mail apps), from their notifications: time, app, who, text.",
                props("date" to s("yyyy-MM-dd, default today."), "query" to s("Only ones mentioning this; optional."), "app" to s("Only this app, e.g. WhatsApp; optional.")))
        }
        if (Today.usageAccess) {
            out += tool("app_usage", "How long each app was used on the phone on a date.", props("date" to s("yyyy-MM-dd, default today.")))
        }
        return JSONArray(out)
    }

    /** Runs a tool; errors come back as text so the model can tell the user. */
    suspend fun run(name: String, input: JSONObject): String = try {
        withContext(Dispatchers.Main) { perform(name, input) }
    } catch (e: CancellationException) {
        throw e
    } catch (e: Throwable) {
        "Error: ${e.userMessage()}"
    }

    private suspend fun perform(name: String, a: JSONObject): String {
        fun str(k: String) = a.optString(k, "").trim()
        fun int(k: String): Int? = if (a.has(k)) a.optInt(k) else null
        fun bool(k: String) = a.optBoolean(k, false)
        return when (name) {
            "search_notes" -> searchNotes(str("query"), int("limit") ?: 10)
            "read_note" -> readNote(str("id"), bool("transcript"))
            "list_tasks" -> listTasks(bool("mine_only"), bool("include_done"))
            "set_task_done" -> setTaskDone(str("task_id"), if (a.has("done")) bool("done") else true)
            "calendar" -> calendar(str("from"), int("days") ?: 1)
            "create_event" -> {
                val start = Paths.parseMinute(str("start")) ?: throw AppError("start must be yyyy-MM-dd HH:mm.")
                val minutes = int("minutes") ?: 30
                val cal = Today.addEvent(FollowUp(str("title"), start, minutes, str("with")), "Nikxel chat")
                Today.refresh()
                "Added \"${str("title")}\" on ${str("start")} for $minutes min to $cal."
            }
            "list_reminders" -> Today.openReminders.takeIf { it.isNotEmpty() }
                ?.joinToString("\n") { "- ${it.title}${it.due?.let { d -> " (due ${d.format(Paths.minute)})" } ?: ""}" } ?: "No open reminders."
            "add_reminder" -> {
                val due = Paths.parseMinute(str("due")) ?: Paths.parseDay(str("due"))?.atTime(9, 0)
                Today.addReminder(str("title"), due)
                "Reminder added: ${str("title")}${due?.let { ", ${it.format(Paths.minute)}" } ?: ""}."
            }
            "mail_draft" -> {
                val i = Intent(Intent.ACTION_SENDTO, Uri.parse("mailto:")).putExtra(Intent.EXTRA_EMAIL, str("to").split(",").map { it.trim() }.filter { it.contains("@") }.toTypedArray())
                    .putExtra(Intent.EXTRA_SUBJECT, str("subject")).putExtra(Intent.EXTRA_TEXT, str("body")).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                if (!AppModel.inForeground) return "The draft is ready, but a mail app can only be opened while Nikxel is on screen. Subject: ${str("subject")}\n\n${str("body")}"
                runCatching { Paths.app.startActivity(i) }.getOrElse { throw AppError("There's no mail app on this phone.") }
                "The draft is open in the user's mail app (not sent). They check it and press send themselves."
            }
            "day_review" -> {
                val day = Paths.parseDay(str("date")) ?: LocalDate.now()
                if (!bool("rewrite")) DayReview.existing(day)?.let { return it }
                DayReview.write(day).readText()
            }
            "edit_note" -> {
                val n = note(str("id")) ?: throw AppError("No note with id ${str("id")}.")
                val msg = NoteEdit.apply(str("instruction"), n)
                Library.reload()
                "Done: $msg"
            }
            "messages" -> NotifLog.text(Paths.parseDay(str("date")) ?: LocalDate.now(), str("query"), str("app"), 60_000)
                .ifEmpty { "No messages were seen then." }
            "app_usage" -> Today.appUsage(Paths.parseDay(str("date")) ?: LocalDate.now()).ifEmpty { "No app usage was recorded then." }
            else -> "Unknown tool $name."
        }
    }

    fun note(id: String): Note? = Library.notes.firstOrNull { it.stem == id || NoteName.stamp(it.stem) == id || it.title == id }

    fun searchNotes(query: String, limit: Int): String {
        val words = query.lowercase().split(Regex("""\s+""")).filter { it.isNotEmpty() }
        val hits = mutableListOf<Triple<Note, Int, String>>()
        for (n in Library.notes) {
            if (words.isEmpty()) { hits += Triple(n, 0, ""); continue }
            val text = n.markdown
            val md = text.lowercase()
            val title = n.title.lowercase()
            val tx = runCatching { n.transcriptFile.readText().lowercase() }.getOrDefault("")
            var score = 0
            for (w in words) {
                if (title.contains(w)) score += 5
                score += md.split(w).size - 1
                if (tx.contains(w)) score += 1
            }
            if (score == 0) continue
            val at = md.indexOf(words.first())
            val snippet = if (at >= 0) text.substring(maxOf(0, at - 80), minOf(text.length, at + words.first().length + 120)).replace("\n", " ") else ""
            hits += Triple(n, score, snippet)
        }
        if (words.isNotEmpty()) hits.sortWith(compareByDescending<Triple<Note, Int, String>> { it.second }.thenByDescending { it.first.date })
        val shown = hits.take(limit.coerceIn(1, 30))
        if (shown.isEmpty()) return "No notes match \"$query\"."
        return shown.joinToString("\n") { (n, _, snip) ->
            "- id: ${n.stem} | ${n.mode.title} | ${Summarizer.titleDate(n.date)} | ${n.title} | ${n.headline}${if (snip.isEmpty()) "" else " | …$snip…"}"
        }
    }

    fun readNote(id: String, transcript: Boolean): String {
        val n = note(id) ?: throw AppError("No note with id $id. Use search_notes first.")
        val limit = if (Settings.engine == Engine.gemini) 3_000 else 60_000
        if (transcript) {
            if (!n.hasTranscript) throw AppError("This note has no transcript.")
            return n.transcriptFile.readText().take(limit)
        }
        return "${n.mode.title}, ${Summarizer.titleDate(n.date)}:\n${n.markdown.take(limit)}"
    }

    fun listTasks(mineOnly: Boolean, includeDone: Boolean): String {
        val all = Tasks.all().filter { (includeDone || !it.item.done) && (!mineOnly || it.isMine) }
        if (all.isEmpty()) return if (mineOnly) "No open tasks of the user's." else "No open tasks."
        return all.take(40).joinToString("\n") { t ->
            "- task_id: ${t.note.stem}#${t.item.task.take(40)} | ${if (t.item.done) "done" else "open"} | ${t.item.task} | owner ${t.item.owner} | due ${t.item.due ?: "not set"} | from \"${t.note.title}\" ${Summarizer.titleDate(t.note.date).take(10)}"
        }
    }

    private fun setTaskDone(taskId: String, done: Boolean): String {
        val parts = taskId.split("#", limit = 2)
        val t = Tasks.all().firstOrNull { parts.size == 2 && it.note.stem == parts[0] && it.item.task.startsWith(parts[1]) }
            ?: throw AppError("No task $taskId. Use list_tasks first.")
        Tasks.setDone(t, done)
        return "${if (done) "Ticked" else "Unticked"}: ${t.item.task}."
    }

    private suspend fun calendar(from: String, days: Int): String {
        if (!Today.calendarAccess) return "The calendar isn't allowed yet. The user can turn it on in Nikxel's Settings."
        val start = Paths.parseDay(from) ?: LocalDate.now()
        val df = DateTimeFormatter.ofPattern("EEE d MMM HH:mm", Locale.US)
        val tf = DateTimeFormatter.ofPattern("HH:mm")
        val events = withContext(Dispatchers.IO) { Today.query(start, days.coerceIn(1, 14)) }
        if (events.isEmpty()) return "Nothing on the calendar then."
        return events.joinToString("\n") { e ->
            "- ${if (e.allDay) "all day " + e.start.format(df).take(10) else e.start.format(df) + "–" + e.end.format(tf)} ${e.title}" +
                "${if (e.link != null) " (video call)" else ""}${e.location?.let { " @ $it" } ?: ""} [${e.calendar}]"
        }
    }
}

/**
 * The end-of-day summary (the Mac's 10pm day page): the day's meetings and notes,
 * the calendar, the tasks and reminders, and, because Android shares them, which
 * apps the phone was used for and the messages that came in. Saved as
 * nikxel/daily/yyyy-MM-dd.md, like the Mac.
 */
object DayReview {
    /** Goes up each time a review is written, so the Today tab shows it wherever it was started from. */
    var version by mutableStateOf(0)
        private set
    val dir: File get() = Paths.ensure(File(Paths.root, "daily"))
    fun file(day: LocalDate) = File(dir, "${day.format(Paths.day)}.md")
    fun existing(day: LocalDate): String? = runCatching { file(day).readText() }.getOrNull()

    /** Past reviews, newest first. */
    fun all(): List<Pair<LocalDate, File>> = (dir.listFiles { f -> f.extension == "md" } ?: emptyArray())
        .mapNotNull { f -> Paths.parseDay(f.nameWithoutExtension)?.let { it to f } }.sortedByDescending { it.first }

    /** Writes (or rewrites) the review of `day`. */
    suspend fun write(day: LocalDate = LocalDate.now()): File {
        if (Settings.engine == Engine.gemini) GeminiNano.refresh()
        LLM.notReadyReason?.let { throw AppError(it) }
        val facts = gather(day)
        if (facts.isEmpty()) throw AppError("There's nothing from this day yet: no meetings, notes, events or tasks.")
        val budget = if (Settings.engine.isBig) 80_000 else 4_500
        val who = if (Settings.promptName == "Me") "the user" else Settings.promptName
        val about = if (Settings.userContext.isBlank()) "" else "About the user: ${Settings.userContext.take(600)}\n"
        val prompt = """
            |Write $who's end-of-day review for ${day.format(Paths.day)} from the facts below. ${Settings.languageInstruction}
            |{{about}}
            |Output exactly this Markdown, headings in English, nothing before or after it:
            |
            |# ${day.format(Paths.day)} — Day in review
            |
            |## Summary
            |**One sentence: what the day was mostly about.**
            |
            |Two or three sentences on how it went: what moved, what got decided, what's still hanging.
            |
            |## Meetings
            |- One bullet per meeting or talk: "**HH:MM, Title**: what came out of it". If none, "- None today."
            |
            |## Done
            |- What got finished or decided today. If nothing shows it, "- None today."
            |
            |## Open tasks
            |- Each open task that's the user's or due soon, ending with " — open". If none, "- None today."
            |
            |## Tomorrow
            |- What tomorrow holds (calendar, due tasks), and the one thing to start with.
            |
            |Rules: only facts from below; never invent meetings, numbers or tasks. Keep it short. If the facts include app usage or messages, use them only for one or two lines in the Summary on where the time went and who needs an answer; never quote private messages at length.
            |
            |FACTS:
            |{{facts}}
        """.trimMargin().replace("{{about}}", about).replace("{{facts}}", facts.take(budget))
        val md = Summarizer.clean(LLM.complete("You write a short, factual end-of-day review.", prompt, "dayreview"))
        if (!md.startsWith("#")) throw AppError("The review came back empty. Try again.")
        return file(day).also { it.writeText(md + "\n"); version++; LibrarySync.changed() }
    }

    /** A review came in from another device: show it. */
    fun touch() { version++ }

    /** The day's facts as plain text. */
    suspend fun gather(day: LocalDate): String {
        val tf = DateTimeFormatter.ofPattern("HH:mm")
        val parts = mutableListOf<String>()
        val full = Settings.engine.isBig

        val notes = Library.notes.filter { it.date.toLocalDate() == day }.sortedBy { it.date }
        if (notes.isNotEmpty()) {
            parts += "Recorded today:\n" + notes.joinToString("\n") { n ->
                if (full) "=== ${n.date.format(tf)} ${n.mode.title}: ${n.title} ===\n${n.markdown.take(12_000)}"
                else "- ${n.date.format(tf)} ${n.mode.title} \"${n.title}\": ${n.headline}" +
                    n.actionItems.take(4).joinToString("") { "\n  - task: ${it.task} (${it.owner}, ${if (it.done) "done" else "open"})" }
            }
        }
        val events = withContext(Dispatchers.IO) { runCatching { Today.query(day, 2) }.getOrDefault(emptyList()) }
        fun line(e: Today.Event) = "- ${if (e.allDay) "all day" else e.start.format(tf)} ${e.title}"
        events.filter { it.start.toLocalDate() == day }.takeIf { it.isNotEmpty() }?.let { parts += "Calendar today:\n" + it.joinToString("\n", transform = ::line) }
        events.filter { it.start.toLocalDate() == day.plusDays(1) }.takeIf { it.isNotEmpty() }?.let { parts += "Calendar tomorrow:\n" + it.joinToString("\n", transform = ::line) }

        val open = Tasks.all(14).filter { !it.item.done }
        if (open.isNotEmpty()) {
            parts += "Open tasks from meetings:\n" + open.take(15).joinToString("\n") {
                "- ${it.item.task} (owner ${it.item.owner}${it.item.due?.let { d -> ", due $d" } ?: ""})"
            }
        }
        Today.openReminders.takeIf { it.isNotEmpty() }?.let { parts += "Reminders:\n" + it.take(10).joinToString("\n") { r -> "- ${r.title}" } }

        val usage = withContext(Dispatchers.IO) { runCatching { Today.appUsage(day) }.getOrDefault("") }
        if (usage.isNotEmpty()) parts += "Apps used on the phone today:\n$usage"
        val messages = NotifLog.digest(day, if (full) 6_000 else 600)
        if (messages.isNotEmpty()) parts += "Messages that came in today (from notifications):\n$messages"
        return parts.joinToString("\n\n")
    }
}

/**
 * The user's automations (the Mac's Automation.swift): after every meeting or
 * notes, or every day at a time, Nikxel carries out a plain-English instruction
 * through the chat's tools. Daily ones run by themselves at their time.
 */
data class Automation(
    val id: String = UUID.randomUUID().toString(), val name: String, val trigger: Trigger,
    /** Minutes after midnight, for `daily`. */
    val at: Int = 9 * 60, val instruction: String, val enabled: Boolean = true,
) {
    enum class Trigger(val title: String) { meeting("After every meeting"), notes("After every notes"), daily("Every day") }

    val whenText: String get() = if (trigger == Trigger.daily) "Every day at %02d:%02d".format(at / 60, at % 60) else trigger.title

    fun json() = JSONObject().put("id", id).put("name", name).put("trigger", trigger.name).put("at", at)
        .put("instruction", instruction).put("enabled", enabled)

    companion object {
        val ideas = listOf(
            Automation(name = "My tasks as reminders", trigger = Trigger.meeting,
                instruction = "Add the action items from this meeting that are mine as reminders, with their due dates."),
            Automation(name = "Follow-ups to calendar", trigger = Trigger.meeting,
                instruction = "Put every follow-up meeting from this meeting that has a date and time on my calendar."),
            Automation(name = "Morning plan", trigger = Trigger.daily, at = 8 * 60 + 30,
                instruction = "Look at today's calendar and my open tasks, and tell me the three things to focus on today."),
        )
    }
}

object Automations {
    data class Run(val automation: String, val date: LocalDateTime, val result: String, val failed: Boolean)

    var list by mutableStateOf(listOf<Automation>())
        private set
    var runs by mutableStateOf(listOf<Run>())
        private set
    var running by mutableStateOf<String?>(null)
        private set

    private val file get() = File(Paths.support, "automations.json")
    private val runsFile get() = File(Paths.support, "automation-runs.json")

    fun init() {
        list = runCatching {
            val a = JSONArray(file.readText())
            (0 until a.length()).map { a.getJSONObject(it) }.map {
                Automation(it.getString("id"), it.getString("name"), Automation.Trigger.valueOf(it.getString("trigger")),
                    it.optInt("at", 540), it.getString("instruction"), it.optBoolean("enabled", true))
            }
        }.getOrDefault(emptyList())
        runs = runCatching {
            val a = JSONArray(runsFile.readText())
            (0 until a.length()).map { a.getJSONObject(it) }.map {
                Run(it.getString("automation"), LocalDateTime.parse(it.getString("date")), it.getString("result"), it.optBoolean("failed"))
            }
        }.getOrDefault(emptyList())
    }

    fun save(a: Automation) {
        list = if (list.any { it.id == a.id }) list.map { if (it.id == a.id) a else it } else list + a
        persist()
    }

    fun delete(a: Automation) { list = list.filter { it.id != a.id }; persist() }

    private fun persist() {
        file.writeText(JSONArray(list.map { it.json() }).toString())
        Alarms.scheduleAll()
    }

    /** A summary was just written. */
    fun fire(mode: CaptureMode, note: File) {
        val trigger = if (mode == CaptureMode.meeting) Automation.Trigger.meeting else Automation.Trigger.notes
        AppModel.scope.launch { for (a in list.filter { it.enabled && it.trigger == trigger }) run(a, note) }
    }

    suspend fun run(id: String) { list.firstOrNull { it.id == id }?.let { run(it, null) } }

    /** Runs one automation; `picked` is the note it's about (the latest of its kind when null). */
    suspend fun run(a: Automation, picked: File?) {
        if (running != null) return
        running = a.id
        AppModel.setStatus("auto:${a.id}", "Running “${a.name}”…")
        try {
            var context = ""
            if (a.trigger != Automation.Trigger.daily) {
                val mode = if (a.trigger == Automation.Trigger.meeting) CaptureMode.meeting else CaptureMode.notes
                val what = if (mode == CaptureMode.meeting) "meeting" else "notes"
                val note = picked?.let { Library.note(it) } ?: Library.notes.firstOrNull { it.mode == mode }
                    ?: run { record(a, "There's no $what to run this on yet.", true); return }
                context = "This automation runs on the $what just recorded, id ${note.stem}, \"${note.title}\":\n\n" +
                    note.markdown.take(if (Settings.engine.isBig) 40_000 else 2_500)
            }
            val prompt = "${a.instruction}\n\n$context\n\nDo it with your tools, then reply in two or three short sentences saying what you did."
            if (Settings.engine == Engine.gemini) GeminiNano.refresh()
            LLM.notReadyReason?.let { throw AppError(it) }
            val system = ChatModel.system(Settings.engine.isBig) + "\n\nYou are running the user's automation \"${a.name}\". Never send anything to anyone; drafts only."
            val reply = when (Settings.engine) {
                Engine.claude -> Claude.agent(Settings.claudeKey, Settings.claudeModel, system, listOf(ChatTurn("user", prompt)), ChatTools.definitions(), {}, {})
                Engine.mac -> macWithActions(system, prompt)
                Engine.gemini -> GeminiNano.complete(system, "${a.instruction}\n\n$context\n\nReply in two or three short sentences.")
            }
            record(a, reply.trim(), false)
        } catch (e: CancellationException) {
            throw e
        } catch (e: Throwable) {
            record(a, e.userMessage(), true)
        } finally {
            running = null
            AppModel.setStatus("auto:${a.id}", null)
        }
    }

    /**
     * The Mac can't reach this phone's tools, so it's asked to end its reply with the
     * actions to take as plain lines, and the phone carries those out itself.
     */
    private suspend fun macWithActions(system: String, prompt: String): String {
        val reply = MacBridge.complete(system, prompt + """


            You can't use tools here. Instead, after your reply to the user, list what should be done on the phone, one per line, in exactly these forms (leave the list out when there's nothing to do):
            ACTION reminder | <title> | <yyyy-MM-dd HH:mm or empty>
            ACTION event | <title> | <yyyy-MM-dd HH:mm> | <minutes> | <with or empty>
            Write your reply as if those were done.""".trimIndent(), "automation")
        val said = mutableListOf<String>()
        val notes = mutableListOf<String>()
        for (line in reply.lines()) {
            if (!line.trim().startsWith("ACTION ")) { said += line; continue }
            val f = line.trim().removePrefix("ACTION ").split("|").map { it.trim() }
            runCatching {
                when (f[0]) {
                    "reminder" -> Today.addReminder(f[1], f.getOrNull(2)?.let { Paths.parseMinute(it) ?: Paths.parseDay(it)?.atTime(9, 0) })
                    "event" -> Today.addEvent(FollowUp(f[1], Paths.parseMinute(f[2]), f.getOrNull(3)?.toIntOrNull() ?: 30, f.getOrNull(4) ?: ""), "automation")
                    else -> {}
                }
            }.onFailure { notes += "Couldn't add \"${f.getOrNull(1) ?: ""}\": ${it.userMessage()}" }
        }
        return (said.joinToString("\n").trim() + if (notes.isEmpty()) "" else "\n" + notes.joinToString("\n")).trim()
    }

    private fun record(a: Automation, text: String, failed: Boolean) {
        runs = (listOf(Run(a.name, LocalDateTime.now(), text, failed)) + runs).take(50)
        runsFile.writeText(JSONArray(runs.map {
            JSONObject().put("automation", it.automation).put("date", it.date.toString()).put("result", it.result).put("failed", it.failed)
        }).toString())
        AppModel.say(Bubble(if (failed) Bubble.Kind.failure else Bubble.Kind.ready, a.name, text.take(220), null, if (failed) null else 20.0))
        if (!AppModel.inForeground) Notify.post(Notify.READY, a.name, text.take(300), Notify.open { putExtra("tab", "settings") })
    }
}

/**
 * Keeps the day's incoming messages (from their notifications) so the day review
 * and the chat can say who wrote and what's waiting: the phone's version of the
 * Mac's WhatsApp and Slack activity. Only when the user turns on Notification
 * access; the log never leaves the phone and is kept for a week.
 */
class NotifLog : NotificationListenerService() {
    companion object {
        private val apps = mapOf(
            "com.whatsapp" to "WhatsApp", "com.whatsapp.w4b" to "WhatsApp Business", "com.Slack" to "Slack",
            "org.telegram.messenger" to "Telegram", "com.microsoft.teams" to "Teams", "com.google.android.apps.messaging" to "Messages",
            "com.google.android.gm" to "Gmail", "com.microsoft.office.outlook" to "Outlook", "com.google.android.apps.dynamite" to "Google Chat",
            "org.thoughtcrime.securesms" to "Signal", "com.discord" to "Discord",
        )
        private val dir get() = Paths.ensure(File(Paths.support, "messages"))
        private fun file(day: LocalDate) = File(dir, "${day.format(Paths.day)}.jsonl")

        val enabled: Boolean
            get() = android.provider.Settings.Secure.getString(Paths.app.contentResolver, "enabled_notification_listeners")
                ?.contains(ComponentName(Paths.app, NotifLog::class.java).flattenToString()) == true

        data class Message(val time: LocalTime, val app: String, val from: String, val text: String)

        fun read(day: LocalDate): List<Message> = runCatching {
            file(day).readLines().mapNotNull { l ->
                runCatching { JSONObject(l) }.getOrNull()?.let { Message(LocalTime.parse(it.getString("t")), it.getString("app"), it.getString("from"), it.getString("text")) }
            }
        }.getOrDefault(emptyList())

        /** Counts per app and per sender, with each sender's last line: enough for the day review. */
        fun digest(day: LocalDate, budget: Int): String {
            if (!enabled) return ""
            return read(day).groupBy { it.app }.entries.joinToString("\n") { (app, list) ->
                "- $app: ${list.size} messages. " + list.groupBy { it.from }.entries.sortedByDescending { it.value.size }.take(8)
                    .joinToString("; ") { (from, ms) -> "$from (${ms.size}, last ${ms.last().time.toString().take(5)}: \"${ms.last().text.take(80)}\")" }
            }.take(budget)
        }

        fun text(day: LocalDate, query: String, app: String, budget: Int): String = read(day)
            .filter { (app.isEmpty() || it.app.contains(app, true)) && (query.isEmpty() || it.text.contains(query, true) || it.from.contains(query, true)) }
            .joinToString("\n") { "- ${it.time.toString().take(5)} ${it.app} · ${it.from}: ${it.text.take(400)}" }.takeLast(budget)
    }

    private var last = ""

    override fun onNotificationPosted(sbn: StatusBarNotification) {
        val app = apps[sbn.packageName] ?: return
        val n = sbn.notification ?: return
        if (n.flags and android.app.Notification.FLAG_GROUP_SUMMARY != 0) return
        val extras = n.extras
        val from = (extras.getCharSequence(android.app.Notification.EXTRA_CONVERSATION_TITLE) ?: extras.getCharSequence(android.app.Notification.EXTRA_TITLE))?.toString()?.trim() ?: return
        val text = extras.getCharSequence(android.app.Notification.EXTRA_TEXT)?.toString()?.trim() ?: return
        if (text.isEmpty() || from.isEmpty()) return
        // The same notification is posted again whenever it's updated.
        val key = "$app|$from|$text"
        if (key == last) return
        last = key
        runCatching {
            val today = LocalDate.now()
            file(today).appendText(JSONObject().put("t", LocalTime.now().withNano(0).toString()).put("app", app).put("from", from).put("text", text.take(2_000)).toString() + "\n")
            dir.listFiles()?.filter { f -> Paths.parseDay(f.nameWithoutExtension)?.isBefore(today.minusDays(7)) == true }?.forEach { it.delete() }
        }
    }
}
