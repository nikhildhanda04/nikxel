import Foundation

/// Builds the text the avatar chat answers from: the last 14 days of daily summaries, meeting minutes and notes
/// under ~/Documents/nikxel, plus the dashboard project feed. Foundation only. Mirrors chatContext.ts.
enum ChatContext {
    /// Characters of context sent to the agent (measured in Task 2: see report).
    static let cap = 250_000

    struct Block: Equatable { let kind, date, name, text: String }

    private static func dayString(_ d: Date) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX"); f.dateFormat = "yyyy-MM-dd"
        return f.string(from: d)
    }

    /// Daily summaries, meeting minutes and notes dated within `days` days up to today, newest first
    /// (daily, meeting, note within a day). Files not dated by NoteName.stamp, or that don't end .md, are skipped.
    static func localBlocks(root: URL, today: Date, days: Int = 14) -> [Block] {
        let end = dayString(today)
        let start = dayString(Calendar.current.date(byAdding: .day, value: -(days - 1), to: today) ?? today)
        let dateRe = try! NSRegularExpression(pattern: #"^\d{4}-\d{2}-\d{2}$"#)
        var out: [Block] = []
        for kind in ["daily", "meeting", "note"] {
            let dir = root.appendingPathComponent(kind == "meeting" ? "meetings" : kind == "note" ? "notes" : "daily")
            for f in (try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? [] where f.hasSuffix(".md") {
                let date = String(NoteName.stamp(String(f.dropLast(3))).prefix(10))  // "<name> <stamp>" once named
                guard dateRe.firstMatch(in: date, range: NSRange(date.startIndex..., in: date)) != nil,
                      date >= start, date <= end,
                      let text = try? String(contentsOf: dir.appendingPathComponent(f), encoding: .utf8) else { continue }
                out.append(Block(kind: kind, date: date, name: String(f.dropLast(3)), text: text.trimmingCharacters(in: .whitespacesAndNewlines)))
            }
        }
        let order = ["daily": 0, "meeting": 1, "note": 2, "project": 3]
        return out.sorted { ($0.date, order[$1.kind]!, $1.name) > ($1.date, order[$0.kind]!, $0.name) }
    }

    /// One block per project per day from the device project feed.
    static func projectBlocks(_ feed: [[String: Any]]) -> [Block] {
        var out: [Block] = []
        for p in feed {
            guard let name = p["name"] as? String else { continue }
            for d in p["days"] as? [[String: Any]] ?? [] {
                guard let date = d["date"] as? String else { continue }
                var lines: [String] = []
                for m in d["meetings"] as? [[String: Any]] ?? [] {
                    lines.append("Meeting: \(m["title"] as? String ?? "")" + ((m["name"] as? String).map { " (\($0))" } ?? "") + "\n" + (m["body"] as? String ?? ""))
                }
                for i in d["items"] as? [[String: Any]] ?? [] {
                    lines.append("- " + (i["what"] as? String ?? "") + ((i["name"] as? String).map { " (\($0))" } ?? ""))
                }
                if !lines.isEmpty { out.append(Block(kind: "project", date: date, name: name, text: lines.joined(separator: "\n"))) }
            }
        }
        return out
    }

    /// Blocks newest first as "### kind · date · name" sections, at most `cap` characters. Over the cap,
    /// daily summaries older than 2 days go first, then the oldest of anything; a lone block is cut to fit.
    static func build(_ blocks: [Block], cap: Int) -> String {
        var bs = blocks.enumerated().sorted { ($0.element.date, $1.offset) > ($1.element.date, $0.offset) }.map(\.element) // stable
        func render(_ b: Block) -> String { "### \(b.kind) · \(b.date) · \(b.name)\n\(b.text)" }
        func joined() -> String { bs.map(render).joined(separator: "\n\n") }
        let cutoff = dayString(Calendar.current.date(byAdding: .day, value: -2, to: Date()) ?? Date())
        // Each block's length once and a running total (plus "\n\n" between blocks): joining per drop was quadratic.
        var lens = bs.map { render($0).count }
        var total = lens.reduce(0, +) + 2 * max(bs.count - 1, 0)
        while total > cap && bs.count > 1 {
            let i = bs.lastIndex { $0.kind == "daily" && $0.date < cutoff } ?? bs.count - 1
            total -= lens[i] + 2
            bs.remove(at: i); lens.remove(at: i)
        }
        return String(joined().prefix(cap))
    }

    enum Click { case chat, none }

    /// A press-and-release on the avatar: under 4 pt of travel with no second click opens (or closes) the chat.
    /// 4 pt or more was a drag; a second click is the recording double-click.
    static func clickDecision(moved: Double, secondClick: Bool) -> Click {
        moved < 4 && !secondClick ? .chat : .none
    }

    /// How to use Nikxel, for "how do I record a meeting?" or "where are my day summaries?". The Nikxel
    /// window comes first; folders only as a second way. Mirrors windows/src/main/system/chatContext.ts.
    static let appHelp = """
        - Open the Nikxel window: click the Nikxel icon in the menu bar, then Open Nikxel… (or press ⌘ ,). Everything below is in its sidebar.
        - Record a meeting: double-click me (the avatar) to start, double-click again to stop. Or the Record button in the Nikxel window, or the menu bar icon. When it stops I write the meeting summary.
        - Chat with me: click me once on your screen, or Chat in the Nikxel window.
        - Meeting summaries: Library → Meetings in the Nikxel window. Open one to read, share, edit or rename it there.
        - Daily summaries: Library → Days; weekly ones: Library → Weeks. The time your day is written up: Recording & notes.
        - Notes (not meetings): Library → Notes. Switch between Meeting and Notes recording in Recording & notes.
        - Action items from meetings: Tasks. People you've met with: People.
        - Things to do every time (after a meeting, each morning), or once on a day: Automations. To be reminded of something, say "remind me tomorrow morning to …" and I add a one-time automation; I never just promise to remind you without one. My suggestions about how you work, including any you missed on screen: Automations → What I've suggested.
        - Give me a document or image to read (a template, an SOP format, a price list): drop it on Chat, or press + beside the box. To use one in an automation, attach it in the automation's editor, or attach it here and say "make an automation that…".
        - WhatsApp replies and settings: WhatsApp. Google, Gmail, ERP and Slack: Connections. Your name, avatar and what I know about you: You.
        - What an update added, and its tour again (Show me): What’s new.
        - What I did on WhatsApp today and AI cost: Activity. Folders, logs, updates, setup again and the tour again: Advanced.
        - Move me: drag me anywhere. Hide or show me, mute, record: the menu bar icon.
        - Profiles (one Google account + one ERP + one organization each; your meetings, notes and days are shared by all): switch from Profile at the top of the Nikxel window's sidebar, or the menu bar icon → Profile. Add one: Add profile… in either place. Delete one: Connections → Profiles → Remove beside it (only shown when you have more than one; it forgets that profile's logins here unless another profile uses them). Extra Google accounts and ERP logins are listed under Connections too, each with Disconnect.
        - Organization (your team space): the Organization button in the sidebar opens it: Overview, Org chart, Projects, Roles, Shared by me, Organizations; Back to my Nikxel returns. Join or start one, or add another: Organizations. Sign in with Google there, or use a pairing code. Bring your ERP projects in: Projects → Bring in your ERP projects.
        - Send your day to your team: open the day in Library → Days, untick what stays private, press Send to <your organization>. Share a meeting to a project: open it, press Share. Undo a share: Organization → Shared by me.
        - A new version: an Update badge appears in the sidebar; press it to install. Or Advanced → Updates.
        - Never answer a question about Nikxel from git commits or code in the notes; if it isn't covered here, say you're not sure and point to What’s new.
        - The files themselves, only if they ask for the folder: ~/Documents/nikxel (meetings, daily, weekly, notes), settings in ~/.nikxel. Advanced in the Nikxel window opens them.
        """

    /// "open my latest meeting summary", "show me the Sarvam minutes": which of `entries` (newest first, as
    /// SummaryLibrary.scan gives them) to open, or nil when the question isn't asking to open a summary.
    /// Mirrors windows/src/main/system/chatContext.ts.
    static func openTarget(_ question: String, entries: [(kind: String, title: String)]) -> Int? {
        let q = question.lowercased()
        func has(_ re: String) -> Bool { q.range(of: re, options: .regularExpression) != nil }
        guard has(#"\b(open|show me|pull up|bring up)\b"#), has(#"summar|minutes|\bmom\b|\bnotes?\b|meeting|\bcall\b|recap"#) else { return nil }
        let kind = has(#"meeting|minutes|\bmom\b|\bcall\b"#) ? "meetings" : has(#"\bweek"#) ? "weekly"
            : has(#"\b(day|daily)\b"#) ? "daily" : has(#"\bnotes?\b"#) ? "notes" : nil
        let pool = entries.indices.filter { kind == nil || entries[$0].kind == kind }
        if has(#"\b(latest|last|most recent|newest|recent|just now)\b"#) { return pool.first }
        let generic: Set = ["open", "show", "pull", "bring", "summary", "summaries", "meeting", "meetings", "minutes", "notes",
                            "note", "recap", "please", "call", "daily", "weekly", "today", "from", "with", "about", "that", "this", "file"]
        let words = q.split { !$0.isLetter && !$0.isNumber }.map(String.init).filter { $0.count >= 4 && !generic.contains($0) }
        if words.isEmpty { return pool.first }
        return pool.first { i in words.contains { entries[i].title.lowercased().contains($0) } }
    }

    static func prompt(context: String, history: [(q: String, a: String)], question: String, today: Date) -> String {
        var p = """
        You are the user's desk avatar. Today is \(dayString(today)). Answer using only the notes below. \
        If the answer isn't in them, say so plainly; never guess. Reply in a few short lines or bullets, \
        and name the meeting, person or date you got it from.

        If the question is about Nikxel itself (how to do something, where something is), answer from HOW NIKXEL WORKS: \
        point to the place in the Nikxel window first, and give a folder only as a second way or if they ask for files. \
        End every answer about Nikxel with one short line saying that what Nikxel records and saves stays on this computer.

        HOW NIKXEL WORKS:
        \(appHelp)

        NOTES:
        \(context)

        """
        for h in history { p += "\nUser: \(h.q)\nYou: \(h.a)\n" }
        return p + "\nUser: \(question)"
    }
}
