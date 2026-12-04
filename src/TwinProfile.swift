import Foundation

/// What Nikxel has learned about the user over time, kept in
/// ~/.nikxel/twin/profile.md (0600, like the ERP session). Separate from the
/// user's own `userContext`, which this never touches.
enum TwinProfile {
    static var file = NSHomeDirectory() + "/.nikxel/twin/profile.md"   // settable for checks

    static var learned: String {
        get { (try? String(contentsOfFile: file, encoding: .utf8)) ?? "" }
        set {
            if !newValue.isEmpty {
                try? FileManager.default.createDirectory(atPath: (file as NSString).deletingLastPathComponent,
                                                         withIntermediateDirectories: true)
                try? newValue.write(toFile: file, atomically: true, encoding: .utf8)
                try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file)
            } else {
                try? FileManager.default.removeItem(atPath: file)
            }
        }
    }

    /// The learned profile as a prompt block, or "" when empty. The
    /// <!--corrections--> region is machine data and never goes into prompts.
    static var injectedBlock: String {
        var t = learned
        if let a = t.range(of: "<!--corrections-->") {
            // No close marker (cap truncation): strip to end of string.
            let end = t.range(of: "<!--/corrections-->", range: a.upperBound..<t.endIndex)?.upperBound ?? t.endIndex
            t.removeSubrange(a.lowerBound..<end)
        }
        t = t.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { return "" }
        return "What Nikxel has learned about this user over time — their work, the correct names and terms they use, and how they talk and write. Match it.\n\(t)"
    }

    /// `wrong -> right` lines inside the <!--corrections--> region of `learned`.
    static func corrections() -> [(wrong: String, right: String)] {
        let t = learned
        guard let a = t.range(of: "<!--corrections-->") else { return [] }
        let end = t.range(of: "<!--/corrections-->", range: a.upperBound..<t.endIndex)?.lowerBound ?? t.endIndex
        return t[a.upperBound..<end].split(whereSeparator: \.isNewline).compactMap { line in
            let p = line.components(separatedBy: " -> ")
            guard p.count == 2 else { return nil }
            let w = p[0].trimmingCharacters(in: .whitespaces), r = p[1].trimmingCharacters(in: .whitespaces)
            return w.isEmpty ? nil : (w, r)
        }
    }

    /// The text of every `[ts] Me: ...` line in a meeting transcript (the user's own mic channel).
    static func selfLines(fromTranscript t: String) -> [String] {
        t.components(separatedBy: .newlines).compactMap { line in
            guard let r = line.range(of: "] Me: ") else { return nil }
            return String(line[r.upperBound...])
        }
    }

    /// Remembers `wrong -> right` (a person renamed on one page, say), so it's fixed everywhere from now on.
    /// Speaker labels ("Speaker 2", "Other") aren't names and aren't kept; a name already corrected keeps its first fix.
    static func addCorrection(_ wrong: String, _ right: String) {
        let w = wrong.trimmingCharacters(in: .whitespaces), r = right.trimmingCharacters(in: .whitespaces)
        guard !w.isEmpty, !r.isEmpty, w.caseInsensitiveCompare(r) != .orderedSame, !w.contains("->"), !r.contains("->"),
              w.range(of: #"^(speaker|other|unknown|person|participant|me)\b"#, options: [.regularExpression, .caseInsensitive]) == nil,
              !corrections().contains(where: { $0.wrong.caseInsensitiveCompare(w) == .orderedSame }) else { return }
        var t = learned
        if let end = t.range(of: "<!--/corrections-->") { t.insert(contentsOf: "\(w) -> \(r)\n", at: end.lowerBound) }
        else { t += (t.isEmpty ? "" : "\n\n") + "<!--corrections-->\n\(w) -> \(r)\n<!--/corrections-->\n" }
        learned = t
    }

    /// Applies each learned correction, case-insensitive and on word boundaries. `fixes`: corrections() read once by a caller in a loop.
    static func correct(_ text: String, with fixes: [(wrong: String, right: String)]? = nil) -> String {
        var out = text
        for (wrong, right) in fixes ?? corrections() {
            guard let re = try? NSRegularExpression(pattern: "\\b" + NSRegularExpression.escapedPattern(for: wrong) + "\\b",
                                                    options: [.caseInsensitive]) else { continue }
            out = re.stringByReplacingMatches(in: out, range: NSRange(out.startIndex..., in: out),
                                              withTemplate: NSRegularExpression.escapedTemplate(for: right))
        }
        return out
    }

    static var sentFile: String { NSHomeDirectory() + "/.nikxel/wa_sent.jsonl" }

    /// The user's own sent WhatsApp texts, newest first, from wa_sent.jsonl.
    static func recentSentMessages(limit: Int = 40) -> [String] {
        guard let t = try? String(contentsOfFile: sentFile, encoding: .utf8) else { return [] }
        let texts: [String] = t.split(whereSeparator: \.isNewline).compactMap { line in
            guard let d = line.data(using: .utf8),
                  let o = try? JSONSerialization.jsonObject(with: d) as? [String: Any] else { return nil }
            return o["text"] as? String
        }
        return Array(texts.suffix(limit).reversed())
    }
}
