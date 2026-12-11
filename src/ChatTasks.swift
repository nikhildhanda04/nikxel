import Foundation

/// Things people ask of you in WhatsApp chats. Each poll's chat list (WhatsAppActivityLogger, every 2 min)
/// is diffed against the last one; latest messages from someone else go to one small AI call per batch, and
/// a concrete ask becomes a task in ~/.nikxel/chat-tasks.json (listed in the Tasks tab, ticked back here)
/// and a Google Task. A later message in that chat showing it is done (your "sent it", their "got it") ticks it.
/// Works whether or not auto-replies are on. Mirrors windows/src/main/whatsapp/chatTasks.ts.
/// ponytail: reads each chat's latest message as the list previews it every 2 min, so of two asks sent within
/// one poll only the last is seen; read the open thread too if that misses real tasks.
enum ChatTasks {
    struct Task: Codable, Equatable {
        let id: String
        let contact: String
        let text: String
        let at: TimeInterval
        var done: Bool
    }

    static var file = NSHomeDirectory() + "/.nikxel/chat-tasks.json"
    private static let agent = MOMGenerator()
    /// Chat -> latest message last seen, and whether the first list (what was already there) was taken.
    private static var seen: [String: String] = [:]
    private static var seeded = false

    /// A message worth reading for a task: someone else's (not your chat with yourself), and more than an "ok thanks".
    static func candidate(_ p: WAChatPreview) -> (contact: String, text: String)? {
        guard !p.preview.hasPrefix("You: "), p.name != NikxelSettings.userName,
              p.preview.split(whereSeparator: \.isWhitespace).count >= 3 else { return nil }
        return (p.name, p.preview)
    }

    /// The chats whose latest message changed since the last list. The first list only records what's there.
    static func fresh(_ chats: [WAChatPreview]) -> [WAChatPreview] {
        let changed = chats.filter { seen[$0.name] != $0.preview }
        for c in chats { seen[c.name] = c.preview }
        if !seeded { seeded = true; return [] }
        return changed
    }

    static func prompt(_ msgs: [(contact: String, text: String)], open: [Task] = [], user: String) -> String {
        """
        These are the latest WhatsApp messages in \(user)'s chats. In a group, a message reads "Sender: text". \
        A message starting "You:" is \(user)'s own: never a task.
        Find only real to-dos: a message that directly asks \(user) to produce or deliver something specific \
        (send a file or info, fix or build something, book, pay, decide, review something by a date). When in doubt, \
        leave it out: an empty answer is far better than a weak task. These are never tasks:
        - "reply to them" or "answer them": every message wants a reply; only a specific thing they asked for counts
        - looking at, checking out or watching something they shared (a post, video, link, photo, update)
        - joining a call or meeting, call invites, missed calls, voice notes
        - greetings, thanks, news, chit-chat, questions about how \(user) is, deleted messages
        - in a group, anything aimed at someone else or at everyone
        For each real to-do, write one line exactly like this:
        <number> | <short imperative task, under 12 words>
        Keep any date or name they gave inside it ("Send the deck to Priya by Friday"). Write nothing else, and no \
        line at all for a message without a to-do; write NONE if there are none.

        Messages:
        \(msgs.enumerated().map { "\($0.offset + 1). [\($0.element.contact)] \($0.element.text)" }.joined(separator: "\n"))
        \(open.isEmpty ? "" : """

        Open tasks \(user) already has from these chats:
        \(open.enumerated().map { "T\($0.offset + 1). [\($0.element.contact)] \($0.element.text)" }.joined(separator: "\n"))
        If a message above clearly shows one of these is done (\(user) says it's sent or done, or the other person \
        confirms they got it), also write a line exactly like this: DONE | T<number>
        """)
        """
    }

    /// "DONE | T2" lines -> 0-based indexes into the open tasks the prompt listed.
    static func parseDone(_ raw: String, count: Int) -> [Int] {
        raw.split(separator: "\n").compactMap { line in
            let parts = line.split(separator: "|", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces).uppercased() }
            guard parts.count == 2, parts[0] == "DONE", parts[1].hasPrefix("T"), let i = Int(parts[1].dropFirst()),
                  (1...max(1, count)).contains(i) else { return nil }
            return i - 1
        }
    }

    /// "3 | Send the deck by Friday" lines -> (0-based index, task); anything else is ignored.
    static func parse(_ raw: String, count: Int) -> [(index: Int, task: String)] {
        raw.split(separator: "\n").compactMap { line in
            let parts = line.split(separator: "|", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
            guard parts.count == 2, let i = Int(parts[0].trimmingCharacters(in: CharacterSet(charactersIn: ". "))),
                  (1...max(1, count)).contains(i), !parts[1].isEmpty, parts[1].uppercased() != "NONE",
                  !["not a task", "no task", "(deleted"].contains(where: parts[1].lowercased().contains) else { return nil }
            return (i - 1, String(parts[1].prefix(200)))
        }
    }

    static func load() -> [Task] {
        (try? Data(contentsOf: URL(fileURLWithPath: file))).flatMap { try? JSONDecoder().decode([Task].self, from: $0) } ?? []
    }

    private static func save(_ tasks: [Task]) {
        if let d = try? JSONEncoder().encode(tasks) { try? d.write(to: URL(fileURLWithPath: file), options: .atomic) }
    }

    /// Adds a task unless that contact already has the same one; true when added. The newest 500 are kept.
    @discardableResult
    static func add(contact: String, text: String, at: Date = Date()) -> Bool {
        var all = load()
        guard !all.contains(where: { $0.contact == contact && $0.text.lowercased() == text.lowercased() }) else { return false }
        all.append(Task(id: UUID().uuidString, contact: contact, text: text, at: at.timeIntervalSince1970, done: false))
        save(Array(all.suffix(500)))
        return true
    }

    @discardableResult
    static func setDone(_ id: String, done: Bool) -> Bool {
        var all = load()
        guard let i = all.firstIndex(where: { $0.id == id }) else { return false }
        all[i].done = done
        save(all)
        return true
    }

    /// "make a task to send Piyush the invoice" / "add a to-do: call Sam": adds it to the Tasks tab and says so.
    /// nil when it isn't a request for one of Nikxel's own tasks: an ERP task ("create an ERP task", or any
    /// "task" when the ERP is connected and neither Nikxel nor a to-do is named) is the ERP's.
    static func localRequest(_ text: String, erpConnected: Bool) -> String? {
        let lower = text.lowercased()
        guard lower.range(of: #"\b(make|create|add|new|log|raise|set ?up|put)\b[^.?!\n]{0,40}\b(tasks?|to-?dos?)\b"#, options: .regularExpression) != nil,
              !lower.contains("erp") else { return nil }
        let own = lower.contains("nikxel") || lower.range(of: #"\bto-?dos?\b"#, options: .regularExpression) != nil
        guard !erpConnected || own else { return nil }
        guard let body = taskText(text) else {
            return "What should the task say? Try “add a task to send Piyush the invoice by Friday”."
        }
        guard add(contact: "Nikxel · You", text: body) else { return "That's already in your Tasks: “\(body)”." }
        DispatchQueue.main.async { DashboardWindowController.refresh() }
        return "Added to your Tasks: “\(body)”."
    }

    /// What the task says in "make a task to X" / "add a to-do: X" (without a trailing "in Nikxel"); nil when it names none.
    static func taskText(_ request: String) -> String? {
        guard let m = request.range(of: #"\b(?:tasks?|to-?dos?)\b(?:\s+in\s+(?:the\s+)?nikxel(?:\s+only)?)?\s*(?:to|for|called|named|that|saying|[:\-–])\s*(.+)$"#,
                                    options: [.regularExpression, .caseInsensitive]) else { return nil }
        var t = String(request[m])
        t = t.replacingOccurrences(of: #"^.*?\b(?:tasks?|to-?dos?)\b(?:\s+in\s+(?:the\s+)?nikxel(?:\s+only)?)?\s*(?:to|for|called|named|that|saying|[:\-–])\s*"#, with: "", options: [.regularExpression, .caseInsensitive])
        t = t.replacingOccurrences(of: #"\s+(?:in|on)\s+(?:the\s+)?(?:nikxel|tasks?)(?:\s+(?:only|section|tab))*\s*[.!]?$"#, with: "", options: [.regularExpression, .caseInsensitive])
        t = t.trimmingCharacters(in: CharacterSet(charactersIn: " .!\"“”"))
        guard t.count >= 3 else { return nil }
        return String(t.prefix(200)).prefix(1).uppercased() + t.prefix(200).dropFirst()
    }

    /// For the Tasks tab, shaped like a meeting's action item: "chat:<id>" stands where the .md would be.
    static func dicts() -> [[String: Any]] {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd HH:mm"
        return load().map { t in
            ["md": "chat:" + t.id, "n": 0, "text": t.text, "owner": "", "due": "", "done": t.done, "mine": true,
             "meeting": ["id": "", "title": t.contact.hasPrefix("Nikxel · ") ? t.contact : "WhatsApp · " + t.contact, "date": f.string(from: Date(timeIntervalSince1970: t.at))]]
        }
    }

    /// Messages waiting for the next AI call: each chat's latest only.
    private static var pending: [(contact: String, text: String)] = []
    private static var lastRun = Date.distantPast
    /// One AI call at most this often. Every 2-min poll with a new message used to start one, and on a busy
    /// WhatsApp (plus the fallback to every other installed AI tool when the first fails) that slowed the Mac.
    static let interval: TimeInterval = 600

    /// One poll's chat list. Blocking (one AI call when anything new came in); call on the logger's queue.
    static func scan(_ chats: [WAChatPreview]) {
        // Asks from others, plus anything new (your reply too) in a chat with an open task: it may show that task is done.
        let openFrom = Set(load().filter { !$0.done }.map(\.contact))
        for p in fresh(chats) {
            guard let c = candidate(p) ?? (openFrom.contains(p.name) ? (p.name, p.preview) : nil) else { continue }
            pending.removeAll { $0.contact == c.contact }; pending.append(c)
        }
        guard NikxelSettings.waChatTasks else { pending = []; return }
        guard !pending.isEmpty, Date().timeIntervalSince(lastRun) >= interval else { return }
        let batch = Array(pending.suffix(30))
        pending = []; lastRun = Date()
        let inBatch = Set(batch.map(\.contact))
        let open = Array(load().filter { !$0.done && inBatch.contains($0.contact) }.suffix(30))
        guard let raw = try? agent.runPrompt(prompt(batch, open: open, user: NikxelSettings.userName), kind: "chat-tasks", claudeModel: "haiku", timeout: 60)
        else { return }
        var added = false
        for i in parseDone(raw, count: open.count) where setDone(open[i].id, done: true) {
            added = true
            cblog("ChatTasks: ticked '\(open[i].text)', done per the chat with \(open[i].contact)")
        }
        for (i, task) in parse(raw, count: batch.count) where batch[i].text.hasPrefix("You: ") == false && add(contact: batch[i].contact, text: task) {
            added = true
            cblog("ChatTasks: '\(task)' from \(batch[i].contact)")
            GoogleSync.createChatTask(title: task, from: batch[i].contact)
        }
        if added { DispatchQueue.main.async { DashboardWindowController.refresh() } }
    }
}
