import Foundation

/// The chat, kept per day in ~/.nikxel/chats/<yyyy-MM-dd>.json: the user's messages, the replies, and what
/// automations posted with the tasks they suggest. One thread per day. Mirrors windows/src/main/system/chatLog.ts.
enum ChatLog {
    static var dir = URL(fileURLWithPath: NSHomeDirectory() + "/.nikxel/chats")
    private static let lock = NSLock()

    static func day(_ d: Date = Date()) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX"); f.dateFormat = "yyyy-MM-dd"
        return f.string(from: d)
    }

    static func load(_ day: String) -> [[String: Any]] {
        guard let data = try? Data(contentsOf: dir.appendingPathComponent(day + ".json")),
              let msgs = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] else { return [] }
        return msgs
    }

    private static func save(_ day: String, _ msgs: [[String: Any]]) {
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        if let data = try? JSONSerialization.data(withJSONObject: msgs) {
            try? data.write(to: dir.appendingPathComponent(day + ".json"), options: .atomic)
        }
    }

    /// Adds a message to its day's thread. `who`: "me" or "bot"; `from`: the automation that posted it;
    /// `tasks`: what it suggests adding to Tasks; `error`: a failed answer, shown but never the chat's memory.
    /// `docs`: paths of documents the reply made (ChatFiles), drawn as cards.
    static func append(who: String, text: String, from: String? = nil, tasks: [String] = [], docs: [String] = [], error: Bool = false, at: Date = Date()) {
        lock.lock(); defer { lock.unlock() }
        var m: [String: Any] = ["who": who, "text": text, "t": at.timeIntervalSince1970]
        if let from { m["from"] = from }
        if !docs.isEmpty { m["docs"] = docs.map { ["name": URL(fileURLWithPath: $0).deletingPathExtension().lastPathComponent, "path": $0] } }
        if !tasks.isEmpty { m["tasks"] = tasks.map { ["text": $0, "state": "ask"] } }
        if error { m["error"] = true }
        let d = day(at)
        save(d, load(d) + [m])
    }

    /// When the user last looked at the chat (seconds since 1970; 0 never), for the sidebar's unread badge.
    static var seen: Double { (try? String(contentsOf: dir.appendingPathComponent("seen"), encoding: .utf8)).flatMap { Double($0) } ?? 0 }
    static func markSeen() {
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try? String(Date().timeIntervalSince1970).write(to: dir.appendingPathComponent("seen"), atomically: true, encoding: .utf8)
    }
    /// What Nikxel posted on its own (an automation's result) after `seen`: the badge's number.
    static func unread(_ msgs: [[String: Any]], seen: Double) -> Int {
        msgs.filter { $0["from"] != nil && ($0["t"] as? Double ?? 0) > seen }.count
    }

    /// Days with a chat, newest first.
    static func days() -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? [])
            .filter { $0.hasSuffix(".json") }.map { String($0.dropLast(5)) }.sorted(by: >)
    }

    /// Yes or No on a task message `m` suggested. Yes gives the task and the automation it came from;
    /// nil for No, or when it was already answered.
    static func answer(day: String, message m: Int, task i: Int, add: Bool) -> (text: String, from: String)? {
        lock.lock(); defer { lock.unlock() }
        var msgs = load(day)
        guard msgs.indices.contains(m), var tasks = msgs[m]["tasks"] as? [[String: Any]], tasks.indices.contains(i),
              tasks[i]["state"] as? String == "ask" else { return nil }
        tasks[i]["state"] = add ? "added" : "no"
        msgs[m]["tasks"] = tasks
        save(day, msgs)
        return add ? (tasks[i]["text"] as? String ?? "", msgs[m]["from"] as? String ?? "Nikxel") : nil
    }

    /// The day's thread as the chat's memory: each question with the reply after it. An automation's post is a turn
    /// of its own, so "draft a reply to the second one" can point at it. Failed answers are left out.
    static func history(_ msgs: [[String: Any]]) -> [(q: String, a: String)] {
        var out: [(q: String, a: String)] = [], q = ""
        for m in msgs where m["error"] as? Bool != true {
            let text = m["text"] as? String ?? ""
            if m["who"] as? String == "me" { q = text }
            else if let from = m["from"] as? String { out.append((q: "(Your automation “\(from)” ran.)", a: text)) }
            else { out.append((q: q, a: text + docsNote(((m["docs"] as? [[String: Any]]) ?? []).compactMap { $0["path"] as? String }))); q = "" }
        }
        return out
    }

    /// Where a reply's documents were saved, for the chat's memory: a revision reads the file back.
    static func docsNote(_ paths: [String]) -> String {
        paths.isEmpty ? "" : "\n(Saved as " + paths.joined(separator: ", ") + ".)"
    }

    /// An automation's reply split into what it says and the tasks it suggests ("TASK: …" lines), at most 5.
    static func splitTasks(_ reply: String) -> (text: String, tasks: [String]) {
        var keep: [String] = [], tasks: [String] = []
        for line in reply.components(separatedBy: "\n") {
            var t = line.trimmingCharacters(in: .whitespaces)
            if t.hasPrefix("- ") || t.hasPrefix("* ") { t = String(t.dropFirst(2)) }
            guard t.uppercased().hasPrefix("TASK:") else { keep.append(line); continue }
            let task = t.dropFirst(5).trimmingCharacters(in: .whitespaces)
            if !task.isEmpty && tasks.count < 5 { tasks.append(task) }
        }
        return (keep.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines), tasks)
    }
}
