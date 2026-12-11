import Foundation

/// Every action item across the meeting minutes (the Mac's Tasks tab). The
/// Markdown is the source of truth: ticking one rewrites its "- [ ]" to "- [x]"
/// in the note, so the Mac, the Files app and the next summary all see it.
struct TaskEntry: Identifiable, Hashable {
    var item: ActionItem
    var note: Note
    var id: String { note.id + "|" + item.id }

    /// Owned by the user: their name, "Me", or a first-name match.
    @MainActor var isMine: Bool {
        let owner = item.owner.lowercased()
        let name = Settings.shared.userName.lowercased().trimmingCharacters(in: .whitespaces)
        if owner == "me" { return true }
        guard !name.isEmpty else { return false }
        let first = name.split(separator: " ").first.map(String.init) ?? name
        return owner == name || owner.split(separator: " ").first.map(String.init) == first
    }
}

@MainActor
enum Tasks {
    /// Meeting action items from the last `days`, open first, then by due date.
    static func all(days: Int = 60) -> [TaskEntry] {
        let since = Date().addingTimeInterval(-Double(days) * 86_400)
        var out: [TaskEntry] = []
        for n in Library.shared.notes where n.mode == .meeting && n.date >= since {
            out += n.actionItems.map { TaskEntry(item: $0, note: n) }
        }
        return out.sorted {
            if $0.item.done != $1.item.done { return !$0.item.done }
            let a = $0.item.dueDate ?? .distantFuture, b = $1.item.dueDate ?? .distantFuture
            return a != b ? a < b : $0.note.date > $1.note.date
        }
    }

    static func setDone(_ t: TaskEntry, _ done: Bool) {
        let md = t.note.markdown
        guard let updated = toggle(in: md, task: t.item.task, done: done) else { return }
        try? updated.write(to: t.note.url, atomically: true, encoding: .utf8)
        Library.shared.reload()
    }

    /// `md` with the matching Action Items checkbox set; nil when it isn't found.
    nonisolated static func toggle(in md: String, task: String, done: Bool) -> String? {
        var lines = md.components(separatedBy: "\n")
        var inside = false
        for i in lines.indices {
            let line = lines[i].trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("## ") { inside = line.dropFirst(3).lowercased().hasPrefix("action items"); continue }
            guard inside, line.firstMatch(of: #/^[-*]\s*\[( |x|X)\]/#) != nil else { continue }
            guard line.replacingOccurrences(of: "**", with: "").contains(task) else { continue }
            let to = done ? "[x]" : "[ ]"
            if let r = lines[i].range(of: #"\[( |x|X)\]"#, options: .regularExpression) {
                lines[i].replaceSubrange(r, with: to)
                return lines.joined(separator: "\n")
            }
        }
        return nil
    }
}
