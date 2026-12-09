package com.nikxel.app

import java.io.File
import java.time.LocalDateTime
import java.time.format.DateTimeFormatter
import java.util.Locale

/**
 * Writes the meeting minutes or notes from a transcript.
 *
 * Claude and the Mac get the Mac's prompts (MOMGenerator), adapted for one phone
 * mic. Gemini Nano has a small window, so a long transcript is first condensed
 * part by part, and the final pass writes the same Markdown from those notes, so
 * the Library, Tasks and the Mac all read the result the same way.
 */
object Summarizer {
    data class Output(val markdown: String, val title: String?)

    private fun asset(name: String) = Paths.app.assets.open(name).bufferedReader().use { it.readText() }
    val meetingPrompt: String by lazy { asset("prompts/meeting.txt") }
    val notesPrompt: String by lazy { asset("prompts/notes.txt") }

    /** Fails with "Nothing was heard" when a transcript has fewer than three words. */
    fun requireSpeech(raw: String) {
        if (Corrections.apply(raw).split(Regex("""\s+""")).count { it.isNotBlank() } < 3) {
            throw AppError("Nothing was heard in this recording, so there was nothing to summarize.")
        }
    }

    suspend fun summarize(raw: String, mode: CaptureMode, date: LocalDateTime, duration: Double,
                          template: String? = null, status: (String) -> Unit): Output {
        val transcript = Corrections.apply(raw)
        requireSpeech(transcript)
        val meeting = mode == CaptureMode.meeting
        val prompt = fill(if (meeting) meetingPrompt else notesPrompt, date, duration, transcript, template)
        return when (Settings.engine) {
            Engine.mac -> {
                status(if (meeting) "Your Mac is writing the minutes…" else "Your Mac is writing the notes…")
                val md = clean(MacBridge.complete("You write meeting minutes and notes for Nikxel. Reply with the Markdown only.", prompt, "minutes"))
                if (md.isEmpty()) throw AppError("The Mac returned an empty summary.")
                status("Naming it…")
                val title = runCatching { MacBridge.complete("Reply with a short title only.", NoteName.prompt(md), "title") }.getOrNull()
                Output(md, title)
            }
            Engine.claude -> {
                status(if (meeting) "Writing the minutes…" else "Writing the notes…")
                val md = clean(Claude.complete(Settings.claudeKey, Settings.claudeModel, "You write meeting minutes and notes for Nikxel.", prompt))
                if (md.isEmpty()) throw AppError("Claude returned an empty summary.")
                status("Naming it…")
                val title = runCatching {
                    Claude.complete(Settings.claudeKey, Settings.claudeModel, "Reply with a short title only.", NoteName.prompt(md), "low")
                }.getOrNull()
                Output(md, title)
            }
            Engine.gemini -> {
                var source = transcript
                var round = 1
                while (source.length > NANO_FINAL_BUDGET && round <= 4) {
                    status(if (round == 1) "Reading it in parts…" else "Condensing…")
                    source = condense(source, mode) { done, total -> status("Reading part $done of $total…") }
                    round++
                }
                status(if (meeting) "Writing the minutes…" else "Writing the notes…")
                nanoFinal(source, round > 1, mode, date, duration, template)
            }
        }
    }

    /** A model sometimes wraps the whole answer in a code fence or adds a line before the title. */
    fun clean(md: String): String {
        var s = md.trim()
        if (s.startsWith("```")) s = s.substringAfter("\n").removeSuffix("```").trim()
        if (!s.startsWith("# ")) { val at = s.indexOf("\n# "); if (at >= 0) s = s.substring(at + 1) }
        return s.trim()
    }

    fun fill(prompt: String, date: LocalDateTime, duration: Double, transcript: String, template: String? = null): String {
        val custom = Settings.customInstructions(template)
        return prompt
            .replace("{{language_instruction}}", Settings.languageInstruction)
            .replace("{{user_name}}", Settings.promptName)
            .replace("{{custom_instructions}}", if (custom.isEmpty()) "" else custom + "\n")
            .replace("{{date}}", recordedDate(date))
            .replace("{{duration}}", durationText(duration))
            .replace("{{transcript}}", transcript)
    }

    private val recorded = DateTimeFormatter.ofPattern("yyyy-MM-dd HH:mm (EEEE)", Locale.US)
    fun recordedDate(d: LocalDateTime): String = d.format(recorded)
    fun titleDate(d: LocalDateTime): String = d.format(Paths.minute)

    fun durationText(t: Double): String {
        val m = t.toInt() / 60
        val s = t.toInt() % 60
        return if (m >= 60) "${m / 60}h ${m % 60}m" else if (m > 0) "${m}m ${s}s" else "${s}s"
    }

    // Gemini Nano (on device)

    /** Characters of source the final on-device pass takes; the rest of the window is instructions and the answer. */
    const val NANO_FINAL_BUDGET = 5_000
    private const val NANO_CHUNK = 4_500

    /** Map step: terse notes per part, so the final pass sees the whole arc. */
    private suspend fun condense(text: String, mode: CaptureMode, progress: (Int, Int) -> Unit): String {
        val parts = chunks(text, NANO_CHUNK)
        val kind = if (mode == CaptureMode.meeting) "a meeting" else "a talk or video"
        val instructions = "You take notes on one part of $kind. Write terse bullet notes that keep: the topics, concrete claims and numbers, names of people, anything decided, every commitment (who will do what, by when), questions left open, and any meeting someone agreed to schedule (with its day and time). At most 12 bullets. No preamble. Keep timestamps for commitments only."
        return parts.mapIndexed { i, part ->
            progress(i + 1, parts.size)
            "Part ${i + 1}:\n" + GeminiNano.complete(instructions, "Part ${i + 1} of ${parts.size}:\n\n$part")
        }.joinToString("\n\n")
    }

    /** Splits on line or sentence ends near `size` characters. */
    fun chunks(text: String, size: Int): List<String> {
        val out = mutableListOf<String>()
        val sep = if (text.contains("\n")) "\n" else ". "
        var cur = StringBuilder()
        for (p in text.split(sep)) {
            if (cur.length + p.length > size && cur.isNotEmpty()) { out += cur.toString(); cur = StringBuilder() }
            if (p.length > size) {
                var rest = p
                while (rest.length > size) { out += rest.take(size); rest = rest.drop(size) }
                cur.append(rest)
            } else {
                if (cur.isNotEmpty()) cur.append(sep)
                cur.append(p)
            }
        }
        if (cur.isNotEmpty()) out += cur.toString()
        return out
    }

    private suspend fun nanoFinal(source: String, condensed: Boolean, mode: CaptureMode, date: LocalDateTime,
                                  duration: Double, template: String?): Output {
        val from = if (condensed) "notes taken on each part of" else "the transcript of"
        val custom = Settings.customInstructions(template).take(800)
        val shape = if (mode == CaptureMode.meeting) """
            |# Meeting — ${titleDate(date)}
            |
            |## Summary
            |**One sentence under 25 words: what the meeting was about and where it landed.**
            |
            |3 to 5 sentences: the main threads, what was agreed, what is still open.
            |
            |## Speakers
            |- One line per distinct person: their label, then the evidence for it.
            |
            |## Decisions
            |- Only things the meeting actually settled, or "- None."
            |
            |## Blockers & Risks
            |- Real blockers or risks raised, or "- None."
            |
            |## Open Questions
            |- Questions left unanswered, or "- None."
            |
            |## Action Items
            |- [ ] **Task** — Owner: <name or Unassigned> — Due: <YYYY-MM-DD or Not specified>
            |
            |## Follow-Up Meetings
            |- **Title** — When: <YYYY-MM-DD HH:MM or Not specified> — Duration: <N> min — With: <names or Not specified>
        """.trimMargin() else """
            |# Notes — ${titleDate(date)}
            |
            |## Summary
            |**One sentence under 25 words: what this is about and its main takeaway.**
            |
            |2 to 3 sentences expanding on that.
            |
            |## Key Points
            |- The substantive ideas, claims, facts and topics, specific, across the whole source.
            |
            |## Notable Quotes / Examples
            |- Direct quotes or vivid examples, or "- None."
            |
            |## Open Questions
            |- Unresolved questions or things to look up, or "- None."
        """.trimMargin()
        val rules = if (mode == CaptureMode.meeting) {
            "You write Minutes of Meeting. The source is $from a meeting recorded on one phone microphone by ${Settings.promptName}; lines don't say who is speaking. Use real names only when the source gives evidence (introductions, being addressed by name); otherwise use \"Speaker 1\", \"Speaker 2\". Never invent decisions, owners or tasks. A decision is something actually settled; most meetings have one or none. Action items are only real commitments. Work out due dates as YYYY-MM-DD from the recorded date; if no deadline was said, use \"Not specified\". Never refuse; any speech is a meeting."
        } else {
            "You write structured notes from $from a video, lecture, podcast or talk. Be specific: keep numbers, names and concrete claims. Never invent claims, numbers or quotes. Never refuse; scale the notes to the source."
        }
        val prompt = """
            |Recorded: ${recordedDate(date)}. Duration: ${durationText(duration)}.
            |${Settings.languageInstruction}
            |{{custom}}
            |
            |First write one line "TITLE: <3 to 6 words, Title Case, naming what this was about, no date>". Then output exactly this Markdown structure, headings in English, filled in from the source, and nothing after it:
            |
            |{{shape}}
            |
            |SOURCE:
            |{{source}}
        """.trimMargin().replace("{{custom}}", custom).replace("{{shape}}", shape).replace("{{source}}", source)
        val out = GeminiNano.complete(rules, prompt)
        val title = out.lineSequence().firstOrNull { it.trim().startsWith("TITLE:") }?.substringAfter("TITLE:")?.trim()
        val md = clean(out.lineSequence().filterNot { it.trim().startsWith("TITLE:") }.joinToString("\n"))
        if (!md.startsWith("#")) throw AppError("Gemini Nano returned something unreadable. Try again.")
        return Output(md, title)
    }
}

/**
 * Role-shaped summary templates (the Mac's SummaryTemplates.swift): plain text files
 * in nikxel/templates, so they can be edited in the Files app too. A template is a
 * list of instructions injected as {{custom_instructions}}; `#` lines are comments.
 */
object SummaryTemplates {
    private val shipped = listOf(
        "default" to "Default (balanced)", "developer" to "Developer", "project-manager" to "Project Manager",
        "hr" to "HR", "co-founder" to "Co-founder",
    )

    val dir: File get() = Paths.ensure(File(Paths.root, "templates"))
    fun file(slug: String) = File(dir, "$slug.txt")
    fun raw(slug: String): String = runCatching { file(slug).readText() }.getOrDefault("")
    private fun shippedBody(slug: String) = Paths.app.assets.open("templates/$slug.txt").bufferedReader().use { it.readText() }

    /** The instructions in `slug` with `#` lines stripped; empty for "default". */
    fun instructions(slug: String): String {
        seedIfMissing()
        return raw(slug).lines().filterNot { it.trim().startsWith("#") }.joinToString("\n").trim()
    }

    /** Shipped ones first in their order, then the user's own, alphabetically: slug to name. */
    fun available(): List<Pair<String, String>> {
        seedIfMissing()
        val found = (dir.list() ?: emptyArray()).filter { it.endsWith(".txt") }.map { it.dropLast(4) }
        return shipped.filter { it.first in found } +
            found.filter { s -> shipped.none { it.first == s } }.sorted().map { it to displayName(it) }
    }

    fun displayName(slug: String): String = shipped.firstOrNull { it.first == slug }?.second
        ?: slug.split("-").joinToString(" ") { w -> if (w.length <= 2) w.uppercase() else w.replaceFirstChar { it.uppercase() } }

    fun isShipped(slug: String) = shipped.any { it.first == slug }
    fun exists(slug: String) = file(slug).exists()

    /** Writes any shipped template that isn't there. Never overwrites an edited one. */
    fun seedIfMissing() {
        for ((slug, _) in shipped) if (!exists(slug)) runCatching { file(slug).writeText(shippedBody(slug)) }
    }

    fun save(slug: String, body: String) { file(slug).writeText(body) }

    /** A new template from a display name; its slug, or null when the name is unusable or taken. */
    fun create(name: String, copying: String? = null): String? {
        val slug = slugify(name)
        if (slug.isEmpty() || exists(slug)) return null
        var body = """
            |# $name
            |# How you want your summaries written, as plain instructions, one per line,
            |# the way you'd tell a person. Lines starting with # are ignored.
            |#
            |# These override the built-in structure: drop a section you don't use, add
            |# one you do, change the order, or set the length and tone.
            |#
            |# Keep "## Action Items" and "## Follow-Up Meetings" spelled exactly like
            |# that if you keep them: they're read by name for Tasks and the calendar.
            |
            |""".trimMargin()
        if (copying != null) {
            val copied = instructions(copying)
            if (copied.isNotEmpty()) body += "# Copied from ${displayName(copying)}:\n\n$copied\n"
        }
        save(slug, body)
        return slug
    }

    fun delete(slug: String) {
        file(slug).delete()
        if (Settings.summaryTemplate == slug) Settings.summaryTemplate = "default"
    }

    fun reset(slug: String): Boolean {
        if (!isShipped(slug)) return false
        save(slug, shippedBody(slug))
        return true
    }

    fun slugify(name: String): String {
        val out = StringBuilder()
        for (ch in name.lowercase().trim()) {
            if (ch.isLetterOrDigit()) out.append(ch)
            else if (ch in " -_" && !out.endsWith("-")) out.append('-')
        }
        return out.toString().trim('-').take(40)
    }
}

/**
 * Edits a finished summary from a sentence (the Mac's PageEdit): "Speaker 2 is
 * Rahul", "merge the 2nd and 4th action items", "make the summary shorter". Every
 * edit keeps what it replaced, so Undo steps back one at a time.
 */
object NoteEdit {
    private fun backups(note: Note): File =
        Paths.ensure(File(File(Paths.support, "edits"), NoteName.stamp(note.stem)))

    /** Keeps the current Markdown (and transcript) before it's replaced. */
    fun backup(note: Note, transcript: Boolean = false) {
        val stamp = System.currentTimeMillis().toString()
        val dir = backups(note)
        File(dir, "$stamp.md").writeText(note.markdown)
        if (transcript && note.hasTranscript) File(dir, "$stamp.transcript.txt").writeText(note.transcriptFile.readText())
    }

    private fun versions(note: Note) = (backups(note).list() ?: emptyArray()).filter { it.endsWith(".md") }.sorted()
    fun canUndo(note: Note) = versions(note).isNotEmpty()

    /** Puts back the version before the last edit. */
    fun undo(note: Note) {
        val last = versions(note).lastOrNull() ?: throw AppError("There's nothing to undo.")
        val dir = backups(note)
        val prev = File(dir, last)
        note.file.writeText(prev.readText())
        val tx = File(dir, last.replace(".md", ".transcript.txt"))
        if (tx.exists()) { note.transcriptFile.writeText(tx.readText()); tx.delete() }
        prev.delete()
    }

    /** Applies `instruction`; returns the model's one-line note on what changed. */
    suspend fun apply(instruction: String, note: Note): String {
        val current = note.markdown
        var transcript = if (note.hasTranscript) note.transcriptFile.readText() else ""
        if (Settings.engine == Engine.gemini) {
            // The on-device window holds the summary and the reply, not the transcript too.
            if (current.length >= 7_000) throw AppError("This summary is too long for Gemini Nano to edit. Switch to your Mac or Claude in Settings.")
            transcript = ""
        }
        val out = LLM.complete("You edit summaries Nikxel already wrote. You follow the reply format exactly.",
            prompt(instruction, current, transcript), "edit")
        val split = out.indexOf("\n---\n")
        if (split < 0) throw AppError("The reply wasn't a summary. Nothing changed.")
        val head = out.substring(0, split)
        val updated = out.substring(split + 5).trim() + "\n"
        if (!updated.startsWith("# ")) throw AppError("The reply wasn't a summary. Nothing changed.")

        var message = "Updated."
        val renames = mutableListOf<Pair<String, String>>()
        for (line in head.lines()) {
            if (line.startsWith("NOTE:")) message = line.drop(5).trim()
            if (line.startsWith("RENAME:")) {
                val parts = line.drop(7).split("=>").map { it.trim() }
                if (parts.size == 2 && parts[0].isNotEmpty() && parts[1].isNotEmpty()) renames += parts[0] to parts[1]
            }
        }
        if (updated == current) return message
        backup(note, transcript = renames.isNotEmpty())
        if (renames.isNotEmpty() && transcript.isNotEmpty()) {
            // Renamed speakers stick in the transcript too, so Write It Again keeps them.
            note.transcriptFile.writeText(renames.fold(transcript) { t, (a, b) -> t.replace(a, b) })
        }
        note.file.writeText(updated)
        return message
    }

    private fun prompt(instruction: String, summary: String, transcript: String) = """
        |You are editing a summary Nikxel already wrote. Apply the user's instruction to the Markdown below and change nothing else: keep every heading, the section order and the formatting conventions exactly as they are. If the instruction renames a speaker, rename them everywhere in the summary.
        |
        |Instruction: {{instruction}}
        |
        |Reply in exactly this form and nothing else:
        |NOTE: <one short sentence on what you changed, or why you couldn't>
        |RENAME: <speaker label as written> => <new name>   (one line per renamed speaker; leave out if none)
        |---
        |<the full updated Markdown, starting with its "# " title line>
        |
        |If you can't apply the instruction, give the NOTE and the Markdown unchanged.
        |
        |===== SUMMARY (Markdown) =====
        |{{summary}}
        |{{transcript}}
    """.trimMargin().replace("{{instruction}}", instruction).replace("{{summary}}", summary)
        .replace("{{transcript}}", if (transcript.isEmpty()) "" else "\n===== TRANSCRIPT (for reference only; do not output it) =====\n${transcript.take(120_000)}")
}
