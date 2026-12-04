import AppKit

/// Talks to the company's Odoo ERP over its web JSON-RPC — no API key and no
/// resident browser. A real browser window opens exactly once, for the Google
/// sign-in (this server's Cloudflare clears a genuine browser but 403s headless
/// ones); from it we read the Odoo `session_id` cookie, store it, and close the
/// browser. Every read and write after that is a plain HTTPS call carrying that
/// cookie — verified to clear Cloudflare — so nothing runs in the background.
/// The session lasts months; only when Odoo finally expires it, or the user
/// disconnects, do they sign in again.
enum ERP {
    /// The connected ERP's origin ("https://erp.example.com"). Forklyft's was the
    /// only one before the address became a setting, so it stays the fallback.
    /// Resolution: the `with(host:)` override, the active profile's ERP, the typed
    /// address in settings, then Forklyft. Everything per-host below follows `host`.
    static var base: String {
        if let o = NikxelSettings.erpURL.flatMap(origin), URL(string: o)?.host == host { return o }   // keeps a typed scheme/port
        return "https://" + host
    }
    static var host: String {
        overrideHost ?? activeHost ?? NikxelSettings.erpURL.flatMap(origin).flatMap { URL(string: $0)?.host } ?? "erp.forklyft.in"
    }
    static var activeHost: String? { Profiles.active?.erp }
    private static var overrideHost: String? { Thread.current.threadDictionary["nikxel.erp.host"] as? String }
    /// Runs `body` against `host` on this thread (thread-local, so fan-outs can run in parallel).
    static func with<T>(host: String, _ body: () -> T) -> T {
        let d = Thread.current.threadDictionary, prev = d["nikxel.erp.host"]
        d["nikxel.erp.host"] = host
        defer { if let p = prev { d["nikxel.erp.host"] = p } else { d.removeObject(forKey: "nikxel.erp.host") } }
        return body()
    }
    private static func dir(_ h: String) -> String { Profiles.home + "/.nikxel/erp/" + h }
    /// Every ERP a profile references that holds a session.
    static var hosts: [String] {
        let root = Profiles.home + "/.nikxel/erp", used = Set(Profiles.all().compactMap(\.erp))
        return ((try? FileManager.default.contentsOfDirectory(atPath: root)) ?? []).filter {
            used.contains($0) && ((try? String(contentsOfFile: root + "/\($0)/session", encoding: .utf8))?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty) == false
        }.sorted()
    }
    /// Why the last sign-in didn't connect, for the Connections page.
    static var signInProblem = ""

    /// "erp.example.com" or "https://erp.example.com/odoo/" → "https://erp.example.com";
    /// nil when it isn't a web address.
    static func origin(_ input: String) -> String? {
        guard let u = address(input), let h = u.host, let scheme = u.scheme else { return nil }
        return "\(scheme)://\(h)" + (u.port.map { ":\($0)" } ?? "")
    }

    /// What the user typed, as a URL to open: https:// added when there's no scheme.
    static func address(_ input: String) -> URL? {
        var s = input.trimmingCharacters(in: .whitespacesAndNewlines)
        if s.isEmpty || s.contains(" ") { return nil }
        if !s.contains("://") { s = "https://" + s }
        guard let u = URL(string: s), let h = u.host?.lowercased(), ["http", "https"].contains(u.scheme?.lowercased() ?? ""),
              h.contains(".") || h == "localhost" else { return nil }
        return u
    }

    /// Forgets the session (the address stays, for reconnecting); the workspaces that used it no longer have an ERP.
    static func disconnect() {
        let h = host
        storedSession = nil
        Profiles.unlinkERP(h)
        DispatchQueue.global(qos: .utility).async { with(host: h) { quit() } }
    }
    static let port = 9223
    /// The sign-in browser profile for the resolved host; the old single ~/.nikxel/erp-profile moves in on first use.
    static var profileDir: String {
        let new = dir(host) + "/profile", old = Profiles.home + "/.nikxel/erp-profile", fm = FileManager.default
        if fm.fileExists(atPath: old) && !fm.fileExists(atPath: new) {
            try? fm.createDirectory(atPath: dir(host), withIntermediateDirectories: true)
            try? fm.moveItem(atPath: old, toPath: new)
        }
        return new
    }

    private static let lock = NSLock()
    private static var cdp: CDPClient?
    private static var sessionFile: String { dir(host) + "/session" }
    private static let userAgent = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/159.0.0.0 Safari/537.36"

    // MARK: - Browser

    /// Opens the ERP browser for the one-time Google sign-in. A REAL
    /// (non-headless) window, because this server's Cloudflare clears a genuine
    /// browser but 403s headless ones. Loads the login/app URL and shares
    /// ChromeBot's discovery. After sign-in we read the session cookie and quit;
    /// no browser is kept for the reads and writes, which go over plain HTTPS.
    @discardableResult
    static func launch() -> Bool {
        if isPortOpen() { return true }
        guard let browser = ChromeBot.availableBrowser() else {
            cblog("ERP: no Chromium browser installed"); return false
        }
        try? FileManager.default.createDirectory(atPath: profileDir, withIntermediateDirectories: true)
        let task = Process()
        task.launchPath = browser.path
        task.arguments = [
            "--remote-debugging-port=\(port)",
            "--user-data-dir=\(profileDir)",
            "--no-first-run", "--no-default-browser-check",
            "--disable-background-networking", "--disable-component-update",
            "--disable-sync", "--disable-default-apps", "--no-pings", "--remote-allow-origins=*",
            "--disable-features=Translate,MediaRouter,OptimizationHints,OptimizationGuideModelDownloading,SpareRendererForSitePerProcess",
            "--app=\(base)/odoo/",
        ]
        task.standardOutput = FileHandle(forWritingAtPath: "/dev/null")
        task.standardError = FileHandle(forWritingAtPath: "/dev/null")
        do { try task.run() } catch { cblog("ERP: launch failed — \(error)"); return false }
        cblog("ERP: launched \(browser.name)")
        guard waitForPort(30) else { return false }
        return true
    }

    static func quit() {
        lock.lock(); cdp?.disconnect(); cdp = nil; lock.unlock()
        let kill = Process()
        kill.launchPath = "/usr/bin/pkill"
        kill.arguments = ["-f", "user-data-dir=\(profileDir)"]  // SIGTERM: Chrome exits cleanly and flushes cookies
        try? kill.run(); kill.waitUntilExit()
        // Wait for it to actually be gone before anyone relaunches on the same
        // profile — otherwise the fresh session cookie isn't flushed yet and the
        // relaunched browser reads a stale/expired session.
        let deadline = Date().addingTimeInterval(8)
        while Date() < deadline && isPortOpen() { Thread.sleep(forTimeInterval: 0.2) }
    }

    private static func client() -> CDPClient? {
        lock.lock(); defer { lock.unlock() }
        if let c = cdp, c.isConnected { return c }
        guard isPortOpen() else { return nil }
        let c = CDPClient(); c.port = port
        // Any erp tab; the headless launch opened one on the ERP origin.
        guard c.connect(urlContains: host) else {
            // No tab yet (freshly launched): make one and retry.
            _ = newTab("\(base)/web/session/get_session_info")
            Thread.sleep(forTimeInterval: 0.6)
            guard c.connect(urlContains: host) else { return nil }
            cdp = c; return c
        }
        cdp = c; return c
    }

    @discardableResult
    private static func newTab(_ url: String) -> Bool {
        guard let u = URL(string: "http://localhost:\(port)/json/new?\(url)") else { return false }
        var req = URLRequest(url: u, timeoutInterval: 3); req.httpMethod = "PUT"
        let sema = DispatchSemaphore(value: 0); var ok = false
        URLSession.shared.dataTask(with: req) { d, _, _ in ok = (d != nil); sema.signal() }.resume()
        _ = sema.wait(timeout: .now() + 3.5)
        return ok
    }

    // MARK: - Session

    /// The Odoo session cookie captured at sign-in, or nil. Lives in a 0600 file
    /// (like the share token), not the Chrome profile, so reads need no browser.
    /// A profile with no ERP of its own (another org's) has none: it never borrows the fallback host's.
    static var storedSession: String? {
        get {
            if overrideHost == nil, let p = Profiles.active, p.erp == nil { return nil }
            let s = (try? String(contentsOfFile: sessionFile, encoding: .utf8))?
                .trimmingCharacters(in: .whitespacesAndNewlines)
            return (s?.isEmpty == false) ? s : nil
        }
        set {
            if let v = newValue, !v.isEmpty {
                try? FileManager.default.createDirectory(atPath: (sessionFile as NSString).deletingLastPathComponent,
                                                         withIntermediateDirectories: true)
                try? v.write(toFile: sessionFile, atomically: true, encoding: .utf8)
                try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: sessionFile)
            } else {
                try? FileManager.default.removeItem(atPath: sessionFile)
            }
        }
    }

    static var isConnected: Bool { storedSession != nil }

    /// Whether the stored session still logs in right now (a cheap HTTP check).
    /// Lets Assign tell a real sign-out apart from a transient hiccup and ask the
    /// user to reconnect instead of failing opaquely.
    static func hasLiveSession() -> Bool {
        guard storedSession != nil else { return false }
        return (sessionUID() ?? 0) > 0
    }

    /// The signed-in user's Odoo uid, or nil when logged out or unreachable.
    static func sessionUID() -> Int? {
        guard let resp = post("/web/session/get_session_info", params: [:], timeout: 10),
              let result = resp["result"] as? [String: Any] else { return nil }
        return result["uid"] as? Int
    }

    /// Clears the session on a confirmed sign-out, so the menu and the Assign
    /// buttons reflect that the user must reconnect. Only on a real Odoo
    /// SessionExpired — never on a transient network failure.
    static func markDisconnected() {
        storedSession = nil
        cblog("ERP: session expired — reconnect needed")
    }

    /// One Odoo web-JSON-RPC POST carrying the stored session cookie; the decoded
    /// JSON object, or nil on a transport failure. A browser-like User-Agent plus
    /// the `session_id` cookie are all this server's Cloudflare needs (verified).
    private static func post(_ path: String, params: [String: Any], timeout: Double) -> [String: Any]? {
        guard let sid = storedSession, let url = URL(string: base + path),
              let data = try? JSONSerialization.data(withJSONObject:
                ["jsonrpc": "2.0", "method": "call", "params": params]) else { return nil }
        var req = URLRequest(url: url, timeoutInterval: timeout)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        req.setValue("session_id=\(sid)", forHTTPHeaderField: "Cookie")
        req.httpBody = data
        let sema = DispatchSemaphore(value: 0); var out: [String: Any]?
        URLSession.shared.dataTask(with: req) { d, _, _ in
            defer { sema.signal() }
            if let d = d { out = try? JSONSerialization.jsonObject(with: d) as? [String: Any] }
        }.resume()
        _ = sema.wait(timeout: .now() + timeout + 2)
        return out
    }

    // MARK: - Reads

    /// `model.method(args, kwargs)` through Odoo web JSON-RPC, carrying the
    /// stored session cookie — no browser. Returns the decoded `result` (a bare
    /// id for create, a list for search_read, …), or nil on error (logged, not
    /// thrown). A SessionExpired clears the session so the UI can prompt a
    /// reconnect.
    static func callKw(_ model: String, _ method: String, args: [Any], kwargs: [String: Any] = [:]) -> Any? {
        guard storedSession != nil else { cblog("ERP: \(model).\(method) — not connected"); return nil }
        // Writes (create/write/unlink) can be slow when Odoo fires assignment
        // notifications, so give them headroom.
        let slow = ["create", "write", "unlink"].contains(method)
        guard let resp = post("/web/dataset/call_kw",
                              params: ["model": model, "method": method, "args": args, "kwargs": kwargs],
                              timeout: slow ? 30 : 15) else {
            cblog("ERP: \(model).\(method) — no response"); return nil
        }
        if let err = resp["error"] as? [String: Any] {
            let name = (err["data"] as? [String: Any])?["name"] as? String ?? ""
            if (err["code"] as? Int) == 100 || name.contains("SessionExpired") { markDisconnected() }
            // The ERP's own words ("Log your time before Testing"), for the chat to pass on.
            let said = (err["data"] as? [String: Any])?["message"] as? String ?? err["message"] as? String ?? "The ERP refused it."
            Thread.current.threadDictionary["nikxel.erp.error"] = said
            cblog("ERP: \(model).\(method) failed — \(said)"); return nil
        }
        return resp["result"]
    }
    /// Why this thread's last callKw failed, in the ERP's words.
    static var lastError: String { Thread.current.threadDictionary["nikxel.erp.error"] as? String ?? "No answer from the ERP." }

    struct Employee { let name: String; let email: String; let role: String; let department: String }

    /// Everyone in hr.employee, for meeting context and the assignee picker.
    static func employees() -> [Employee] {
        let fields = ["name", "work_email", "job_title", "department_id"]
        guard let rows = callKw("hr.employee", "search_read",
                                args: [[], fields],
                                kwargs: ["context": ["active_test": false]]) as? [[String: Any]] else { return [] }
        return rows.map { r in
            // department_id comes back as [id, "Name"] or false.
            let dept = (r["department_id"] as? [Any])?.last as? String ?? ""
            return Employee(
                name: (r["name"] as? String) ?? "",
                email: (r["work_email"] as? String) ?? "",
                role: (r["job_title"] as? String) ?? "",
                department: dept)
        }.filter { !$0.name.isEmpty }
    }

    struct User { let id: Int; let name: String; let email: String }

    /// Internal users a task can be assigned to (res.users, share=false).
    /// Not every employee has a login, so this is the real assignee list.
    static func assignableUsers() -> [User] {
        guard let rows = callKw("res.users", "search_read",
                                args: [[["share", "=", false]], ["name", "login"]]) as? [[String: Any]] else { return [] }
        return rows.compactMap { r in
            guard let id = r["id"] as? Int, let name = r["name"] as? String else { return nil }
            return User(id: id, name: name, email: (r["login"] as? String) ?? "")
        }
    }

    struct Project { let id: Int; let name: String }

    /// Open projects a task can be filed under.
    static func projects() -> [Project] {
        guard let rows = callKw("project.project", "search_read",
                                args: [[], ["id", "name"]]) as? [[String: Any]] else { return [] }
        return rows.compactMap { r in
            guard let id = r["id"] as? Int, let name = r["name"] as? String else { return nil }
            return Project(id: id, name: name)
        }
    }

    /// Names of the projects where the user has a task assigned to them, or assigned one (created it), plus the ones they
    /// manage, created or starred, so a new project with no tasks yet shows too. nil when not connected or on failure.
    static func myProjectNames() -> [String]? {
        guard isConnected, let uid = sessionUID(), uid > 0,
              let rows = callKw("project.task", "search_read",
                                args: [["|", ["user_ids", "in", [uid]], ["create_uid", "=", uid]], ["project_id"]]) as? [[String: Any]] else { return nil }
        // A server without favourites (older Odoo) still answers the task half.
        let own = callKw("project.project", "search_read",
                         args: [["|", "|", ["user_id", "=", uid], ["create_uid", "=", uid], ["favorite_user_ids", "in", [uid]]], ["name"]]) as? [[String: Any]] ?? []
        return Array(Set(rows.compactMap { ($0["project_id"] as? [Any])?.last as? String } + own.compactMap { $0["name"] as? String })).sorted()
    }

    struct TouchedTask { let name, project, stage, deadline: String }

    /// The user's tasks written on `day` (local), for the 10pm summary. [] when not connected or on any failure.
    static func tasksTouched(on day: Date) -> [TouchedTask] {
        guard isConnected, let uid = sessionUID(), uid > 0 else { return [] }
        let start = Calendar.current.startOfDay(for: day)
        guard let end = Calendar.current.date(byAdding: .day, value: 1, to: start) else { return [] }
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX"); f.timeZone = TimeZone(identifier: "UTC"); f.dateFormat = "yyyy-MM-dd HH:mm:ss"
        guard let rows = callKw("project.task", "search_read",
                                args: [[["user_ids", "in", [uid]], ["write_date", ">=", f.string(from: start)], ["write_date", "<", f.string(from: end)]],
                                       ["name", "project_id", "stage_id", "date_deadline"]]) as? [[String: Any]] else { return [] }
        // Many2one fields come back as [id, "Name"] or false.
        func m2o(_ v: Any?) -> String { (v as? [Any])?.last as? String ?? "" }
        return rows.compactMap { r in
            guard let name = r["name"] as? String, !name.isEmpty else { return nil }
            return TouchedTask(name: name, project: m2o(r["project_id"]), stage: m2o(r["stage_id"]), deadline: r["date_deadline"] as? String ?? "")
        }
    }

    static func tasksTouchedAll(on day: Date) -> [(host: String, task: TouchedTask)] {
        hosts.flatMap { h in with(host: h) { tasksTouched(on: day) }.map { (host: h, task: $0) } }
    }

    /// "what's pending in ERP?", "Aarib's open tasks": a question or automation that's about ERP work.
    static func asksAboutTasks(_ text: String) -> Bool {
        text.range(of: #"\b(erp|forklyft|tasks?|pending|assigned|deadlines?|overdue)\b"#,
                   options: [.regularExpression, .caseInsensitive]) != nil
    }

    /// The open (not closed) tasks the signed-in user can see, newest first, as a
    /// context block for chat and automations. "" when not connected or on any failure.
    static func openTasksBlock(limit: Int = 150) -> String {
        guard isConnected,
              let rows = callKw("project.task", "search_read",
                                args: [[["is_closed", "=", false]],
                                       ["name", "user_ids", "reviewer_ids", "project_id", "stage_id", "date_deadline", "create_date"]],
                                kwargs: ["limit": limit, "order": "create_date desc"]) as? [[String: Any]] else { return "" }
        let names = Dictionary(assignableUsers().map { ($0.id, $0.name) }, uniquingKeysWith: { a, _ in a })
        func m2o(_ v: Any?) -> String { (v as? [Any])?.last as? String ?? "" }
        func day(_ v: Any?) -> String { (v as? String).map { String($0.prefix(10)) } ?? "" }
        let lines = rows.compactMap { r -> String? in
            guard let name = r["name"] as? String, !name.isEmpty else { return nil }
            let who = ((r["user_ids"] as? [Int]) ?? []).compactMap { names[$0] }.joined(separator: ", ")
            var parts = [name, "for: " + (who.isEmpty ? "nobody" : who)]
            // reviewer_ids is a many2one here despite the name: [id, "Name"] or false.
            for (label, value) in [("reviewer: ", m2o(r["reviewer_ids"])), ("project: ", m2o(r["project_id"])),
                                   ("stage: ", m2o(r["stage_id"])), ("due ", day(r["date_deadline"]))] where !value.isEmpty {
                parts.append(label + value)
            }
            parts.append("created " + day(r["create_date"]))
            return "- " + parts.joined(separator: " · ")
        }
        guard !lines.isEmpty else { return "" }
        // Who "my tasks" means: the ERP's signed-in user, not a guess from an email or a name.
        let me = sessionUID().flatMap { names[$0] }.map { "Signed in to this ERP as \($0): \"my tasks\" means tasks for \($0).\n" } ?? ""
        return "### ERP: open tasks (live, read just now; the \(lines.count) newest)\n" + me + lines.joined(separator: "\n")
    }

    /// One "### <host>" group per ERP when there's more than one; the plain block when there's one.
    static func openTasksBlockAll(limit: Int = 150) -> String {
        let hs = hosts
        if hs.count < 2 { return hs.first.map { h in with(host: h) { openTasksBlock(limit: limit) } } ?? "" }
        return hs.compactMap { h in
            let b = with(host: h) { openTasksBlock(limit: limit) }
            return b.isEmpty ? nil : "### \(h)\n" + b.replacingOccurrences(of: "### ERP: ", with: "")
        }.joined(separator: "\n")
    }

    // MARK: - Tasks

    /// Create a project.task and return its id (nil on failure). The page's
    /// Assign button then opens `taskURL(id)` in the user's own browser, where
    /// the summary is, so they review and keep editing the real record.
    static func createTask(title: String, descriptionHTML: String,
                           assigneeUserID: Int?, projectID: Int?, deadline: String?, reviewerUserID: Int? = nil) -> Int? {
        var vals: [String: Any] = ["name": title, "description": descriptionHTML]
        if let u = assigneeUserID { vals["user_ids"] = [[6, 0, [u]]] }   // many2many replace
        if let r = reviewerUserID { vals["reviewer_ids"] = r }           // Forklyft's own field: one user
        if let p = projectID { vals["project_id"] = p }
        if let d = deadline, !d.isEmpty { vals["date_deadline"] = d }    // "YYYY-MM-DD HH:MM:SS"
        guard let id = callKw("project.task", "create", args: [vals]) as? Int else { return nil }
        return id
    }

    /// A short task title from a long action-item sentence: the first clause,
    /// capped near 70 chars at a word boundary. The full text goes in the body.
    static func shortTitle(_ s: String) -> String {
        let t = s.trimmingCharacters(in: .whitespacesAndNewlines)
        var head = t.split(whereSeparator: { ".;:".contains($0) }).first.map(String.init)?
            .trimmingCharacters(in: .whitespaces) ?? t
        if head.count > 70 {
            let cut = String(head.prefix(70))
            head = (cut.range(of: " ", options: .backwards).map { String(cut[..<$0.lowerBound]) } ?? cut) + "…"
        }
        return head.isEmpty ? String(t.prefix(70)) : head
    }

    /// Task body for a plain (non-code) item: the action split into points under
    /// a bold heading, then the meeting context — rendered as the structured HTML
    /// the ERP shows, instead of two flat paragraphs.
    static func taskDescription(item: String, context: String) -> String {
        var md = "**What to do**\n\n" + bulletize(item)
        if !context.isEmpty { md += "\n**Context**\n\n\(context)\n" }
        return NoteExporter.richHTML(from: TwinProfile.correct(md))
    }

    /// A run-on action item as bullet lines, split on clause breaks ("; ") and
    /// newlines so the body reads as points. A single clause stays one bullet.
    private static func bulletize(_ s: String) -> String {
        let parts = s.components(separatedBy: .newlines)
            .flatMap { $0.components(separatedBy: "; ") }
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
        return (parts.isEmpty ? [s] : parts).map { "- \($0)" }.joined(separator: "\n") + "\n"
    }

    /// If the meeting's markdown has an "## Agent Prompts" brief whose task
    /// matches this action item, return it as HTML — a full, team-style brief
    /// (goal, background, specifics, done-when) the LLM already wrote at summary
    /// time. nil when there's no close match (non-code tasks have no prompt).
    static func briefFromAgentPrompts(item: String, mdURL: URL) -> String? {
        guard let md = try? String(contentsOf: mdURL, encoding: .utf8),
              let apr = md.range(of: "## Agent Prompts") else { return nil }
        var section = String(md[apr.upperBound...])
        if let next = section.range(of: "\n## ") { section = String(section[..<next.lowerBound]) }
        var prompts: [(head: String, body: String)] = []
        for part in section.components(separatedBy: "### ").dropFirst() {
            guard let nl = part.firstIndex(of: "\n") else { continue }
            let head = String(part[..<nl])
            let after = part[part.index(after: nl)...]
            guard let open = after.range(of: "```") else { continue }
            let rest = after[open.upperBound...]
            guard let close = rest.range(of: "```") else { continue }
            let body = String(rest[..<close.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
            if !body.isEmpty { prompts.append((head, body)) }
        }
        let want = significantWords(item)
        guard !prompts.isEmpty, !want.isEmpty else { return nil }
        var best: (score: Double, body: String)?
        for p in prompts {
            let hay = significantWords(p.head + " " + p.body.prefix(220))
            let score = Double(want.filter(hay.contains).count) / Double(want.count)
            if best == nil || score > best!.score { best = (score, p.body) }
        }
        guard let b = best, b.score >= 0.35 else { return nil }
        return NoteExporter.richHTML(from: b.body)
    }

    private static func significantWords(_ s: String) -> Set<String> {
        Set(s.lowercased().split(whereSeparator: { !$0.isLetter && !$0.isNumber })
            .map(String.init).filter { $0.count >= 4 })
    }

    // === Chat-initiated tasks ===
    // The avatar chat can create a task too, drafting it from the user's request
    // plus the recent meetings/WhatsApp/projects it already has in context —
    // the same ERP.createTask path the meeting summary's "Assign" button uses.

    /// Does this chat message ask to create a task? A creation verb within a few
    /// words of "task" — "make a task", "create an ERP task", "add a new task" —
    /// or "draft a task" / "assign an ERP task" said outright ("draft a nudge for each task" isn't one).
    /// Questions about existing tasks ("what tasks did I create") don't match:
    /// the verb has to come before "task".
    static func looksLikeTaskRequest(_ text: String) -> Bool {
        let re = try! NSRegularExpression(
            pattern: #"\b(make|create|add|new|log|raise|set ?up)\b[^.?!\n]{0,40}\btasks?\b|\b(draft|assign)\s+(a|an|the|this)\s+((new|erp|forklyft)\s+)*task\b"#,
            options: .caseInsensitive)
        return re.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) != nil
    }

    /// A task drafted by the chat agent from the request plus context.
    struct TaskDraft: Equatable {
        var title: String
        var body: String            // markdown; rendered to the ERP's HTML on create
        var assignee: String?       // person's name, matched to a user on create
        var project: String?        // project name, matched on create
        var due: String?            // "YYYY-MM-DD"
        var reviewer: String? = nil // person's name, matched to a user on create
    }

    /// The prompt that turns a chat request + context into one TaskDraft as JSON.
    static func taskDraftPrompt(request: String, context: String, today: Date) -> String {
        let df = DateFormatter(); df.locale = Locale(identifier: "en_US_POSIX")
        df.dateFormat = "yyyy-MM-dd"; df.timeZone = .current
        return """
        You turn a request into one ERP task. Reply with ONLY a JSON object — no prose, no code fences:
        {"title": string, "body": string, "assignee": string|null, "reviewer": string|null, "project": string|null, "due": string|null}
        - title: under 70 chars, imperative.
        - body: markdown. Pull the concrete details — what to do, who, which project, any deadline — from the recent meetings, WhatsApp and project notes below when they relate to the request. If nothing relates, write a plain description from the request alone.
        - assignee: a person's name if the request or context names who it's for, else null.
        - reviewer: the person's name if the request says who reviews it ("keep me i.e. Shreya as the reviewer" → "Shreya"), else null.
        - project: a project name if clear from the context, else null.
        - due: "YYYY-MM-DD" if a date or relative day is given ("tomorrow", "Friday"), else null. Today is \(df.string(from: today)).

        Request: \(request)

        Context:
        \(context)
        """
    }

    /// Parse the agent's reply into a TaskDraft, tolerating code fences and
    /// surrounding prose. nil when there's no object or no title.
    static func parseTaskDraft(_ reply: String) -> TaskDraft? {
        guard let open = reply.firstIndex(of: "{"), let close = reply.lastIndex(of: "}"), open < close,
              let data = String(reply[open...close]).data(using: .utf8),
              let o = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return nil }
        func s(_ k: String) -> String? {
            guard let v = o[k] as? String else { return nil }
            let t = v.trimmingCharacters(in: .whitespacesAndNewlines)
            return (t.isEmpty || t.lowercased() == "null") ? nil : t
        }
        guard let title = s("title") else { return nil }
        return TaskDraft(title: shortTitle(title), body: s("body") ?? title,
                         assignee: s("assignee"), project: s("project"), due: s("due"), reviewer: s("reviewer"))
    }

    /// Create a task from a drafted TaskDraft: match the assignee and project
    /// names to the live roster, render the body, create the record. Returns the
    /// new task's web URL on success, or an error message. Call only with a live
    /// session (hits the network).
    static func createTask(draft: TaskDraft) -> (url: String?, error: String?) {
        let users = assignableUsers()
        let uid = draft.assignee.flatMap { matchUser($0, in: users)?.id }
        let rid = draft.reviewer.flatMap { matchUser($0, in: users)?.id }
        let pid = draft.project.flatMap { name in
            projects().first { $0.name.range(of: name, options: .caseInsensitive) != nil }?.id
        }
        let deadline = draft.due.flatMap { $0.isEmpty ? nil : $0 + " 17:00:00" }
        let descHTML = NoteExporter.richHTML(from: TwinProfile.correct(draft.body))
        guard let id = createTask(title: draft.title, descriptionHTML: descHTML,
                                  assigneeUserID: uid, projectID: pid, deadline: deadline, reviewerUserID: rid) else {
            return (nil, "ERP didn't create the task.")
        }
        cblog("ERP: chat created task \(id) — \(draft.title.prefix(60))")
        return (taskURL(id: id), nil)
    }

    /// Web URL for a task's form — opens the record in whatever browser the
    /// user clicks from. `/web#` is honoured across Odoo 17/18.
    static func taskURL(id: Int) -> String { "\(base)/web#id=\(id)&model=project.task&view_type=form" }

    // MARK: - Moving tasks between stages
    // The chat lists what it will move and waits for a yes (ChatSession.handleMove). When the
    // ERP refuses a move (Testing wants time logged and an MR link), it suggests those, asks,
    // then logs the time, sets the link and moves it again.

    /// "move my tasks from assigned to in progress", "change X to testing", "mark … as delivered".
    // ponytail: this ERP's stage names; other ERPs with other names need adding here.
    static func looksLikeMoveRequest(_ text: String) -> Bool {
        text.range(of: #"\b(move|change|shift|put|set|mark|push|send)\b[^.?!\n]{0,160}\b(to|into|as)\s+([a-z]+\s+){0,3}(specifications?|assigned|in[ -]?prog[a-z]*|mr review|testing( failed| passed)?|delivered)\b"#,
                   options: [.regularExpression, .caseInsensitive]) != nil
    }

    struct MoveTask: Equatable { let id: Int; let name: String; let projectID: Int; let project: String; let stage: String; let who: String }

    /// The open tasks the chat can pick from, with ids.
    static func movableTasks() -> [MoveTask] {
        guard let rows = callKw("project.task", "search_read", args: [[["is_closed", "=", false]], ["name", "project_id", "stage_id", "user_ids"]],
                                kwargs: ["limit": 200, "order": "create_date desc"]) as? [[String: Any]] else { return [] }
        let names = Dictionary(assignableUsers().map { ($0.id, $0.name) }, uniquingKeysWith: { a, _ in a })
        func m2o(_ v: Any?) -> (Int, String) { let a = v as? [Any]; return (a?.first as? Int ?? 0, a?.last as? String ?? "") }
        return rows.compactMap { r in
            guard let id = r["id"] as? Int, let name = r["name"] as? String else { return nil }
            let p = m2o(r["project_id"])
            return MoveTask(id: id, name: name, projectID: p.0, project: p.1, stage: m2o(r["stage_id"]).1,
                            who: ((r["user_ids"] as? [Int]) ?? []).compactMap { names[$0] }.joined(separator: ", "))
        }
    }

    /// The prompt that picks which tasks a move request means, and the stage it names.
    static func movePrompt(request: String, tasks: [MoveTask]) -> String {
        let me = sessionUID().flatMap { uid in assignableUsers().first { $0.id == uid }?.name } ?? "unknown"
        return """
        Pick the ERP tasks this request wants moved, and the stage it wants them in. Reply with ONLY JSON, no prose:
        {"ids": [task ids], "stage": "stage name as the request says it, e.g. In Progress"}
        - The user is signed in as \(me): "my tasks" means tasks whose "for" includes \(me).
        - "from <stage>" means only tasks now in that stage. A task named in the request means just that one.
        - If nothing matches, {"ids": [], "stage": ""}.

        Request: \(request)

        Tasks (id | name | for | project | stage):
        \(tasks.map { "\($0.id) | \($0.name) | \($0.who) | \($0.project) | \($0.stage)" }.joined(separator: "\n"))
        """
    }

    static func parseMove(_ reply: String, from tasks: [MoveTask]) -> (tasks: [MoveTask], stage: String)? {
        guard let o = jsonObject(reply), let ids = o["ids"] as? [Int],
              let stage = (o["stage"] as? String)?.trimmingCharacters(in: .whitespaces), !stage.isEmpty else { return nil }
        let picked = tasks.filter { ids.contains($0.id) }   // only ids it was shown
        return picked.isEmpty ? nil : (picked, stage)
    }

    private static func jsonObject(_ s: String) -> [String: Any]? {
        guard let a = s.firstIndex(of: "{"), let b = s.lastIndex(of: "}"), a < b else { return nil }
        return (try? JSONSerialization.jsonObject(with: Data(s[a...b].utf8))) as? [String: Any]
    }

    /// Move one task; nil when it moved, else why not (the ERP's words).
    static func move(_ t: MoveTask, to stage: String) -> String? {
        guard let rows = callKw("project.task.type", "search_read",
                                args: [[["name", "=ilike", stage], ["project_ids", "in", [t.projectID]]], ["id"]], kwargs: ["limit": 1]) as? [[String: Any]],
              let sid = rows.first?["id"] as? Int else { return "\(t.project.isEmpty ? "Its project" : t.project) has no “\(stage)” stage." }
        return callKw("project.task", "write", args: [[t.id], ["stage_id": sid]]) == nil ? lastError : nil
    }

    /// What a refused move needs, and what to fill in: suggested by the chat, then confirmed or corrected by the user.
    struct TaskFix: Equatable { let task: MoveTask; let reason: String; let needsTime: Bool; let needsMR: Bool
        var hours: Double = 0; var note = ""; var mrLink = "" }

    /// A refusal this can fix: it asks for time logged or an MR link. nil for anything else (the reason is passed on as it is).
    static func fix(for t: MoveTask, reason: String) -> TaskFix? {
        let r = reason.lowercased()
        let time = ["timesheet", "time", "hour", "log"].contains { r.contains($0) }
        var mr = ["mr", "merge", "link", "commit"].contains { r.range(of: "\\b\($0)", options: .regularExpression) != nil }
        if mr, let row = (callKw("project.task", "read", args: [[t.id], ["mr_link"]]) as? [[String: Any]])?.first,
           let have = row["mr_link"] as? String, !have.isEmpty { mr = false }
        return time || mr ? TaskFix(task: t, reason: reason, needsTime: time, needsMR: mr) : nil
    }

    /// Fill in hours / note / MR link for each fix: from the context (what was worked on today, git, chats), or from the user's answer.
    static func fixPrompt(_ fixes: [TaskFix], answer: String?, context: String) -> String {
        """
        These ERP tasks can't change stage until time is logged and/or an MR link is set. Reply with ONLY JSON, no prose:
        {"fixes": [{"id": task id, "hours": number, "note": "one line on what was done", "mr_link": "https://… or empty"}]}
        \(answer.map { "The user answered: \($0)\nUse their hours and links; keep the earlier values where they didn't say." } ??
          "Suggest from the context: hours worked on each task (today's apps, code and meetings), and an MR / merge request / pull request link if one appears. Never make up a link: leave it empty.")

        \(fixes.map { "- id \($0.task.id): “\($0.task.name)” (\($0.task.project)). ERP said: \($0.reason). Needs: \([$0.needsTime ? "time" : nil, $0.needsMR ? "MR link" : nil].compactMap { $0 }.joined(separator: " and ")). Now: \($0.hours)h, “\($0.note)”, link \($0.mrLink.isEmpty ? "none" : $0.mrLink)" }.joined(separator: "\n"))

        Context:
        \(answer == nil ? context : "")
        """
    }

    static func parseFixes(_ reply: String, into fixes: [TaskFix]) -> [TaskFix] {
        let got = (jsonObject(reply)?["fixes"] as? [[String: Any]]) ?? []
        return fixes.map { f in
            guard let g = got.first(where: { ($0["id"] as? Int) == f.task.id }) else { return f }
            var f = f
            if let h = (g["hours"] as? NSNumber)?.doubleValue, h > 0, h <= 24 { f.hours = h }
            if let n = g["note"] as? String, !n.isEmpty { f.note = n }
            if let l = g["mr_link"] as? String, l.hasPrefix("http") { f.mrLink = l }
            return f
        }
    }

    /// Log the time, set the link, move it. nil when it moved, else why not.
    static func apply(_ f: TaskFix, to stage: String, today: Date) -> String? {
        if f.needsTime && f.hours <= 0 { return "How many hours should I log?" }
        if f.needsMR && f.mrLink.isEmpty { return "It needs the MR link." }
        if f.needsTime {
            let df = DateFormatter(); df.locale = Locale(identifier: "en_US_POSIX"); df.dateFormat = "yyyy-MM-dd"
            guard callKw("account.analytic.line", "create", args: [["task_id": f.task.id, "project_id": f.task.projectID, "unit_amount": f.hours,
                                                                     "name": f.note.isEmpty ? f.task.name : f.note, "date": df.string(from: today)]]) != nil
            else { return "Couldn't log the time: \(lastError)" }
        }
        if f.needsMR, callKw("project.task", "write", args: [[f.task.id], ["mr_link": f.mrLink]]) == nil { return "Couldn't set the MR link: \(lastError)" }
        return move(f.task, to: stage)
    }

    /// Best-effort match of an action-item assignee name to an internal user.
    /// Exact/first-name match on name, else the local part of the login.
    static func matchUser(_ name: String, in users: [User]) -> User? {
        let n = name.lowercased().trimmingCharacters(in: .whitespaces)
        guard !n.isEmpty else { return nil }
        if let u = users.first(where: { $0.name.lowercased() == n }) { return u }
        let first = n.split(separator: " ").first.map(String.init) ?? n
        if let u = users.first(where: { $0.name.lowercased().split(separator: " ").first.map(String.init) == first }) { return u }
        let hits = users.filter { $0.email.lowercased().split(separator: "@").first.map(String.init)?.contains(first) == true }
        return hits.count == 1 ? hits[0] : nil
    }

    // MARK: - Helpers

    static func isPortOpen() -> Bool {
        guard let url = URL(string: "http://localhost:\(port)/json/version") else { return false }
        let req = URLRequest(url: url, timeoutInterval: 0.5)
        let sema = DispatchSemaphore(value: 0); var ok = false
        URLSession.shared.dataTask(with: req) { d, _, _ in ok = (d.map { !$0.isEmpty } ?? false); sema.signal() }.resume()
        _ = sema.wait(timeout: .now() + 0.8)
        return ok
    }

    private static func waitForPort(_ seconds: Int) -> Bool {
        let deadline = Date().addingTimeInterval(Double(seconds))
        while Date() < deadline { if isPortOpen() { return true }; Thread.sleep(forTimeInterval: 0.4) }
        return false
    }
}

// MARK: - Sign-in (the one window the user sees)

extension ERP {
    /// Opens a visible ERP window for the one-time Google sign-in. Polls until
    /// the browser holds a logged-in Odoo session, grabs its `session_id` cookie,
    /// stores it, and closes the browser — from then on every call is plain
    /// HTTPS, nothing stays open. `done(true)` once connected. Call off the main
    /// thread.
    static func signIn(done: @escaping (Bool) -> Void) {
        quit()  // clear any prior instance (blocks until gone)
        signInProblem = ""
        let prev = storedSession   // a failed or cancelled sign-in must leave a working session alone
        guard launch() else {
            signInProblem = ChromeBot.availableBrowser() == nil
                ? "I need Chrome, Edge or Brave to open the sign-in. Install one, then try again."
                : "The sign-in window didn’t open. Try again."
            done(false); return
        }
        // Poll for a login for up to 3 minutes while the user signs in.
        // Give the window a moment to come up, then poll. Closing the window
        // (port drops) means "cancel" -- never reopen it behind the user.
        Thread.sleep(forTimeInterval: 2)
        let deadline = Date().addingTimeInterval(180)
        while Date() < deadline {
            guard isPortOpen() else {
                cblog("ERP: sign-in window closed — cancelled"); storedSession = prev
                signInProblem = "The window closed before you signed in."
                done(false); return
            }
            // captureSession stores whatever cookie the browser currently holds
            // (anonymous at first); sessionUID over HTTP confirms it's logged in.
            if captureSession(), let uid = sessionUID(), uid > 0 {
                cblog("ERP: signed in (uid \(uid))")
                Profiles.setActiveERP(host)
                quit()   // no resident browser — reads and writes go over HTTPS
                done(true); return
            }
            Thread.sleep(forTimeInterval: 2)
        }
        cblog("ERP: sign-in timed out")
        signInProblem = "No sign-in after 3 minutes. Check it’s your ERP’s address, then try again."
        storedSession = prev
        quit()
        done(false)
    }

    /// Read the Odoo `session_id` cookie from the signed-in browser via CDP and
    /// store it. false until the browser actually has one.
    private static func captureSession() -> Bool {
        guard let c = client(),
              let r = c.sendSync("Storage.getCookies") as? [String: Any],
              let cookies = r["cookies"] as? [[String: Any]],
              let sid = cookies.first(where: {
                  ($0["name"] as? String) == "session_id" &&
                  cookieIsOurs(($0["domain"] as? String) ?? "")
              })?["value"] as? String, !sid.isEmpty else { return false }
        storedSession = sid
        return true
    }

    /// A cookie set for the ERP's host or a parent of it (".example.com").
    static func cookieIsOurs(_ domain: String) -> Bool {
        let d = domain.trimmingCharacters(in: CharacterSet(charactersIn: ".")).lowercased()
        return !d.isEmpty && (host == d || host.hasSuffix("." + d))
    }

    /// Nothing to start — reads and writes are plain HTTPS with the stored
    /// cookie; no browser runs in the background. Kept for the launch call site.
    static func startIfConnected() {}
}
