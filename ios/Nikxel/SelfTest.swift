#if DEBUG
import EventKit
import Foundation
import FoundationModels

/// Debug builds only: `-selfTest YES` runs every feature end to end on this
/// device (real speech model, real Apple Intelligence) and writes a report to
/// Documents/nikxel/selftest.txt. Put a spoken meeting at Documents/selftest.m4a
/// first. What it creates is removed at the end unless `-selfTestKeep YES`.
@MainActor
enum SelfTest {
    private static var lines: [String] = []
    private static var report: URL { Paths.root.appendingPathComponent("selftest.txt") }
    private static var passed = 0, failed = 0

    private static func log(_ s: String) {
        let line = "[\(Date().formatted(date: .omitted, time: .standard))] \(s)"
        print("SELFTEST", line)
        lines.append(line)
        try? lines.joined(separator: "\n").write(to: report, atomically: true, encoding: .utf8)
    }

    private static func step(_ name: String, _ body: () async throws -> String) async {
        let t0 = Date()
        do {
            let detail = try await body()
            passed += 1
            log("PASS \(name) (\(String(format: "%.1f", Date().timeIntervalSince(t0)))s)\(detail.isEmpty ? "" : "\n     " + detail.replacingOccurrences(of: "\n", with: "\n     "))")
        } catch {
            failed += 1
            log("FAIL \(name) (\(String(format: "%.1f", Date().timeIntervalSince(t0)))s): \(AppleLLM.describe(error))")
        }
    }

    private static func check(_ ok: Bool, _ why: String) throws { if !ok { throw AppError(why) } }

    static func run() async {
        lines = []; passed = 0; failed = 0
        let s = Settings.shared
        let keep = UserDefaults.standard.bool(forKey: "selfTestKeep")
        let m = SystemLanguageModel.default
        log("locale \(Locale.current.identifier), preferred \(Locale.preferredLanguages.prefix(3)), supportsLocale(current) \(m.supportsLocale(Locale.current)), availability \(m.availability), supported: \(m.supportedLanguages.map { $0.maximalIdentifier }.sorted().prefix(30))")
        log("Nikxel self-test on \(ProcessInfo.processInfo.operatingSystemVersionString), engine \(s.engine.rawValue)")
        let savedEngine = s.engine
        if s.engine == .claude && s.claudeKey.isEmpty { s.engine = .apple; log("No Claude key: using Apple Intelligence") }
        var made: [URL] = []

        await step("Apple Intelligence available") {
            if s.engine == .mac {
                try check(await MacBridge.shared.reachable(), "can't reach the paired Mac \(MacBridge.shared.macName)")
                return "using the Mac: \(MacBridge.shared.macName)"
            }
            try check(AppleLLM.isAvailable || s.engine.isBig, AppleLLM.unavailableReason ?? "unavailable")
            return AppleLLM.unavailableReason ?? "ready"
        }
        await step("Summary templates") {
            SummaryTemplates.seedIfMissing()
            let all = SummaryTemplates.available()
            try check(all.count >= 5, "only \(all.count) templates")
            try check(SummaryTemplates.instructions(in: "default").isEmpty, "default isn't empty")
            try check(SummaryTemplates.instructions(in: "hr").contains("Commitments Made"), "HR template body missing")
            return all.map(\.name).joined(separator: ", ")
        }
        await step("Word fixes") {
            let out = Corrections.apply("pryia and PRYIA said", fixes: [.init(wrong: "Pryia", right: "Priya")])
            try check(out == "Priya and Priya said", out)
            return out
        }
        await step("What's new") {
            let r = WhatsNew.releases
            try check(!r.isEmpty && !(r.first?.items.isEmpty ?? true), "whatsnew.md missing from the bundle")
            return "\(r.first!.id): \(r.first!.items.map(\.title).joined(separator: " · "))"
        }
        await step("Send rule") {
            try check(Gmail.isSendCommand("ok send it") && !Gmail.isSendCommand("send a mail to Priya"), "send rule wrong")
            return ""
        }

        // The real pipeline: audio → transcript → minutes → named note.
        let sample = Paths.documents.appendingPathComponent("selftest.m4a")
        await step("Transcribe on device (speech model)") {
            try check(FileManager.default.fileExists(atPath: sample.path), "no Documents/selftest.m4a")
            let text = try await Transcriber.transcribe(sample, localeId: s.speechLocale, timestamps: true) { _ in }
            try check(text.lowercased().contains("pricing"), "didn't hear 'pricing': \(text.prefix(200))")
            return String(text.prefix(400))
        }
        var note: Note?
        await step("Record → transcribe → minutes (full pipeline)") {
            try check(FileManager.default.fileExists(atPath: sample.path), "no Documents/selftest.m4a")
            let stamp = Paths.stampFormatter.string(from: Date())
            let job = Job(stamp: stamp, mode: .meeting, startedAt: Date(), duration: AppModel.audioDuration(sample), stage: .transcribing)
            try? FileManager.default.removeItem(at: job.audioURL)
            try FileManager.default.copyItem(at: sample, to: job.audioURL)
            Library.shared.upsert(job)
            await AppModel.shared.process(job)
            Library.shared.reload()
            if let j = Library.shared.jobs.first(where: { $0.id == stamp }) {
                let why = j.error ?? "unknown"
                Library.shared.discard(j)
                throw AppError(why)
            }
            guard let n = Library.shared.notes.first(where: { NoteName.stamp($0.stem) == stamp }) else { throw AppError("no note was saved") }
            note = n
            made.append(n.url)
            let tx = (try? String(contentsOf: n.transcriptURL, encoding: .utf8)) ?? ""
            try check(tx.count > 40, "transcript too short: \(tx)")
            try check(n.markdown.contains("## Action Items"), "no Action Items section")
            return "title: \(n.title)\nheadline: \(n.headline)\ntranscript: \(tx.prefix(200))…\naction items: \(n.actionItems.map { "\($0.task) [\($0.owner), \($0.due ?? "-")]" }.joined(separator: "; "))"
        }

        if let n = note {
            await step("Tasks: list and tick") {
                let mine = Tasks.all().filter { $0.note.url == n.url }
                guard let t = mine.first else { throw AppError("no action items parsed from the minutes") }
                Tasks.setDone(t, true)
                try check(Library.shared.note(at: n.url)?.actionItems.first { $0.task == t.item.task }?.done == true, "tick didn't stick")
                if let again = Tasks.all().first(where: { $0.id == TaskEntry(item: ActionItem(task: t.item.task, owner: t.item.owner, due: t.item.due, done: true), note: Library.shared.note(at: n.url)!).id }) {
                    Tasks.setDone(again, false)
                }
                return "\(mine.count) task(s); ticked and unticked \"\(t.item.task)\""
            }
            await step("Edit a note in a sentence, then Undo") {
                let cur = Library.shared.note(at: n.url)!
                let before = cur.markdown
                let msg = try await NoteEdit.apply("Add the line \"Edited by self-test.\" at the end of the Summary section.", to: cur)
                let after = Library.shared.note(at: n.url)?.markdown ?? ""
                try check(after != before, "nothing changed (\(msg))")
                try NoteEdit.undo(cur)
                try check(Library.shared.note(at: n.url)?.markdown == before, "undo didn't restore")
                return msg
            }
            await step("Write It Again As… (Developer template)") {
                let cur = Library.shared.note(at: n.url)!
                guard let re = try await AppModel.shared.regenerate(cur, template: "developer") else { throw AppError("no note after rewrite") }
                try check(re.markdown.hasPrefix("# "), "rewrite isn't Markdown")
                try NoteEdit.undo(re)
                return "headline: \(re.headline)"
            }
        }

        await step("Chat tools run directly") {
            var out: [String] = []
            for (name, input) in [("search_notes", ["query": ""] as [String: Any]), ("list_tasks", [:]), ("list_reminders", [:]),
                                  ("calendar", ["days": 2])] {
                let r = await ChatTools.run(name, input)
                out.append("\(name): \(r.prefix(140).replacingOccurrences(of: "\n", with: " | "))")
            }
            if let n = note { out.append("read_note: \(await ChatTools.run("read_note", ["id": n.stem]).prefix(80))") }
            return out.joined(separator: "\n")
        }

        if s.engine == .apple { await step("Chat answers using tools") {
            try AppleLLM.check()
            let session = LanguageModelSession(tools: AppleTools.all, instructions: ChatModel.shared.system(full: false)
                + "\n\nUse your tools to look things up.")
            let reply = try await session.respond(to: "Search my notes and tell me what tasks came out of my latest meeting.").content
            var calls: [String] = []
            for e in session.transcript { if case .toolCalls(let c) = e { calls += c.map(\.toolName) } }
            try check(!reply.isEmpty, "empty reply")
            return "tools called: \(calls.isEmpty ? "none" : calls.joined(separator: ", "))\nreply: \(reply.prefix(400))"
        } }

        await step("Chat screen path (ChatModel)") {
            let chat = ChatModel.shared
            let before = chat.turns.count
            chat.send("What's on my calendar today?")
            for _ in 0..<240 where chat.isStreaming { try await Task.sleep(for: .milliseconds(500)) }
            if let e = chat.error { throw AppError(e) }
            let reply = chat.turns.last?.role == .assistant ? chat.turns.last!.text : ""
            chat.debugDrop(to: before)
            try check(!reply.isEmpty, "no reply")
            return String(reply.prefix(300))
        }

        await step("Day in review") {
            let url = try await DayReview.write()
            made.append(url)
            let md = (try? String(contentsOf: url, encoding: .utf8)) ?? ""
            try check(md.contains("## Summary"), "no Summary section")
            return Note.headline(of: md)
        }

        await step("Automation after a meeting") {
            let a = Automation(name: "Self-test automation", trigger: .meeting,
                               instruction: "List the open tasks from this meeting. Don't add anything anywhere.")
            await Automations.shared.run(a, on: note?.url)
            guard let r = Automations.shared.runs.first, r.automation == a.name else { throw AppError("no run recorded") }
            if r.failed { throw AppError(r.result) }
            return String(r.result.prefix(300))
        }

        if !keep {
            for u in made {
                if let n = Library.shared.note(at: u) { Library.shared.delete(n) } else { try? FileManager.default.removeItem(at: u) }
            }
            Library.shared.reload()
        }
        s.engine = savedEngine
        log("DONE: \(passed) passed, \(failed) failed")
    }
}
#endif
