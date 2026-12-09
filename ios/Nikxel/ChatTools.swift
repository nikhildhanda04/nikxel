import EventKit
import Foundation
import FoundationModels

/// What the chat can look up and do by itself (the Mac's chat that "looks things
/// up for you"): search and read your notes and transcripts, your tasks, the
/// calendar, reminders, Gmail, and the day review; add a reminder, a Google task or
/// a calendar event, tick a task, draft a mail. It never deletes anything, and mail
/// only goes out when your own message says "send it".
@MainActor
enum ChatTools {
    /// Status shown under the chat while a tool runs.
    static func label(_ name: String) -> String {
        switch name {
        case "search_notes": "Searching your notes…"
        case "read_note": "Reading the note…"
        case "list_tasks": "Checking your tasks…"
        case "set_task_done": "Ticking it off…"
        case "calendar": "Looking at your calendar…"
        case "create_event": "Adding it to your calendar…"
        case "list_reminders": "Checking your reminders…"
        case "add_reminder": "Adding a reminder…"
        case "add_google_task": "Adding it to Google Tasks…"
        case "mail_search": "Looking through your mail…"
        case "mail_read": "Reading the mail…"
        case "mail_draft": "Drafting the mail…"
        case "mail_modify": "Tidying your inbox…"
        case "day_review": "Summing up the day…"
        case "edit_note": "Editing the note…"
        default: "Working…"
        }
    }

    // MARK: Claude tool definitions

    static var definitions: [[String: Any]] {
        func tool(_ name: String, _ description: String, _ props: [String: [String: Any]], _ required: [String] = []) -> [String: Any] {
            ["name": name, "description": description,
             "input_schema": ["type": "object", "properties": props, "required": required]]
        }
        let str: [String: Any] = ["type": "string"]
        func s(_ d: String) -> [String: Any] { str.merging(["description": d]) { $1 } }
        var out = [
            tool("search_notes", "Search the user's recorded meeting minutes and notes (summaries and transcripts). Returns matching notes with id, date, title, headline and a snippet. An empty query lists the most recent ones.",
                 ["query": s("Words to look for; empty for the latest."), "limit": ["type": "integer", "description": "At most this many, default 10."]]),
            tool("read_note", "Read one note's full Markdown summary, or its transcript.",
                 ["id": s("The note id from search_notes."), "transcript": ["type": "boolean", "description": "true for the raw transcript instead of the summary."]], ["id"]),
            tool("list_tasks", "Action items from the user's meetings (last 60 days), with owner, due date, done/open, the meeting they came from, and a task_id.",
                 ["mine_only": ["type": "boolean"], "include_done": ["type": "boolean"]]),
            tool("set_task_done", "Tick (or untick) a meeting action item. Only when the user says it's done.",
                 ["task_id": s("From list_tasks."), "done": ["type": "boolean"]], ["task_id", "done"]),
            tool("calendar", "Events from Google Calendar and the iPhone's calendars.",
                 ["from": s("yyyy-MM-dd, default today."), "days": ["type": "integer", "description": "How many days, default 1, at most 14."]]),
            tool("create_event", "Put an event on the user's Google Calendar (with a Meet link). Only when the user asks for it.",
                 ["title": str, "start": s("yyyy-MM-dd HH:mm, 24-hour, local time."), "minutes": ["type": "integer"], "with": s("Who, optional.")], ["title", "start"]),
            tool("list_reminders", "The user's open Apple Reminders.", [:]),
            tool("add_reminder", "Add an Apple Reminder, which alerts the user at its due time. Use for \"remind me…\".",
                 ["title": str, "due": s("yyyy-MM-dd HH:mm, optional.")], ["title"]),
            tool("add_google_task", "Add a task to the user's Google Tasks.",
                 ["title": str, "due": s("yyyy-MM-dd, optional."), "notes": s("Optional.")], ["title"]),
            tool("day_review", "The end-of-day review for a date: meetings, what got done, open tasks, tomorrow. Writes it if it doesn't exist yet.",
                 ["date": s("yyyy-MM-dd, default today."), "rewrite": ["type": "boolean"]]),
            tool("edit_note", "Change a note's summary from an instruction, e.g. rename Speaker 2 to Rahul, or fix an action item. Only when the user asks to change a note.",
                 ["id": str, "instruction": str], ["id", "instruction"]),
        ]
        if Google.shared.hasMail {
            out += [
                tool("mail_search", "Search the user's Gmail with Gmail's search syntax (e.g. \"is:unread in:inbox\", \"from:priya invoice newer_than:7d\"). Returns id, from, subject, date and snippet.",
                     ["query": str, "limit": ["type": "integer"]], ["query"]),
                tool("mail_read", "Read one mail's text.", ["id": str], ["id"]),
                tool("mail_draft", "Save a draft in Gmail (never sends). Tell the user it's in Drafts and that they can say \"send it\" to send it.",
                     ["to": str, "cc": str, "subject": str, "body": str, "reply_to_id": s("A mail id when this is a reply.")], ["to", "subject", "body"]),
                tool("mail_modify", "Archive, mark read/unread or star mails. Only when the user asks.",
                     ["ids": ["type": "array", "items": str], "op": ["type": "string", "enum": ["archive", "read", "unread", "star"]]], ["ids", "op"]),
            ]
        }
        return out
    }

    /// Runs a tool; errors come back as text so the model can tell the user.
    static func run(_ name: String, _ input: [String: Any]) async -> String {
        do {
            return try await perform(name, input)
        } catch {
            return "Error: \(error.localizedDescription)"
        }
    }

    private static func perform(_ name: String, _ a: [String: Any]) async throws -> String {
        func str(_ k: String) -> String { (a[k] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines) }
        func int(_ k: String) -> Int? { (a[k] as? NSNumber)?.intValue ?? (a[k] as? String).flatMap { Int($0) } }
        func bool(_ k: String) -> Bool { (a[k] as? Bool) ?? (a[k] as? NSNumber)?.boolValue ?? false }
        switch name {
        case "search_notes": return searchNotes(str("query"), limit: int("limit") ?? 10)
        case "read_note": return try readNote(str("id"), transcript: bool("transcript"))
        case "list_tasks": return listTasks(mineOnly: bool("mine_only"), includeDone: bool("include_done"))
        case "set_task_done": return try setTaskDone(str("task_id"), a["done"] == nil ? true : bool("done"))
        case "calendar": return try await calendar(from: str("from"), days: int("days") ?? 1)
        case "create_event": return try await createEvent(title: str("title"), start: str("start"), minutes: int("minutes") ?? 30, with: str("with"))
        case "list_reminders": return listReminders()
        case "add_reminder": return try addReminder(str("title"), due: str("due"))
        case "add_google_task":
            let due = str("due").firstMatch(of: #/\d{4}-\d{2}-\d{2}/#).map { String($0.0) }
            try await Google.shared.addTask(ActionItem(task: str("title"), owner: Settings.shared.promptName, due: due, done: false),
                                            source: str("notes").isEmpty ? "Nikxel chat" : str("notes"))
            return "Added to Google Tasks: \(str("title"))\(due.map { ", due \($0)" } ?? "")."
        case "day_review": return try await dayReview(str("date"), rewrite: bool("rewrite"))
        case "edit_note":
            guard let n = note(str("id")) else { throw AppError("No note with id \(str("id")).") }
            let msg = try await NoteEdit.apply(str("instruction"), to: n)
            Library.shared.reload()
            return "Done: \(msg)"
        case "mail_search":
            let ms = try await Gmail.list(str("query"), max: min(int("limit") ?? 10, 25))
            return ms.isEmpty ? "No mail matches." : ms.map { "- [\($0.id)] \($0.from) · \($0.subject) · \($0.date): \($0.snippet.prefix(160))" }.joined(separator: "\n")
        case "mail_read":
            let m = try await Gmail.message(str("id"), full: true)
            return "From: \(m.from)\nTo: \(m.to)\nDate: \(m.date)\nSubject: \(m.subject)\n\n\(m.body.isEmpty ? m.snippet : m.body)"
        case "mail_draft":
            let reply = str("reply_to_id").isEmpty ? nil : try? await Gmail.message(str("reply_to_id"))
            let id = try await Gmail.createDraft(to: str("to"), cc: str("cc"), subject: str("subject"), body: str("body"), replyTo: reply)
            ChatModel.shared.lastDraft = (id, str("subject"), str("to"))
            return "Draft saved in Gmail (not sent). The user can say \"send it\" to send it."
        case "mail_modify":
            let ids = a["ids"] as? [String] ?? []
            guard let op = Gmail.LabelOp(rawValue: str("op")), !ids.isEmpty else { throw AppError("Nothing to change.") }
            try await Gmail.modify(ids, op)
            return "Done: \(op.rawValue) \(ids.count) mail\(ids.count == 1 ? "" : "s")."
        default: return "Unknown tool \(name)."
        }
    }

    // MARK: Notes

    static func note(_ id: String) -> Note? {
        Library.shared.notes.first { $0.stem == id || NoteName.stamp($0.stem) == id || $0.title == id }
    }

    static func searchNotes(_ query: String, limit: Int) -> String {
        let df = Summarizer.titleDate
        let words = query.lowercased().split(whereSeparator: { $0.isWhitespace }).map(String.init)
        var hits: [(Note, Int, String)] = []
        for n in Library.shared.notes {
            guard !words.isEmpty else { hits.append((n, 0, "")); continue }
            let md = n.markdown.lowercased(), title = n.title.lowercased()
            let tx = ((try? String(contentsOf: n.transcriptURL, encoding: .utf8)) ?? "").lowercased()
            var score = 0
            for w in words {
                score += title.contains(w) ? 5 : 0
                score += md.components(separatedBy: w).count - 1
                score += tx.contains(w) ? 1 : 0
            }
            guard score > 0 else { continue }
            var snippet = ""
            let text = n.markdown
            if let r = text.range(of: words.first!, options: .caseInsensitive) {
                let lo = text.index(r.lowerBound, offsetBy: -80, limitedBy: text.startIndex) ?? text.startIndex
                let hi = text.index(r.upperBound, offsetBy: 120, limitedBy: text.endIndex) ?? text.endIndex
                snippet = text[lo..<hi].replacingOccurrences(of: "\n", with: " ")
            }
            hits.append((n, score, snippet))
        }
        if !words.isEmpty { hits.sort { $0.1 != $1.1 ? $0.1 > $1.1 : $0.0.date > $1.0.date } }
        let shown = hits.prefix(max(1, min(limit, 30)))
        guard !shown.isEmpty else { return "No notes match \"\(query)\"." }
        return shown.map { n, _, snip in
            "- id: \(n.stem) | \(n.mode.title) | \(df(n.date)) | \(n.title) | \(n.headline)\(snip.isEmpty ? "" : " | …\(snip)…")"
        }.joined(separator: "\n")
    }

    static func readNote(_ id: String, transcript: Bool) throws -> String {
        guard let n = note(id) else { throw AppError("No note with id \(id). Use search_notes first.") }
        let limit = Settings.shared.engine == .apple ? 3_000 : 60_000
        if transcript {
            guard let t = try? String(contentsOf: n.transcriptURL, encoding: .utf8) else { throw AppError("This note has no transcript.") }
            return String(t.prefix(limit))
        }
        return "\(n.mode.title), \(Summarizer.titleDate(n.date)):\n\(n.markdown.prefix(limit))"
    }

    // MARK: Tasks

    static func listTasks(mineOnly: Bool, includeDone: Bool) -> String {
        let all = Tasks.all().filter { (includeDone || !$0.item.done) && (!mineOnly || $0.isMine) }
        guard !all.isEmpty else { return mineOnly ? "No open tasks of the user's." : "No open tasks." }
        return all.prefix(40).enumerated().map { i, t in
            "- task_id: \(t.note.stem)#\(t.item.task.prefix(40)) | \(t.item.done ? "done" : "open") | \(t.item.task) | owner \(t.item.owner) | due \(t.item.due ?? "not set") | from \"\(t.note.title)\" \(Summarizer.titleDate(t.note.date).prefix(10))"
        }.joined(separator: "\n")
    }

    static func setTaskDone(_ taskId: String, _ done: Bool) throws -> String {
        let parts = taskId.split(separator: "#", maxSplits: 1).map(String.init)
        guard parts.count == 2, let t = Tasks.all().first(where: { $0.note.stem == parts[0] && $0.item.task.hasPrefix(parts[1]) }) else {
            throw AppError("No task \(taskId). Use list_tasks first.")
        }
        Tasks.setDone(t, done)
        return "\(done ? "Ticked" : "Unticked"): \(t.item.task)."
    }

    // MARK: Calendar & reminders

    static let minute: DateFormatter = {
        let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.dateFormat = "yyyy-MM-dd HH:mm"; return f
    }()

    static func calendar(from: String, days: Int) async throws -> String {
        let start = ActionItem.day.date(from: from) ?? Calendar.current.startOfDay(for: Date())
        let n = max(1, min(days, 14))
        let end = Calendar.current.date(byAdding: .day, value: n, to: start)!
        var lines: [(Date, String)] = []
        var seen = Set<String>()
        let df = DateFormatter(); df.dateFormat = "EEE d MMM HH:mm"
        if Google.shared.isConnected {
            for e in try await Google.shared.events(days: n, from: start) {
                seen.insert("\(e.title)|\(Int(e.start.timeIntervalSince1970))")
                lines.append((e.start, "- \(e.allDay ? "all day " + df.string(from: e.start).prefix(10) : df.string(from: e.start))–\(e.end.formatted(date: .omitted, time: .shortened)) \(e.title)\(e.link != nil ? " (video call)" : "")\(e.location.map { " @ \($0)" } ?? "")"))
            }
        }
        let today = Today.shared
        if Settings.shared.useAppleCalendar, today.calendarAccess {
            for e in today.store.events(matching: today.store.predicateForEvents(withStart: start, end: end, calendars: nil)) {
                guard !seen.contains("\(e.title ?? "")|\(Int(e.startDate.timeIntervalSince1970))") else { continue }
                lines.append((e.startDate, "- \(e.isAllDay ? "all day " + df.string(from: e.startDate).prefix(10) : df.string(from: e.startDate)) \(e.title ?? "") [\(e.calendar.title)]"))
            }
        }
        guard Google.shared.isConnected || today.calendarAccess else { return "No calendar is connected. The user can connect Google or allow the iPhone's calendars in Settings." }
        return lines.isEmpty ? "Nothing on the calendar then." : lines.sorted { $0.0 < $1.0 }.map(\.1).joined(separator: "\n")
    }

    static func createEvent(title: String, start: String, minutes: Int, with: String) async throws -> String {
        guard let when = minute.date(from: start) else { throw AppError("start must be yyyy-MM-dd HH:mm.") }
        guard Google.shared.isConnected else { throw AppError("Google isn't connected, so I can't add calendar events.") }
        try await Google.shared.addEvent(FollowUp(title: title, when: when, minutes: max(minutes, 5), with: with), source: "Nikxel chat")
        await Today.shared.refresh(force: true)
        return "Added \"\(title)\" on \(start) for \(minutes) min, with a Meet link."
    }

    static func listReminders() -> String {
        let t = Today.shared
        guard t.remindersAccess else { return "Reminders aren't allowed yet; the user can turn them on in Settings." }
        return t.reminders.isEmpty ? "No open reminders due." : t.reminders.map { r in
            "- \(r.title ?? "")\(r.dueDateComponents?.date.map { " (due \(minute.string(from: $0)))" } ?? "")"
        }.joined(separator: "\n")
    }

    static func addReminder(_ title: String, due: String) throws -> String {
        let t = Today.shared
        guard t.remindersAccess else { throw AppError("Reminders aren't allowed. Turn on Apple Reminders in Nikxel's Settings.") }
        let r = EKReminder(eventStore: t.store)
        r.title = title
        r.calendar = t.store.defaultCalendarForNewReminders()
        if let d = minute.date(from: due) ?? ActionItem.day.date(from: due) {
            r.dueDateComponents = Calendar.current.dateComponents([.year, .month, .day, .hour, .minute], from: d)
            if due.count > 10 { r.addAlarm(EKAlarm(absoluteDate: d)) }
        }
        try t.store.save(r, commit: true)
        Task { await t.refresh(force: true) }
        return "Reminder added: \(title)\(due.isEmpty ? "" : ", \(due)")."
    }

    static func dayReview(_ date: String, rewrite: Bool) async throws -> String {
        let day = ActionItem.day.date(from: date) ?? Date()
        if !rewrite, let md = DayReview.existing(for: day) { return md }
        let url = try await DayReview.write(for: day)
        return (try? String(contentsOf: url, encoding: .utf8)) ?? ""
    }
}

// MARK: - The same tools for Apple Intelligence

/// Apple's on-device model calls these through FoundationModels; replies are
/// kept short because its window is small.
private func brief(_ s: String) -> String { s.count > 1_800 ? String(s.prefix(1_800)) + "\n…(cut)" : s }

struct SearchNotesTool: Tool {
    let name = "searchNotes"
    let description = "Search the user's recorded meetings and notes. Returns ids, dates, titles and headlines."
    @Generable struct Arguments {
        @Guide(description: "Words to look for; empty for the latest notes.") var query: String
    }
    func call(arguments: Arguments) async throws -> String {
        await brief(ChatTools.searchNotes(arguments.query, limit: 6))
    }
}

struct ReadNoteTool: Tool {
    let name = "readNote"
    let description = "Read one note's summary by its id from searchNotes."
    @Generable struct Arguments { var id: String }
    func call(arguments: Arguments) async throws -> String {
        await brief(ChatTools.run("read_note", ["id": arguments.id]))
    }
}

struct TasksTool: Tool {
    let name = "listTasks"
    let description = "Open action items from the user's meetings, with owners and due dates."
    @Generable struct Arguments {
        @Guide(description: "true for only the user's own tasks") var mineOnly: Bool
    }
    func call(arguments: Arguments) async throws -> String {
        await brief(ChatTools.listTasks(mineOnly: arguments.mineOnly, includeDone: false))
    }
}

struct CalendarTool: Tool {
    let name = "calendar"
    let description = "The user's calendar events for a date range."
    @Generable struct Arguments {
        @Guide(description: "Start date as yyyy-MM-dd; empty for today") var from: String
        @Guide(description: "Number of days, 1 to 7", .range(1...7)) var days: Int
    }
    func call(arguments: Arguments) async throws -> String {
        await brief(ChatTools.run("calendar", ["from": arguments.from, "days": arguments.days]))
    }
}

struct ReminderTool: Tool {
    let name = "addReminder"
    let description = "Add an Apple Reminder that alerts the user. Use when they say remind me."
    @Generable struct Arguments {
        var title: String
        @Guide(description: "yyyy-MM-dd HH:mm, or empty") var due: String
    }
    func call(arguments: Arguments) async throws -> String {
        await ChatTools.run("add_reminder", ["title": arguments.title, "due": arguments.due])
    }
}

struct MailTool: Tool {
    let name = "searchMail"
    let description = "Search the user's Gmail, e.g. \"is:unread in:inbox\" or \"from:priya\"."
    @Generable struct Arguments { var query: String }
    func call(arguments: Arguments) async throws -> String {
        await brief(ChatTools.run("mail_search", ["query": arguments.query, "limit": 6]))
    }
}

@MainActor
enum AppleTools {
    static var all: [any Tool] {
        var t: [any Tool] = [SearchNotesTool(), ReadNoteTool(), TasksTool(), CalendarTool(), ReminderTool()]
        if Google.shared.hasMail { t.append(MailTool()) }
        return t
    }
}

// MARK: - Claude with tools

extension Claude {
    /// A chat turn that may call tools: streams text as it comes, runs the tools the
    /// model asks for, feeds the results back, and repeats (at most `rounds` times).
    @MainActor
    static func agent(key: String, model: String, system: String, turns: [ChatTurn], tools: [[String: Any]],
                      onText: @escaping (String) -> Void, onTool: @escaping (String) -> Void) async throws -> String {
        guard !key.isEmpty else { throw AppError("Add your Claude API key in Settings first.") }
        var messages: [[String: Any]] = turns.map { ["role": $0.role.rawValue, "content": $0.text] }
        var shown = ""
        for _ in 0..<10 {
            var req = URLRequest(url: endpoint, timeoutInterval: 600)
            req.httpMethod = "POST"
            req.setValue("application/json", forHTTPHeaderField: "content-type")
            req.setValue(key, forHTTPHeaderField: "x-api-key")
            req.setValue("2026-10-21", forHTTPHeaderField: "anthropic-version")
            var body: [String: Any] = ["model": model, "max_tokens": 16_000, "stream": true, "system": system,
                                       "messages": messages, "tools": tools, "output_config": ["effort": "low"]]
            if !model.contains("haiku") {
                req.setValue("server-side-fallback-2026-07-01", forHTTPHeaderField: "anthropic-beta")
                body["fallbacks"] = "default"
            }
            req.httpBody = try JSONSerialization.data(withJSONObject: body)
            let (bytes, response) = try await URLSession.shared.bytes(for: req)
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            guard status == 200 else {
                var raw = ""
                for try await line in bytes.lines { raw += line }
                throw AppError(errorMessage(status: status, body: raw))
            }

            // Blocks in order: text, or tool_use with its JSON arriving in pieces.
            var blocks: [[String: Any]] = []
            var json: [Int: String] = [:]
            var stop = ""
            let prefix = shown.isEmpty ? "" : shown + "\n\n"
            var roundText = ""
            for try await line in bytes.lines {
                try Task.checkCancellation()
                guard line.hasPrefix("data:"),
                      let obj = try? JSONSerialization.jsonObject(with: Data(line.dropFirst(5).trimmingCharacters(in: .whitespaces).utf8)) as? [String: Any]
                else { continue }
                switch obj["type"] as? String {
                case "content_block_start":
                    let i = obj["index"] as? Int ?? blocks.count
                    var b = obj["content_block"] as? [String: Any] ?? [:]
                    if b["type"] as? String == "tool_use" { json[i] = ""; onTool(b["name"] as? String ?? "") }
                    if b["type"] as? String == "text" { b["text"] = "" }
                    while blocks.count <= i { blocks.append([:]) }
                    blocks[i] = b
                case "content_block_delta":
                    let i = obj["index"] as? Int ?? 0
                    guard let d = obj["delta"] as? [String: Any], i < blocks.count else { continue }
                    if d["type"] as? String == "text_delta", let t = d["text"] as? String {
                        blocks[i]["text"] = (blocks[i]["text"] as? String ?? "") + t
                        roundText += t
                        onText(prefix + roundText)
                    } else if d["type"] as? String == "input_json_delta", let p = d["partial_json"] as? String {
                        json[i, default: ""] += p
                    } else if let sig = d["signature"] as? String {
                        blocks[i]["signature"] = sig
                    } else if let th = d["thinking"] as? String {
                        blocks[i]["thinking"] = (blocks[i]["thinking"] as? String ?? "") + th
                    }
                case "message_delta":
                    if let d = obj["delta"] as? [String: Any], let s = d["stop_reason"] as? String { stop = s }
                case "error":
                    let e = obj["error"] as? [String: Any]
                    throw AppError("Claude: \(e?["message"] as? String ?? "the stream failed").")
                default: break
                }
            }
            for (i, raw) in json where i < blocks.count {
                blocks[i]["input"] = (try? JSONSerialization.jsonObject(with: Data((raw.isEmpty ? "{}" : raw).utf8))) ?? [String: Any]()
            }
            blocks = blocks.filter { !$0.isEmpty && !($0["type"] as? String == "text" && ($0["text"] as? String ?? "").isEmpty) }
            if !roundText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { shown = prefix + roundText }
            if stop == "refusal" { throw AppError("Claude declined to answer this one.") }
            guard stop == "tool_use" else { return shown }

            messages.append(["role": "assistant", "content": blocks])
            var results: [[String: Any]] = []
            for b in blocks where b["type"] as? String == "tool_use" {
                let name = b["name"] as? String ?? ""
                onTool(name)
                let out = await ChatTools.run(name, b["input"] as? [String: Any] ?? [:])
                results.append(["type": "tool_result", "tool_use_id": b["id"] as? String ?? "", "content": out,
                                "is_error": out.hasPrefix("Error:")])
            }
            onTool("")
            messages.append(["role": "user", "content": results])
        }
        return shown
    }
}
