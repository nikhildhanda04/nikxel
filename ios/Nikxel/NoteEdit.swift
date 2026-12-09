import Foundation

/// Edits a finished summary from a sentence (the Mac's PageEdit): "Speaker 2 is
/// Rahul", "merge the 2nd and 4th action items", "make the summary shorter".
/// The model gets the Markdown, the transcript (Claude only, it's long) and the
/// instruction, and hands back the whole updated Markdown. Every edit keeps what
/// it replaced, so Undo steps back one at a time.
@MainActor
enum NoteEdit {
    static func backups(_ note: Note) -> URL {
        Paths.ensure(Paths.support.appendingPathComponent("edits", isDirectory: true)
            .appendingPathComponent(NoteName.stamp(note.stem), isDirectory: true))
    }

    /// Keeps the current Markdown (and transcript) before it's replaced.
    @discardableResult
    static func backup(_ note: Note, transcript: Bool = false) -> String {
        let stamp = String(Int(Date().timeIntervalSince1970 * 1000))
        let dir = backups(note)
        try? note.markdown.write(to: dir.appendingPathComponent("\(stamp).md"), atomically: true, encoding: .utf8)
        if transcript, let t = try? String(contentsOf: note.transcriptURL, encoding: .utf8) {
            try? t.write(to: dir.appendingPathComponent("\(stamp).transcript.txt"), atomically: true, encoding: .utf8)
        }
        return stamp
    }

    static func canUndo(_ note: Note) -> Bool { !versions(note).isEmpty }

    private static func versions(_ note: Note) -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: backups(note).path)) ?? []).filter { $0.hasSuffix(".md") }.sorted()
    }

    /// Puts back the version before the last edit.
    static func undo(_ note: Note) throws {
        guard let last = versions(note).last else { throw AppError("There's nothing to undo.") }
        let dir = backups(note)
        let prev = dir.appendingPathComponent(last)
        try String(contentsOf: prev, encoding: .utf8).write(to: note.url, atomically: true, encoding: .utf8)
        let tx = dir.appendingPathComponent(last.replacingOccurrences(of: ".md", with: ".transcript.txt"))
        if FileManager.default.fileExists(atPath: tx.path) {
            try? FileManager.default.removeItem(at: note.transcriptURL)
            try? FileManager.default.moveItem(at: tx, to: note.transcriptURL)
        }
        try FileManager.default.removeItem(at: prev)
    }

    /// Applies `instruction`; returns the model's one-line note on what changed.
    static func apply(_ instruction: String, to note: Note) async throws -> String {
        let current = note.markdown
        let s = Settings.shared
        var transcript = (try? String(contentsOf: note.transcriptURL, encoding: .utf8)) ?? ""
        if s.engine == .apple {
            // The on-device window holds the summary and the reply, not the transcript too.
            guard current.count < 7_000 else {
                throw AppError("This summary is too long for Apple Intelligence to edit. Switch to Claude in Settings, or edit it in the Files app.")
            }
            transcript = ""
        }
        let out = try await LLM.complete(system: "You edit summaries Nikxel already wrote. You follow the reply format exactly.",
                                         prompt: prompt(instruction, current, transcript))
        guard let split = out.range(of: "\n---\n") else { throw AppError("The reply wasn't a summary. Nothing changed.") }
        let head = out[..<split.lowerBound]
        let updated = String(out[split.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines) + "\n"
        guard updated.hasPrefix("# ") else { throw AppError("The reply wasn't a summary. Nothing changed.") }

        var message = "Updated.", renames: [(String, String)] = []
        for line in head.split(separator: "\n") {
            if line.hasPrefix("NOTE:") { message = line.dropFirst(5).trimmingCharacters(in: .whitespaces) }
            if line.hasPrefix("RENAME:") {
                let parts = line.dropFirst(7).components(separatedBy: "=>").map { $0.trimmingCharacters(in: .whitespaces) }
                if parts.count == 2, !parts[0].isEmpty, !parts[1].isEmpty { renames.append((parts[0], parts[1])) }
            }
        }
        guard updated != current else { return message }
        backup(note, transcript: !renames.isEmpty)
        if !renames.isEmpty, !transcript.isEmpty {
            // Renamed speakers stick in the transcript too, so Write It Again keeps them.
            let renamed = renames.reduce(transcript) { $0.replacingOccurrences(of: $1.0, with: $1.1) }
            try? renamed.write(to: note.transcriptURL, atomically: true, encoding: .utf8)
        }
        try updated.write(to: note.url, atomically: true, encoding: .utf8)
        return message
    }

    private static func prompt(_ instruction: String, _ summary: String, _ transcript: String) -> String {
        """
        You are editing a summary Nikxel already wrote. Apply the user's instruction to the Markdown below and change nothing else: keep every heading, the section order and the formatting conventions exactly as they are. If the instruction renames a speaker, rename them everywhere in the summary.

        Instruction: \(instruction)

        Reply in exactly this form and nothing else:
        NOTE: <one short sentence on what you changed, or why you couldn't>
        RENAME: <speaker label as written> => <new name>   (one line per renamed speaker; leave out if none)
        ---
        <the full updated Markdown, starting with its "# " title line>

        If you can't apply the instruction, give the NOTE and the Markdown unchanged.

        ===== SUMMARY (Markdown) =====
        \(summary)
        \(transcript.isEmpty ? "" : "\n===== TRANSCRIPT (for reference only; do not output it) =====\n\(transcript.prefix(120_000))")
        """
    }
}
