import Foundation
import FoundationModels
import Observation

/// Talking to the avatar. It answers from what Nikxel knows about your day:
/// today's calendar, open reminders, and your recent minutes and notes.
@MainActor @Observable
final class ChatModel {
    static let shared = ChatModel()

    private(set) var turns: [ChatTurn] = []
    private(set) var streaming: String?
    /// What a tool is doing right now ("Looking at your calendar…"), or nil.
    private(set) var toolStatus: String?
    var error: String?
    /// The last Gmail draft the chat made, for "send it".
    var lastDraft: (id: String, subject: String, to: String)?
    private var appleSession: LanguageModelSession?
    private var task: Task<Void, Never>?

    private var file: URL { Paths.support.appendingPathComponent("chat.json") }

    private init() {
        if let data = try? Data(contentsOf: file), let t = try? JSONDecoder().decode([ChatTurn].self, from: data) { turns = t }
    }

    var isStreaming: Bool { streaming != nil }

    func clear() {
        task?.cancel()
        turns = []; streaming = nil; error = nil; appleSession = nil
        save()
    }

    func stop() { task?.cancel() }

    #if DEBUG
    /// The self-test's turns come back out of the user's history.
    func debugDrop(to count: Int) {
        turns = Array(turns.prefix(count)); appleSession = nil; save()
    }
    #endif

    func send(_ raw: String) {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !isStreaming else { return }
        error = nil
        turns.append(ChatTurn(role: .user, text: text))
        streaming = ""
        AppModel.shared.flash(.thinking, for: 1.5)
        task = Task {
            do {
                await Org.shared.refreshForChat()
                let s = Settings.shared
                if Gmail.isSendCommand(text), let d = lastDraft {
                    // Matched on the user's own words, never decided by the model.
                    toolStatus = "Sending…"
                    try await Gmail.sendDraft(d.id)
                    lastDraft = nil
                    streaming = "Sent \"\(d.subject)\" to \(d.to)."
                } else {
                switch s.engine {
                case .claude:
                    guard !s.claudeKey.isEmpty else { throw AppError("Add your Claude API key in Settings first.") }
                    let recent = Array(turns.suffix(30))
                    _ = try await Claude.agent(key: s.claudeKey, model: s.claudeModel, system: system(full: true),
                                               turns: recent, tools: ChatTools.definitions,
                                               onText: { [weak self] t in self?.streaming = t },
                                               onTool: { [weak self] n in self?.toolStatus = n.isEmpty ? nil : ChatTools.label(n) })
                case .mac:
                    // Claude Code on the Mac: one shot with the briefing and the conversation so far.
                    toolStatus = "Asking your Mac…"
                    let stamp = DateFormatter(); stamp.dateFormat = "EEE d MMM HH:mm"
                    let convo = turns.suffix(20).map {
                        "[\($0.at.map { stamp.string(from: $0) } ?? "earlier")] " + ($0.role == .user ? "User: " : "Nikxel: ") + $0.text
                    }.joined(separator: "\n\n")
                    streaming = try await macChat(convo)
                case .apple:
                    try AppleLLM.check()
                    if appleSession == nil { appleSession = newAppleSession() }
                    do {
                        try await streamApple(text)
                    } catch LanguageModelSession.GenerationError.exceededContextWindowSize {
                        // The small window filled up: start over with just the briefing.
                        appleSession = newAppleSession()
                        try await streamApple(text)
                    }
                }
                }
                let reply = (streaming ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                if !reply.isEmpty { turns.append(ChatTurn(role: .assistant, text: reply)) }
            } catch is CancellationError {
                if let partial = streaming, !partial.isEmpty { turns.append(ChatTurn(role: .assistant, text: partial)) }
            } catch {
                self.error = AppleLLM.describe(error)
            }
            streaming = nil
            toolStatus = nil
            save()
        }
    }

    /// The Mac answers in one shot and can't reach this iPhone, so it asks for the phone's
    /// tools in <tool> lines; the phone runs them and asks again with the results.
    private func macChat(_ convo: String) async throws -> String {
        let tools = ChatTools.definitions.map { d -> String in
            let schema = d["input_schema"] as? [String: Any]
            let props = (schema?["properties"] as? [String: Any])?.keys.sorted().joined(separator: ", ") ?? ""
            return "- \(d["name"] ?? ""): \(d["description"] ?? "") Input: {\(props)}"
        }.joined(separator: "\n")
        let system = system(full: true) + """


        You are answering from the user's Mac, but you live on their iPhone, and only the iPhone can change \
        their notes, tasks, reminders, calendar and mail. Never run commands on the Mac to do it instead. \
        To use one of the iPhone's tools, reply with only lines like
        <tool name="add_reminder">{"title": "Call Riya", "due": "2026-12-11 17:00"}</tool>
        and nothing else. The iPhone runs them and sends you the results; then answer the user. \
        Say something was done only when a tool result says so. The iPhone's tools:
        \(tools)
        """
        var prompt = convo + "\n\nReply to the user's last message as Nikxel."
        let pattern = /<tool name="([a-z_]+)">([\s\S]*?)<\/tool>/
        for _ in 0..<4 {
            let reply = try await MacBridge.complete(system: system, prompt: prompt, kind: "chat")
            let calls = reply.matches(of: pattern)
            if calls.isEmpty { return reply }
            var results: [String] = []
            for c in calls.prefix(6) {
                let name = String(c.output.1)
                toolStatus = ChatTools.label(name)
                let input = (try? JSONSerialization.jsonObject(with: Data(c.output.2.utf8))) as? [String: Any] ?? [:]
                let out = await ChatTools.run(name, input)
                results.append("<result name=\"\(name)\">\n\(out.prefix(6_000))\n</result>")
            }
            toolStatus = "Asking your Mac…"
            let asked: String = calls.map { String($0.output.0) }.joined(separator: "\n")
            let got: String = results.joined(separator: "\n")
            prompt += "\n\nYou asked the iPhone for:\n\(asked)\n\nThe iPhone's results:\n\(got)"
            prompt += "\n\nUse more tools the same way if you need to, or answer the user now."
        }
        return "I couldn't finish that. Try asking again in fewer steps."
    }

    private func newAppleSession() -> LanguageModelSession {
        LanguageModelSession(tools: AppleTools.all, instructions: system(full: false)
            + "\n\nYou can look things up with your tools: search and read notes, tasks, the calendar, mail, and add reminders. Use them instead of guessing.")
    }

    private func streamApple(_ text: String) async throws {
        guard let session = appleSession else { return }
        for try await snap in session.streamResponse(to: text) { streaming = snap.content }
    }

    private func save() {
        if let data = try? JSONEncoder().encode(Array(turns.suffix(200))) { try? data.write(to: file, options: .atomic) }
    }

    // MARK: What it knows

    /// The briefing. Claude gets the recent notes in full; the on-device model's
    /// window is small, so it gets their headlines and open tasks.
    func system(full: Bool) -> String {
        let s = Settings.shared
        let df = DateFormatter(); df.dateFormat = "EEEE d MMMM yyyy, HH:mm"
        let tf = DateFormatter(); tf.dateFormat = "EEE HH:mm"
        var parts: [String] = []
        parts.append("""
        You are Nikxel, a tiny pixel-art companion who lives on \(s.userName.isEmpty ? "the user" : s.userName)'s iPhone. \
        You record their meetings and talks and write the notes, and you keep an eye on their day. \
        Answer briefly and plainly, like a helpful friend; use short Markdown lists when listing things. \
        Only state facts that are in the briefing below, the conversation, or what your tools return; \
        look things up with the tools instead of asking the user to paste them, and if you still don't know, say so. \
        Dates for tools are local time. Never claim you did something a tool didn't confirm. \
        It is now \(df.string(from: Date())).
        """)
        let me = s.userContext.trimmingCharacters(in: .whitespacesAndNewlines)
        if !me.isEmpty { parts.append("About the user:\n\(me)") }

        let today = Today.shared
        if !today.events.isEmpty {
            parts.append("Calendar (today and tomorrow):\n" + today.events.prefix(20).map {
                "- \($0.allDay ? "all day " + tf.string(from: $0.start).prefix(3) : tf.string(from: $0.start)): \($0.title)\($0.link != nil ? " (video call)" : "")"
            }.joined(separator: "\n"))
        }
        if !today.reminders.isEmpty {
            parts.append("Open reminders:\n" + today.reminders.prefix(15).map { "- \($0.title ?? "")" }.joined(separator: "\n"))
        }
        let orgBlock = Org.shared.chatBlock(budget: full ? 30_000 : 1_500)
        if !orgBlock.isEmpty { parts.append(orgBlock) }

        let notes = Library.shared.notes
        if !notes.isEmpty {
            if full {
                var budget = 60_000
                var blocks: [String] = []
                for n in notes.prefix(15) {
                    let md = n.markdown
                    guard budget > 0 else { break }
                    let body = String(md.prefix(budget))
                    budget -= body.count
                    blocks.append("=== \(n.mode.title): \(n.title) (\(tf.string(from: n.date)), \(Summarizer.titleDate(n.date))) ===\n\(body)")
                }
                parts.append("Recent minutes and notes, newest first:\n\n" + blocks.joined(separator: "\n\n"))
            } else {
                var lines: [String] = []
                for n in notes.prefix(6) {
                    lines.append("- \(Summarizer.titleDate(n.date)) \(n.mode.title) \"\(n.title)\": \(n.headline)")
                    for a in n.actionItems.filter({ !$0.done }).prefix(4) {
                        lines.append("  - task: \(a.task) (owner \(a.owner)\(a.due.map { ", due \($0)" } ?? ""))")
                    }
                }
                parts.append("Recent minutes and notes:\n" + String(lines.joined(separator: "\n").prefix(2_500)))
            }
        } else {
            parts.append("There are no recorded meetings or notes yet.")
        }
        return parts.joined(separator: "\n\n")
    }
}
