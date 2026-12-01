import Foundation

/// Things people ask of you in WhatsApp chats. Each poll's chat list (WhatsAppActivityLogger, every 2 min)
/// is diffed against the last one; latest messages from someone else go to one small AI call per batch, and
/// a concrete ask becomes a task in ~/.nikxel/chat-tasks.json (listed in the Tasks tab, ticked back here)
/// and a Google Task. Works whether or not auto-replies are on. Mirrors windows/src/main/whatsapp/chatTasks.ts.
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

    /// A message worth reading for a task: someone else's, and more than an "ok thanks".
    static func candidate(_ p: WAChatPreview) -> (contact: String, text: String)? {
        guard !p.preview.hasPrefix("You: "), p.preview.split(whereSeparator: \.isWhitespace).count >= 3 else { return nil }
        return (p.name, p.preview)
    }

    /// The chats whose latest message changed since the last list. The first list only records what's there.
    static func fresh(_ chats: [WAChatPreview]) -> [WAChatPreview] {
        let changed = chats.filter { seen[$0.name] != $0.preview }
        for c in chats { seen[c.name] = c.preview }
        if !seeded { seeded = true; return [] }
        return changed
    }

    static func prompt(_ msgs: [(contact: String, text: String)], user: String) -> String {
        """
        These are the latest WhatsApp messages sent to \(user). In a group, a message reads "Sender: text".
        For each message that asks \(user) to DO something concrete (a request, a deadline, something to send, \
        check, book or reply about), write one line exactly like this:
        <number> | <short imperative task, under 12 words>
        Keep any date or name they gave inside the task ("Send the deck to Priya by Friday"). Only asks aimed at \(user): \
        in a group, a message aimed at someone else or at everyone is not \(user)'s task. Greetings, chit-chat, news, \
        "how are you", call invites and "join the call" are not tasks: an empty answer is better than an invented task. \
        Never write a line for a message that isn't a task. Write nothing else, or NONE if there are no tasks.

        Messages:
        \(msgs.enumerated().map { "\($0.offset + 1). [\($0.element.contact)] \($0.element.text)" }.joined(separator: "\n"))
        """
    }

    /// "3 | Send the deck by Friday" lines -> (0-based index, task); anything else is ignored.
    static func parse(_ raw: String, count: Int) -> [(index: Int, task: String)] {
        raw.split(separator: "\n").compactMap { line in
            let parts = line.split(separator: "|", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
            guard parts.count == 2, let i = Int(parts[0].trimmingCharacters(in: CharacterSet(charactersIn: ". "))),
                  (1...max(1, count)).contains(i), !parts[1].isEmpty, parts[1].uppercased() != "NONE",
                  !parts[1].lowercased().contains("not a task") else { return nil }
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

    /// For the Tasks tab, shaped like a meeting's action item: "chat:<id>" stands where the .md would be.
    static func dicts() -> [[String: Any]] {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd HH:mm"
        return load().map { t in
            ["md": "chat:" + t.id, "n": 0, "text": t.text, "owner": "", "due": "", "done": t.done, "mine": true,
             "meeting": ["id": "", "title": "WhatsApp · " + t.contact, "date": f.string(from: Date(timeIntervalSince1970: t.at))]]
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
        for c in fresh(chats).compactMap(candidate) { pending.removeAll { $0.contact == c.contact }; pending.append(c) }
        guard NikxelSettings.waChatTasks else { pending = []; return }
        guard !pending.isEmpty, Date().timeIntervalSince(lastRun) >= interval else { return }
        let batch = Array(pending.suffix(30))
        pending = []; lastRun = Date()
        guard let raw = try? agent.runPrompt(prompt(batch, user: NikxelSettings.userName), kind: "chat-tasks", claudeModel: "haiku", timeout: 60)
        else { return }
        var added = false
        for (i, task) in parse(raw, count: batch.count) where add(contact: batch[i].contact, text: task) {
            added = true
            cblog("ChatTasks: '\(task)' from \(batch[i].contact)")
            GoogleSync.createChatTask(title: task, from: batch[i].contact)
        }
        if added { DispatchQueue.main.async { DashboardWindowController.refresh() } }
    }
}
