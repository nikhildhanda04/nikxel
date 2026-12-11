import Foundation
import CryptoKit

/// Pairs this Mac with the org dashboard and pushes the derived work summary.
/// DATA BOUNDARY: the only things that ever leave are {kind, date, headline, items:[{id,section,what,type,minutes,details,project}]}, sent on the user's Send click
/// (items include ERP task names, stages, deadlines and project names), and a meeting's minutes minus its Client Summary, sent on Share to project
/// (never the transcript or audio), plus the device token as bearer. Never logs, twin, erp.md, raw activity or email.
/// Mirrors cloudSync.ts.
enum CloudSync {
    /// Production dashboard API; set NIKXEL_BACKEND to point at a local dev server.
    static var backendBase: String { ProcessInfo.processInfo.environment["NIKXEL_BACKEND"] ?? "https://api.nikxel.ai" }
    private static func tokenFile(_ id: String) -> String { Profiles.home + "/.nikxel/cloud/" + id }

    /// One device token per profile (cloud/<id>); nil when that profile isn't connected to an org.
    static func token(for profileId: String) -> String? {
        let t = (try? String(contentsOfFile: tokenFile(profileId), encoding: .utf8))?.trimmingCharacters(in: .whitespacesAndNewlines)
        return (t?.isEmpty ?? true) ? nil : t
    }
    /// The current workspace's device token; nil when it has none or was signed out (a 401 said so).
    static var token: String? { Profiles.active.flatMap { $0.signedOut == nil ? token(for: $0.id) : nil } }

    /// Blocking POST (callers are off the main thread). Returns the 2xx body, nil on any failure.
    typealias Poster = (_ path: String, _ body: [String: Any], _ bearer: String?) -> Data?
    /// Blocking POST: the HTTP status and body, nil when the server can't be reached.
    typealias StatusPoster = (_ path: String, _ body: [String: Any], _ bearer: String?) -> (status: Int, data: Data?)?

    static let httpSend: StatusPoster = { path, body, bearer in send("POST", path, body, bearer) }

    /// One blocking call to the org server; nil when it can't be reached. A 401 for a workspace's token signs it out.
    static func send(_ method: String, _ path: String, _ body: Any?, _ bearer: String?, timeout: TimeInterval = 20) -> (status: Int, data: Data?)? {
        guard let url = URL(string: backendBase + path) else { return nil }
        var req = URLRequest(url: url, timeoutInterval: timeout)
        req.httpMethod = method
        if let b = bearer { req.setValue("Bearer \(b)", forHTTPHeaderField: "Authorization") }
        if let body, !(body is NSNull), let data = try? JSONSerialization.data(withJSONObject: body) {
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            req.httpBody = data
        }
        var out: (status: Int, data: Data?)?
        let sem = DispatchSemaphore(value: 0)
        URLSession.shared.dataTask(with: req) { d, r, _ in
            if let h = r as? HTTPURLResponse { out = (h.statusCode, d) }
            sem.signal()
        }.resume()
        sem.wait()
        if out?.status == 401, let b = bearer { signedOut(token: b) }
        return out
    }

    /// The server no longer accepts this token (removed, org dissolved, computer removed elsewhere): its workspace
    /// shows "signed out" with Sign in again, instead of looking connected while every call fails.
    static func signedOut(token b: String) {
        for p in Profiles.all() where token(for: p.id) == b { Profiles.setSignedOut(p.id, "revoked") }
    }

    /// The Nikxel window's Organization side: one call to the org API as this device, any method.
    /// Only these routes; the page can't reach anything else with the token. (0, nil) when unreachable.
    static let orgRoutes = #"^/api/(org(/leave|/owner)?|me/orgs|roles(/[\w-]+)?|members(/[\w-]+)?|invites|projects(/[\w-]+(/members/[\w-]+|/meetings/[^/?#]+)?)?|shared/mine|summaries/mine/\d{4}-\d\d-\d\d|pairing-code)$"#
    static func orgRequest(method: String, path: String, body: Any?) -> (status: Int, data: Any?) {
        guard ["GET", "POST", "PATCH", "PUT", "DELETE"].contains(method),
              path.range(of: orgRoutes, options: .regularExpression) != nil,
              let tok = token, let r = send(method, path, body, tok) else { return (0, nil) }
        return (r.status, r.data.flatMap { try? JSONSerialization.jsonObject(with: $0, options: .fragmentsAllowed) })
    }

    /// Forgets the active profile's pairing and the team's names cached for tags; other profiles keep theirs.
    static func unpair() {
        guard let p = Profiles.active else { return }
        for f in [tokenFile(p.id), projectsFile(p.id), projectFeedFile(p.id)] { try? FileManager.default.removeItem(atPath: f) }
        var q = p; q.orgId = nil; q.orgName = nil; Profiles.upsert(q)
    }

    static let httpPost: Poster = { path, body, bearer in
        httpSend(path, body, bearer).flatMap { (200..<300).contains($0.status) ? $0.data : nil }
    }

    /// Pairs profile `profileId` (the active one when the code was typed, captured then).
    static func pair(_ code: String, for profileId: String? = Profiles.active?.id, post: Poster = httpPost, get: Getter = httpGet) -> Bool {
        let c = code.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !c.isEmpty, let pid = profileId, let data = post("/api/pair", ["code": c], nil),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let tok = obj["deviceToken"] as? String else { return false }
        guard save(token: tok, for: pid) else { return false }
        fillOrg(pid, get: get)
        return true
    }

    /// "Sign in with Google" in the Organization side: Google's ID token (who the user is) for a
    /// device token, in place of a pairing code. The ID token is all that's sent; the Gmail and
    /// Calendar tokens it came with stay in ~/.nikxel. nil when connected, else what to tell them.
    /// `extra` starts an organization ({org_name}) or joins one ({invite}) when the account isn't in one yet.
    /// The token goes to profile `profileId`: the one that started the sign-in, not whichever is active when it answers.
    static func signIn(idToken: String, extra: [String: String] = [:], for profileId: String, send: StatusPoster = httpSend, get: Getter = httpGet) -> String? {
        guard let r = send("/api/auth/app", extra.merging(["id_token": idToken, "name": Profiles.ownerName]) { $1 }, nil) else { return "Couldn’t reach your organization’s server. Check your internet, then try again." }
        let obj = r.data.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
        if r.status == 403 { return "Your Google account isn’t in an organization yet. Start one below, or paste an invite link from your admin." }
        if r.status == 404 { return "That invite link doesn’t work any more. Ask your admin for a new one." }
        if r.status == 503 { return "Your organization’s server isn’t set up for Google sign-in yet. Use a pairing code for now." }
        guard (200..<300).contains(r.status), let tok = obj?["deviceToken"] as? String,
              save(token: tok, for: profileId, org: obj?["org"] as? String, orgId: extra["org"]) else {
            return "Sign-in didn’t work" + ((obj?["error"] as? String).map { " (\($0))" } ?? "") + ". Try again."
        }
        fillOrg(profileId, get: get)
        return nil
    }

    /// Stores the token for profile `profileId` and records which org it is for. orgId is nil when unknown
    /// (a pairing code, or a new or joined org: the server returns only the name).
    private static func save(token tok: String, for profileId: String, org: String? = nil, orgId: String? = nil) -> Bool {
        guard !tok.isEmpty, var p = Profiles.all().first(where: { $0.id == profileId }) else { return false }
        let f = tokenFile(p.id)
        try? FileManager.default.createDirectory(atPath: (f as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
        guard FileManager.default.createFile(atPath: f, contents: Data(tok.utf8), attributes: [.posixPermissions: 0o600]) else { return false }
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: f)
        try? FileManager.default.removeItem(atPath: projectsFile(p.id)) // this profile's last org's project names; others keep theirs
        try? FileManager.default.removeItem(atPath: projectFeedFile(p.id))
        p.orgId = orgId; p.orgName = org ?? p.orgName; p.signedOut = nil
        Profiles.upsert(p)
        return true
    }

    // MARK: - Workspaces

    /// Before choosing: the orgs this Google account is in ([{id, name, role_name}]), so joining offers them.
    /// nil when the server can't be reached or doesn't know the token.
    static func orgs(idToken: String, send: StatusPoster = httpSend) -> (email: String, orgs: [[String: Any]])? {
        guard let r = send("/api/auth/app/orgs", ["id_token": idToken], nil), (200..<300).contains(r.status),
              let o = r.data.flatMap({ try? JSONSerialization.jsonObject(with: $0) }) as? [String: Any] else { return nil }
        return (o["email"] as? String ?? "", o["orgs"] as? [[String: Any]] ?? [])
    }

    /// "Remove from this computer": the server forgets this computer's token (the membership stays), then the
    /// workspace goes. Blocking; call off the main thread. The workspace goes even when the server can't be reached.
    @discardableResult static func removeWorkspace(_ id: String, send: StatusPoster = httpSend) -> String? {
        if let tok = token(for: id) { _ = send("/api/device/logout", [:], tok) }
        return Profiles.remove(id)
    }

    /// A declined invite stops working on the server too. Fire and forget.
    static func declineInvite(_ token: String, send: StatusPoster = httpSend) {
        guard token.range(of: "^[0-9a-f]{16,128}$", options: .regularExpression) != nil else { return }
        _ = send("/api/invites/\(token)/decline", [:], nil)
    }

    /// The user's name, edited in Nikxel, reaches every org they're signed in to. Blocking; call off the main thread.
    static func pushName(_ name: String) {
        let n = name.trimmingCharacters(in: .whitespaces)
        guard !n.isEmpty else { return }
        for p in Profiles.all() where p.signedOut == nil { if let tok = token(for: p.id) { _ = send("PUT", "/api/device/me", ["name": n], tok) } }
    }

    /// Two workspaces on one org (a pairing code on top of a sign-in, or an older build) become one: the one with an
    /// ERP, else the current, else the most recent stays, taking the other's token if it has none. Logins are kept.
    static func mergeDuplicates() {
        let groups = Dictionary(grouping: Profiles.all().filter { $0.orgId != nil }, by: { $0.orgId! }).values.filter { $0.count > 1 }
        for g in groups {
            let keep = g.first { $0.erp != nil } ?? g.first { $0.id == Profiles.active?.id } ?? g.max { ($0.lastUsed ?? 0) < ($1.lastUsed ?? 0) }!
            for p in g where p.id != keep.id {
                if token(for: keep.id) == nil, token(for: p.id) != nil { try? FileManager.default.moveItem(atPath: tokenFile(p.id), toPath: tokenFile(keep.id)) }
                if var k = Profiles.all().first(where: { $0.id == keep.id }), k.google == nil, let g = p.google { k.google = g; Profiles.upsert(k) }
                if Profiles.active?.id == p.id { Profiles.setActive(keep.id) }
                Profiles.remove(p.id, keepAccounts: true)
            }
        }
    }

    /// Fills orgId/orgName from GET /api/org with this profile's device token (paired by code, org_name, invite, or
    /// migrated), and refreshes a known org's name, so a renamed org's workspace shows its new name. Blocking; call off the main thread.
    static func fillOrg(_ profileId: String, get: Getter = httpGet) {
        guard var p = Profiles.all().first(where: { $0.id == profileId }), p.signedOut == nil, let tok = token(for: profileId),
              let o = (get("/api/org", tok).flatMap { try? JSONSerialization.jsonObject(with: $0) } as? [String: Any])?["org"] as? [String: Any],
              let id = o["id"] as? String else { return }
        let was = p
        p.orgId = id; p.orgName = (o["name"] as? String) ?? p.orgName
        if p != was { Profiles.upsert(p) }
    }

    /// The server moved this profile's device token to another org (Leave while in others): the old org id,
    /// and that org's cached project names, go; the new org is read. Blocking; call off the main thread.
    static func orgMoved(_ profileId: String, get: Getter = httpGet) {
        guard var p = Profiles.all().first(where: { $0.id == profileId }) else { return }
        for f in [projectsFile(p.id), projectFeedFile(p.id)] { try? FileManager.default.removeItem(atPath: f) }
        p.orgId = nil; Profiles.upsert(p)
        fillOrg(profileId, get: get)
    }

    /// Joins or opens a workspace as `email` (nil: the current workspace's): one of the user's orgs (`extra` {org}),
    /// a new ({org_name}) or joined ({invite}) one, or (none of those) the org the account used last. An org that
    /// already has a workspace just becomes current. The current workspace signs in itself when it's "Just me" with
    /// nothing signed in (and no other email); otherwise a new workspace is made, with its own device token (never
    /// /me/switch, which would revoke another workspace's). `identity` hands over that workspace's Google ID token
    /// (GoogleAuth.identity); on any failure a new workspace goes and the previous one is current again. Two
    /// workspaces that end up on one org (an invite to an org already joined) merge. `done`: nil, else what to say.
    static func addOrgProfile(extra: [String: String], email: String? = nil, identity: @escaping (_ profileId: String, _ done: @escaping (String?) -> Void) -> Void,
                              send: @escaping StatusPoster = httpSend, get: @escaping Getter = httpGet, done: @escaping (String?) -> Void) {
        DispatchQueue.global(qos: .userInitiated).async {
            for p in Profiles.all() { fillOrg(p.id, get: get) } // so an org entered by code, invite or migration is recognised
            DispatchQueue.main.async {
                addOrg(extra: extra, email: email, identity: identity, send: send, get: get) { err in
                    if err != nil { return done(err) }
                    DispatchQueue.global(qos: .userInitiated).async {
                        mergeDuplicates()
                        // An empty "Just me" goes once they're in an org; its email stays connected.
                        for p in Profiles.all() where p.orgId == nil && p.erp == nil && token(for: p.id) == nil && p.id != Profiles.active?.id {
                            Profiles.remove(p.id, keepAccounts: true)
                        }
                        DispatchQueue.main.async { done(nil) }
                    }
                }
            }
        }
    }

    private static func addOrg(extra: [String: String], email: String?, identity: @escaping (String, @escaping (String?) -> Void) -> Void,
                               send: @escaping StatusPoster, get: @escaping Getter, done: @escaping (String?) -> Void) {
        if let org = extra["org"], let have = Profiles.all().first(where: { $0.orgId == org }), have.signedOut == nil {
            if have.id != Profiles.active?.id { Profiles.setActive(have.id) }
            return done(nil)
        }
        guard let prev = Profiles.active else { return done("Connect this computer to your organization first.") }
        let email = email ?? (prev.google == "_pending" ? nil : prev.google)
        // Signed out of this org, or "Just me" with nothing signed in: that workspace signs in itself.
        let again = extra["org"].flatMap { o in Profiles.all().first { $0.orgId == o && $0.signedOut != nil } }
        let fresh = prev.orgId == nil && token(for: prev.id) == nil && (prev.google == nil || prev.google == email) ? prev : nil
        if let w = again ?? fresh {
            if w.google == nil, let e = email { Profiles.setGoogle(e, for: w.id) }
            if w.id != prev.id { Profiles.setActive(w.id) }
            return identity(w.id) { idToken in
                guard let idToken else { return done("Google sign-in didn’t finish. Try again.") }
                DispatchQueue.global(qos: .userInitiated).async {
                    let err = signIn(idToken: idToken, extra: extra, for: w.id, send: send, get: get)
                    DispatchQueue.main.async { done(err) }
                }
            }
        }
        let id = String(UUID().uuidString.replacingOccurrences(of: "-", with: "").prefix(8)).lowercased()
        Profiles.upsert(Profile(id: id, name: Profiles.ownerName, google: email, erp: nil, orgId: nil, orgName: nil))
        Profiles.setActive(id)
        func fail(_ msg: String) { Profiles.remove(id); Profiles.setActive(prev.id); done(msg) }
        identity(id) { idToken in
            guard let idToken else { return fail("Google sign-in didn’t finish. Try again.") }
            DispatchQueue.global(qos: .userInitiated).async {
                let err = signIn(idToken: idToken, extra: extra, for: id, send: send, get: get)
                DispatchQueue.main.async {
                    if let err { return fail(err) }
                    done(nil)
                }
            }
        }
    }

    /// The sections that are sent (work and meetings; never chats or open tasks),
    /// and the type an untagged bullet in each gets.
    static let sectionTypes = ["what you worked on": "other", "meetings": "meeting", "browsing & reading": "research", "erp tasks": "planning"]
    static let types: Set<String> = ["coding", "shipped", "meeting", "research", "learning", "writing", "review", "planning", "comms", "other"]

    /// First 12 hex of SHA-256(section + "\n" + what.lowercased()). The daily page uses it for data-id.
    /// A trailing "— open/done/unclear" is left out, so ticking a task doesn't change its id.
    static func itemID(section: String, what: String) -> String {
        let what = what.replacingOccurrences(of: #"\s+[—–-]\s*\**(done|open|unclear)\**\.?\s*$"#, with: "", options: [.regularExpression, .caseInsensitive])
        return SHA256.hash(data: Data((section + "\n" + what.lowercased()).utf8)).map { String(format: "%02x", $0) }.joined().prefix(12).description
    }

    /// Sends the day (minus `skip` ids; "headline" drops the headline) as kind "day" with `token`: the device token of the
    /// org it was opened for, taken when the request started. False on no token, no items (unless allowEmpty: retracts a sent day) or failed POST.
    static func pushDay(token: String?, summary: String, day: String, skip: Set<String>, stats: [String: Int]? = nil, allowEmpty: Bool = false, post: Poster = httpPost) -> Bool {
        guard let tok = token else { return false }
        let (headline, all) = dayItems(fromDailySummary: summary)
        let items = all.filter { !skip.contains($0.id) }.map {
            ["id": $0.id, "section": $0.section, "what": $0.what, "type": $0.type, "minutes": $0.minutes, "details": $0.details, "project": $0.project] as [String: Any]
        }
        guard !items.isEmpty || allowEmpty else { return false }
        var body: [String: Any] = ["kind": "day", "date": day, "headline": skip.contains("headline") ? "" : headline, "items": items]
        if let stats = stats, !stats.isEmpty { body["stats"] = stats } // measured tiles, so the dashboard matches the day page
        return post("/api/summaries", body, tok) != nil
    }

    /// Minutes from an owner stat value like "17h 6m", "14h", "45m" (nil if none).
    static func statMinutes(_ s: String) -> Int? {
        let ns = s as NSString, r = NSRange(location: 0, length: ns.length)
        func g(_ p: String) -> Int { (try! NSRegularExpression(pattern: p, options: .caseInsensitive)).firstMatch(in: s, range: r).map { Int(ns.substring(with: $0.range(at: 1))) ?? 0 } ?? 0 }
        let total = g(#"(\d+)\s*h"#) * 60 + g(#"(\d+)\s*m"#)
        return total > 0 ? total : nil
    }

    /// Owner `<!--stat key=value-->` tile overrides (coding/computer in minutes,
    /// meetings/messages as counts) — sent so the dashboard tiles match the page's.
    static func statsFromMarkers(_ md: String) -> [String: Int] {
        var out: [String: Int] = [:]
        let ns = md as NSString
        let re = try! NSRegularExpression(pattern: #"<!--stat\s+(coding|computer|meetings|messages)\s*=\s*([^>]*?)-->"#, options: .caseInsensitive)
        for mt in re.matches(in: md, range: NSRange(location: 0, length: ns.length)) {
            let key = ns.substring(with: mt.range(at: 1)).lowercased()
            let val = ns.substring(with: mt.range(at: 2)).trimmingCharacters(in: .whitespaces)
            if key == "meetings" || key == "messages" { if let n = Int(val) { out[key] = n } }
            else if let m = statMinutes(val) { out[key] = m }
        }
        return out
    }

    /// Blocking GET (callers are off the main thread). Returns the 2xx body, nil on any failure.
    typealias Getter = (_ path: String, _ bearer: String?) -> Data?

    static let httpGet: Getter = getter(timeout: 20)

    /// httpGet with its own timeout: the chat box's feed fetch gives up after a few seconds (the cache covers it).
    static func getter(timeout: TimeInterval) -> Getter { { path, bearer in
        send("GET", path, nil, bearer, timeout: timeout).flatMap { (200..<300).contains($0.status) ? $0.data : nil }
    } }

    struct Project: Equatable { let id, name: String }
    private static func projectsFile(_ id: String) -> String { Profiles.home + "/.nikxel/projects-\(id).json" }
    private static var activeId: String { Profiles.active?.id ?? "" }

    /// The user's dashboard projects (for [[Project]] tags and Share to project). The last good list
    /// (~/.nikxel/projects-<profileId>.json) when the dashboard can't be reached; [] when unpaired or never fetched.
    /// `profileId` picks another profile's org than the active one.
    static func projects(profileId: String? = nil, get: Getter = httpGet) -> [Project] {
        let pid = profileId ?? activeId
        guard let tok = token(for: pid) else { return [] }
        func parse(_ d: Data?) -> [Project]? {
            (d.flatMap { try? JSONSerialization.jsonObject(with: $0) } as? [[String: Any]])?.compactMap { r in
                guard let id = r["id"] as? String, let name = r["name"] as? String else { return nil }
                return Project(id: id, name: name)
            }
        }
        let d = get("/api/device/projects", tok)
        if let fresh = parse(d) {
            try? d?.write(to: URL(fileURLWithPath: projectsFile(pid)), options: .atomic)
            return fresh
        }
        return parse(FileManager.default.contents(atPath: projectsFile(pid))) ?? []
    }

    private static func projectFeedFile(_ id: String) -> String { Profiles.home + "/.nikxel/project-feed-\(id).json" }

    /// The last 14 days of the user's project work (chat context). Cached to project-feed-<profileId>.json; the cache when the
    /// dashboard can't be reached. offline is true only when neither is available; ([], false) when unpaired.
    static func projectFeed(get: Getter = httpGet) -> (feed: [[String: Any]], offline: Bool) {
        guard let tok = token else { return ([], false) }
        func parse(_ d: Data?) -> [[String: Any]]? { d.flatMap { try? JSONSerialization.jsonObject(with: $0) } as? [[String: Any]] }
        let d = get("/api/device/projects/feed?days=14", tok)
        if let fresh = parse(d) {
            try? FileManager.default.createDirectory(atPath: (projectFeedFile(activeId) as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
            try? d?.write(to: URL(fileURLWithPath: projectFeedFile(activeId)), options: .atomic)
            return (fresh, false)
        }
        if let cached = parse(FileManager.default.contents(atPath: projectFeedFile(activeId))) { return (cached, false) }
        return ([], true)
    }

    /// The chat's team context: GET /api/device/team from every organization signed in here. Only roles that read
    /// teammates' days (the owner always) get one; the rest answer 403 and are left out. Each is {org, days, people}.
    static func teams(get: Getter = httpGet) -> [[String: Any]] {
        Profiles.all().filter { $0.orgId != nil && $0.signedOut == nil }.compactMap { p in
            guard let tok = token(for: p.id) else { return nil }
            return get("/api/device/team?days=14", tok).flatMap { try? JSONSerialization.jsonObject(with: $0) } as? [String: Any]
        }
    }

    /// The meeting minutes as shared to a project: everything but the "## Client Summary" section
    /// (up to the next "## "), capped at the server's 20000 characters. Never the transcript.
    static func meetingShareBody(_ md: String) -> String {
        var skipping = false
        let kept = md.components(separatedBy: "\n").filter { line in
            if line.hasPrefix("## ") { skipping = line.dropFirst(3).trimmingCharacters(in: .whitespaces).lowercased() == "client summary" }
            return !skipping
        }.joined(separator: "\n")
        guard kept.utf16.count > 20000 else { return kept }
        return String(kept[..<kept.utf16.index(kept.utf16.startIndex, offsetBy: 20000)])
    }

    /// Sends a meeting's minutes to one of the user's projects; re-sharing the same meeting replaces it.
    /// False on no token or failed POST (404 when the user isn't on that project).
    /// `profileId` sends it to that profile's org instead of the active one.
    static func shareMeeting(projectID: String, meetingID: String, title: String, date: String, body: String, profileId: String? = nil, post: Poster = httpPost) -> Bool {
        guard let tok = profileId.map({ token(for: $0) }) ?? token,
              let id = projectID.addingPercentEncoding(withAllowedCharacters: .alphanumerics.union(CharacterSet(charactersIn: "-._~"))) else { return false }
        return post("/api/projects/\(id)/meetings", ["meeting_id": meetingID, "title": title, "date": date, "body": body], tok) != nil
    }

    struct DayItem: Equatable { let id, section, what, type: String; let minutes: Int; let details: [String]; var project = ""; var source = "" }   // source: "", "g:<email>" or "erp:<host>"

    /// Top-level bullets of every "## " section but Summary; indented bullets become details.
    /// Minutes from "1h 30m" / "45 min" / "2h" (0 if none). Headline = first paragraph of Summary.
    static func dayItems(fromDailySummary md: String) -> (headline: String, items: [DayItem]) {
        let body = #"(?:(\d+)\s*h(?:ours?|rs?)?(?:\s*(\d+)\s*m(?:in(?:ute)?s?)?)?|(\d+)\s*m(?:in(?:ute)?s?)?)"#
        let dur = try! NSRegularExpression(pattern: #"\b"# + body + #"\b"#, options: .caseInsensitive)
        // A trailing "(~45m)" estimate (optionally before a " — Done" tail or a final ".") beats any duration mentioned earlier in the text.
        let est = try! NSRegularExpression(pattern: #"\(\s*~?\s*"# + body + #"\s*\)(?=\s*(?:[—–-].*)?\.?\s*$)"#, options: .caseInsensitive)
        var section = "", headline = "", headlineDone = false
        var out: [DayItem] = []
        var open = false // last top-level bullet was kept, so indented bullets attach to it
        for line in md.components(separatedBy: "\n") {
            if line.hasPrefix("## ") { section = line.dropFirst(3).lowercased().trimmingCharacters(in: .whitespaces); open = false; continue }
            if section == "summary" {
                let t = line.trimmingCharacters(in: .whitespaces)
                if t.isEmpty { if !headline.isEmpty { headlineDone = true } } else if !headlineDone { headline += (headline.isEmpty ? "" : " ") + t }
                continue
            }
            guard let base = sectionTypes[section] else { continue }
            if line.hasPrefix("- ") || line.hasPrefix("* ") {
                open = false
                var text = String(line.dropFirst(2)).replacingOccurrences(of: "**", with: "")
                var source = ""   // a {@…} tag, wherever the model left it, is kept as `source`, not part of what
                if let r = text.range(of: #"\{@[^}]*\}"#, options: .regularExpression) { source = String(text[r].dropFirst(2).dropLast()) }
                text = text.replacingOccurrences(of: #"[ \t]*\{@[^}]*\}"#, with: "", options: .regularExpression)
                var type = base
                // Any [word] tag is hidden on the daily page, so strip it here; unknown ones keep the default type.
                if let r = text.range(of: #"^\[[a-z]+\]\s*"#, options: .regularExpression) {
                    let tag = String(text[r]).trimmingCharacters(in: CharacterSet(charactersIn: "[] "))
                    if types.contains(tag) { type = tag }
                    text.removeSubrange(r)
                }
                // Then an optional [[ERP project]] tag.
                var project = ""
                if let r = text.range(of: #"^\[\[([^\]]+?)\]\]\s*"#, options: .regularExpression) {
                    project = String(text[r].dropFirst(2).prefix(while: { $0 != "]" })).trimmingCharacters(in: .whitespaces)
                    text.removeSubrange(r)
                }
                var minutes = 0
                let ns = text as NSString
                let all = NSRange(location: 0, length: ns.length)
                if section != "erp tasks", let m = est.firstMatch(in: text, range: all) ?? dur.firstMatch(in: text, range: all) {
                    func g(_ i: Int) -> Int { m.range(at: i).location == NSNotFound ? 0 : Int(ns.substring(with: m.range(at: i))) ?? 0 }
                    minutes = g(1) * 60 + g(2) + g(3)
                    text = ns.replacingCharacters(in: m.range, with: "")
                }
                let what = text.replacingOccurrences(of: "~", with: "").replacingOccurrences(of: "()", with: "")
                    .replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
                    .replacingOccurrences(of: #" \.$"#, with: ".", options: .regularExpression)
                    .trimmingCharacters(in: CharacterSet(charactersIn: " —-–:,;"))
                let low = what.lowercased()
                if what.count < 3 || isNone(low) || low.hasPrefix("none today") || low.hasPrefix("nothing") || low.hasPrefix("no calls") || low.hasPrefix("no tasks") { continue }
                out.append(DayItem(id: itemID(section: section, what: what), section: section, what: what, type: type, minutes: minutes, details: [], project: project, source: source))
                open = true
            } else if open, line.hasPrefix(" ") || line.hasPrefix("\t") {
                var d = line.trimmingCharacters(in: .whitespaces)
                guard d.hasPrefix("- ") || d.hasPrefix("* ") else { continue }
                d = String(d.dropFirst(2)).replacingOccurrences(of: "**", with: "")
                let last = out.removeLast()
                out.append(DayItem(id: last.id, section: last.section, what: last.what, type: last.type, minutes: last.minutes, details: last.details + [d], project: last.project, source: last.source))
            }
        }
        return (headline, out)
    }

    /// Items whose source the active profile doesn't own but another profile does: unticked the first time a day is sent to
    /// this org. `meetingSources` (the day's `<!--meeting-sources-->` marker) fails closed: when any of the day's meetings
    /// was another profile's, untagged meeting items start unticked too (the model may have dropped their tag).
    /// Other untagged items, and sources no profile owns, stay ticked.
    static func defaultSkip(_ items: [DayItem], meetingSources: [String] = [], for me: String? = Profiles.active?.id) -> [String] {
        func other(_ s: String) -> Bool { !s.isEmpty && (Profiles.owner(source: s).map { $0.id != me } ?? false) }
        let unsure = meetingSources.contains(where: other)
        return items.filter { other($0.source) || (unsure && $0.section == "meetings" && $0.source.isEmpty) }.map(\.id)
    }

    /// The hidden line DayLogger adds to a day's .md: every Google account the day's meetings came from
    /// ("g:<email>"), written by the app, not the model. Empty when no meeting had one.
    static func meetingSourcesMarker(_ sources: [String]) -> String {
        let u = sources.reduce(into: [String]()) { if !$0.contains($1) { $0.append($1) } }
        return u.isEmpty ? "" : "\n<!--meeting-sources \(u.joined(separator: ","))-->\n"
    }

    /// An edited day keeps the meeting-sources line the model may have dropped.
    static func keepMeetingSources(from old: String, in new: String) -> String {
        meetingSources(new).isEmpty ? new + meetingSourcesMarker(meetingSources(old)) : new
    }

    static func meetingSources(_ md: String) -> [String] {
        guard let r = md.range(of: #"<!--meeting-sources [^>]*-->"#, options: .regularExpression) else { return [] }
        return md[r].dropFirst(20).dropLast(3).split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    }

    /// The tiles sent with a day: meetings and their minutes from the ticked meeting items (an owner <!--stat--> marker
    /// still wins for the count); coding/computer/messages (`today`) only while the "stats" row is ticked.
    static func sentStats(markers: [String: Int], items: [DayItem], skip: Set<String>, today: [String: Int]) -> [String: Int] {
        var s = markers
        let meets = items.filter { $0.section == "meetings" && !skip.contains($0.id) }
        if !meets.isEmpty { s["meetings"] = markers["meetings"] ?? meets.count; s["meetingMinutes"] = meets.reduce(0) { $0 + $1.minutes } }
        if skip.contains("stats") { for k in ["coding", "computer", "messages"] { s[k] = nil } }
        else { for (k, v) in today where s[k] == nil { s[k] = v } }
        return s
    }

    /// Same rule as NoteExporter.isNone (kept local so this file stands alone).
    private static func isNone(_ low: String) -> Bool {
        low == "none" || low == "none." || low.hasPrefix("none —") || low.hasPrefix("none -")
    }
}
