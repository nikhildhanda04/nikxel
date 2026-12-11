import AVFoundation
import AppKit

/// One conversation with Nikxel: what the avatar's floating chat and the Nikxel
/// window's Chat section both run. It reads the inbox and the project feed once
/// as it starts, WhatsApp again for each question (and opens any chat the
/// question names, WAChatMatch), then answers from those,
/// what Nikxel knows about the user, what's happening right now, and the last
/// two weeks of summaries (ChatContext). Mail commands and "make a task to …"
/// are handled here, never by the model.
final class ChatSession {
    // Held here: transcribe() bails out quietly if its Transcriber is gone.
    private static let transcriber = Transcriber()

    let agent: MOMGenerator
    /// Today's thread so far (ChatLog), so the chat picks up where it left off; the last 20 turns.
    private(set) var history: [(q: String, a: String)] = Array(ChatLog.history(ChatLog.load(ChatLog.day())).suffix(20))
    private var feed: (feed: [[String: Any]], offline: Bool) = ([], true)
    private var teams: [[String: Any]] = []   // CloudSync.teams: everyone in the orgs where the user reads teammates' days
    private var waSnapshot = ""   // the latest read of WhatsApp (unread, recent chats, open thread)
    private var mailSnapshot = "" // the inbox at open time, when Gmail is connected
    private var knownMailIds: [String: String] = [:]  // id -> account, for what the chat has shown the model; labels only touch these
    private var lastDraft: (id: String, account: String)?  // what "send it" sends
    private var pendingMove: (tasks: [ERP.MoveTask], stage: String)?   // listed, waiting for a yes
    private var pendingFix: (fixes: [ERP.TaskFix], stage: String)?      // refused by the ERP, waiting for hours / MR links
    private var files: [String] = []            // what the user attached in this chat (Attachments ids); in every answer's context
    private let feedReady = DispatchGroup()
    private var recorder: AVAudioRecorder?
    private let voiceURL = URL(fileURLWithPath: NSHomeDirectory() + "/.nikxel/edits/chat-voice.wav")
    private static let root = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Documents/nikxel")

    init(agent: MOMGenerator) {
        self.agent = agent
        feedReady.enter()
        DispatchQueue.global(qos: .userInitiated).async {
            self.feed = CloudSync.projectFeed(get: CloudSync.getter(timeout: 3))
            self.teams = CloudSync.teams(get: CloudSync.getter(timeout: 4))
            self.waSnapshot = ChatSession.waContextBlock()
            if Gmail.isReady {
                let (unread, recent) = Gmail.inbox()
                self.mailSnapshot = MailIntent.contextBlock(unread: unread, recent: recent, tagAccounts: Gmail.accounts.count > 1)
                for m in unread + recent { self.knownMailIds[m.id] = m.account }
            }
            self.feedReady.leave()
        }
    }

    /// What this chat can see, for the window's context panel: [{name, detail, on}].
    /// Waits for the start-up reads, so call it off the main thread.
    func sources() -> [[String: Any]] {
        feedReady.wait()
        let today = Date(), local = ChatContext.localBlocks(root: Self.root, today: today)
        func count(_ kind: String, _ one: String) -> String {
            let n = local.filter { $0.kind == kind }.count
            return n == 0 ? "None in the last 14 days" : "\(n) \(one)\(n == 1 ? "" : "s") from the last 14 days"
        }
        let about = NikxelSettings.userContext.trimmingCharacters(in: .whitespacesAndNewlines)
        let projects = ChatContext.projectBlocks(feed.feed)
        let waLive = !waSnapshot.isEmpty && !waSnapshot.contains("can't be read live")
        return [
            ["name": "About you", "detail": about.isEmpty ? "Nothing yet. Add it under You." : String(about.prefix(140)), "on": !about.isEmpty],
            ["name": "Right now", "detail": "The app you're in and what you've done today.", "on": DayLogger.current != nil],
            ["name": "Meetings", "detail": count("meeting", "set of minutes"), "on": local.contains { $0.kind == "meeting" }],
            ["name": "Days", "detail": count("daily", "day summary").replacingOccurrences(of: "summarys", with: "summaries"), "on": local.contains { $0.kind == "daily" }],
            ["name": "Notes", "detail": count("note", "note"), "on": local.contains { $0.kind == "note" }],
            ["name": "Projects", "detail": feed.offline ? "Team dashboard not reachable." : "\(Set(projects.map(\.name)).count) projects on your team dashboard.", "on": !feed.offline && !projects.isEmpty],
            ["name": "Team", "detail": teams.isEmpty ? "Only owners, and roles that read teammates' days, see their team here." :
                teams.map { "\(($0["people"] as? [Any])?.count ?? 0) people in \($0["org"] as? String ?? "")" }.joined(separator: ", ") + ", from the days they sent.", "on": !teams.isEmpty],
            ["name": "WhatsApp", "detail": waLive ? "Unread, recent chats and the open thread." : "Can't read it live; I'll say why and use today's log.", "on": waLive],
            ["name": "Gmail", "detail": mailSnapshot.isEmpty ? ((GoogleAuth.active?.isAuthorized ?? false) ? "Reconnect Google to give me your mail." : "Connect Google to search, draft and tidy mail.") : "Your inbox: search, draft, label, send.", "on": !mailSnapshot.isEmpty],
            ["name": "ERP", "detail": ERP.isConnected ? "I read its open tasks live; say “make a task to …” to create one, or “move … to In Progress”." : "Not connected.", "on": ERP.isConnected],
        ]
    }

    /// Answers `text`; `done` gets {text, offline, error} on the main thread.
    /// `attach` goes into the context only (an automation's meeting summary),
    /// so what it says can't be taken as a mail or ERP command. `automation`: an automation running,
    /// whose "remind me…" mustn't make another automation.
    /// `files`: newly attached ones (Attachments ids), kept for the rest of this chat.
    func send(_ text: String, attach: String = "", files: [String] = [], automation: Bool = false, done: @escaping ([String: Any]) -> Void) {
        self.files += files.filter { !self.files.contains($0) }
        // An automation answers on its own, not as part of today's conversation.
        let history = automation ? [] : self.history, agent = self.agent, today = Date(), attached = self.files
        // "open my latest meeting summary": opened here, never left to the model, which can only answer in words.
        let library = SummaryLibrary.scan()
        if attach.isEmpty, files.isEmpty, let i = ChatContext.openTarget(text, entries: library.map { (kind: $0.kind, title: $0.title) }) {
            let e = library[i]
            // Always the Nikxel window's reader, whatever "open summaries in" says; a .md-only one has no page to show.
            DispatchQueue.main.async {
                if DashboardWindowController.canRead(e.file) { DashboardWindowController.open(summary: e.file) } else { NSWorkspace.shared.openFile(e.file) }
            }
            let shelf = ["meetings": "Meetings", "daily": "Days", "weekly": "Weeks", "notes": "Notes"][e.kind] ?? "Library"
            let reply = "Opened “\(e.title)” in the Nikxel window. You'll find it any time under Library → \(shelf). It's saved only on this computer."
            self.history.append((q: text, a: reply))
            if !automation { ChatLog.append(who: "me", text: text); ChatLog.append(who: "bot", text: reply) }
            return done(["text": reply, "offline": false, "error": false])
        }
        DispatchQueue.global(qos: .userInitiated).async {
            self.feedReady.wait()
            let (feed, offline) = self.feed
            // WhatsApp as it is now, not as it was when the chat opened, plus
            // any chat the question names, opened and read in full.
            self.waSnapshot = ChatSession.waContextBlock()
            let named = self.waNamedThreads(text) ?? ""
            // `docs`: documents the answer made (ChatFiles), shown as cards and remembered by path for a revision.
            func finish(_ reply: String, answered: Bool, docs: [URL] = []) {
                DispatchQueue.main.async {
                    if answered { self.history.append((q: text, a: reply + ChatLog.docsNote(docs.map(\.path)))) }
                    // Kept in today's thread; an automation's own run is posted by Automations, once, as its result.
                    if !automation { ChatLog.append(who: "me", text: text); ChatLog.append(who: "bot", text: reply, docs: docs.map(\.path), error: !answered) }
                    done(["text": reply, "offline": offline, "error": !answered,
                          "docs": docs.map { ["name": $0.deletingPathExtension().lastPathComponent, "path": $0.path] }])
                }
            }
            // What Nikxel has learned about the user (names, projects, people) goes first.
            // What Nikxel is doing right now and has done today (apps, code, agent asks),
            // then the WhatsApp read, then the written summaries/notes/projects.
            let live = (DayLogger.current?.liveContext(inMeeting: MeetingDetector.shared.isInMeeting)).map { "### right now\n\($0)" } ?? ""
            // Live connection state, so "is my Gmail connected?" isn't answered from old notes.
            let g = GoogleAuth.active, yn = { (b: Bool) in b ? "connected" : "not connected" }
            let status = """
                ### connected right now (live; trust this over anything in older notes)
                Google: \(yn(g?.isAuthorized ?? false)); Gmail: \(yn(g?.isAuthorized == true && g?.hasScope("https://www.googleapis.com/auth/gmail.modify") == true)); \
                Calendar: \(yn(g?.isAuthorized == true && g?.hasScope("https://www.googleapis.com/auth/calendar.readonly") == true)); \
                WhatsApp: \(yn(NikxelSettings.whatsappConnected)); WhatsApp auto-reply: \(ChatbotEngine.shared.isEnabled ? "on" : "off"); \
                Slack: \(yn(Slack.isConnected)); ERP: \(yn(ERP.isConnected)); Organization: \(yn(CloudSync.token != nil))
                Work apps (read when a question names one, or the CRM / ERP): \(WorkApps.all().isEmpty ? "none" : WorkApps.all().map { $0.name }.joined(separator: ", "))
                Organizations you're in: \(Profiles.all().filter { $0.orgId != nil }.map { $0.title + ($0.id == Profiles.active?.id ? " (open)" : "") }.joined(separator: ", "))
                \(ERP.isConnected ? "With ERP connected, I read its open tasks live (below, when the question is about tasks) and I create a task when asked to make or draft one, and move tasks between stages when asked (I list them and wait for a yes; if the ERP wants time logged or an MR link first, I suggest them, ask, then log them and move it). Never say I can't reach the ERP." : "")
                """
            // ERP tasks as they are now, when the question (or automation) is about them.
            let erp = ERP.asksAboutTasks(text) ? ERP.openTasksBlockAll() : ""
            // Work apps the question (or automation) names, read now as the user sees them.
            let apps = WorkApps.blocks(for: text)
            // What they attached comes first after who they are: it's what the question is usually about.
            let fileBlocks = attached.compactMap { Attachments.block($0) }.joined(separator: "\n\n")
            var context = [NikxelSettings.userContextBlock, fileBlocks, attach, live, status, ChatContext.teamBlock(self.teams), erp, apps, named, self.waSnapshot, self.mailSnapshot,
                           ChatContext.build(ChatContext.localBlocks(root: Self.root, today: today) + ChatContext.projectBlocks(feed),
                                             cap: ChatContext.cap)].filter { !$0.isEmpty }.joined(separator: "\n\n")
            // Mail: "send it", drafts and labels answer here; a search adds to the context.
            switch self.handleMail(text: text, context: context, history: history, today: today) {
            case .reply(let reply): return finish(reply, answered: true)
            case .context(let more): context += "\n\n" + more
            case .none: break
            }
            // "remind me tomorrow to …" becomes a one-time automation, so it really happens.
            if !automation, Automation.looksLikeReminder(text) {
                return finish(Automations.shared.remind(text, files: attached, agent: agent), answered: true)
            }
            // "make a task to …" creates one in ERP, drafted from the same
            // meeting/WhatsApp/project context, then opens it to review.
            // "move my tasks to In Progress": listed first, moved on a yes.
            if !automation, let reply = self.handleMove(text: text, context: context, today: today, agent: agent) {
                return finish(reply, answered: true)
            }
            // Not an ERP task (none connected, or "to-do" / "in Nikxel" said): it goes in the Tasks tab.
            if !automation, let reply = ChatTasks.localRequest(text, erpConnected: ERP.isConnected) {
                return finish(reply, answered: true)
            }
            if ERP.looksLikeTaskRequest(text) {
                return finish(ChatSession.makeERPTask(request: text, context: context, today: today, agent: agent), answered: true)
            }
            do {
                // The chat looks Nikxel and the user's files up itself (Claude Code); other AI tools get the description inlined.
                let lookup = !automation && NikxelSettings.connectedAgent == .claude
                // "make a SOW from this": written in full on Sonnet, handed over as a file (ChatFiles).
                let doc = !automation && ChatFiles.isDocumentTurn(text, lastAnswer: history.last?.a)
                let ask = { (look: Bool) in
                    try agent.runPrompt(ChatContext.prompt(context: context, history: history, question: doc ? text + "\n\n" + ChatFiles.instructions : text, today: today,
                                                           selfInline: look || automation ? "" : SelfKnowledge.inlineFallback()),
                                        // An automation writes more (an SOP, a follow-up email) and nobody's waiting on it.
                                        kind: "chat", claudeModel: automation || doc ? "sonnet" : "haiku", timeout: automation ? 180 : doc ? 240 : 60, lookup: look)
                }
                // A Claude Code too old for the lookup flags fails the run; answer the old way instead.
                let a = try (lookup ? ((try? ask(true)) ?? ask(false)) : ask(false)).trimmingCharacters(in: .whitespacesAndNewlines)
                cblog("ChatSession: \(context.count) chars of context, answered")
                let (reply, files) = ChatFiles.extract(a)
                finish(reply, answered: true, docs: files)
            } catch MOMGenerator.MOMError.agentNotFound {
                finish("Connect Claude in Settings to use chat.", answered: false)
            } catch {
                cblog("ChatSession: \(context.count) chars of context, failed — \(error)")
                finish("⚠︎ " + ChatContext.failureText("\(error)"), answered: false)
            }
        }
    }

    /// Tap once to listen, again to stop and transcribe. `done` gets "recording",
    /// "busy" (the meeting recorder has the mic), "" (no mic), or what was heard.
    func mic(meeting: Bool, done: @escaping (String) -> Void) {
        if let r = recorder {
            r.stop(); recorder = nil
            ChatSession.transcriber.transcribe(audioURL: voiceURL, outputFormat: .txt) { result in
                let heard = (try? result.get()).flatMap { try? String(contentsOf: $0, encoding: .utf8) }?
                    .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                DispatchQueue.main.async { done(heard) }
            }
            return
        }
        if meeting { return done("busy") }
        try? FileManager.default.createDirectory(at: voiceURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        let settings: [String: Any] = [AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: 16000,
                                       AVNumberOfChannelsKey: 1, AVLinearPCMBitDepthKey: 16]
        if let r = try? AVAudioRecorder(url: voiceURL, settings: settings), r.record() {
            recorder = r; done("recording")
        } else {
            done("")
        }
    }

    func stopMic() { recorder?.stop(); recorder = nil }

    /// Draft an ERP task from the chat request plus context, create it, and open
    /// the record to review — the chat-side twin of the summary's Assign button.
    /// Runs on the send background queue, so the network calls are off main.
    private static func makeERPTask(request: String, context: String, today: Date, agent: MOMGenerator) -> String {
        guard ERP.isConnected else { return "Connect your ERP under Connections in Nikxel first, then ask again." }
        guard ERP.hasLiveSession() else {
            return "Your ERP session has ended — reconnect it under Connections in Nikxel, then try again."
        }
        let draftReply: String   // context already carries the live activity + WhatsApp read
        do {
            draftReply = try agent.runPrompt(ERP.taskDraftPrompt(request: request, context: context, today: today),
                                             kind: "erp-task", claudeModel: "haiku", timeout: 30)
        } catch MOMGenerator.MOMError.agentNotFound {
            return "Connect Claude in Settings to use chat."
        } catch {
            cblog("ChatSession: ERP task draft failed — \(error)")
            return "⚠︎ " + ChatContext.failureText("\(error)")
        }
        guard let draft = ERP.parseTaskDraft(draftReply) else {
            return "I couldn't turn that into a task. Try naming what to do, e.g. “make a task to send Piyush the invoice by Friday”."
        }
        let r = ERP.createTask(draft: draft)
        guard let url = r.url else { return r.error ?? "ERP didn't create the task." }
        if let u = URL(string: url) { DispatchQueue.main.async { NSWorkspace.shared.open(u) } }
        // Names where it went: the profile (when there are several) and the ERP's host.
        var line = "Created “\(draft.title)” in \(Profiles.all().count > 1 ? (Profiles.active?.name ?? "") + " " : "")ERP (\(ERP.host))"
        if let a = draft.assignee { line += " · for \(a)" }
        if let r = draft.reviewer { line += " · reviewer \(r)" }
        if let p = draft.project { line += " · \(p)" }
        if let d = draft.due { line += " · due \(d)" }
        return line + ". Opening it so you can review and edit."
    }

    private static func isYes(_ t: String) -> Bool {
        t.trimmingCharacters(in: .whitespacesAndNewlines).range(of: #"^(yes|yep|yeah|y|ok(ay)?|sure|go ahead|do it|confirm(ed)?|move (them|it)|please do|log (it|them)|go)\b"#,
                                                                 options: [.regularExpression, .caseInsensitive]) != nil
    }
    private static func isNo(_ t: String) -> Bool {
        t.trimmingCharacters(in: .whitespacesAndNewlines).range(of: #"^(no|nope|cancel|stop|don'?t|never ?mind|leave (it|them))\b"#,
                                                                 options: [.regularExpression, .caseInsensitive]) != nil
    }

    /// ERP stage moves, decided here and never by the model: nothing moves until the user says yes
    /// to the list, and time / MR links are only logged after they've seen them. nil: not about a move.
    private func handleMove(text: String, context: String, today: Date, agent: MOMGenerator) -> String? {
        if let p = pendingFix {
            if ChatSession.isNo(text) { pendingFix = nil; return "Okay, I left them where they are." }
            let answer = ChatSession.isYes(text) ? nil : text
            // Something else entirely (no hours, no link): drop it and answer that instead.
            guard answer == nil || text.range(of: #"\d|https?://"#, options: .regularExpression) != nil else { pendingFix = nil; return nil }
            pendingFix = nil
            let fixes = answer.map { a in ERP.parseFixes((try? agent.runPrompt(ERP.fixPrompt(p.fixes, answer: a, context: ""), kind: "erp-move", claudeModel: "haiku", timeout: 30)) ?? "", into: p.fixes) } ?? p.fixes
            var done: [String] = [], left: [ERP.TaskFix] = [], lines: [String] = []
            for f in fixes {
                if let why = ERP.apply(f, to: p.stage, today: today) { left.append(f); lines.append("- “\(f.task.name)”: \(why)") }
                else { done.append("- “\(f.task.name)”" + (f.needsTime ? " · logged \(ChatSession.hours(f.hours))" : "") + (f.needsMR ? " · MR link set" : "")) }
            }
            var out = done.isEmpty ? [] : ["Moved to \(p.stage):"] + done
            if !left.isEmpty {
                pendingFix = (left, p.stage)
                out += ["Still not moved:"] + lines + ["Tell me what's missing and I'll try again."]
            }
            return out.joined(separator: "\n")
        }
        if let p = pendingMove {
            pendingMove = nil
            if ChatSession.isNo(text) { return "Okay, nothing moved." }
            if ChatSession.isYes(text) { return runMoves(p.tasks, to: p.stage, context: context, agent: agent) }
        }
        guard ERP.looksLikeMoveRequest(text) else { return nil }
        guard ERP.isConnected else { return "Connect your ERP under Connections in Nikxel first, then ask again." }
        guard ERP.hasLiveSession() else { return "Your ERP session has ended. Reconnect it under Connections in Nikxel, then try again." }
        let tasks = ERP.movableTasks()
        guard !tasks.isEmpty else { return "I couldn't read your ERP tasks just now: \(ERP.lastError)" }
        guard let reply = try? agent.runPrompt(ERP.movePrompt(request: text, tasks: tasks), kind: "erp-move", claudeModel: "haiku", timeout: 30),
              let plan = ERP.parseMove(reply, from: tasks) else {
            return "I couldn't tell which tasks to move. Name them or the stage they're in, like “move my Assigned tasks to In Progress”."
        }
        pendingMove = plan
        return "Move \(plan.tasks.count == 1 ? "this task" : "these \(plan.tasks.count) tasks") to \(plan.stage)?\n" +
            plan.tasks.map { "- “\($0.name)” (\($0.project), now \($0.stage))" }.joined(separator: "\n") + "\nSay “yes” to move them, or “no”."
    }

    private func runMoves(_ tasks: [ERP.MoveTask], to stage: String, context: String, agent: MOMGenerator) -> String {
        var moved: [String] = [], failed: [String] = [], blocked: [ERP.TaskFix] = []
        for t in tasks {
            guard let why = ERP.move(t, to: stage) else { moved.append("- “\(t.name)”"); continue }
            if let f = ERP.fix(for: t, reason: why) { blocked.append(f) } else { failed.append("- “\(t.name)”: \(why)") }
        }
        var out = moved.isEmpty ? [] : ["Moved to \(stage):"] + moved
        if !failed.isEmpty { out += ["Not moved:"] + failed }
        if !blocked.isEmpty {
            let s = ERP.parseFixes((try? agent.runPrompt(ERP.fixPrompt(blocked, answer: nil, context: context), kind: "erp-move", claudeModel: "haiku", timeout: 45)) ?? "", into: blocked)
            pendingFix = (s, stage)
            out += ["The ERP needs more before \(s.count == 1 ? "this one goes" : "these go") to \(stage):"] + s.map { f in
                "- “\(f.task.name)”: \(f.reason)" +
                    (f.needsTime ? "\n  Log: " + (f.hours > 0 ? "\(ChatSession.hours(f.hours)), “\(f.note.isEmpty ? f.task.name : f.note)”" : "how many hours?") : "") +
                    (f.needsMR ? "\n  MR link: " + (f.mrLink.isEmpty ? "send it to me" : f.mrLink) : "")
            } + ["Say “yes” to log these and move them, or tell me the right hours and MR link."]
        }
        return out.joined(separator: "\n")
    }

    private static func hours(_ h: Double) -> String { (h == h.rounded() ? String(Int(h)) : String(format: "%.1f", h)) + "h" }

    private enum MailOutcome { case none, reply(String), context(String) }

    /// Off the main thread. Sending is decided here, never by the model: only "send it"
    /// for the draft this chat made. Everything else mail-like goes through the router.
    private func handleMail(text: String, context: String, history: [(q: String, a: String)], today: Date) -> MailOutcome {
        if MailIntent.isSendCommand(text) {
            guard let d = lastDraft else { return .reply("There's no draft from this chat to send.") }
            guard Gmail.sendDraft(d.id, account: d.account) else { return .reply("Gmail didn't send it. The draft is still in your Drafts.") }
            lastDraft = nil
            return .reply("Sent.")
        }
        guard MailIntent.looksLikeMail(text), GoogleAuth.all.contains(where: \.isAuthorized) else { return .none }
        guard Gmail.isReady else { return .reply("Reconnect Google from the Nikxel menu to give me your mail.") }
        let routed: String
        do {
            routed = try agent.runPrompt(MailIntent.routerPrompt(request: text, context: context, history: history, today: today),
                                         kind: "mail", claudeModel: "haiku", timeout: 30)
        } catch { return .none }
        switch MailIntent.parseAction(routed) {
        case .answer:
            return .none
        case .search(let q):
            let found = Gmail.search(q)
            for m in found { knownMailIds[m.id] = m.account }
            return .context(MailIntent.searchBlock(query: q, found, tagAccounts: Gmail.accounts.count > 1))
        case .draft(let d):
            let original = d.replyTo.flatMap { id in knownMailIds[id].flatMap { Gmail.message(id, account: $0) } }
            var draft = d
            if let o = original {
                if draft.to.isEmpty { draft.to = o.from }
                if draft.subject.isEmpty { draft.subject = o.subject.lowercased().hasPrefix("re:") ? o.subject : "Re: \(o.subject)" }
            }
            guard !draft.to.isEmpty else { return .reply("Who should it go to? Give me a name from your mail or an address.") }
            guard let account = MailIntent.draftAccount(replyFrom: original?.account, active: GoogleAuth.active?.email) else {
                return .reply("\(Profiles.active?.name ?? "This profile") has no Google account yet. Connect one under Connections to draft new mail from it.")
            }
            guard let made = Gmail.createDraft(draft, replyTo: original, account: account) else { return .reply("Gmail didn't save the draft.") }
            lastDraft = (made.draftId, account)
            if let u = MailIntent.draftLink(account: account, messageId: made.messageId) {
                DispatchQueue.main.async { NSWorkspace.shared.open(u) }
            }
            return .reply("Draft from \(account) to \(draft.to) — “\(draft.subject)”. Opened in Gmail; say “send it” to send.")
        case .label(let ids, let op):
            let known = ids.filter { knownMailIds[$0] != nil }
            guard !known.isEmpty else { return .reply("I couldn't tell which emails you meant.") }
            let byAccount = Dictionary(grouping: known) { knownMailIds[$0]! }
            guard byAccount.allSatisfy({ Gmail.modify($0.value, op, account: $0.key) }) else { return .reply("Gmail didn't make that change.") }
            let verb = switch op { case .archive: "Archived"; case .read: "Marked read:"; case .unread: "Marked unread:"; case .star: "Starred" }
            return .reply("\(verb) \(known.count) email\(known.count == 1 ? "" : "s").")
        }
    }

    /// A read of WhatsApp for the chat: who's waiting (unread), the recent chats,
    /// and the thread on screen in full — best-effort, no chat switching, only
    /// when the WA browser is up and logged in. nil when there's nothing.
    /// The live read, or when WhatsApp Web can't be read, why (so the chat can tell the user) and today's and
    /// yesterday's logged chats, so "any asks in my recent chats?" isn't answered with nothing.
    private static func waContextBlock() -> String {
        let running = ChromeBot.isPortOpen(), loggedIn = running && ChromeWhatsApp.isLoggedIn()
        if loggedIn, let live = waLiveBlock() { return live }
        let now = Date()
        return ChatContext.waLogBlock(WhatsAppActivityLogger.readLog(file: "chats", for: now.addingTimeInterval(-86_400))
                                      + WhatsAppActivityLogger.readLog(file: "chats", for: now),
                                      why: ChatContext.waUnreadable(connected: NikxelSettings.whatsappConnected, running: running, loggedIn: loggedIn))
    }

    private static func waLiveBlock() -> String? {
        var parts: [String] = []
        let unread = ChromeWhatsApp.unreadChats()
        if !unread.isEmpty {
            parts.append("Unread (who's waiting on you):\n" + unread.prefix(15).map {
                "- \($0.name) (\($0.unread)): \($0.preview.prefix(140))" }.joined(separator: "\n"))
        }
        let recent = ChromeWhatsApp.allChatsPreview(limit: 25)
        if !recent.isEmpty {
            parts.append("Recent chats (newest first):\n" + recent.map {
                "- \($0.name): \($0.preview.prefix(140))" }.joined(separator: "\n"))
        }
        // readThread (not readMessages) keeps direction, so each line is labelled
        // by who sent it — otherwise the chat can't tell your words from theirs.
        let thread = ChromeWhatsApp.readThread()
        if !thread.isEmpty {
            let who = ChromeWhatsApp.conversationHeader() ?? "them"
            let lines = thread.suffix(14).map { "\($0.outgoing ? "You" : $0.sender.isEmpty ? who : $0.sender): \($0.text)" }
            parts.append("Open thread with \(who) (each line is labelled with who sent it):\n" + lines.joined(separator: "\n"))
        }
        guard !parts.isEmpty else { return nil }
        return "### whatsapp\n" + parts.joined(separator: "\n\n")
    }

    /// The chats a question names, opened and read now: "what did Piyush say
    /// in the Nikxel group" reads the chats whose names share a word with it.
    /// Opening a chat marks it read in WhatsApp, as it would on the phone.
    /// Afterwards the chat that was open before is opened again.
    /// The chats the last question read: "and yesterday?" reads them again.
    private var lastWANames: [String] = []

    private func waNamedThreads(_ question: String) -> String? {
        guard ChromeBot.isPortOpen(), ChromeWhatsApp.isLoggedIn() else { return nil }
        let day = WAChatMatch.day(in: question)
        var names = WAChatMatch.named(in: question, chats: ChromeWhatsApp.allChatsPreview(limit: 60).map(\.name))
        if names.isEmpty, day != nil { names = lastWANames }
        guard !names.isEmpty else { return nil }
        lastWANames = names
        let when = DateFormatter()
        when.dateFormat = "d MMM h:mm a"
        var parts: [String] = []
        ChatbotEngine.shared.withPollingHeld {
            let back = ChromeWhatsApp.conversationHeader()
            for name in names {
                guard ChromeWhatsApp.clickChat(name: name), ChromeWhatsApp.waitForMessages() else { continue }
                // A day asked about: scroll back to it and read that day; else the latest 40.
                var thread = day.map(ChromeWhatsApp.readBack) ?? ChromeWhatsApp.readThread()
                if let day, let end = Calendar.current.date(byAdding: .day, value: 1, to: day) {
                    // Bubbles in a run carry no stamp: they take the one above.
                    var last: Date?
                    thread = thread.map { m in last = m.at ?? last; return WAMessage(outgoing: m.outgoing, at: last, text: m.text, sender: m.sender) }
                        .filter { ($0.at ?? .distantPast) >= day && ($0.at ?? .distantPast) < end }
                } else {
                    thread = Array(thread.suffix(40))
                }
                guard !thread.isEmpty else { continue }
                parts.append("\(name), read just now (each line: when, who, what):\n" + thread.suffix(200).map {
                    "\($0.at.map { when.string(from: $0) + " " } ?? "")\($0.outgoing ? "You" : $0.sender.isEmpty ? name : $0.sender): \($0.text.prefix(500))"
                }.joined(separator: "\n"))
            }
            if let back, !names.contains(back) { _ = ChromeWhatsApp.clickChat(name: back) }
            return true
        }
        cblog("ChatSession: read \(parts.count) of \(names.count) WhatsApp chats the question named\(day.map { " (back to \($0))" } ?? "")")
        return parts.isEmpty ? nil : "### whatsapp chats you asked about\n" + parts.joined(separator: "\n\n")
    }
}
