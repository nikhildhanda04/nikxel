import Foundation

/// Words the speech model keeps getting wrong, and what they should be: a name it
/// spells "Pryia", a product it hears as "pheetchhar". Applied to every transcript
/// before the summary is written (the Mac's learned corrections), and filled in
/// automatically when an edit renames a speaker.
enum Corrections {
    struct Fix: Codable, Hashable, Identifiable {
        var wrong: String
        var right: String
        var id: String { wrong.lowercased() }
    }

    private static var file: URL { Paths.support.appendingPathComponent("corrections.json") }

    static func load() -> [Fix] {
        (try? Data(contentsOf: file)).flatMap { try? JSONDecoder().decode([Fix].self, from: $0) } ?? []
    }

    static func save(_ list: [Fix]) {
        let clean = list.map { Fix(wrong: $0.wrong.trimmingCharacters(in: .whitespaces), right: $0.right.trimmingCharacters(in: .whitespaces)) }
            .filter { !$0.wrong.isEmpty && !$0.right.isEmpty && $0.wrong != $0.right }
        if let data = try? JSONEncoder().encode(clean) { try? data.write(to: file, options: .atomic) }
    }

    static func add(_ wrong: String, _ right: String) {
        var list = load().filter { $0.id != wrong.lowercased() }
        list.append(Fix(wrong: wrong, right: right))
        save(list)
    }

    /// Each fix, case-insensitive, on word boundaries.
    static func apply(_ text: String, fixes: [Fix] = load()) -> String {
        fixes.reduce(text) { t, f in
            let pattern = "(?<![\\p{L}\\p{N}])" + NSRegularExpression.escapedPattern(for: f.wrong) + "(?![\\p{L}\\p{N}])"
            guard let re = try? NSRegularExpression(pattern: pattern, options: .caseInsensitive) else { return t }
            return re.stringByReplacingMatches(in: t, range: NSRange(t.startIndex..., in: t),
                                               withTemplate: NSRegularExpression.escapedTemplate(for: f.right))
        }
    }
}
