import Foundation

/// What each update added, from whatsnew.md in the app bundle (same format as the
/// Mac's WHATSNEW.md: `## id` an update, `### title` a change, its paragraph under it).
/// Shown once after an update, and any time from Settings.
enum WhatsNew {
    struct Item: Hashable { var title: String; var body: String }
    struct Release: Hashable, Identifiable { var id: String; var items: [Item] }

    static func parse(_ md: String) -> [Release] {
        var out: [Release] = [], comment = false
        var cur: (title: String, lines: [String])?
        func flush() {
            guard let c = cur, !out.isEmpty else { return }
            let body = c.lines.split(separator: "", omittingEmptySubsequences: true).map { $0.joined(separator: " ") }.joined(separator: "\n\n")
            out[out.count - 1].items.append(Item(title: c.title, body: body))
            cur = nil
        }
        for l in md.components(separatedBy: .newlines) {
            let line = l.trimmingCharacters(in: .whitespaces)
            if comment { if line.contains("-->") { comment = false }; continue }
            if line.hasPrefix("<!--") { comment = !line.contains("-->"); continue }
            if line.hasPrefix("## ") {
                flush(); out.append(Release(id: String(line.dropFirst(3)).trimmingCharacters(in: .whitespaces), items: []))
            } else if line.hasPrefix("### ") {
                flush(); cur = (String(line.dropFirst(4)).trimmingCharacters(in: .whitespaces), [])
            } else if cur != nil, !line.lowercased().hasPrefix("tour:") {
                cur?.lines.append(line)
            }
        }
        flush()
        return out
    }

    static var releases: [Release] {
        Bundle.main.url(forResource: "whatsnew", withExtension: "md")
            .flatMap { try? String(contentsOf: $0, encoding: .utf8) }.map(parse) ?? []
    }

    /// Updates above the last one seen; empty on a first install (onboarding covers that).
    static func unseen() -> [Release] {
        let all = releases
        let d = UserDefaults.standard
        guard let seen = d.string(forKey: "whatsNewSeen") else {
            markSeen(); return []
        }
        return Array(all.prefix { $0.id != seen })
    }

    static func markSeen() {
        if let id = releases.first?.id { UserDefaults.standard.set(id, forKey: "whatsNewSeen") }
    }
}
