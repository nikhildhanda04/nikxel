import AppKit
import EventKit
import WebKit

/// The Nikxel dashboard: every option the menu bar holds, in one window
/// (DashboardPage.swift), in the onboarding's look. Each control goes through
/// the same NikxelAppDelegate handler its menu item does, so the menu, the
/// running bot and this window never disagree; the few settings with no menu
/// item are written to NikxelSettings directly. The page only draws `state()`
/// and posts back what was changed.
final class DashboardWindowController: NSWindowController, NSWindowDelegate, WKScriptMessageHandler, WKNavigationDelegate, WKUIDelegate {
    private static var shared: DashboardWindowController?

    static func show() {
        if shared == nil { shared = DashboardWindowController() }
        shared?.present()
    }

    /// Shows the window on `section` (an automation's card opens Automations).
    static func show(section: String) {
        if shared == nil { shared = DashboardWindowController() }
        shared?.section = section
        shared?.showSection()
        shared?.present()
        shared?.web.evaluateJavaScript("nx.go(\(PageAssets.json([section]) ?? "[]")[0])")
    }

    /// Sends the open window fresh state (an update was found, say). No-op while it's closed.
    static func refresh() { shared?.push() }

    /// An invite link was opened: the window comes up and asks to join or decline (nx.invite), once the page is ready.
    static func openInvite(_ token: String) {
        if shared == nil { shared = DashboardWindowController() }
        shared?.pendingInvite = token
        shared?.present()
        NSApp.activate(ignoringOtherApps: true)
        shared?.deliverInvite()
    }

    private func deliverInvite() {
        guard pageLoaded, let token = pendingInvite, let json = PageAssets.json([token]) else { return }
        pendingInvite = nil
        web.evaluateJavaScript("nx.invite(\(json)[0])")
    }

    /// Every screen as Markdown (nx.selfMap), for the chat's self folder (SelfKnowledge). Loads the page hidden
    /// when the window isn't open (it then opens fast later). nil after 20 s or on a page error.
    static func describeSelf(_ done: @escaping (String?) -> Void) {
        if shared == nil { shared = DashboardWindowController() }
        guard let c = shared else { return done(nil) }
        let start = Date()
        func attempt() {
            guard c.pageLoaded else {
                if Date().timeIntervalSince(start) > 20 { return done(nil) }
                return DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { attempt() }
            }
            c.web.evaluateJavaScript("nx.selfMap()") { r, _ in
                // Loaded only for this: no refreshes (each reads the whole library) until it's opened.
                if c.window?.isVisible != true { c.idleHidden = true }
                done(r as? String)
            }
        }
        attempt()
    }

    /// Opens the template dialog on Recording & notes: the menu bar's Edit and New.
    static func editTemplate(creating: Bool = false) {
        show(section: "meetings")
        shared?.openTemplate(NikxelSettings.summaryTemplate, creating: creating)
        shared?.push()
    }

    /// A summary page the reader can show: an .html or .pdf under ~/Documents/nikxel.
    static func canRead(_ url: URL) -> Bool {
        ["html", "pdf"].contains(url.pathExtension.lowercased())
            && url.resolvingSymlinksInPath().path.hasPrefix(SummaryLibrary.root.resolvingSymlinksInPath().path + "/")
    }

    /// A What's new tour step inside a meeting summary: "tourMeeting" opens the latest meeting and parks
    /// the step here; that page's widget shows it (PageShare /coach), then /coach-done hands back.
    static var coach: (file: URL, step: [String: Any])?
    static func tourResume(skip: Bool) {
        DispatchQueue.main.async { shared?.web.evaluateJavaScript("nx.tourResume(\(skip))") }
    }

    /// Shows the window with `url` open in the reader.
    static func open(summary url: URL) {
        show()
        shared?.read(url)
    }

    private let web: WKWebView
    private let strip: DragStrip
    /// The summary open in the reader, over the main area; nil on the settings.
    /// Summaries open in tabs, like files in an editor; `active` is the one shown,
    /// nil while a section is. Each tab keeps its own page (scroll, edits, chat).
    private final class Tab { var file: URL; let view = SummaryViewer(); init(_ file: URL) { self.file = file } }
    private var tabs: [Tab] = []
    private var active: Tab?
    /// The sidebar's width: the page's 248px column, or 76 folded to icons.
    private var sideWidth: CGFloat { sideCollapsed ? 76 : 248 }
    private var sideCollapsed = UserDefaults.standard.bool(forKey: "nikxel.dashboardSideCollapsed")
    /// The text file open in the page's editor (personality, a contact list, a template).
    private var editing: (url: URL, title: String, help: String)?
    /// The summary template open in the page's template dialog. `templateRev`
    /// tells the page to reload its draft (opened, created, reset); `templateNew`
    /// opens it on the new-template form.
    private var template: String?
    private var templateRev = 0
    private var templateNew = false
    private var templateError = ""
    /// The ERP sign-in under Connections: the window is open and we're waiting,
    /// or why the last try didn't connect.
    private var erpWaiting = false
    private var erpProblem = ""
    /// The Chat section's conversation, the same engine as the avatar's chat.
    private var chat: ChatSession?
    /// Today's calendar, fetched at most every few minutes as the window comes forward.
    private var events: [[String: Any]] = []
    private var eventsFetched: Date?
    /// The tab bar the page draws above the open summary.
    /// (the page's 248px column).
    private static let barHeight: CGFloat = 52
    private var pageLoaded = false
    private var pendingInvite: String?
    /// Loaded hidden by describeSelf and not opened since: state isn't pushed to it.
    private var idleHidden = false
    private var section = "home"
    private var app: NikxelAppDelegate? { NSApp.delegate as? NikxelAppDelegate }

    /// The page's paper (#f6f4ee, or #151411 in dark), so nothing flashes before it paints.
    private static let paper = NSColor(name: nil) { a in
        a.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            ? NSColor(srgbRed: 0.082, green: 0.078, blue: 0.067, alpha: 1)
            : NSColor(srgbRed: 0.965, green: 0.957, blue: 0.933, alpha: 1)
    }

    private init() {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1120, height: 780),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered, defer: false
        )
        window.title = "Nikxel"
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.appearance = Self.appearance()
        window.backgroundColor = Self.paper
        window.minSize = NSSize(width: 900, height: 620)
        window.isReleasedWhenClosed = false
        window.setFrameAutosaveName("NikxelDashboard")

        let config = WKWebViewConfiguration()
        PageAssets.install(into: config.userContentController)
        web = EditableWebView(frame: .zero, configuration: config)
        strip = DragStrip(frame: NSRect(x: 0, y: 740, width: 1120, height: 40))
        super.init(window: window)
        window.delegate = self
        Automations.shared.onChange = { [weak self] in self?.push() }
        // A profile switch (here or from the menu bar): the page reads the Organization side again.
        NotificationCenter.default.addObserver(forName: Notification.Name("NikxelProfileChanged"), object: nil, queue: .main) { [weak self] _ in
            self?.app?.refreshERPMenu(); self?.push()
        }
        config.userContentController.add(self, name: "nx")
        web.navigationDelegate = self
        web.uiDelegate = self
        web.setValue(false, forKey: "drawsBackground")

        let content = NSView(frame: NSRect(x: 0, y: 0, width: 1120, height: 780))
        web.frame = content.bounds
        web.autoresizingMask = [.width, .height]
        content.addSubview(web)
        strip.autoresizingMask = [.width, .minYMargin]
        content.addSubview(strip)
        window.contentView = content
        window.center()
        web.loadHTMLString(DashboardPage.html, baseURL: nil)
    }

    required init?(coder: NSCoder) {
        fatalError("DashboardWindowController does not support NSCoding")
    }

    private func present() {
        idleHidden = false
        // Reopened: start the page over so it fades in again, on the same section.
        if pageLoaded, window?.isVisible == false {
            tabs.forEach { $0.view.removeFromSuperview() }
            tabs = []
            showSection()
            chat = nil
            pageLoaded = false
            web.loadHTMLString(DashboardPage.html, baseURL: nil)
        }
        window?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    /// Back from the browser (Google, Slack), a text editor or another app:
    /// the connections may have changed.
    func windowDidBecomeKey(_ notification: Notification) { push() }

    // MARK: - Page bridge

    /// The page's confirm() ("Delete this automation?") as a sheet.
    func webView(_ webView: WKWebView, runJavaScriptConfirmPanelWithMessage message: String,
                 initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping (Bool) -> Void) {
        let alert = NSAlert()
        alert.messageText = message
        alert.addButton(withTitle: "OK")
        alert.addButton(withTitle: "Cancel")
        guard let window else { return completionHandler(alert.runModal() == .alertFirstButtonReturn) }
        alert.beginSheetModal(for: window) { completionHandler($0 == .alertFirstButtonReturn) }
    }

    /// macOS ends a web view's page process under memory pressure or after sleep, and the window is left
    /// blank white until the page is loaded again.
    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        cblog("Dashboard: the page's process ended — reloading it")
        pageLoaded = false
        webView.loadHTMLString(DashboardPage.html, baseURL: nil)
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        pageLoaded = true
        if let json = PageAssets.json(PageAssets.spriteRows()) { web.evaluateJavaScript("nx.frames(\(json))") }
        push()
        deliverInvite()
    }

    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        guard let body = message.body as? [String: Any], let type = body["type"] as? String else { return }
        switch type {
        case "section":
            section = body["id"] as? String ?? "home"
        case "set":
            guard let key = body["key"] as? String else { return }
            set(key, body["value"])
            push()
        case "tourDone":
            NikxelSettings.dashboardTourDone = true
            // Someone new just had the whole tour: today's update isn't news to them.
            if NikxelSettings.whatsNewSeen == nil { WhatsNew.markSeen() }
            push()
        case "whatsNewSeen":
            WhatsNew.markSeen()
            push()
        case "chatStart":
            startChat()
        case "chat":
            let id = body["id"] as? Int ?? 0
            startChat()
            chat?.send(body["text"] as? String ?? "", files: body["files"] as? [String] ?? []) { [weak self] in self?.reply(id, $0); self?.push() }
        case "attachAdd":
            // A file dropped on the chat or an automation: read here, never uploaded.
            let id = body["id"] as? Int ?? 0, name = body["name"] as? String ?? "file"
            let data = (body["data"] as? String).flatMap { Data(base64Encoded: $0) } ?? Data()
            DispatchQueue.global(qos: .userInitiated).async {
                let r = Attachments.add(name: name, data: data)
                DispatchQueue.main.async { self.reply(id, r) }
            }
        case "attachPick":
            // The + button: files from a Finder sheet, each read like a dropped one.
            let id = body["id"] as? Int ?? 0
            let panel = NSOpenPanel()
            panel.allowsMultipleSelection = true
            panel.message = "Give Nikxel a document or image to read"
            guard let window else { return reply(id, []) }
            panel.beginSheetModal(for: window) { [weak self] r in
                let urls = r == .OK ? panel.urls : []
                DispatchQueue.global(qos: .userInitiated).async {
                    let out = urls.map(Attachments.add(url:))
                    DispatchQueue.main.async { self?.reply(id, out) }
                }
            }
        case "chatMic":
            let id = body["id"] as? Int ?? 0
            startChat()
            chat?.mic(meeting: app?.meetingCoordinator?.isRecording ?? false) { [weak self] in self?.reply(id, $0) }
        case "workApp":
            // Connections → Work apps: add one (and open its sign-in), sign in again, or remove it.
            switch body["op"] as? String ?? "" {
            case "add": if let a = WorkApps.add(name: body["name"] as? String ?? "", url: body["url"] as? String ?? "") { WorkApps.signIn(a) }
            case "signIn": if let a = WorkApps.all().first(where: { $0.id == body["id"] as? String }) { WorkApps.signIn(a) }
            case "remove": WorkApps.remove(body["id"] as? String ?? "")
            default: break
            }
            push()
        case "chatSeen":
            // Only while the window is on screen: a closed window's page still gets state pushes.
            if window?.isVisible == true && window?.isMiniaturized == false { ChatLog.markSeen(); push() }
        case "chatDoc":
            // A document card's button in the chat: PDF, Word, or show the file. "" when done, else what went wrong.
            let id = body["id"] as? Int ?? 0
            ChatFiles.open(body["text"] as? String ?? "", as: body["as"] as? String ?? "pdf") { [weak self] in self?.reply(id, $0 ?? "") }
        case "chatDay":
            // An earlier day's thread, to read back.
            reply(body["id"] as? Int ?? 0, ["msgs": ChatLog.load(body["text"] as? String ?? "")])
        case "chatTask":
            // Yes or No on a task an automation suggested in the chat; Yes files it in Tasks.
            if let day = body["day"] as? String, let m = body["m"] as? Int, let i = body["i"] as? Int,
               let t = ChatLog.answer(day: day, message: m, task: i, add: body["add"] as? Bool ?? false) {
                ChatTasks.add(contact: "Nikxel · " + t.from, text: t.text)
            }
            push()
        case "chatNew":
            chat?.stopMic()
            chat = nil
            startChat()
        case "addTask":
            // A task typed into the Tasks tab.
            if let text = (body["text"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty {
                ChatTasks.add(contact: "Nikxel · You", text: String(text.prefix(200)))
            }
            push()
        case "task":
            // A meeting's action item, ticked in the Tasks list or a person's page.
            if let path = body["md"] as? String, path.hasPrefix("chat:") { ChatTasks.setDone(String(path.dropFirst(5)), done: body["done"] as? Bool ?? false) }
            else if let path = body["md"] as? String, let n = body["n"] as? Int { tickItem(URL(fileURLWithPath: path), n: n, done: body["done"] as? Bool ?? false) }
            push()
        case "dayTask":
            if let path = body["id"] as? String, let i = body["i"] as? Int { _ = DayPage.tick(URL(fileURLWithPath: path), index: i, done: true) }
            push()
        case "search":
            let q = body["q"] as? String ?? ""
            let files = SummaryLibrary.scan().map { (id: $0.file.path, md: $0.file.deletingPathExtension().appendingPathExtension("md")) }
            DispatchQueue.global(qos: .userInitiated).async { [weak self] in
                let found = DashboardData.search(q, in: files)
                DispatchQueue.main.async {
                    guard let qs = PageAssets.json([q]), let json = PageAssets.json(found) else { return }
                    self?.web.evaluateJavaScript("nx.found(\(qs)[0], \(json))")
                }
            }
        case "neverReply":
            if let name = body["name"] as? String, !name.isEmpty, !WAContactLists.contains(.neverReply, contact: name) {
                let url = WAContactLists.seedIfMissing(.neverReply)
                let text = (try? String(contentsOf: url, encoding: .utf8)) ?? ""
                try? (text + (text.hasSuffix("\n") || text.isEmpty ? "" : "\n") + name + "\n").write(to: url, atomically: true, encoding: .utf8)
            }
            push()
        case "openURL":
            if let u = (body["url"] as? String).flatMap(URL.init(string:)), u.scheme == "https" { NSWorkspace.shared.open(u) }
        case "openChat":
            guard let name = body["name"] as? String else { return }
            app?.openWhatsAppWindow()
            DispatchQueue.global(qos: .userInitiated).async { _ = ChromeWhatsApp.openChatBySearch(name) }
        case "autoSave":
            guard let d = body["a"] as? [String: Any] else { return }
            let a = Automation(id: d["id"] as? String ?? "", name: d["name"] as? String ?? "", trigger: d["trigger"] as? String ?? "",
                               time: d["time"] as? String ?? "09:00", days: d["days"] as? String ?? "daily",
                               instruction: d["instruction"] as? String ?? "", date: d["date"] as? String,
                               files: (d["files"] as? [String])?.filter { Attachments.name($0) != nil })
            guard var clean = Automation.clean(a) else { return }
            var list = Automation.load()
            if let i = list.firstIndex(where: { $0.id == clean.id }) {
                // A one-time one moved to another day or time runs again.
                let moved = clean.date != nil && (clean.date != list[i].date || clean.time != list[i].time)
                clean.enabled = moved || list[i].enabled; clean.lastRun = moved ? "" : list[i].lastRun; list[i] = clean
            }
            else { list.append(clean) }
            Automation.save(list)
            push()
        case "autoToggle":
            var list = Automation.load()
            if let i = list.firstIndex(where: { $0.id == body["id"] as? String }) { list[i].enabled = body["on"] as? Bool ?? true; Automation.save(list) }
            push()
        case "autoDelete":
            Automation.save(Automation.load().filter { $0.id != body["id"] as? String })
            push()
        case "org":
            let id = body["id"] as? Int ?? 0, method = body["method"] as? String ?? "GET", path = body["path"] as? String ?? "", payload = body["body"]
            DispatchQueue.global(qos: .userInitiated).async {
                let r = CloudSync.orgRequest(method: method, path: path, body: payload)
                DispatchQueue.main.async { self.reply(id, ["status": r.status, "data": r.data ?? NSNull()]) }
            }
        case "inviteInfo":
            // What an invite is for (org and role), for the join-or-decline dialog. nil: used, taken back or offline.
            let id = body["id"] as? Int ?? 0, token = body["text"] as? String ?? ""
            DispatchQueue.global(qos: .userInitiated).async {
                let info = CloudSync.httpGet("/api/invites/" + token, nil).flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
                DispatchQueue.main.async { self.reply(id, info ?? NSNull()) }
            }
        case "orgSignIn", "orgSwitch":
            // The Organization page's Sign in with Google, join and start: through the same path as the join sheet.
            // A signed-out workspace signs in again to its own org.
            let id = body["id"] as? Int ?? 0
            var req = ["org": body["org"], "org_name": body["orgName"], "invite": body["invite"]].compactMapValues { ($0 as? String).flatMap { $0.isEmpty ? nil : $0 } }
            if req.isEmpty, let a = Profiles.active, a.signedOut != nil, let o = a.orgId { req["org"] = o }
            CloudSync.addOrgProfile(extra: req, identity: GoogleAuth.identity) { [weak self] error in
                cblog("Dashboard: organization sign-in \(error == nil ? "done" : "failed")")
                self?.reply(id, ["error": (error as Any?) ?? NSNull()]); self?.push()
            }
        case "orgMoved":
            // Left an org while in others. With other workspaces, this one just goes; as the only one, the server
            // moved its token to another org, which is read again.
            if let pid = Profiles.active?.id {
                DispatchQueue.global(qos: .userInitiated).async {
                    if Profiles.all().count > 1 { if let g = CloudSync.removeWorkspace(pid) { GoogleAuth.evict(g) } } else { CloudSync.orgMoved(pid) }
                    DispatchQueue.main.async { self.push() }
                }
            }
        case "workspace":
            workspaceOp(body)
        case "tourMeeting":
            // A tour step that lives inside a meeting summary: the newest one opens, and its page shows the step.
            guard let m = SummaryLibrary.scan().first(where: { $0.kind == "meetings" && $0.file.pathExtension == "html" }) else { return Self.tourResume(skip: false) }
            Self.coach = (m.file, body)
            read(m.file)
            // A page that never asks for it (an old one without the widget) doesn't leave the tour stuck.
            DispatchQueue.main.asyncAfter(deadline: .now() + 8) {
                if Self.coach?.file == m.file { Self.coach = nil; Self.tourResume(skip: false) }
            }
        case "erpMyProjects":
            let id = body["id"] as? Int ?? 0
            DispatchQueue.global(qos: .userInitiated).async {
                let names = ERP.myProjectNames()
                DispatchQueue.main.async { self.reply(id, names.map { ["names": $0] } ?? ["error": "Couldn’t read your ERP. Connect it under Connections, then try again."]) }
            }
        case "orgDisconnect":
            // Removed from this computer, or left: the workspace goes (the server forgets this computer). The only
            // one becomes "Just me" instead, keeping its email and ERP.
            guard let pid = Profiles.active?.id else { return }
            DispatchQueue.global(qos: .userInitiated).async {
                if Profiles.all().count > 1 { if let g = CloudSync.removeWorkspace(pid) { GoogleAuth.evict(g) } }
                else { if let tok = CloudSync.token(for: pid) { _ = CloudSync.httpSend("/api/device/logout", [:], tok) }; CloudSync.unpair() }
                cblog("Dashboard: workspace removed from this computer")
                DispatchQueue.main.async { self.push() }
            }
        case "copyText":
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(body["text"] as? String ?? "", forType: .string)
        case "learnDecide":
            if let key = body["key"] as? String {
                let yes = body["yes"] as? Bool ?? false
                DispatchQueue.global(qos: .userInitiated).async { Learning.decide(key, yes: yes); DispatchQueue.main.async { self.push() } }
            }
        case "autoRun":
            // "Run on…": a meeting (or day, week) the user picked, which it then does even if it would have skipped it.
            let picked = (body["file"] as? String).map { URL(fileURLWithPath: $0).standardizedFileURL }
                .flatMap { $0.path.hasPrefix(SummaryLibrary.root.path + "/") ? $0 : nil }
            if let a = Automation.load().first(where: { $0.id == body["id"] as? String }) { Automations.shared.runNow(a, on: picked) }
        case "autoMake":
            let id = body["id"] as? Int ?? 0
            Automations.shared.make(body["text"] as? String ?? "") { [weak self] a in
                self?.reply(id, a.map { $0.dict } ?? ["error": "I couldn't turn that into an automation. Try saying when it should run and what I should do."])
            }
        case "autoSuggest":
            let id = body["id"] as? Int ?? 0
            Automations.shared.suggest { [weak self] list in
                self?.reply(id, list.map { $0.0.dict.merging(["why": $0.why]) { a, _ in a } })
            }
        case "saveFile":
            if let edit = editing, let text = body["text"] as? String {
                try? text.write(to: edit.url, atomically: true, encoding: .utf8)
            }
            editing = nil
            push()
        case "closeFile":
            editing = nil
            push()
        case "erp":
            erpOp(body["op"] as? String ?? "", url: body["url"] as? String ?? "")
            push()
        case "template":
            templateOp(body["op"] as? String ?? "", slug: body["slug"] as? String ?? "", body)
            push()
        case "tab":
            if let id = body["id"] as? String, let t = tabs.first(where: { $0.file.path == id }) { activate(t) }
        case "closeTab":
            if let id = body["id"] as? String { closeTab(id) }
            push()
        case "side":
            sideCollapsed = body["collapsed"] as? Bool ?? false
            UserDefaults.standard.set(sideCollapsed, forKey: "nikxel.dashboardSideCollapsed")
            layout(animated: true)
        case "open":
            if let id = body["id"] as? String { open(URL(fileURLWithPath: id)) }
        case "step":
            if let id = body["id"] as? String { step(to: URL(fileURLWithPath: id)) }
        case "action":
            guard let name = body["name"] as? String else { return }
            run(name)
            // Most actions open something or change a connection; give it a
            // moment, then show where things stand.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { [weak self] in self?.push() }
        default:
            break
        }
    }

    // MARK: - Tasks, people, today

    /// The .md beside the page, and the page's box with it.
    private func tickItem(_ md: URL, n: Int, done: Bool) { DashboardData.tickMeetingTask(md, n: n, done: done) }

    /// Today: the calendar (refetched now and then), the latest day page's open tasks.
    private func today(_ library: [SummaryLibrary.Entry]) -> [String: Any] {
        if (GoogleAuth.active?.isAuthorized ?? false), eventsFetched.map({ Date().timeIntervalSince($0) > 300 }) ?? true {
            eventsFetched = Date()
            fetchEvents()
        }
        var out: [String: Any] = ["events": events, "google": (GoogleAuth.active?.isAuthorized ?? false)]
        if let day = library.first(where: { $0.kind == "daily" && $0.file.pathExtension == "html" }),
           let md = try? String(contentsOf: day.file.deletingPathExtension().appendingPathExtension("md"), encoding: .utf8) {
            out["dayId"] = day.file.path
            out["dayDate"] = day.date
            out["openTasks"] = DayPage.openTasks(in: md).map { ["i": $0.i, "text": $0.text] }
        }
        return out
    }

    private func fetchEvents() {
        GoogleAuth.withActiveToken { [weak self] token in
            guard let token else { return }
            let iso = ISO8601DateFormatter(), now = Date()
            let end = Calendar.current.date(bySettingHour: 23, minute: 59, second: 59, of: now) ?? now
            var c = URLComponents(string: "https://www.googleapis.com/calendar/v3/calendars/primary/events")!
            c.queryItems = [URLQueryItem(name: "timeMin", value: iso.string(from: now.addingTimeInterval(-1800))),
                            URLQueryItem(name: "timeMax", value: iso.string(from: end)),
                            URLQueryItem(name: "singleEvents", value: "true"), URLQueryItem(name: "orderBy", value: "startTime"),
                            URLQueryItem(name: "maxResults", value: "12")]
            var req = URLRequest(url: c.url!)
            req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
            URLSession.shared.dataTask(with: req) { data, _, _ in
                guard let data, let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
                      let items = obj["items"] as? [[String: Any]] else { return }
                let events = items.compactMap { item -> [String: Any]? in
                    guard let s = (item["start"] as? [String: Any])?["dateTime"] as? String,
                          let start = GoogleCalendarWatcher.parseGCalDate(s) else { return nil }   // all-day events aren't meetings
                    let end = ((item["end"] as? [String: Any])?["dateTime"] as? String).flatMap(GoogleCalendarWatcher.parseGCalDate) ?? start
                    return ["title": item["summary"] as? String ?? "Meeting", "start": start.timeIntervalSince1970,
                            "end": end.timeIntervalSince1970, "link": item["hangoutLink"] as? String ?? ""]
                }
                DispatchQueue.main.async { self?.events = events; self?.push() }
            }.resume()
        }
    }

    /// Cost and calls per day for the last 14 days, oldest first.
    private static func usageDays() -> [[String: Any]] {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd"
        return (0..<14).reversed().compactMap { back -> [String: Any]? in
            guard let d = Calendar.current.date(byAdding: .day, value: -back, to: Date()) else { return nil }
            let t = UsageLog.totals(for: d).values
            return ["day": f.string(from: d), "cost": t.reduce(0) { $0 + $1.cost }, "calls": t.reduce(0) { $0 + $1.calls }]
        }
    }

    // MARK: - Chat

    private func startChat() {
        guard chat == nil, let agent = app?.meetingCoordinator?.momGen else { return }
        let session = ChatSession(agent: agent)
        chat = session
        // What it can see takes the start-up reads (WhatsApp, mail, the team feed).
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let sources = session.sources()
            DispatchQueue.main.async {
                guard let self, self.chat === session, let json = PageAssets.json(sources) else { return }
                self.web.evaluateJavaScript("nx.sources(\(json))")
            }
        }
    }

    private func reply(_ id: Int, _ value: Any) {
        guard let json = PageAssets.json([value]) else { return }
        web.evaluateJavaScript("nx.reply(\(id), \(json)[0])")
    }

    // MARK: - Reader

    /// A library row: pages and PDFs in the reader, .md and .docx in their own app.
    private func open(_ url: URL) {
        if Self.canRead(url) { read(url) } else { NSWorkspace.shared.open(url) }
    }

    /// A page was renamed (PageShare /name). WebKit won't follow the page's own
    /// location.replace to the new file, so its tab stayed on the old, now missing
    /// one, and every edit after "reloaded" the old page. Move the tab here instead.
    static func renamed(_ old: URL, to new: URL) {
        DispatchQueue.main.async {
            guard let self = shared else { return }
            for tab in self.tabs where tab.file.resolvingSymlinksInPath().path == old.resolvingSymlinksInPath().path {
                tab.file = new
                tab.view.show(new)
            }
            self.push()
        }
    }

    private func read(_ url: URL) {
        if let open = tabs.first(where: { $0.file == url }) { return activate(open) }
        let tab = Tab(url)
        tab.view.autoresizingMask = [.width, .height]
        tab.view.onTitle = { [weak self] _ in self?.push() }
        tab.view.onOpen = { [weak self, weak tab] url in tab?.file = url; self?.push() }   // renamed, or the client view
        tab.view.show(url)
        tabs.append(tab)
        activate(tab)
    }

    /// Prev / next in the reader: the open tab moves to the neighbour instead of opening another.
    private func step(to url: URL) {
        if let open = tabs.first(where: { $0.file == url }) { return activate(open) }
        guard let tab = active, Self.canRead(url) else { return open(url) }
        tab.file = url
        tab.view.show(url)
        push()
    }

    private func activate(_ tab: Tab) {
        guard let content = window?.contentView else { return }
        active = tab
        for t in tabs where t !== tab { t.view.removeFromSuperview() }
        if tab.view.superview == nil { content.addSubview(tab.view, positioned: .below, relativeTo: strip) }
        layout()
        push()
    }

    /// Back to the section; the tabs stay open.
    private func showSection() {
        active?.view.removeFromSuperview()
        active = nil
        layout()
    }

    private func closeTab(_ path: String) {
        guard let i = tabs.firstIndex(where: { $0.file.path == path }) else { return }
        let tab = tabs.remove(at: i)
        tab.view.removeFromSuperview()
        if tab === active {
            if tabs.isEmpty { showSection() } else { activate(tabs[min(i, tabs.count - 1)]) }
        }
        layout()
    }

    /// The open summary fills the main column under the tab bar. The tab bar's
    /// buttons sit under the drag strip, so then only the sidebar's top drags.
    private func layout(animated: Bool = false) {
        guard let content = window?.contentView else { return }
        let b = content.bounds
        let frame = NSRect(x: sideWidth, y: 0, width: b.width - sideWidth, height: b.height - Self.barHeight)
        if let v = active?.view {
            if animated {
                NSAnimationContext.runAnimationGroup { c in c.duration = 0.35; c.timingFunction = CAMediaTimingFunction(controlPoints: 0.16, 1, 0.3, 1); v.animator().frame = frame }
            } else { v.frame = frame }
        }
        strip.frame = NSRect(x: 0, y: b.height - 40, width: active == nil && tabs.isEmpty ? b.width : sideWidth, height: 40)
        strip.autoresizingMask = active == nil && tabs.isEmpty ? [.width, .minYMargin] : [.minYMargin]
    }

    private func push() {
        guard pageLoaded, !idleHidden, let json = PageAssets.json(state()) else { return }
        web.evaluateJavaScript("nx.state(\(json))")
    }

    private func state() -> [String: Any] {
        let reminders = EKEventStore.authorizationStatus(for: .reminder)
        let today = UsageLog.totals(for: Date())
        var all = UsageLog.Totals()
        for t in today.values { all.calls += t.calls; all.tokens += t.tokens; all.cost += t.cost }
        let (avg, days) = UsageLog.dailyAverage()
        let library = SummaryLibrary.scan()
        let (tasks, people) = DashboardData.tasksAndPeople(library, me: [NikxelSettings.userName, NikxelSettings.waOwnName])
        let waLogs = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/Nikxel/whatsapp")
        return [
            "section": section,
            "library": library.map(\.dict),
            "tabs": tabs.map { t -> [String: Any] in
                let e = library.first { $0.file == t.file }
                return ["id": t.file.path, "title": e?.title ?? t.view.title.flatMap { $0.isEmpty ? nil : $0 } ?? t.file.deletingPathExtension().lastPathComponent,
                        "date": e?.date ?? "", "kind": e?.kind ?? ""]
            },
            "active": active?.file.path ?? NSNull(),
            "sideCollapsed": sideCollapsed,
            "recording": app?.meetingCoordinator?.isRecording ?? false,
            "micMuted": app?.meetingCoordinator?.recorder.isMicMuted ?? false,
            "visible": app?.window?.isVisible ?? false,
            "templateShipped": SummaryTemplates.isShipped(NikxelSettings.summaryTemplate),
            "openInApp": NikxelSettings.openSummariesInApp,
            "appearance": NikxelSettings.appearance,
            "tour": !NikxelSettings.dashboardTourDone,
            "whatsNew": WhatsNew.dicts(WhatsNew.releases),
            "whatsNewUnseen": WhatsNew.pending,
            "update": app?.availableUpdate.map { ["count": $0.behind, "canUpdate": $0.canAutoUpdate] as [String: Any] } ?? NSNull(),
            "tasks": tasks + ChatTasks.dicts(),
            "people": people,
            "today": self.today(library),
            "recordingSince": app?.meetingCoordinator?.recorder.startedAt?.timeIntervalSince1970 ?? 0,
            "captureLabel": CaptureMode.current == .notes ? "Notes" : "Meeting",
            "botReplies": DashboardData.botReplies(on: Date(), in: waLogs),
            "neverReply": WAContactLists.names(.neverReply),
            "usageDays": Self.usageDays(),
            // Each automation's files with their names, for its chips.
            "automations": Automation.load().map { a -> [String: Any] in
                var d = a.dict
                d["files"] = (a.files ?? []).compactMap { id in Attachments.name(id).map { ["id": id, "name": $0] } }
                return d
            },
            "automationRuns": Automations.shared.runs,
            // Today's chat thread (what automations posted and what was asked), and the days there is one for.
            "chatDay": ChatLog.day(), "chatToday": ChatLog.load(ChatLog.day()), "chatDays": ChatLog.days(),
            "chatUnread": ChatLog.unread(ChatLog.load(ChatLog.day()), seen: ChatLog.seen),
            "workApps": WorkApps.all().map { ["id": $0.id, "name": $0.name, "url": $0.url] },
            "automationRunning": Automations.shared.running ?? "",
            "nikxelSuggested": Learning.history(),
            "ideas": Automation.ideas.map(\.dict),
            "editor": editing.map { e -> [String: Any] in
                ["title": e.title, "help": e.help, "text": (try? String(contentsOf: e.url, encoding: .utf8)) ?? ""]
            } ?? NSNull(),
            "erp": ["connected": ERP.activeHost != nil && ERP.isConnected, "waiting": erpWaiting, "problem": erpProblem,
                    "url": ERP.activeHost == nil ? "" : ERP.isConnected ? ERP.base : (NikxelSettings.erpURL ?? "")],
            "profiles": DashboardData.profiles(active: Profiles.active?.id,
                profiles: Profiles.all().map { ($0.id, $0.name, $0.google, $0.erp, $0.orgName, $0.orgId, $0.signedOut) },
                accounts: GoogleAuth.all.map(\.email).sorted(), erps: ERP.hosts),
            "templateEditor": template.map { slug -> [String: Any] in
                ["slug": slug, "name": SummaryTemplates.displayName(for: slug), "shipped": SummaryTemplates.isShipped(slug),
                 "text": (try? String(contentsOf: SummaryTemplates.url(for: slug), encoding: .utf8)) ?? "",
                 "rev": templateRev, "creating": templateNew, "error": templateError]
            } ?? NSNull(),
            "hour": Calendar.current.component(.hour, from: Date()),
            "name": NikxelSettings.hasUserName ? NikxelSettings.userName : (NikxelSettings.accountFirstName ?? ""),
            "waOwnName": NikxelSettings.waOwnName,
            "userContext": NikxelSettings.userContext,
            "language": NikxelSettings.language,
            "transcriptionLanguage": NikxelSettings.transcriptionLanguage,
            "avatarSize": NikxelSettings.avatarSize,
            "agent": NikxelSettings.connectedAgent.rawValue,
            "agents": CodingAgent.allCases.map { ["id": $0.rawValue, "name": $0.displayName] },
            "captureMode": CaptureMode.current.rawValue,
            "noteFormat": NikxelSettings.noteFormat.rawValue,
            "noteFormats": NoteExporter.Format.allCases.map { ["id": $0.rawValue, "name": $0.displayName] },
            "autoRecordCalls": NikxelSettings.autoRecordCalls,
            "forceMeeting": app?.meetingDetector?.manualOverride ?? false,
            "summaryMinutes": NikxelSettings.summaryMinutes,
            "summaryTemplate": NikxelSettings.summaryTemplate,
            "templates": SummaryTemplates.available().map { ["id": $0.slug, "name": $0.name] },
            "googleSyncEnabled": NikxelSettings.googleSyncEnabled,
            "botEnabled": ChatbotEngine.shared.isEnabled,
            "waBotMode": NikxelSettings.waBotMode.rawValue,
            "waModes": WABotMode.allCases.map { ["id": $0.rawValue, "name": $0.displayName] },
            "waUnattendedMinutes": NikxelSettings.waUnattendedMinutes,
            "waGroupReplies": NikxelSettings.waGroupReplies,
            "waDraftOnly": NikxelSettings.waDraftOnly,
            "waQuietHours": NikxelSettings.waQuietHours,
            "waQuietFrom": NikxelSettings.waQuietFrom,
            "waQuietTo": NikxelSettings.waQuietTo,
            "waWorkContext": NikxelSettings.waWorkContext,
            "waChatTasks": NikxelSettings.waChatTasks,
            "botMemoryDays": NikxelSettings.botMemoryDays,
            "projectsRoot": (NikxelSettings.projectsRoot as NSString).abbreviatingWithTildeInPath,
            "status": [
                "whatsapp": NikxelSettings.whatsappConnected,
                "google": (GoogleAuth.active?.isAuthorized ?? false),
                "slack": Slack.isConnected,
                "reminders": reminders == .fullAccess,
                "dashboard": CloudSync.token != nil,
                "erp": ERP.isConnected,
            ],
            "usageToday": UsageLog.line(all),
            "usageAverage": days == 0 ? "" : UsageLog.line(avg),
        ]
    }

    // MARK: - Changes

    /// A stand-in menu item, for the handlers that read their choice from one.
    private func item(_ value: Any) -> NSMenuItem {
        let item = NSMenuItem()
        item.representedObject = value
        return item
    }

    private func set(_ key: String, _ value: Any?) {
        let on = value as? Bool ?? false
        let text = (value as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let number = (value as? NSNumber)?.intValue ?? Int(text) ?? 0
        // Toggles go through the menu's own handler, so its side effects
        // (the bot's poller, the menu titles) happen exactly as from the menu.
        func flip(_ current: Bool, _ handler: () -> Void) { if on != current { handler() } }
        switch key {
        case "botEnabled": flip(ChatbotEngine.shared.isEnabled) { app?.toggleBotEnabled() }
        case "waGroupReplies": flip(NikxelSettings.waGroupReplies) { app?.toggleWAGroups() }
        case "waDraftOnly": flip(NikxelSettings.waDraftOnly) { app?.toggleWADraftOnly() }
        case "waQuietHours": flip(NikxelSettings.waQuietHours) { app?.toggleWAQuietHours() }
        case "waWorkContext": flip(NikxelSettings.waWorkContext) { app?.toggleWAWorkContext() }
        case "waChatTasks": flip(NikxelSettings.waChatTasks) { app?.toggleWAChatTasks() }
        case "googleSyncEnabled": flip(NikxelSettings.googleSyncEnabled) { app?.toggleGoogleSync() }
        case "forceMeeting": flip(app?.meetingDetector?.manualOverride ?? false) { app?.toggleForceMeeting() }
        case "autoRecordCalls": NikxelSettings.autoRecordCalls = on
        case "openInApp": NikxelSettings.openSummariesInApp = on
        case "appearance": NikxelSettings.appearance = text; window?.appearance = Self.appearance()
        case "waBotMode": app?.setWABotMode(item(text))
        case "captureMode": text == CaptureMode.notes.rawValue ? app?.setModeNotes() : app?.setModeMeeting()
        case "noteFormat": app?.setNoteFormat(item(text))
        case "avatarSize": app?.setAvatarSize(item((value as? NSNumber)?.doubleValue ?? Double(text) ?? 1))
        case "summaryTemplate": app?.selectTemplate(item(text))
        case "agent": if let agent = CodingAgent(rawValue: text) { NikxelSettings.connectedAgent = agent }
        case "language": NikxelSettings.language = text.isEmpty ? "auto" : text
        case "transcriptionLanguage": NikxelSettings.transcriptionLanguage = text
        case "summaryMinutes": NikxelSettings.summaryMinutes = number
        case "botMemoryDays": NikxelSettings.botMemoryDays = number
        case "waUnattendedMinutes": NikxelSettings.waUnattendedMinutes = max(1, min(120, number)); app?.refreshWAMenu()
        case "waQuietFrom": NikxelSettings.waQuietFrom = number; app?.refreshWAMenu()
        case "waQuietTo": NikxelSettings.waQuietTo = number; app?.refreshWAMenu()
        case "userName":
            if !text.isEmpty { NikxelSettings.userName = text; DispatchQueue.global(qos: .utility).async { CloudSync.pushName(text) } }
        case "waOwnName": NikxelSettings.waOwnName = text
        case "userContext": NikxelSettings.userContext = text
        default: break
        }
    }

    private func run(_ name: String) {
        guard let app = app else { return }
        switch name {
        case "summarizeNow": app.summarizeNow()
        case "summarizeWeek": app.summarizeWeekNow()
        case "openNotes": app.openNotes()
        case "openMeetings": app.openMeetings()
        case "openDaily": app.openDaily()
        case "openUsage": app.openUsageFolder()
        case "regenerate": app.regenerateUnfinished()
        case "editTemplate", "resetTemplate", "deleteTemplate": openTemplate(NikxelSettings.summaryTemplate); push()
        case "aboutMeVoice": app.openAboutMe()
        case "openWhatsApp": app.openWhatsAppWindow()
        case "editPersonality":
            edit(app.botPersonalityURL(), "How I sound on WhatsApp", "The voice and rules I reply with. Write it the way you’d brief an assistant.")
        case "editTrusted":
            edit(WAContactLists.seedIfMissing(.trusted), "Trusted contacts", "One name per line, as it shows in WhatsApp. I can say more to these people. Lines starting with # are ignored.")
        case "editNeverReply":
            edit(WAContactLists.seedIfMissing(.neverReply), "Never reply to", "One name per line, as it shows in WhatsApp. I always leave these chats to you. Lines starting with # are ignored.")
        case "whatsappConnection": app.toggleWhatsAppConnection()
        case "connectGoogle": app.connectGoogleCalendar()
        case "connectSlack": app.connectSlack()
        case "connectReminders": app.connectAppleReminders()
        case "connectDashboard": app.connectDashboard()
        case "connectERP": app.connectERP()
        case "editSettings": app.editSettings()
        case "copyLogs": app.copyLogs()
        case "checkUpdates": app.checkForUpdates()
        case "installUpdate": app.installAvailableUpdate()
        case "setupWizard": app.openOnboarding()
        case "chooseProjects": chooseProjectsFolder()
        case "toggleRecording": app.toggleRecording()
        case "toggleMicMute": app.toggleMicMute()
        case "toggleVisibility": app.toggleVisibility()
        case "quit": app.quitApp()
        case "newTemplate": openTemplate(NikxelSettings.summaryTemplate, creating: true); push()
        case "openTemplates": app.openTemplatesFolder()
        case "closeSummary": showSection(); push()
        case "replayTour": CoachTour.replay()
        case "openInBrowser": if let url = active?.file { NSWorkspace.shared.open(url) }
        case "revealSummary": if let url = active?.file { NSWorkspace.shared.activateFileViewerSelecting([url]) }
        case "deleteSummary":
            // To the Trash, every file of it, so it can be put back from there.
            guard let url = active?.file else { break }
            let dir = url.deletingLastPathComponent()
            for name in SummaryLibrary.parts(of: url, among: (try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []) {
                try? FileManager.default.trashItem(at: dir.appendingPathComponent(name), resultingItemURL: nil)
            }
            closeTab(url.path); push()
        default: break
        }
    }

    /// The profile switcher, Add profile and Connections: switch, add, remove, give a profile a Google
    /// account, add or disconnect a Google account, disconnect an ERP. Changes that move the active
    /// profile post NikxelProfileChanged, which pushes fresh state.
    /// The workspace switcher, Connections and the join sheet. `id` is the request id; `pid` a workspace.
    private func workspaceOp(_ body: [String: Any]) {
        let id = body["id"] as? Int ?? 0, pid = body["pid"] as? String ?? "", email = (body["email"] as? String).flatMap { $0.isEmpty ? nil : $0 }
        switch body["op"] as? String ?? "" {
        case "switch": Profiles.setActive(pid)
        case "orgs":
            // The orgs `email` is in, before choosing one; `have`: already a workspace here.
            guard let email else { return reply(id, ["error": "Pick an email first."]) }
            GoogleAuth.account(email).identityToken { [weak self] idToken in
                guard let idToken else { self?.reply(id, ["error": "Google sign-in didn’t finish. Try again."]); return }
                DispatchQueue.global(qos: .userInitiated).async {
                    let r = CloudSync.orgs(idToken: idToken)
                    let have = Set(Profiles.all().compactMap { $0.signedOut == nil ? $0.orgId : nil })
                    let orgs = (r?.orgs ?? []).map { o in o.merging(["have": have.contains(o["id"] as? String ?? "")]) { a, _ in a } }
                    DispatchQueue.main.async { self?.reply(id, r == nil ? ["error": "Couldn’t reach your organization’s server. Check your internet, then try again."] : ["orgs": orgs]) }
                }
            }
        case "add":
            // Join or open: {org}, {orgName} (create) or {invite}, as `email`.
            let req = ["org": body["org"], "org_name": body["orgName"], "invite": body["invite"]].compactMapValues { ($0 as? String).flatMap { $0.isEmpty ? nil : $0 } }
            CloudSync.addOrgProfile(extra: req, email: email, identity: GoogleAuth.identity) { [weak self] error in
                cblog("Dashboard: workspace \(error == nil ? "added" : "not added")")
                self?.reply(id, ["error": (error as Any?) ?? NSNull()]); self?.push()
            }
        case "remove":
            guard Profiles.all().count > 1 else { return }
            DispatchQueue.global(qos: .userInitiated).async {
                if let g = CloudSync.removeWorkspace(pid) { GoogleAuth.evict(g) }
                DispatchQueue.main.async { self.push() }
            }
        case "setEmail":
            if let email { Profiles.setGoogle(email, for: pid); push() }
        case "googleAdd":
            // A new email for the list; the join sheet then picks a workspace for it.
            GoogleAuth.add(for: nil) { [weak self] email in
                self?.reply(id, ["email": (email as Any?) ?? NSNull()])
                self?.push()
            }
        case "googleRemove":
            if let email { Profiles.unlinkGoogle(email); GoogleAuth.evict(email); push() }
        case "erpRemove":
            if let host = body["host"] as? String { ERP.with(host: host) { ERP.disconnect() }; app?.refreshERPMenu(); push() }
        case "decline":
            if let t = body["token"] as? String { DispatchQueue.global(qos: .utility).async { CloudSync.declineInvite(t) } }
        default: break
        }
    }

    /// Connections → ERP: the address is typed in the page, the sign-in window
    /// opens on it, and the page shows waiting, connected, or what went wrong.
    private func erpOp(_ op: String, url: String) {
        switch op {
        case "connect":
            guard !erpWaiting else { return }
            guard let address = ERP.address(url) else {
                erpProblem = "That doesn’t look like a web address. Try something like erp.yourcompany.com."
                return
            }
            NikxelSettings.erpURL = address.absoluteString
            erpProblem = ""
            erpWaiting = true
            app?.signInERP(host: address.host?.lowercased() ?? ERP.host) { [weak self] ok in
                guard let self = self else { return }
                self.erpWaiting = false
                self.erpProblem = ok ? "" : ERP.signInProblem
                self.push()
            }
        case "cancel":
            let h = ERP.address(url)?.host?.lowercased() ?? ERP.host
            DispatchQueue.global(qos: .userInitiated).async { ERP.with(host: h) { ERP.quit() } }   // the sign-in sees its window gone and reports
        case "disconnect":
            ERP.disconnect()
            erpProblem = ""
            app?.refreshERPMenu()
        default: break
        }
    }

    private func openTemplate(_ slug: String, creating: Bool = false) {
        SummaryTemplates.seedIfMissing()
        template = slug
        templateNew = creating
        templateError = ""
        templateRev += 1
    }

    /// The template dialog's requests: everything happens in the page, nothing opens a file.
    private func templateOp(_ op: String, slug: String, _ body: [String: Any]) {
        let use = {
            NikxelSettings.summaryTemplate = slug
            self.app?.rebuildTemplateMenu()
        }
        templateError = ""
        switch op {
        case "open": openTemplate(slug)
        case "save":
            if let text = body["text"] as? String, SummaryTemplates.exists(slug) {
                try? text.write(to: SummaryTemplates.url(for: slug), atomically: true, encoding: .utf8)
            }
            if body["use"] as? Bool == true { use() }
            template = nil
        case "use": use()
        case "new":
            let name = (body["name"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let copy = (body["copy"] as? String).flatMap { $0.isEmpty ? nil : $0 }
            if let made = SummaryTemplates.create(named: name, copying: copy) {
                NikxelSettings.summaryTemplate = made
                app?.rebuildTemplateMenu()
                openTemplate(made)
            } else {
                templateError = SummaryTemplates.slugify(name).isEmpty
                    ? "Give it a name with at least one letter or number in it."
                    : "There’s already a template called that. Pick another name, or edit that one."
            }
        case "reset": SummaryTemplates.reset(slug); openTemplate(slug)
        case "delete":
            SummaryTemplates.delete(slug)
            app?.rebuildTemplateMenu()
            openTemplate(NikxelSettings.summaryTemplate)
        default: template = nil
        }
    }

    private func edit(_ url: URL, _ title: String, _ help: String) {
        editing = (url, title, help)
        push()
    }

    /// What You → Appearance asks for; nil follows the system. The page's
    /// prefers-color-scheme (and the summary tabs') reads this.
    private static func appearance() -> NSAppearance? {
        switch NikxelSettings.appearance {
        case "light": return NSAppearance(named: .aqua)
        case "dark": return NSAppearance(named: .darkAqua)
        default: return nil
        }
    }

    private func chooseProjectsFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.directoryURL = URL(fileURLWithPath: NikxelSettings.projectsRoot)
        panel.message = "Pick the folder your git projects live in"
        guard let window = window else { return }
        panel.beginSheetModal(for: window) { [weak self] response in
            guard response == .OK, let url = panel.url else { return }
            NikxelSettings.projectsRoot = url.path
            self?.push()
        }
    }
}

/// Seen and unseen updates, kept in settings (WhatsNew.swift stays settings-free for its check).
extension WhatsNew {
    /// Unseen updates, for the window and the launch card. [] for someone who
    /// hasn't had the first-run tour yet: everything is new to them.
    static var pending: [String] {
        NikxelSettings.dashboardTourDone ? unseen(releases, seen: NikxelSettings.whatsNewSeen) : []
    }

    static func markSeen() {
        if let id = releases.first?.id { NikxelSettings.whatsNewSeen = id }
    }
}
