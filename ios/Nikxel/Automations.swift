import Foundation
import FoundationModels
import Observation
import UserNotifications

/// The user's automations (the Mac's Automation.swift): after every meeting or
/// notes, or every day at a time, Nikxel carries out a plain-English instruction
/// through the chat's tools ("add my action items to Google Tasks", "draft a
/// follow-up mail to everyone"). It never sends mail by itself.
///
/// iOS doesn't let an app wake itself at a set time to run a model, so a daily
/// one fires as a notification and runs when it's tapped.
struct Automation: Codable, Identifiable, Hashable {
    enum Trigger: String, Codable, CaseIterable { case meeting, notes, daily
        var title: String {
            switch self { case .meeting: "After every meeting"; case .notes: "After every notes"; case .daily: "Every day" }
        }
    }
    var id = UUID().uuidString
    var name: String
    var trigger: Trigger
    /// Minutes after midnight, for `.daily`.
    var at: Int = 9 * 60
    var instruction: String
    var enabled = true

    var when: String {
        trigger == .daily ? "Every day at \(String(format: "%02d:%02d", at / 60, at % 60))" : trigger.title
    }

    static let ideas: [Automation] = [
        Automation(name: "My tasks to Google", trigger: .meeting,
                   instruction: "Add the action items from this meeting that are mine to Google Tasks, with their due dates."),
        Automation(name: "Follow-up mail", trigger: .meeting,
                   instruction: "Draft a short follow-up email to the people in this meeting with the decisions and who does what. Leave the To field as the names if you don't know their addresses."),
        Automation(name: "Morning plan", trigger: .daily, at: 8 * 60 + 30,
                   instruction: "Look at today's calendar and my open tasks, and tell me the three things to focus on today."),
    ]
}

@MainActor @Observable
final class Automations {
    static let shared = Automations()

    struct Run: Codable, Identifiable, Hashable {
        var id = UUID().uuidString
        var automation: String
        var date: Date
        var result: String
        var failed = false
    }

    private(set) var list: [Automation] = []
    private(set) var runs: [Run] = []
    private(set) var running: String?

    private var file: URL { Paths.support.appendingPathComponent("automations.json") }
    private var runsFile: URL { Paths.support.appendingPathComponent("automation-runs.json") }

    private init() {
        list = (try? Data(contentsOf: file)).flatMap { try? JSONDecoder().decode([Automation].self, from: $0) } ?? []
        runs = (try? Data(contentsOf: runsFile)).flatMap { try? JSONDecoder().decode([Run].self, from: $0) } ?? []
    }

    func save(_ a: Automation) {
        if let i = list.firstIndex(where: { $0.id == a.id }) { list[i] = a } else { list.append(a) }
        persist()
    }

    func delete(_ a: Automation) {
        list.removeAll { $0.id == a.id }
        persist()
    }

    private func persist() {
        if let d = try? JSONEncoder().encode(list) { try? d.write(to: file, options: .atomic) }
        schedule()
    }

    /// A summary was just written.
    func fire(_ mode: CaptureMode, note url: URL) {
        let trigger: Automation.Trigger = mode == .meeting ? .meeting : .notes
        for a in list where a.enabled && a.trigger == trigger {
            Task { await run(a, on: url) }
        }
    }

    func run(id: String) {
        guard let a = list.first(where: { $0.id == id }) else { return }
        Task { await run(a, on: nil) }
    }

    /// Runs one automation; `on` is the note it's about (the latest of its kind when nil).
    func run(_ a: Automation, on picked: URL?) async {
        guard running == nil else { return }
        running = a.id
        defer { running = nil }
        var context = ""
        if a.trigger != .daily {
            let mode: CaptureMode = a.trigger == .meeting ? .meeting : .notes
            let note = picked.flatMap { Library.shared.note(at: $0) } ?? Library.shared.notes.first { $0.mode == mode }
            if let note {
                context = "This automation runs on the \(mode == .meeting ? "meeting" : "notes") just recorded, id \(note.stem), \"\(note.title)\":\n\n"
                    + String(note.markdown.prefix(Settings.shared.engine == .apple ? 2_500 : 40_000))
            } else {
                record(a, "There's no \(mode == .meeting ? "meeting" : "note") to run this on yet.", failed: true); return
            }
        }
        let prompt = "\(a.instruction)\n\n\(context)\n\nDo it with your tools, then reply in two or three short sentences saying what you did."
        do {
            if let why = LLM.notReadyReason { throw AppError(why) }
            let system = ChatModel.shared.system(full: Settings.shared.engine.isBig)
                + "\n\nYou are running the user's automation \"\(a.name)\". Never send mail; drafts only."
            let reply: String
            switch Settings.shared.engine {
            case .claude:
                let s = Settings.shared
                reply = try await Claude.agent(key: s.claudeKey, model: s.claudeModel, system: system,
                                               turns: [ChatTurn(role: .user, text: prompt)], tools: ChatTools.definitions,
                                               onText: { _ in }, onTool: { _ in })
            case .mac:
                reply = try await MacBridge.complete(system: system, prompt: prompt + "\n\nYou can't change anything on the phone from here: say what the user should do.", kind: "automation")
            case .apple:
                let session = LanguageModelSession(tools: AppleTools.all, instructions: system)
                reply = try await session.respond(to: prompt).content
            }
            record(a, reply.trimmingCharacters(in: .whitespacesAndNewlines), failed: false)
        } catch {
            record(a, AppleLLM.describe(error), failed: true)
        }
    }

    private func record(_ a: Automation, _ text: String, failed: Bool) {
        runs.insert(Run(automation: a.name, date: Date(), result: text, failed: failed), at: 0)
        runs = Array(runs.prefix(50))
        if let d = try? JSONEncoder().encode(runs) { try? d.write(to: runsFile, options: .atomic) }
        AppModel.shared.say(Bubble(kind: failed ? .failure : .ready, icon: "bolt", title: a.name, body: String(text.prefix(220)),
                                   action: nil, seconds: failed ? nil : 20))
        let c = UNMutableNotificationContent()
        c.title = a.name; c.body = String(text.prefix(300))
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: "run:\(UUID().uuidString)", content: c, trigger: nil))
    }

    /// One repeating notification per daily automation; tapping it runs it.
    func schedule() {
        let center = UNUserNotificationCenter.current()
        Task {
            let old = await center.pendingNotificationRequests().map(\.identifier).filter { $0.hasPrefix("auto:") }
            center.removePendingNotificationRequests(withIdentifiers: old)
            for a in list where a.enabled && a.trigger == .daily {
                let c = UNMutableNotificationContent()
                c.title = a.name
                c.body = "Tap and Nikxel will do it: \(a.instruction.prefix(120))"
                c.sound = .default
                c.userInfo = ["automation": a.id]
                try? await center.add(UNNotificationRequest(identifier: "auto:\(a.id)", content: c,
                    trigger: UNCalendarNotificationTrigger(dateMatching: DateComponents(hour: a.at / 60, minute: a.at % 60), repeats: true)))
            }
        }
    }
}
