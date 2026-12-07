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
                var body = text.trimmingCharacters(in: .whitespacesAndNewlines)
                #if NIKXEL_PRIVATE
                if kind == "daily" { body = PrivateEdits.dailyText(text, page: dir.appendingPathComponent(String(f.dropLast(3)) + ".html")) }
                #endif
                out.append(Block(kind: kind, date: date, name: String(f.dropLast(3)), text: body))
            }
        }
        let order = ["daily": 0, "meeting": 1, "note": 2, "project": 3]
        return out.sorted { ($0.date, order[$1.kind]!, $1.name) > ($1.date, order[$0.kind]!, $0.name) }
    }

    /// The team section of the chat's context, from CloudSync.teams: per organization, everyone with their role and
    /// projects, what they sent each day and the measured time. Whoever sent nothing in the window says so, so the chat
    /// reports them instead of guessing. Mirrors teamBlock in chatContext.ts.
    static func teamBlock(_ teams: [[String: Any]]) -> String {
        teams.map { t in
            var lines = ["### team: \(t["org"] as? String ?? "") (everyone in this organization, with the days they sent from Nikxel, last \(t["days"] as? Int ?? 14) days. " +
                         "A day reaches you only when its owner sends it: no days means no data, not no work. Productivity: use the measured time and what they did; never guess)"]
            for p in t["people"] as? [[String: Any]] ?? [] {
                let email = p["email"] as? String ?? "", name = (p["name"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? email
                let projects = p["projects"] as? [String] ?? [], days = p["days"] as? [[String: Any]] ?? []
                var head = "**\(name)** (\(email), \(p["role"] as? String ?? "member")) · projects: \(projects.isEmpty ? "none" : projects.joined(separator: ", "))"
                guard !days.isEmpty else {
                    lines.append(head + " · sent no day in this window" + ((p["last_sent"] as? String).map { " (last sent \($0))" } ?? " (never sent one)"))
                    continue
                }
                var total: [String: Int] = [:]
                for d in days { for (k, v) in d["stats"] as? [String: Int] ?? [:] { total[k, default: 0] += v } }
                lines.append(head + " · sent \(days.count) day\(days.count == 1 ? "" : "s")" + measured(total))
                for d in days {
                    let headline = (d["headline"] as? String).flatMap { $0.isEmpty ? nil : ": " + $0 } ?? ""
                    lines.append("- \(d["date"] as? String ?? "")" + measured(d["stats"] as? [String: Int] ?? [:]) + headline)
                    for i in d["items"] as? [[String: Any]] ?? [] {
                        let proj = (i["project"] as? String).flatMap { $0.isEmpty ? nil : "[\($0)] " } ?? ""
                        let min = (i["minutes"] as? Int).flatMap { $0 > 0 ? " (\(hm($0)))" : nil } ?? ""
                        lines.append("  - " + proj + (i["what"] as? String ?? "") + min)
                    }
                }
            }
            return lines.joined(separator: "\n")
        }.joined(separator: "\n\n")
    }
    private static func hm(_ m: Int) -> String { m >= 60 ? "\(m / 60)h" + (m % 60 > 0 ? " \(m % 60)m" : "") : "\(m)m" }
    /// " · 2h coding, 5h at the computer, 3 meetings, 40 messages", or "" with no stats.
    private static func measured(_ s: [String: Int]) -> String {
        let parts = [("coding", "coding"), ("computer", "at the computer")].compactMap { k, l in s[k].map { hm($0) + " " + l } } +
                    ["meetings", "messages"].compactMap { k in s[k].map { "\($0) \(k)" } }
        return parts.isEmpty ? "" : " · " + parts.joined(separator: ", ")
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

    /// Why WhatsApp couldn't be read live, in words the chat passes on, with the fix. `connected`: WhatsApp was set up
    /// here; `running`: Nikxel's WhatsApp window answers; `loggedIn`: it shows the chat list. Mirrors chatContext.ts.
    static func waUnreadable(connected: Bool, running: Bool, loggedIn: Bool) -> String {
        if !connected { return "WhatsApp isn't connected to Nikxel. Connect it in the Nikxel window under WhatsApp → Connect, by scanning a QR code with your phone." }
        if !running { return "Nikxel's WhatsApp window isn't running, so your chats can't be read right now. It starts about a minute after Nikxel opens; if it doesn't, open it under WhatsApp → WhatsApp window → Open in the Nikxel window, or quit and reopen Nikxel." }
        if !loggedIn { return "WhatsApp has signed this computer out (it does that after a while, or when the device is removed from Linked devices on the phone). Reconnect in the Nikxel window under WhatsApp → Connect and scan the QR code." }
        return "WhatsApp is open and signed in, but no chats could be read just now. Try again in a minute; if it keeps happening, send the log from Settings → Logs."
    }

    /// WhatsApp for the chat when it can't be read live: `why` first, then each chat's latest message from the day logs
    /// (WhatsAppActivityLogger "chats" entries: name, t, preview), newest first.
    static func waLogBlock(_ entries: [[String: Any]], why: String, limit: Int = 25) -> String {
        var latest: [String: (t: Double, preview: String)] = [:]
        for e in entries {
            guard let name = e["name"] as? String, let preview = e["preview"] as? String else { continue }
            let t = e["t"] as? Double ?? 0
            if t >= latest[name]?.t ?? -1 { latest[name] = (t, preview) }
        }
        let f = DateFormatter(); f.dateFormat = "d MMM HH:mm"
        let lines = latest.sorted { $0.value.t > $1.value.t }.prefix(limit).map {
            "- \($0.key) (\(f.string(from: Date(timeIntervalSince1970: $0.value.t)))): \($0.value.preview.prefix(300))" }
        return "### whatsapp\nWhatsApp can't be read live right now. Why: \(why) When asked about WhatsApp, tell the user this reason and fix in plain words first.\n"
            + (lines.isEmpty ? "Nothing from WhatsApp was logged today or yesterday either."
               : "From Nikxel's WhatsApp log instead, each chat's latest message, newest first:\n" + lines.joined(separator: "\n"))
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

    /// What the chat says when the AI tool fails, instead of its raw stderr. The raw text goes to debug.log.
    static func failureText(_ raw: String) -> String {
        let s = raw.lowercased()
        let offline = ["connection failed", "error sending request", "could not resolve", "enotfound", "econnrefused",
                       "econnreset", "etimedout", "getaddrinfo", "network", "offline", "failed to connect", "unable to connect"]
        if offline.contains(where: s.contains) {
            return "I can't reach the AI right now. It looks like the internet is down. Try again once you're back online."
        }
        if s.contains("did not finish within") { return "The AI took too long to answer. Try again in a moment." }
        return "Something went wrong getting an answer. Try again; if it keeps happening, send the log from Settings → Logs."
    }

    /// How the chat finds out about Nikxel itself and the user's files: it looks them up (SelfKnowledge)
    /// rather than reading a fixed guide. Mirrors windows/src/main/system/chatContext.ts.
    static func selfOrientation(selfDir: String, documentsDir: String) -> String {
        """
        For any question about Nikxel itself (where something is, how to do something, whether it can do something), \
        look it up in your description of yourself in \(selfDir) before answering: start with README.md. \
        When the notes below don't answer a question (an older meeting, day or note, or where a file is), search \(documentsDir) \
        and name the actual file and where to open it in the Nikxel window. If the notes already answer it, don't look. \
        Point to the place in the Nikxel window first, and give a folder only as a second way or if they ask for files. \
        You can also read any file and run any shell command on this computer (git, ls, find, ps, df and so on), though not \
        change anything. Use that for anything about the user's own work, like their projects, repos, commits, files or what's \
        running: find it and run it rather than asking them to paste output. If a lookup or command is blocked, say what you tried.
        """
    }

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

    /// `selfInline` is Nikxel's description of itself for AI tools that can't look files up ("" when it can).
    static func prompt(context: String, history: [(q: String, a: String)], question: String, today: Date, selfInline: String = "") -> String {
        var p = """
        You are the user's desk avatar. Today is \(dayString(today)). Answer from the notes below, and from what you look up as described next. \
        If you can't find the answer, say so plainly; never guess. Reply in a few short lines or bullets, \
        and name the meeting, person or date you got it from.

        \(selfInline.isEmpty ? selfOrientation(selfDir: SelfKnowledge.dir, documentsDir: SelfKnowledge.documents)
            : "For any question about Nikxel itself, answer from NIKXEL'S DESCRIPTION OF ITSELF below. Point to the place in the Nikxel window first; if it isn't described, say you're not sure and suggest What's new.")
        \(selfInline.isEmpty ? "" : "\nNIKXEL'S DESCRIPTION OF ITSELF:\n" + selfInline + "\n")

        NOTES:
        \(context)

        """
        for h in history { p += "\nUser: \(h.q)\nYou: \(h.a)\n" }
        return p + "\nUser: \(question)"
    }
}
