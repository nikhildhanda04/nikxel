import Foundation
import FoundationModels

/// Writes the meeting minutes or notes from a transcript.
///
/// Claude gets the Mac's prompts (MOMGenerator), adapted for one phone mic.
/// Apple's on-device model has a ~4k-token window, so a long transcript is first
/// condensed part by part, then the final pass fills a typed structure (guided
/// generation) that is rendered into the same Markdown, so the Library, Google
/// Tasks and the Mac all read the result the same way.
@MainActor
enum Summarizer {
    struct Output {
        var markdown: String
        var title: String?
    }

    /// A recording with no speech: Retry can't help it, so the Unfinished card offers Delete instead.
    static let nothingHeard = "Nothing was heard in this recording, so there was nothing to summarize."

    static func summarize(transcript raw: String, mode: CaptureMode, date: Date, duration: TimeInterval,
                          template: String? = nil,
                          status: @escaping (String) -> Void) async throws -> Output {
        let transcript = Corrections.apply(raw)
        let s = Settings.shared
        let words = transcript.split(whereSeparator: \.isWhitespace).count
        guard words >= 3 else { throw AppError(Summarizer.nothingHeard) }

        switch s.engine {
        case .mac:
            status(mode == .meeting ? "Your Mac is writing the minutes…" : "Your Mac is writing the notes…")
            let prompt = fill(mode == .meeting ? meetingPrompt : notesPrompt, date: date, duration: duration,
                              transcript: transcript, template: template)
            let md = try await MacBridge.complete(system: "You write meeting minutes and notes for Nikxel. Reply with the Markdown only.",
                                                  prompt: prompt, kind: "minutes")
            guard !md.isEmpty else { throw AppError("The Mac returned an empty summary.") }
            status("Naming it…")
            let title = try? await MacBridge.complete(system: "Reply with a short title only.", prompt: NoteName.prompt(summary: md), kind: "title")
            return Output(markdown: md, title: title)

        case .claude:
            status(mode == .meeting ? "Writing the minutes…" : "Writing the notes…")
            let prompt = fill(mode == .meeting ? meetingPrompt : notesPrompt, date: date, duration: duration,
                              transcript: transcript, template: template)
            var md = try await Claude.complete(key: s.claudeKey, model: s.claudeModel,
                                               system: "You write meeting minutes and notes for Nikxel.", prompt: prompt)
            md = md.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !md.isEmpty else { throw AppError("Claude returned an empty summary.") }
            status("Naming it…")
            let title = try? await Claude.complete(key: s.claudeKey, model: s.claudeModel, system: "Reply with a short title only.",
                                                   prompt: NoteName.prompt(summary: md), effort: "low")
            return Output(markdown: md, title: title)

        case .apple:
            try AppleLLM.check()
            var source = transcript
            var round = 1
            while source.count > appleFinalBudget {
                status(round == 1 ? "Reading it in parts…" : "Condensing…")
                source = try await condense(source, mode: mode) { done, total in
                    status("Reading part \(done) of \(total)…")
                }
                round += 1
                if round > 4 { break }
            }
            status(mode == .meeting ? "Writing the minutes…" : "Writing the notes…")
            return mode == .meeting
                ? try await appleMeeting(source, condensed: round > 1, date: date, duration: duration, template: template)
                : try await appleNotes(source, condensed: round > 1, date: date, duration: duration, template: template)
        }
    }

    // MARK: - Claude prompts (from MOMGenerator.swift)

    static func fill(_ prompt: String, date: Date, duration: TimeInterval, transcript: String, template: String? = nil) -> String {
        let s = Settings.shared
        let custom = s.customInstructions(template: template)
        return prompt
            .replacingOccurrences(of: "{{language_instruction}}", with: s.languageInstruction)
            .replacingOccurrences(of: "{{user_name}}", with: s.promptName)
            .replacingOccurrences(of: "{{custom_instructions}}", with: custom.isEmpty ? "" : custom + "\n")
            .replacingOccurrences(of: "{{date}}", with: recordedDate(date))
            .replacingOccurrences(of: "{{duration}}", with: durationText(duration))
            .replacingOccurrences(of: "{{transcript}}", with: transcript)
    }

    static func recordedDate(_ d: Date) -> String {
        let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.dateFormat = "yyyy-MM-dd HH:mm (EEEE)"
        return f.string(from: d)
    }

    static func titleDate(_ d: Date) -> String {
        let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.dateFormat = "yyyy-MM-dd HH:mm"
        return f.string(from: d)
    }

    static func durationText(_ t: TimeInterval) -> String {
        let m = Int(t) / 60, s = Int(t) % 60
        return m >= 60 ? "\(m / 60)h \(m % 60)m" : m > 0 ? "\(m)m \(s)s" : "\(s)s"
    }

    static let notesPrompt = """
You are generating structured notes from the transcript of a YouTube video,
lecture, podcast, talk, or other single-source spoken content. Always produce
the Markdown below — never refuse or output a "not enough content" message.

{{language_instruction}}
Section headings (Summary, Key Points, etc.) stay in English regardless, so
the structure is always scannable — only the content inside each section
follows the language rule above.

Recorded: {{date}}
Duration: {{duration}}

{{custom_instructions}}
Output this exact Markdown structure (keep section headings in English):

# Notes — {{date}}

## Summary
**One sentence, under 25 words: what this is about and its main takeaway.**

2-3 sentences expanding on that: the main thrust and how it develops.

## Key Points
- The substantive ideas, claims, arguments, facts, or topics covered.
- Be specific. Quote numbers, names, examples, and concrete claims where they appear.
- Cover the full arc of the content, not just the opening.

## Notable Quotes / Examples
- Direct quotes, vivid examples, or stories the speaker used to make a point.
- If none stand out, write "- None." — don't skip the section.

## Open Questions
- Unresolved questions, things to look up, or topics flagged for later.
- If none, write "- None." — don't skip the section.

Rules:
- Never invent claims, numbers, or quotes not in the transcript.
- If the transcript is short or sparse, still produce all four sections —
  scale the content to the source.
- Output ONLY the Markdown — no preamble, no closing remarks, no commentary.

---
TRANSCRIPT:
{{transcript}}
"""

    static let meetingPrompt = """
You are generating Minutes of Meeting (MOM) from a transcript of a meeting,
call, or 1:1 conversation.

## How to read this transcript

Every line is "[timestamp] text". The whole meeting was recorded by ONE
microphone: the phone of {{user_name}}, who was in the room (or had the call
on speaker). Every voice is mixed into the same track, and nothing in a line
says who is speaking.

Your first job is to work out how many distinct people spoke, and which lines
belong to which of them.

### Separating the people

Use the evidence actually present in the transcript:
- Self-introductions ("Hi, this is Priya", "Rohan here").
- Direct address and handoffs ("Sam, what do you think?", "over to you, Ann")
  — the lines that follow usually belong to the person just addressed.
- Someone answering a question that was clearly put to a specific person.
- Continuity of role and topic: whoever owns the design discussion through the
  call is one person; whoever keeps answering budget questions is another.
- Timestamp gaps between consecutive lines. A noticeable pause often marks a
  turn change; continuous back-to-back lines usually do not.
- Shifts in how someone speaks: a different register, filler words, or
  language mix is a real signal.

### Speaker rules (these matter — getting them wrong is worse than being vague)

- Give every distinct person ONE stable label and use it everywhere in the
  output. Use a real name only when the transcript gives you evidence for it.
  Otherwise use "Speaker 1", "Speaker 2", … numbered by when they first speak.
- Never collapse two different people into one label. If two people clearly
  spoke, list two speakers — even if one of them has no name.
- Never split one person into two just because they paused or changed topic.
- A name MENTIONED in the meeting is not automatically a SPEAKER. People get
  talked about while absent. Only treat a name as a speaker when someone
  addresses them and they respond, or they introduce themselves.
- {{user_name}} recorded this and was almost certainly one of the speakers.
  Label lines as theirs only with evidence (they're addressed by name, or they
  speak about things that are clearly theirs). If {{user_name}} is literally
  "Me", no name was configured — call that person "Me" and do NOT invent a name.
- When you genuinely cannot separate the voices, say so plainly: list
  "Participants — could not be separated reliably" and attribute the lines to
  "Participants". An honest "Participants" beats a confident wrong name.

Always produce the Markdown below — never refuse, never output a "not a real
meeting" message, and never claim "no credible conversation occurred" or any
similar bail-out. If the transcript has any speech at all, treat it as a real
meeting and fill in every section from what was said. A short, casual, or
non-English meeting is still a meeting.

{{language_instruction}}
Section headings stay in English regardless, so the structure is always
scannable — only the content inside each section follows the language rule
above.

Recorded: {{date}}
Duration: {{duration}}

{{custom_instructions}}
Output this exact Markdown structure (keep section headings in English):

# Meeting — {{date}}

## Summary
**One sentence, under 25 words: what the meeting was about and where it landed.**

Then 3-5 sentences: the main threads of discussion, what was agreed, and what
is still open. Someone who missed the call should be able to read only this
section and know what happened. Keep it a short paragraph, not a transcript
recap.

## Speakers
- One line per distinct person you identified: the bold label you will use for
  them below, then the evidence you used ("introduced themselves", "addressed
  as Priya", "answered all the pricing questions").

## Per-Speaker Highlights
One block per person: their label in bold on its own line, then 2-5 short
bullets (one point each, one line where possible) on what they contributed,
asked, proposed, pushed back on, or committed to. Use the exact labels from
the Speakers list.

## Decisions
A decision is something the meeting actually settled and committed to: a
choice between options, a go/no-go, a priority set, a plan agreed. Most
meetings have ONE, or none; a long meeting may have two or three. One line
each. Things only discussed, suggested or proposed, opinions, tasks someone
will do, and status updates are NOT decisions. When unsure whether something
was really decided, it wasn't. If nothing was settled, write "- None."

## Blockers & Risks
- Only real blockers or risks raised on the call, one line each, naming who
  is blocked and on what. If none, write "- None."

## Open Questions
- Only questions left unanswered or points parked for later, one line each.
  If none, write "- None."

## Action Items
Only real commitments: someone agreed, or was asked and accepted, that a
specific thing will get done. Usually 2-5. Fold the small steps of one job
into a single item. Leave out vague intentions ("we should look into…"),
things already done during the call, and anything nobody agreed to do.
- Format every task as: `- [ ] **Task** — Owner: <name or Unassigned> — Due: <YYYY-MM-DD or Not specified>`
- Due dates must be written as YYYY-MM-DD. If a day was named without a date
  ("by Friday", "end of next week"), work out the actual date from the
  "Recorded" date above and write that. If no deadline was mentioned at all,
  write "Not specified" — never guess one.
- Write each task as one short, self-contained instruction someone could act
  on without reading the rest of the note: "Send Priya the updated pricing
  sheet", not "pricing sheet".
- A task someone took on themselves ("I'll check with finance") is owned by
  that speaker. Owner is the speaker label from the Speakers section; if
  nobody picked it up, write "Unassigned".
- Check the last few minutes of the transcript — tasks cluster at the end.
- If there are genuinely none, write "- [ ] None — no tasks came out of this
  meeting."

## Follow-Up Meetings
Only meetings the call actually agreed to schedule — "let's do a design review
Thursday at 3", "same time next week", "I'll set up a call with legal".
- Format each as: `- **Title** — When: <YYYY-MM-DD HH:MM or Not specified> — Duration: <N> min — With: <names or Not specified>`
- When must be a real date and a real 24-hour time, worked out from the
  "Recorded" date above. A meeting agreed for "Thursday afternoon" with no
  time given is `Not specified` — do NOT pick a plausible hour. A calendar
  entry at an invented time is worse than no entry.
- Duration: use what was said; if nothing was said, write 30 min.
- Do not list meetings that already happened, recurring meetings that already
  exist, or vague intentions ("we should sync more often").
- If none, write "- None."

## Agent Prompts
Ready-to-paste prompts for the Action Items that are software work, so a task
can go straight into a coding agent without being rewritten by hand.

Which tasks get one:
- Include anything that lands as a code, config, schema, infrastructure, test,
  or documentation change in a repository.
- Skip everything else — calls, approvals, chasing people, scheduling,
  purchasing, decisions still to be made. Most meetings yield only one or two
  codeable tasks, and sometimes none.
- If none qualify, write "- None — no code changes came out of this meeting."
  and nothing else in this section.

Format each one as a heading followed by a fenced code block, so it can be
copied in one go:

### <short task name> — <Owner>
```
<prompt text>
```

Inside each block, as flowing prose and bullets: the goal in one imperative
sentence; the background from the meeting (the problem, why it came up, stated
constraints, deadline, who wanted it); the specific changes as bullets; how to
tell it's done; and whatever the meeting left unspecified, as open points the
agent should ask about. NEVER invent file paths, function names, table names,
endpoints, libraries or versions — use only identifiers actually said out
loud. Don't guess at the repository's structure. Keep every requirement
traceable to the transcript, and write each prompt so it reads correctly on
its own.

Rules:
- Never invent attendees, decisions, owners, blockers, or commitments that
  aren't in the transcript.
- Keep speaker labels identical across every section.
- Output ONLY the Markdown — no preamble, no closing remarks, no commentary.

---
TRANSCRIPT (one microphone, speakers not labelled):
{{transcript}}
"""

    // MARK: - Apple Intelligence (on device)

    /// Characters of source the final on-device pass takes; the rest of the
    /// window is instructions, the schema and the answer.
    static let appleFinalBudget = 5_000
    static let appleChunk = 4_500

    /// Map step: terse notes per part, so the final pass sees the whole arc.
    static func condense(_ text: String, mode: CaptureMode, progress: (Int, Int) -> Void) async throws -> String {
        let parts = chunks(text, size: appleChunk)
        let kind = mode == .meeting ? "a meeting" : "a talk or video"
        let instructions = """
        You take notes on one part of \(kind). Write terse bullet notes that keep: \
        the topics, concrete claims and numbers, names of people, anything decided, \
        every commitment (who will do what, by when), questions left open, and any \
        meeting someone agreed to schedule (with its day and time). At most 12 bullets. \
        No preamble. Keep timestamps for commitments only.
        """
        var out: [String] = []
        for (i, part) in parts.enumerated() {
            progress(i + 1, parts.count)
            let session = LanguageModelSession(instructions: instructions)
            let notes = try await session.respond(to: "Part \(i + 1) of \(parts.count):\n\n\(part)").content
            out.append("Part \(i + 1):\n\(notes.trimmingCharacters(in: .whitespacesAndNewlines))")
        }
        return out.joined(separator: "\n\n")
    }

    /// Splits on line or sentence ends near `size` characters.
    static func chunks(_ text: String, size: Int) -> [String] {
        var out: [String] = [], cur = ""
        let pieces = text.contains("\n") ? text.components(separatedBy: "\n") : text.components(separatedBy: ". ")
        let sep = text.contains("\n") ? "\n" : ". "
        for p in pieces {
            if cur.count + p.count > size, !cur.isEmpty { out.append(cur); cur = "" }
            if p.count > size {
                var rest = Substring(p)
                while rest.count > size { out.append(String(rest.prefix(size))); rest = rest.dropFirst(size) }
                cur = String(rest)
            } else {
                cur += (cur.isEmpty ? "" : sep) + p
            }
        }
        if !cur.isEmpty { out.append(cur) }
        return out
    }

    private static func appleContext(date: Date, duration: TimeInterval, template: String?) -> String {
        let s = Settings.shared
        let custom = String(s.customInstructions(template: template).prefix(800))
        return """
        Recorded: \(recordedDate(date)). Duration: \(durationText(duration)).
        \(s.languageInstruction)
        \(custom)
        """
    }

    static func appleMeeting(_ source: String, condensed: Bool, date: Date, duration: TimeInterval, template: String?) async throws -> Output {
        let name = Settings.shared.promptName
        let instructions = """
        You write Minutes of Meeting. The source is \(condensed ? "notes taken on each part of" : "the transcript of") \
        a meeting recorded on one phone microphone by \(name); lines don't say who is speaking. \
        Use real names only when the source gives evidence (introductions, being addressed by name); \
        otherwise use "Speaker 1", "Speaker 2". Never invent decisions, owners or tasks. \
        A decision is something actually settled; most meetings have one or none. \
        Action items are only real commitments. Work out due dates as YYYY-MM-DD from the recorded date; \
        if no deadline was said, use "Not specified". Never refuse; any speech is a meeting.
        """
        let prompt = "\(appleContext(date: date, duration: duration, template: template))\n\nSOURCE:\n\(source)"
        let session = LanguageModelSession(instructions: instructions)
        let d = try await session.respond(to: prompt, generating: MeetingDigest.self).content
        return Output(markdown: render(d, date: date), title: d.title)
    }

    static func appleNotes(_ source: String, condensed: Bool, date: Date, duration: TimeInterval, template: String?) async throws -> Output {
        let instructions = """
        You write structured notes from \(condensed ? "notes taken on each part of" : "the transcript of") \
        a video, lecture, podcast or talk. Be specific: keep numbers, names and concrete claims. \
        Never invent claims, numbers or quotes. Never refuse; scale the notes to the source.
        """
        let prompt = "\(appleContext(date: date, duration: duration, template: template))\n\nSOURCE:\n\(source)"
        let session = LanguageModelSession(instructions: instructions)
        let d = try await session.respond(to: prompt, generating: NotesDigest.self).content
        return Output(markdown: render(d, date: date), title: d.title)
    }

    private static func bullets(_ items: [String]) -> String {
        let clean = items.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        return clean.isEmpty ? "- None." : clean.map { "- \($0)" }.joined(separator: "\n")
    }

    static func render(_ d: MeetingDigest, date: Date) -> String {
        let tasks = d.actionItems.filter { !$0.task.isEmpty }
        let taskLines = tasks.isEmpty
            ? "- [ ] None — no tasks came out of this meeting."
            : tasks.map { t in
                let due = t.due.range(of: #"^\d{4}-\d{2}-\d{2}$"#, options: .regularExpression) != nil ? t.due : "Not specified"
                let owner = t.owner.trimmingCharacters(in: .whitespaces).isEmpty ? "Unassigned" : t.owner
                return "- [ ] **\(t.task)** — Owner: \(owner) — Due: \(due)"
            }.joined(separator: "\n")
        let followLines = d.followUps.isEmpty ? "- None." : d.followUps.map { f in
            let when = f.when.range(of: #"^\d{4}-\d{2}-\d{2} \d{2}:\d{2}$"#, options: .regularExpression) != nil ? f.when : "Not specified"
            let with = f.with.isEmpty ? "Not specified" : f.with
            return "- **\(f.title)** — When: \(when) — Duration: \(max(f.minutes, 15)) min — With: \(with)"
        }.joined(separator: "\n")
        return """
        # Meeting — \(titleDate(date))

        ## Summary
        **\(d.headline)**

        \(d.summary)

        ## Speakers
        \(bullets(d.speakers))

        ## Decisions
        \(bullets(d.decisions))

        ## Blockers & Risks
        \(bullets(d.blockers))

        ## Open Questions
        \(bullets(d.openQuestions))

        ## Action Items
        \(taskLines)

        ## Follow-Up Meetings
        \(followLines)
        """
    }

    static func render(_ d: NotesDigest, date: Date) -> String {
        """
        # Notes — \(titleDate(date))

        ## Summary
        **\(d.headline)**

        \(d.summary)

        ## Key Points
        \(bullets(d.keyPoints))

        ## Notable Quotes / Examples
        \(bullets(d.quotes))

        ## Open Questions
        \(bullets(d.openQuestions))
        """
    }
}

// MARK: - Guided generation shapes

@Generable
struct MeetingDigest {
    @Guide(description: "A file name for these minutes: 3 to 6 words, Title Case, naming the client, project or main decision. No date.")
    var title: String
    @Guide(description: "One sentence under 25 words: what the meeting was about and where it landed.")
    var headline: String
    @Guide(description: "3 to 5 sentences: the main threads, what was agreed, what is still open.")
    var summary: String
    @Guide(description: "One entry per distinct person: their label, an em dash, then the evidence for it. Example: \"Priya — introduced herself\".")
    var speakers: [String]
    @Guide(description: "Only things the meeting actually settled. Usually zero or one.")
    var decisions: [String]
    @Guide(description: "Real blockers or risks raised, naming who is blocked on what.")
    var blockers: [String]
    @Guide(description: "Questions left unanswered or parked for later.")
    var openQuestions: [String]
    @Guide(description: "Only real commitments someone agreed to.")
    var actionItems: [TaskDraft]
    @Guide(description: "Only meetings the call agreed to schedule.")
    var followUps: [FollowUpDraft]
}

@Generable
struct TaskDraft {
    @Guide(description: "One short self-contained instruction, e.g. \"Send Priya the updated pricing sheet\".")
    var task: String
    @Guide(description: "The speaker label who owns it, or \"Unassigned\".")
    var owner: String
    @Guide(description: "YYYY-MM-DD worked out from the recorded date, or \"Not specified\".")
    var due: String
}

@Generable
struct FollowUpDraft {
    var title: String
    @Guide(description: "YYYY-MM-DD HH:MM in 24-hour time, or \"Not specified\" when no time was said.")
    var when: String
    @Guide(description: "Minutes; 30 when nothing was said.")
    var minutes: Int
    @Guide(description: "Who attends, or empty.")
    var with: String
}

@Generable
struct NotesDigest {
    @Guide(description: "A file name: 3 to 6 words, Title Case, naming the subject. No date.")
    var title: String
    @Guide(description: "One sentence under 25 words: what this is about and its main takeaway.")
    var headline: String
    @Guide(description: "2 to 3 sentences expanding on that.")
    var summary: String
    @Guide(description: "The substantive ideas, claims, facts and topics, specific, across the whole source.")
    var keyPoints: [String]
    @Guide(description: "Direct quotes or vivid examples the speaker used.")
    var quotes: [String]
    @Guide(description: "Unresolved questions or things to look up.")
    var openQuestions: [String]
}
