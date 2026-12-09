import EventKit
import Foundation
import UserNotifications

/// The end-of-day summary (the Mac's 10pm day page), from what an iPhone can
/// see: the day's meetings and notes, the calendar, the tasks and reminders.
/// The Mac also reads app usage; iOS doesn't share that, so this is the day as
/// your meetings, calendar and to-dos tell it. Saved as
/// Documents/nikxel/daily/yyyy-MM-dd.md, like the Mac.
@MainActor
enum DayReview {
    static var dir: URL { Paths.ensure(Paths.root.appendingPathComponent("daily", isDirectory: true)) }

    static let dayFormatter: DateFormatter = {
        let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.dateFormat = "yyyy-MM-dd"; return f
    }()

    static func url(for day: Date) -> URL { dir.appendingPathComponent("\(dayFormatter.string(from: day)).md") }

    static func existing(for day: Date) -> String? { try? String(contentsOf: url(for: day), encoding: .utf8) }

    /// Past reviews, newest first.
    static func all() -> [(day: Date, url: URL)] {
        let files = (try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? []
        return files.compactMap { u in
            guard u.pathExtension == "md", let d = dayFormatter.date(from: u.deletingPathExtension().lastPathComponent) else { return nil }
            return (d, u)
        }.sorted { $0.day > $1.day }
    }

    /// Writes (or rewrites) the review of `day`.
    static func write(for day: Date = Date()) async throws -> URL {
        if let why = LLM.notReadyReason { throw AppError(why) }
        let facts = await gather(day)
        guard !facts.isEmpty else { throw AppError("There's nothing from this day yet: no meetings, notes, events or tasks.") }
        let s = Settings.shared
        let budget = s.engine == .apple ? 4_500 : 80_000
        let prompt = """
        Write \(s.promptName == "Me" ? "the user" : s.promptName)'s end-of-day review for \(Summarizer.recordedDate(day).prefix(10)) \
        from the facts below. \(s.languageInstruction)
        \(s.userContext.isEmpty ? "" : "About the user: \(s.userContext.prefix(600))\n")
        Output exactly this Markdown, headings in English, nothing before or after it:

        # \(dayFormatter.string(from: day)) — Day in review

        ## Summary
        **One sentence: what the day was mostly about.**

        Two or three sentences on how it went: what moved, what got decided, what's still hanging.

        ## Meetings
        - One bullet per meeting or talk: "**HH:MM, Title**: what came out of it". If none, "- None today."

        ## Done
        - What got finished or decided today. If nothing shows it, "- None today."

        ## Open tasks
        - Each open task that's the user's or due soon, ending with " — open". If none, "- None today."

        ## Tomorrow
        - What tomorrow holds (calendar, due tasks), and the one thing to start with.

        Rules: only facts from below; never invent meetings, numbers or tasks. Keep it short.

        FACTS:
        \(String(facts.prefix(budget)))
        """
        let md = try await LLM.complete(system: "You write a short, factual end-of-day review.", prompt: prompt)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard md.hasPrefix("#") else { throw AppError("The review came back empty. Try again.") }
        let url = url(for: day)
        try (md + "\n").write(to: url, atomically: true, encoding: .utf8)
        return url
    }

    /// The day's facts as plain text.
    static func gather(_ day: Date) async -> String {
        let cal = Calendar.current
        let tf = DateFormatter(); tf.dateFormat = "HH:mm"
        var parts: [String] = []

        let notes = Library.shared.notes.filter { cal.isDate($0.date, inSameDayAs: day) }.sorted { $0.date < $1.date }
        if !notes.isEmpty {
            let full = Settings.shared.engine.isBig
            parts.append("Recorded today:\n" + notes.map { n in
                full ? "=== \(tf.string(from: n.date)) \(n.mode.title): \(n.title) ===\n\(n.markdown.prefix(12_000))"
                     : "- \(tf.string(from: n.date)) \(n.mode.title) \"\(n.title)\": \(n.headline)"
                       + n.actionItems.prefix(4).map { "\n  - task: \($0.task) (\($0.owner), \($0.done ? "done" : "open"))" }.joined()
            }.joined(separator: "\n"))
        }

        let today = Today.shared
        await today.refresh()
        let events = today.events.filter { cal.isDate($0.start, inSameDayAs: day) }
        if !events.isEmpty {
            parts.append("Calendar today:\n" + events.map { "- \($0.allDay ? "all day" : tf.string(from: $0.start)) \($0.title)" }.joined(separator: "\n"))
        }
        if let next = cal.date(byAdding: .day, value: 1, to: day) {
            let tomorrow = today.events.filter { cal.isDate($0.start, inSameDayAs: next) }
            if !tomorrow.isEmpty {
                parts.append("Calendar tomorrow:\n" + tomorrow.map { "- \($0.allDay ? "all day" : tf.string(from: $0.start)) \($0.title)" }.joined(separator: "\n"))
            }
        }

        let open = Tasks.all(days: 14).filter { !$0.item.done }
        if !open.isEmpty {
            parts.append("Open tasks from meetings:\n" + open.prefix(15).map {
                "- \($0.item.task) (owner \($0.item.owner)\($0.item.due.map { ", due \($0)" } ?? ""))"
            }.joined(separator: "\n"))
        }
        if !today.reminders.isEmpty {
            parts.append("Reminders due:\n" + today.reminders.prefix(10).map { "- \($0.title ?? "")" }.joined(separator: "\n"))
        }
        return parts.joined(separator: "\n\n")
    }

    // MARK: The evening nudge

    /// A daily notification at `Settings.dayReviewAt` that opens Today and writes the review.
    static func schedule() {
        let center = UNUserNotificationCenter.current()
        center.removePendingNotificationRequests(withIdentifiers: ["day-review"])
        let at = Settings.shared.dayReviewAt
        guard at >= 0 else { return }
        let c = UNMutableNotificationContent()
        c.title = "How did today go?"
        c.body = "Tap and I'll sum up your day: meetings, what got done, and what's open for tomorrow."
        c.sound = .default
        c.userInfo = ["dayReview": true]
        let comps = DateComponents(hour: at / 60, minute: at % 60)
        center.add(UNNotificationRequest(identifier: "day-review", content: c,
                                         trigger: UNCalendarNotificationTrigger(dateMatching: comps, repeats: true)))
    }
}
