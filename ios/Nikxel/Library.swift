import Foundation
import Observation

/// Where things live. Documents/nikxel is visible in the Files app (On My iPhone ›
/// Nikxel), laid out like the Mac's ~/Documents/nikxel so the two read the same.
enum Paths {
    static let documents = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
    static let root = documents.appendingPathComponent("nikxel", isDirectory: true)
    static func folder(_ mode: CaptureMode) -> URL { ensure(root.appendingPathComponent(mode.folder, isDirectory: true)) }
    /// Raw recordings, kept until their summary is written (the Mac's ~/.nikxel/recordings).
    static var recordings: URL { ensure(root.appendingPathComponent("recordings", isDirectory: true)) }
    static var support: URL {
        ensure(FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Nikxel", isDirectory: true))
    }

    @discardableResult
    static func ensure(_ url: URL) -> URL {
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    static let stampFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd-HHmmss"
        return f
    }()
}

/// Ported from NoteName.swift: "2026-11-24-153012.md", renamed to
/// "Q3 Budget Review 2026-11-24-153012.md" once it has a title.
enum NoteName {
    static func isUnnamed(_ stem: String) -> Bool {
        stem.range(of: #"^\d{4}-\d{2}-\d{2}-\d{6}$"#, options: .regularExpression) != nil
    }

    static func stamp(_ stem: String) -> String {
        stem.range(of: #"\d{4}-\d{2}-\d{2}-\d{4}(\d{2})?$"#, options: .regularExpression).map { String(stem[$0]) } ?? stem
    }

    static func clean(_ raw: String) -> String {
        let line = raw.split(whereSeparator: \.isNewline).first.map(String.init) ?? ""
        let bad = CharacterSet(charactersIn: "/\\:*?\"<>|`#").union(.controlCharacters)
        let kept = String(String.UnicodeScalarView(line.unicodeScalars.filter { !bad.contains($0) }))
            .replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: CharacterSet(charactersIn: " .'-"))
        return String(kept.prefix(60)).trimmingCharacters(in: .whitespaces)
    }

    static func prompt(summary: String) -> String {
        """
        Suggest a file name for this summary: 3 to 6 words, Title Case, naming what it was \
        about (the client, project or main decision). No date, no quotes, no file extension. \
        Reply with the name only.

        \(summary.prefix(6000))
        """
    }

    /// Renames every "<stem>.*" beside `page` to "<name> <stamp>.*", even a named one.
    static func rename(_ page: URL, to raw: String) throws -> URL {
        let name = clean(raw), dir = page.deletingLastPathComponent()
        let stem = page.deletingPathExtension().lastPathComponent
        let newStem = "\(name) \(stamp(stem))"
        guard name.contains(where: { $0.isLetter || $0.isNumber }) else {
            throw AppError("Give it a name with at least one letter or number.")
        }
        guard newStem != stem else { return page }
        let fm = FileManager.default
        let files = try fm.contentsOfDirectory(atPath: dir.path).filter { $0.hasPrefix(stem + ".") }
        let moves = files.map { (dir.appendingPathComponent($0), dir.appendingPathComponent(newStem + $0.dropFirst(stem.count))) }
        guard !moves.contains(where: { fm.fileExists(atPath: $0.1.path) }) else {
            throw AppError("A summary with that name already exists.")
        }
        for (from, to) in moves { try fm.moveItem(at: from, to: to) }
        return dir.appendingPathComponent("\(newStem).\(page.pathExtension)")
    }
}

struct AppError: LocalizedError {
    let errorDescription: String?
    init(_ message: String) { errorDescription = message }
}

/// One meeting minutes or notes file, plus whatever sits beside it.
struct Note: Identifiable, Hashable {
    let url: URL
    let mode: CaptureMode
    let date: Date
    let title: String
    let headline: String

    var id: String { url.path }
    var stem: String { url.deletingPathExtension().lastPathComponent }
    private func sibling(_ ext: String) -> URL { url.deletingLastPathComponent().appendingPathComponent("\(stem).\(ext)") }
    var transcriptURL: URL { sibling("transcript.txt") }
    var audioURL: URL { sibling("m4a") }
    var hasTranscript: Bool { FileManager.default.fileExists(atPath: transcriptURL.path) }
    var hasAudio: Bool { FileManager.default.fileExists(atPath: audioURL.path) }
    var markdown: String { (try? String(contentsOf: url, encoding: .utf8)) ?? "" }

    init?(url: URL, mode: CaptureMode) {
        let stem = url.deletingPathExtension().lastPathComponent
        guard let date = Paths.stampFormatter.date(from: NoteName.stamp(stem)) else { return nil }
        self.url = url; self.mode = mode; self.date = date
        let text = (try? String(contentsOf: url, encoding: .utf8)) ?? ""
        if NoteName.isUnnamed(stem) {
            title = mode == .meeting ? "Meeting" : "Notes"
        } else {
            title = String(stem.dropLast(NoteName.stamp(stem).count)).trimmingCharacters(in: .whitespaces)
        }
        headline = Note.headline(of: text)
    }

    /// The bold first sentence under "## Summary" (both prompts ask for one).
    static func headline(of md: String) -> String {
        var inSummary = false
        for raw in md.split(separator: "\n", omittingEmptySubsequences: false) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("## ") { inSummary = line.lowercased().hasPrefix("## summary"); continue }
            guard inSummary, !line.isEmpty else { continue }
            return line.replacingOccurrences(of: "**", with: "")
        }
        return ""
    }

    /// "- [ ] **Task** — Owner: X — Due: Y" lines: the fixed format the prompt asks for.
    var actionItems: [ActionItem] { ActionItem.parse(markdown) }
    var followUps: [FollowUp] { FollowUp.parse(markdown) }
}

@MainActor @Observable
final class Library {
    static let shared = Library()
    private(set) var notes: [Note] = []
    private(set) var jobs: [Job] = []

    private init() { reload(); loadJobs() }

    func reload() {
        var all: [Note] = []
        let fm = FileManager.default
        for mode in CaptureMode.allCases {
            let dir = Paths.folder(mode)
            let files = (try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? []
            all += files.filter { $0.pathExtension == "md" }.compactMap { Note(url: $0, mode: mode) }
        }
        notes = all.sorted { $0.date > $1.date }
        publishLatest()
    }

    func delete(_ note: Note) {
        let dir = note.url.deletingLastPathComponent()
        let files = (try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []
        for f in files where f.hasPrefix(note.stem + ".") {
            try? FileManager.default.removeItem(at: dir.appendingPathComponent(f))
        }
        reload()
    }

    @discardableResult
    func rename(_ note: Note, to name: String) throws -> Note? {
        let url = try NoteName.rename(note.url, to: name)
        reload()
        return notes.first { $0.url == url }
    }

    func note(at url: URL) -> Note? { notes.first { $0.url.standardizedFileURL == url.standardizedFileURL } }

    private func publishLatest() {
        var snap = WidgetSnapshot.load()
        snap.lastNoteTitle = notes.first.map { $0.title }
        snap.lastNoteLine = notes.first?.headline
        snap.lastNoteDate = notes.first?.date
        snap.save()
    }

    // MARK: Unfinished work

    private var jobsFile: URL { Paths.support.appendingPathComponent("jobs.json") }

    private func loadJobs() {
        guard let data = try? Data(contentsOf: jobsFile),
              let list = try? JSONDecoder().decode([Job].self, from: data) else { return }
        // Anything that was mid-flight when the app died is unfinished now.
        jobs = list.map { var j = $0; if j.stage != .failed { j.stage = .failed; j.error = j.error ?? "Interrupted before it finished." }; return j }
        saveJobs()
    }

    private func saveJobs() {
        if let data = try? JSONEncoder().encode(jobs) { try? data.write(to: jobsFile, options: .atomic) }
    }

    func upsert(_ job: Job) {
        if let i = jobs.firstIndex(where: { $0.id == job.id }) { jobs[i] = job } else { jobs.insert(job, at: 0) }
        saveJobs()
    }

    func finish(_ job: Job) {
        jobs.removeAll { $0.id == job.id }
        saveJobs()
    }

    func discard(_ job: Job) {
        try? FileManager.default.removeItem(at: job.audioURL)
        try? FileManager.default.removeItem(at: job.transcriptURL)
        finish(job)
    }
}

/// A recording on its way to becoming a note. Persisted, so a recording is never
/// lost to a crash or a closed app: it shows under Unfinished with a Retry.
struct Job: Codable, Identifiable, Hashable {
    enum Stage: String, Codable { case transcribing, summarizing, failed }
    var id: String { stamp }
    let stamp: String
    let mode: CaptureMode
    let startedAt: Date
    var duration: TimeInterval
    var stage: Stage
    var error: String?

    var audioURL: URL { Paths.recordings.appendingPathComponent("\(stamp).m4a") }
    /// Written before the summary is attempted, like the Mac: a failed summary never costs the transcript.
    var transcriptURL: URL { Paths.recordings.appendingPathComponent("\(stamp).transcript.txt") }
    var hasTranscript: Bool { FileManager.default.fileExists(atPath: transcriptURL.path) }
}
