import Foundation

/// Where a meeting or note came from ("Google Meet", "WhatsApp call", "Voice note", "Recorded"…), shown as a
/// tag in the Library. Kept in ~/.nikxel/meeting-sources.json by the summary's timestamp, so renaming it keeps
/// its tag. New recordings save what the detector saw. Older ones are guessed once: from the transcript, then
/// a call the transcript can't place is looked up in the calendar. Guesses are saved with a leading "~" so a
/// better guess (a new `version`) can redo them without touching what recordings saved.
/// Same logic in windows/src/main/system/meetingSource.ts.
enum MeetingSource {
    static var file = URL(fileURLWithPath: NSHomeDirectory() + "/.nikxel/meeting-sources.json")
    /// Bump when `guess` improves: every guess is redone.
    static let version = "2"
    /// After the calendar improved some guesses: show them.
    static var refined: () -> Void = { DispatchQueue.main.async { DashboardWindowController.refresh() } }
    private static let lock = NSLock()
    /// Calls still unplaced are looked up again once each launch: the calendar may not have been readable before.
    private static var retried = false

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

    /// Every saved tag by timestamp, guesses still marked "~". Guesses from an older `version` are dropped
    /// (a file from before versions held nothing but guesses).
    static func load() -> [String: String] {
        lock.lock(); defer { lock.unlock() }
        var all = ((try? Data(contentsOf: file)).flatMap { try? JSONSerialization.jsonObject(with: $0) } as? [String: String]) ?? [:]
        if all["_v"] != version { all = all["_v"] == nil ? [:] : all.filter { !$0.value.hasPrefix("~") } }
        all["_v"] = version
        return all
    }

    /// What a recording saw: final, never guessed over.
    static func set(_ label: String, stamp: String) {
        var all = load(); all[stamp] = label
        save(all)
    }

    private static func save(_ all: [String: String]) {
        lock.lock(); defer { lock.unlock() }
        if let d = try? JSONSerialization.data(withJSONObject: all, options: [.sortedKeys]) { try? d.write(to: file, options: .atomic) }
    }

    /// The tag for every meeting and note stem in `stems` (stem → folder); "" means no tag. Ones recorded before
    /// tags are guessed from their transcript now, and a "Call" it can't place is looked up in the calendar after.
    static func tags(for stems: [(stem: String, dir: URL)]) -> [String: String] {
        var all = load(), lookup: [String] = [], out: [String: String] = [:], changed = false
        for (stem, dir) in stems {
            let stamp = NoteName.stamp(stem)
            if all[stamp] == nil {
                let g = guess(transcript: (try? String(contentsOf: dir.appendingPathComponent(stem + ".transcript.txt"), encoding: .utf8)) ?? "")
                all[stamp] = "~" + g; changed = true
                if g == "Call" { lookup.append(stamp) }
            }
            else if all[stamp] == "~Call", !retried { lookup.append(stamp) }
            out[stem] = all[stamp].map { $0.hasPrefix("~") ? String($0.dropFirst()) : $0 }
        }
        retried = true
        if changed { save(all) }
        if !lookup.isEmpty { DispatchQueue.global(qos: .utility).async { fromCalendar(lookup) } }
        return out
    }

    /// The calendar event running when each call started says which app it was on (MeetSpeakers.callApp).
    private static func fromCalendar(_ stamps: [String]) {
        var found: [String: String] = [:]
        for stamp in stamps {
            guard let date = start(stamp), let app = MeetSpeakers.callApp(at: date) else { continue }
            found[stamp] = app
        }
        guard !found.isEmpty else { return }
        var all = load()
        for (stamp, app) in found where all[stamp] == "~Call" { all[stamp] = "~" + app }
        save(all)
        refined()
    }

    /// "2026-11-24-170838" (or the older "…-1708") as the local time the recording started.
    static func start(_ stamp: String) -> Date? {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = stamp.count == 17 ? "yyyy-MM-dd-HHmmss" : "yyyy-MM-dd-HHmm"
        return f.date(from: stamp)
    }

    /// An older recording's source, from its transcript. Meet's own speaker names ("Piyush Chandak", not just
    /// "Me" and "Others") or its "[Google Meet]" header are Google Meet; "Others" alone is a call on some app;
    /// only you for 3 minutes or less is a voice note, longer is in person.
    static func guess(transcript: String) -> String {
        if transcript.isEmpty { return "" }
        if transcript.range(of: #"(?m)^\[Google Meet\]"#, options: .regularExpression) != nil { return "Google Meet" }
        var named = false, others = false, mine = false, last = 0
        let line = try! NSRegularExpression(pattern: #"^\[(\d+):(\d\d)(?::(\d\d))?\] ([^:]+):"#)
        for raw in transcript.split(whereSeparator: \.isNewline) {
            let s = String(raw), ns = s as NSString
            guard let m = line.firstMatch(in: s, range: NSRange(location: 0, length: ns.length)) else { continue }
            let n = (1...3).map { m.range(at: $0).location == NSNotFound ? nil : Int(ns.substring(with: m.range(at: $0))) }
            last = n[2].map { n[0]! * 3600 + n[1]! * 60 + $0 } ?? n[0]! * 60 + n[1]!
            switch ns.substring(with: m.range(at: 4)).trimmingCharacters(in: .whitespaces) {
            case "Me": mine = true
            case "Others": others = true
            default: named = true
            }
        }
        if named { return "Google Meet" }
        if others { return "Call" }
        if mine { return last <= 180 ? "Voice note" : "In person" }
        return ""
    }
}
