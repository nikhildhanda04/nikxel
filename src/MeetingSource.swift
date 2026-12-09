import Foundation

/// Where a meeting or note came from ("Google Meet", "WhatsApp call", "Voice note", "Recorded"…), shown as a
/// tag in the Library. Kept in ~/.nikxel/meeting-sources.json by the summary's timestamp, so renaming it keeps
/// its tag. New recordings save what the detector saw; older ones are worked out once from their transcript.
/// Same logic in windows/src/main/system/meetingSource.ts.
enum MeetingSource {
    static var file = URL(fileURLWithPath: NSHomeDirectory() + "/.nikxel/meeting-sources.json")
    private static let lock = NSLock()

    /// The detector's words ("a WhatsApp call", "Google Meet", "a call in your browser") as a tag; nil (started by
    /// hand) is "Recorded".
    static func label(detected: String?) -> String {
        guard var s = detected?.trimmingCharacters(in: .whitespaces), !s.isEmpty else { return "Recorded" }
        if s == "a call in your browser" { return "Browser call" }
        if s == "a FaceTime call" { return "Phone or FaceTime call" }
        for article in ["a ", "an "] where s.hasPrefix(article) { s.removeFirst(article.count) }
        return s.prefix(1).uppercased() + s.dropFirst()
    }

    /// A WhatsApp "call" with nothing from the other side was you recording a voice note: it holds the mic the same way.
    static func isVoiceNote(detected: String?, callWords: Int) -> Bool {
        (detected ?? "").contains("WhatsApp") && callWords == 0
    }

    static func load() -> [String: String] {
        lock.lock(); defer { lock.unlock() }
        return ((try? Data(contentsOf: file)).flatMap { try? JSONSerialization.jsonObject(with: $0) } as? [String: String]) ?? [:]
    }

    static func set(_ label: String, stamp: String) {
        var all = load(); all[stamp] = label
        save(all)
    }

    private static func save(_ all: [String: String]) {
        lock.lock(); defer { lock.unlock() }
        if let d = try? JSONSerialization.data(withJSONObject: all, options: [.sortedKeys]) { try? d.write(to: file, options: .atomic) }
    }

    /// The tag for every meeting and note stem in `stems` (stem → folder), working out and saving the ones
    /// recorded before tags existed. "" means no tag (nothing to tell from).
    static func tags(for stems: [(stem: String, dir: URL)]) -> [String: String] {
        var all = load(), changed = false, out: [String: String] = [:]
        for (stem, dir) in stems {
            let stamp = NoteName.stamp(stem)
            if all[stamp] == nil {
                all[stamp] = guess(transcript: (try? String(contentsOf: dir.appendingPathComponent(stem + ".transcript.txt"), encoding: .utf8)) ?? "")
                changed = true
            }
            out[stem] = all[stamp]
        }
        if changed { save(all) }
        return out
    }

    /// An older recording's source, from its transcript: a "[Google Meet]" header is Meet; anyone besides "Me"
    /// talking is a call; only you for 3 minutes or less is a voice note, longer is in person.
    static func guess(transcript: String) -> String {
        if transcript.isEmpty { return "" }
        if transcript.range(of: #"(?m)^\[Google Meet\]"#, options: .regularExpression) != nil { return "Google Meet" }
        var others = false, mine = false, last = 0
        let line = try! NSRegularExpression(pattern: #"^\[(\d+):(\d\d)(?::(\d\d))?\] ([^:]+):"#)
        for raw in transcript.split(whereSeparator: \.isNewline) {
            let s = String(raw), ns = s as NSString
            guard let m = line.firstMatch(in: s, range: NSRange(location: 0, length: ns.length)) else { continue }
            let n = (1...3).map { m.range(at: $0).location == NSNotFound ? nil : Int(ns.substring(with: m.range(at: $0))) }
            last = n[2].map { n[0]! * 3600 + n[1]! * 60 + $0 } ?? n[0]! * 60 + n[1]!
            if ns.substring(with: m.range(at: 4)).trimmingCharacters(in: .whitespaces) == "Me" { mine = true } else { others = true }
        }
        if others { return "Call" }
        if mine { return last <= 180 ? "Voice note" : "In person" }
        return ""
    }
}
