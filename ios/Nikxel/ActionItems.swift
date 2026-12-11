import Foundation

/// Parses the Markdown the summary already wrote rather than making a second
/// model call, as the Mac's GoogleSync does: that's why Action Items and
/// Follow-Up Meetings have a fixed line format in the prompt.
struct ActionItem: Identifiable, Hashable {
    var id: String { task + owner + (due ?? "") }
    var task: String
    var owner: String
    /// YYYY-MM-DD, or nil for "Not specified".
    var due: String?
    var done: Bool

    var dueDate: Date? { due.flatMap { ActionItem.day.date(from: $0) } }

    static let day: DateFormatter = {
        let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.dateFormat = "yyyy-MM-dd"; return f
    }()

    static func parse(_ md: String) -> [ActionItem] {
        section("Action Items", in: md).compactMap { line in
            guard let m = line.firstMatch(of: #/^[-*]\s*\[( |x|X)\]\s*(.+)$/#) else { return nil }
            let done = m.1 != " "
            var rest = String(m.2)
            if rest.lowercased().hasPrefix("none") { return nil }
            var owner = "Unassigned", due: String?
            let parts = rest.components(separatedBy: " — ")
            if parts.count > 1 {
                rest = parts[0]
                for p in parts.dropFirst() {
                    let t = p.trimmingCharacters(in: .whitespaces)
                    if t.lowercased().hasPrefix("owner:") { owner = String(t.dropFirst(6)).trimmingCharacters(in: .whitespaces) }
                    if t.lowercased().hasPrefix("due:") {
                        let v = String(t.dropFirst(4)).trimmingCharacters(in: .whitespaces)
                        due = v.firstMatch(of: #/\d{4}-\d{2}-\d{2}/#).map { String($0.0) }
                    }
                }
            }
            let task = rest.replacingOccurrences(of: "**", with: "").trimmingCharacters(in: .whitespaces)
            return task.isEmpty ? nil : ActionItem(task: task, owner: owner, due: due, done: done)
        }
    }

    /// The bullet lines under "## <title>", up to the next "## ".
    static func section(_ title: String, in md: String) -> [String] {
        var out: [String] = [], inside = false
        for raw in md.split(separator: "\n", omittingEmptySubsequences: false) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("## ") { inside = line.dropFirst(3).lowercased().hasPrefix(title.lowercased()); continue }
            if inside, !line.isEmpty { out.append(line) }
        }
        return out
    }
}

struct FollowUp: Identifiable, Hashable {
    var id: String { title + (when.map { "\($0)" } ?? "") }
    var title: String
    var when: Date?
    var minutes: Int
    var with: String

    static let stamp: DateFormatter = {
        let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.dateFormat = "yyyy-MM-dd HH:mm"; return f
    }()

    static func parse(_ md: String) -> [FollowUp] {
        ActionItem.section("Follow-Up Meetings", in: md).compactMap { line in
            guard line.hasPrefix("-") || line.hasPrefix("*") else { return nil }
            let body = line.dropFirst().trimmingCharacters(in: .whitespaces)
            if body.lowercased().hasPrefix("none") { return nil }
            let parts = body.components(separatedBy: " — ")
            let title = parts[0].replacingOccurrences(of: "**", with: "").trimmingCharacters(in: .whitespaces)
            var when: Date?, minutes = 30, with = ""
            for p in parts.dropFirst() {
                let t = p.trimmingCharacters(in: .whitespaces)
                if t.hasPrefix("When:") {
                    if let m = t.firstMatch(of: #/\d{4}-\d{2}-\d{2} \d{2}:\d{2}/#) { when = stamp.date(from: String(m.0)) }
                } else if t.hasPrefix("Duration:") {
                    if let m = t.firstMatch(of: #/\d+/#) { minutes = Int(m.0) ?? 30 }
                } else if t.hasPrefix("With:") {
                    with = String(t.dropFirst(5)).trimmingCharacters(in: .whitespaces)
                    if with.lowercased().hasPrefix("not specified") { with = "" }
                }
            }
            return title.isEmpty ? nil : FollowUp(title: title, when: when, minutes: minutes, with: with)
        }
    }
}
