import CryptoKit
import Foundation
import Observation

/// The shared side of Nikxel, as on the desktop's Organization pages (DashboardPage.swift's org-* views):
/// the organization, your projects and the minutes your teammates shared to them day by day, and
/// everything you shared (with Unshare). Also the project feed and team days the desktop chat reads
/// (CloudSync.projectFeed / teams, ChatContext.projectBlocks / teamBlock). Android's Org.kt does the same.
/// Everything here comes from the server with this iPhone's device token; nothing is sent but what the user picks.
@MainActor @Observable
final class Org {
    static let shared = Org()

    struct Person: Hashable { let id: String; let name: String }
    struct Project: Identifiable, Hashable { let id: String; let name: String; let members: [Person]; let lastActivity: String? }
    struct Meeting: Identifiable, Hashable { let id: String; let title: String; let body: String; let userId: String; let name: String? }
    struct Line: Hashable { let what: String; let name: String? }
    struct Day: Identifiable, Hashable { let date: String; let meetings: [Meeting]; let items: [Line]; var id: String { date } }
    struct Page { let project: Project; let description: String; let canManage: Bool; let days: [Day] }
    struct MyMeeting: Identifiable, Hashable {
        let projectId: String; let projectName: String; let meetingId: String; let title: String; let date: String
        var id: String { projectId + "/" + meetingId }
    }
    struct State {
        let orgName: String, myId: String, role: String, roleName: String, perms: [String]
        let people: Int, projects: [Project], sharedMeetings: [MyMeeting], sharedDays: [String]
        func can(_ perm: String) -> Bool { role == "owner" || perms.contains(perm) }
        var mine: [Project] { projects.filter { $0.members.contains { $0.id == myId } } }
    }

    var state: State?
    var error: String?
    var loading = false
    /// "Saving…", then what happened, like the desktop's note line.
    var note: String?

    private var account: Account { Account.shared }

    private func err(_ r: Account.Reply?) -> String {
        guard let r else { return "Couldn't reach your organization. Check your internet, then try again." }
        if r.status == 401 { account.signOut(); return "This iPhone isn't connected to your organization any more. Sign in again in Settings." }
        if r.status == 403 { return "Your role can't do that." }
        if let e = r.obj?["error"] as? String, !e.isEmpty { return e }
        return "The server said \(r.status)."
    }

    private static func str(_ o: [String: Any], _ k: String) -> String? { (o[k] as? String).flatMap { $0.isEmpty ? nil : $0 } }
    private static func objects(_ v: Any?) -> [[String: Any]] { v as? [[String: Any]] ?? [] }
    private static func people(_ v: Any?) -> [Person] {
        objects(v).map { Person(id: $0["user_id"] as? String ?? "", name: str($0, "name") ?? str($0, "email") ?? "Someone") }
    }
    static func enc(_ s: String) -> String { s.addingPercentEncoding(withAllowedCharacters: .alphanumerics.union(CharacterSet(charactersIn: "-._~"))) ?? s }

    /// GET /api/org, then members, projects, shared and roles, like the desktop's orgLoad + orgFetch.
    func load() async {
        guard account.signedIn, !loading else { return }
        loading = true; error = nil
        defer { loading = false }
        let o = await account.call("GET", "/api/org")
        guard let o, o.ok else { error = err(o); return }
        guard let org = o.obj?["org"] as? [String: Any] else { error = "Your account isn't in an organization yet. Ask an admin for an invite."; return }
        await account.fillOrg()
        let me = o.obj?["me"] as? [String: Any] ?? [:]
        let acct = account
        async let members = acct.call("GET", "/api/members")
        async let projects = acct.call("GET", "/api/projects")
        async let shared = acct.call("GET", "/api/shared/mine")
        async let roles = acct.call("GET", "/api/roles")
        let (m, p, s, r) = await (members, projects, shared, roles)
        let role = me["role"] as? String ?? ""
        let roleName = Self.objects(r?.json).first { $0["key"] as? String == role }.flatMap { Self.str($0, "name") }
            ?? (role.isEmpty ? "Member" : role.prefix(1).uppercased() + role.dropFirst())
        let sh = s?.obj ?? [:]
        state = State(
            orgName: org["name"] as? String ?? "", myId: me["user_id"] as? String ?? "", role: role, roleName: roleName,
            perms: me["perms"] as? [String] ?? [],
            people: (m?.json as? [Any])?.count ?? 0,
            projects: Self.objects(p?.json).map {
                Project(id: $0["id"] as? String ?? "", name: $0["name"] as? String ?? "", members: Self.people($0["members"]), lastActivity: Self.str($0, "last_activity"))
            }.sorted { $0.name.lowercased() < $1.name.lowercased() },
            sharedMeetings: Self.objects(sh["meetings"]).map {
                MyMeeting(projectId: $0["project_id"] as? String ?? "", projectName: $0["project_name"] as? String ?? "",
                          meetingId: $0["meeting_id"] as? String ?? "", title: $0["title"] as? String ?? "", date: $0["date"] as? String ?? "")
            },
            sharedDays: Self.objects(sh["days"]).compactMap { $0["date"] as? String })
    }

    /// One project's page: its people and what was shared to it, newest day first.
    func page(_ id: String) async throws -> Page {
        let r = await account.call("GET", "/api/projects/\(Self.enc(id))")
        guard let r, r.ok, let p = r.obj?["project"] as? [String: Any] else { throw AppError(err(r)) }
        let days = Self.objects(r.obj?["days"]).map { d in
            Day(date: d["date"] as? String ?? "",
                meetings: Self.objects(d["meetings"]).map { Meeting(id: $0["id"] as? String ?? "", title: $0["title"] as? String ?? "", body: $0["body"] as? String ?? "",
                                                                   userId: $0["user_id"] as? String ?? "", name: Self.str($0, "name")) },
                items: Self.objects(d["items"]).map { Line(what: $0["what"] as? String ?? "", name: Self.str($0, "name")) })
        }.filter { !$0.meetings.isEmpty || !$0.items.isEmpty }
        return Page(project: Project(id: p["id"] as? String ?? id, name: p["name"] as? String ?? "", members: Self.people(p["members"]), lastActivity: nil),
                    description: p["description"] as? String ?? "", canManage: p["can_manage"] as? Bool ?? false, days: days)
    }

    /// Takes a set of minutes off a project (yours, or anyone's for a role that sees every project).
    @discardableResult
    func unshare(project: String, meeting: String) async -> Bool {
        note = "Saving…"
        return await change(account.call("DELETE", "/api/projects/\(Self.enc(project))/meetings/\(Self.enc(meeting))"), done: "Unshared.")
    }

    /// Deletes a day you sent from the server.
    @discardableResult
    func deleteDay(_ date: String) async -> Bool {
        note = "Saving…"
        let ok = await change(account.call("DELETE", "/api/summaries/mine/\(Self.enc(date))"), done: "Deleted.")
        if ok { DaySend.forget(date) }
        return ok
    }

    private func change(_ r: Account.Reply?, done: String) async -> Bool {
        note = r?.ok == true ? done : err(r)
        await load()
        return r?.ok == true
    }

    // MARK: Chat context, as the desktop chat reads it

    private var feed: [[String: Any]]?
    private var team: [String: Any]?

    private func cache(_ kind: String) -> URL { Paths.support.appendingPathComponent("org-\(kind).json") }

    /// Fetches the project feed and (for roles that read teammates' days) the team, quickly; the last ones on a slow network.
    func refreshForChat() async {
        guard account.signedIn else { feed = nil; team = nil; return }
        let acct = account
        let job = Task { () -> (Account.Reply?, Account.Reply?) in
            async let f = acct.call("GET", "/api/device/projects/feed?days=14")
            async let t = acct.call("GET", "/api/device/team?days=14")
            return await (f, t)
        }
        let timeout = Task { try? await Task.sleep(for: .seconds(4)); job.cancel() }
        let (f, t) = await job.value
        timeout.cancel()
        if let list = f?.json as? [[String: Any]] {
            feed = list
            if let d = try? JSONSerialization.data(withJSONObject: list) { try? d.write(to: cache("feed"), options: .atomic) }
        }
        if let t, t.ok, let obj = t.obj {
            team = obj
            if let d = try? JSONSerialization.data(withJSONObject: obj) { try? d.write(to: cache("team"), options: .atomic) }
        } else if t?.status == 403 {
            team = nil; try? FileManager.default.removeItem(at: cache("team"))
        }
        if feed == nil { feed = (try? Data(contentsOf: cache("feed"))).flatMap { try? JSONSerialization.jsonObject(with: $0) as? [[String: Any]] } }
        if team == nil { team = (try? Data(contentsOf: cache("team"))).flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] } }
    }

    private static func hm(_ m: Int) -> String { m >= 60 ? "\(m / 60)h" + (m % 60 > 0 ? " \(m % 60)m" : "") : "\(m)m" }

    /// The project feed and the team for the chat's briefing, cut to `budget` characters; empty when signed out.
    func chatBlock(budget: Int) -> String {
        guard account.signedIn else { return "" }
        var out: [String] = []
        if let t = team {
            var lines = ["### team: \(t["org"] as? String ?? "") (everyone in this organization, with the days they sent from Nikxel, last \(t["days"] as? Int ?? 14) days. " +
                         "A day reaches you only when its owner sends it: no days means no data, not no work. Productivity: use the measured time and what they did; never guess)"]
            for p in Self.objects(t["people"]) {
                let email = p["email"] as? String ?? "", name = Self.str(p, "name") ?? email
                let projects = p["projects"] as? [String] ?? [], days = Self.objects(p["days"])
                let head = "**\(name)** (\(email), \(Self.str(p, "role") ?? "member")) · projects: \(projects.isEmpty ? "none" : projects.joined(separator: ", "))"
                guard !days.isEmpty else {
                    lines.append(head + " · sent no day in this window" + (Self.str(p, "last_sent").map { " (last sent \($0))" } ?? " (never sent one)"))
                    continue
                }
                lines.append(head + " · sent \(days.count) day\(days.count == 1 ? "" : "s")")
                for d in days {
                    lines.append("- \(d["date"] as? String ?? "")" + (Self.str(d, "headline").map { ": " + $0 } ?? ""))
                    for i in Self.objects(d["items"]) {
                        let proj = Self.str(i, "project").map { "[\($0)] " } ?? ""
                        let min = (i["minutes"] as? Int).flatMap { $0 > 0 ? " (\(Self.hm($0)))" : nil } ?? ""
                        lines.append("  - " + proj + (i["what"] as? String ?? "") + min)
                    }
                }
            }
            out.append(lines.joined(separator: "\n"))
        }
        for p in feed ?? [] {
            guard let name = p["name"] as? String else { continue }
            for d in Self.objects(p["days"]) {
                var lines: [String] = []
                for m in Self.objects(d["meetings"]) {
                    lines.append("Meeting: \(m["title"] as? String ?? "")" + (Self.str(m, "name").map { " (\($0))" } ?? "") + "\n" + (m["body"] as? String ?? ""))
                }
                for i in Self.objects(d["items"]) { lines.append("- " + (i["what"] as? String ?? "") + (Self.str(i, "name").map { " (\($0))" } ?? "")) }
                if !lines.isEmpty { out.append("### project: \(name), \(d["date"] as? String ?? "") (shared by teammates)\n" + lines.joined(separator: "\n")) }
            }
        }
        guard !out.isEmpty else { return "" }
        let org = account.orgName.isEmpty ? "team dashboard" : account.orgName
        return "Your organization (\(org)): what your teammates shared, from the Nikxel server.\n\n" + String(out.joined(separator: "\n\n").prefix(budget))
    }
}

/// Send my day: the day page's work and meetings go to the organization as kind "day", after the user
/// unticks anything they'd rather keep. CloudSync.dayItems / itemID / pushDay and PageShare's sent record
/// (daily/<day>.sent.json), carried over from the Mac. Never chats or open tasks.
@MainActor
enum DaySend {
    struct Item: Identifiable, Hashable { let id: String; let section: String; let what: String; let type: String; let minutes: Int; let details: [String]; let project: String }

    /// The sections that are sent, and the type an untagged bullet in each gets. The iPhone's "Done" is the Mac's "What you worked on".
    static let sectionTypes = ["what you worked on": "other", "done": "other", "meetings": "meeting", "browsing & reading": "research", "erp tasks": "planning"]
    static let types: Set<String> = ["coding", "shipped", "meeting", "research", "learning", "writing", "review", "planning", "comms", "other"]

    /// First 12 hex of SHA-256(section + "\n" + what.lowercased()), without a trailing "— open/done/unclear". Same ids as the desktop.
    static func itemID(section: String, what: String) -> String {
        let what = what.replacingOccurrences(of: #"\s+[—–-]\s*\**(done|open|unclear)\**\.?\s*$"#, with: "", options: [.regularExpression, .caseInsensitive])
        return String(SHA256.hash(data: Data((section + "\n" + what.lowercased()).utf8)).map { String(format: "%02x", $0) }.joined().prefix(12))
    }

    private static func isNone(_ low: String) -> Bool {
        low == "none" || low == "none." || low.hasPrefix("none —") || low.hasPrefix("none -")
    }

    /// The headline (the Summary's first paragraph) and the items that would be sent.
    static func items(_ md: String) -> (headline: String, items: [Item]) {
        let body = #"(?:(\d+)\s*h(?:ours?|rs?)?(?:\s*(\d+)\s*m(?:in(?:ute)?s?)?)?|(\d+)\s*m(?:in(?:ute)?s?)?)"#
        let dur = try! NSRegularExpression(pattern: #"\b"# + body + #"\b"#, options: .caseInsensitive)
        let est = try! NSRegularExpression(pattern: #"\(\s*~?\s*"# + body + #"\s*\)(?=\s*(?:[—–-].*)?\.?\s*$)"#, options: .caseInsensitive)
        var section = "", headline = "", headlineDone = false
        var out: [Item] = []
        var open = false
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
                text = text.replacingOccurrences(of: #"[ \t]*\{@[^}]*\}"#, with: "", options: .regularExpression)
                var type = base
                if let r = text.range(of: #"^\[[a-z]+\]\s*"#, options: .regularExpression) {
                    let tag = String(text[r]).trimmingCharacters(in: CharacterSet(charactersIn: "[] "))
                    if types.contains(tag) { type = tag }
                    text.removeSubrange(r)
                }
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
                out.append(Item(id: itemID(section: section, what: what), section: section, what: what, type: type, minutes: minutes, details: [], project: project))
                open = true
            } else if open, line.hasPrefix(" ") || line.hasPrefix("\t") {
                var d = line.trimmingCharacters(in: .whitespaces)
                guard d.hasPrefix("- ") || d.hasPrefix("* ") else { continue }
                d = String(d.dropFirst(2)).replacingOccurrences(of: "**", with: "")
                let last = out.removeLast()
                out.append(Item(id: last.id, section: last.section, what: last.what, type: last.type, minutes: last.minutes, details: last.details + [d], project: last.project))
            }
        }
        return (headline.replacingOccurrences(of: "**", with: "").trimmingCharacters(in: .whitespaces), out)
    }

    struct Sent { let skip: Set<String>; let sentAt: Date }

    private static func file(_ date: String) -> URL { DayReview.dir.appendingPathComponent("\(date).sent.json") }

    /// What was sent for this day to this organization (skip set and when), or nil.
    static func sent(_ date: String) -> Sent? {
        guard let data = try? Data(contentsOf: file(date)),
              let o = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              o["org"] as? String == Account.shared.orgId else { return nil }
        return Sent(skip: Set(o["skip"] as? [String] ?? []), sentAt: Date(timeIntervalSince1970: o["sentAt"] as? Double ?? 0))
    }

    static func forget(_ date: String) { try? FileManager.default.removeItem(at: file(date)) }

    /// Sends the day minus `skip` ("headline" drops the headline). nil when sent, else what to tell the user.
    static func send(date: String, md: String, skip: Set<String>) async -> String? {
        let account = Account.shared
        guard account.signedIn else { return "Sign in to your Nikxel account in Settings first." }
        let (headline, all) = items(md)
        let resend = sent(date) != nil
        let items = all.filter { !skip.contains($0.id) }
        if items.isEmpty && !resend { return "Nothing left to send." }
        var body: [String: Any] = ["kind": "day", "date": date, "headline": skip.contains("headline") ? "" : headline,
                                   "items": items.map { ["id": $0.id, "section": $0.section, "what": $0.what, "type": $0.type, "minutes": $0.minutes, "details": $0.details, "project": $0.project] as [String: Any] }]
        // Measured tiles the desktop sends; the iPhone only knows how many meetings are ticked.
        let meetings = items.filter { $0.section == "meetings" }.count
        if meetings > 0 { body["stats"] = ["meetings": meetings] }
        let r = await account.call("POST", "/api/summaries", body)
        if r?.status == 401 { account.signOut(); return "This iPhone was disconnected from your organization. Sign in again in Settings." }
        guard let r, r.ok else { return r == nil ? "Couldn't reach the dashboard. Try again." : "It didn't send (error \(r!.status)). Try again." }
        let record: [String: Any] = ["org": account.orgId, "skip": Array(skip), "sentAt": Date().timeIntervalSince1970]
        if let d = try? JSONSerialization.data(withJSONObject: record) { try? d.write(to: file(date), options: .atomic) }
        return nil
    }
}
