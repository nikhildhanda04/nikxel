import Foundation

/// "Share to project" on a meeting page (PageShare /projects and /share-project).
/// Sends the minutes beside the page (<stem>.md, minus its Client Summary) to one
/// of the user's dashboard projects. Mirrors projectShare.ts.
enum ProjectShare {
    /// What a share of the minutes page `file` sends: the stem is the meeting id,
    /// the "# " line the title, the stem's stamp (NoteName) the date.
    /// nil when the page isn't saved meeting minutes.
    static func meeting(_ file: URL) -> (id: String, title: String, date: String, body: String)? {
        guard file.deletingLastPathComponent().lastPathComponent == "meetings",
              let md = try? String(contentsOf: file.deletingPathExtension().appendingPathExtension("md"), encoding: .utf8) else { return nil }
        let stem = file.deletingPathExtension().lastPathComponent
        let title = md.components(separatedBy: "\n").first { $0.hasPrefix("# ") }
            .map { $0.dropFirst(2).trimmingCharacters(in: .whitespaces) } ?? ""
        return (stem, String((title.isEmpty ? "Meeting" : title).prefix(200)), String(NoteName.stamp(stem).prefix(10)), CloudSync.meetingShareBody(md))
    }

    /// A profile's org id for OrgRecord keys: filled from /api/org when missing (blocking, call off main);
    /// "_" when it still can't be resolved (offline).
    static func orgKey(_ p: Profile?) -> String {
        guard let p = p else { return OrgRecord.unknown }
        CloudSync.fillOrg(p.id)
        return Profiles.all().first { $0.id == p.id }?.orgId ?? OrgRecord.unknown
    }

    /// The org an old-shape sent/shared file belongs to: the migrated (first) profile's.
    static func legacyOrgKey() -> String { orgKey(Profiles.all().first) }

    /// `project` nil: {paired, orgs, org, body}: every organization signed in here ({id, name, projects, suggested, why,
    /// sent}), `org` the one to show first (the meeting's own calendar account's, else the first), body exactly what
    /// Push sends. Otherwise sends to that project in workspace `org` (nil: the meeting's own). Answers through
    /// `later`, off the listener queue (both can block 20s).
    static func handle(project: String?, org orgId: String? = nil, file: URL, later: @escaping ([String: Any]) -> Void) {
        guard let m = meeting(file) else { return later(["error": "Only saved meeting minutes can be shared to a project."]) }
        let sentURL = file.deletingPathExtension().appendingPathExtension("shared.json")
        // The meeting's own profile (its calendar account's), not whichever is open now.
        let own = GoogleSync.profile(forNoteAt: file.deletingPathExtension().appendingPathExtension("md"))
        DispatchQueue.global().async {
            let legacy = legacyOrgKey()
            let signedIn = Profiles.all().filter { $0.orgId != nil && $0.signedOut == nil && CloudSync.token(for: $0.id) != nil }
            guard let project = project else {
                let picks = Picks.load()
                let orgs: [[String: Any]] = signedIn.map { p in
                    let projects = CloudSync.projects(profileId: p.id)
                    let sent = OrgRecord.read(sentURL, org: orgKey(p), legacyOrg: legacy)
                    let pick = suggest(projects, title: m.title, body: m.body, picks: picks)
                    return ["id": p.id, "name": p.title, "projects": projects.map { ["id": $0.id, "name": $0.name] },
                            "suggested": (sent?["project"] as? String) ?? pick?.id ?? NSNull(), "why": sent == nil ? pick?.why ?? "" : "", "sent": sent ?? NSNull()]
                }
                let first = signedIn.first { $0.id == own?.id } ?? signedIn.first
                return later(["paired": !signedIn.isEmpty, "orgs": orgs, "org": first?.id ?? NSNull(), "body": m.body])
            }
            guard let profile = signedIn.first(where: { $0.id == (orgId ?? own?.id) }) else { return later(["error": "Sign in to that organization first, under Organization in the Nikxel window."]) }
            guard !project.isEmpty else { return later(["error": "Pick a project."]) }
            let ok = CloudSync.shareMeeting(projectID: project, meetingID: m.id, title: m.title, date: m.date, body: m.body, profileId: profile.id)
            cblog("ProjectShare: \(m.id) → \(project): \(ok ? "sent" : "failed")")
            guard ok else { return later(["error": "Couldn't push it. Check you're still on that project, then try again."]) }
            // Where it went (this page shows it), and what to suggest next time.
            let name = CloudSync.projects(profileId: profile.id).first { $0.id == project }?.name ?? ""
            let sent: [String: Any] = ["project": project, "name": name, "at": Date().timeIntervalSince1970]
            OrgRecord.write(sentURL, org: orgKey(profile), legacyOrg: legacy, record: sent)
            var picks = Picks.load(); picks.last = project; picks.titles[seriesKey(m.title)] = project; picks.save()
            later(["ok": true, "sent": sent])
        }
    }

    // MARK: - Which project a meeting is from

    /// What the user picked before: the last project, and one per meeting title (a weekly call goes
    /// where it went last week). ~/.nikxel/project-picks.json.
    struct Picks: Codable {
        var last: String?
        var titles: [String: String] = [:]
        static var file = URL(fileURLWithPath: NSHomeDirectory() + "/.nikxel/project-picks.json")
        static func load() -> Picks { (try? Data(contentsOf: file)).flatMap { try? JSONDecoder().decode(Picks.self, from: $0) } ?? Picks() }
        func save() { try? JSONEncoder().encode(self).write(to: Self.file, options: .atomic) }
    }

    /// A meeting title without its dates and numbers, so "Weekly sync 12 Nov" and "Weekly sync 19 Nov" match.
    static func seriesKey(_ title: String) -> String {
        title.lowercased().replacingOccurrences(of: #"[^a-z]+"#, with: " ", options: .regularExpression)
            .replacingOccurrences(of: #"\b(jan|feb|mar|apr|may|jun|jul|aug|sep|oct|nov|dec)[a-z]*\b"#, with: " ", options: .regularExpression)
            .split(separator: " ").joined(separator: " ")
    }

    /// The project these minutes are most likely about, and why: where a meeting with this title went
    /// before (the user's own pick wins); else the one named most in the title and minutes (the title
    /// counts three times); else the last project used. nil: no idea, the user picks.
    /// ponytail: name matching, not a model; ask the agent if suggestions miss too often.
    static func suggest(_ projects: [CloudSync.Project], title: String, body: String, picks: Picks) -> (id: String, why: String)? {
        let ids = Set(projects.map(\.id))
        if let id = picks.titles[seriesKey(title)], ids.contains(id) { return (id, "Where this meeting went last time.") }
        let text = " " + ([title, title, title, body].joined(separator: " ").lowercased()
            .replacingOccurrences(of: #"[^\p{L}\p{N}]+"#, with: " ", options: .regularExpression)) + " "
        func count(_ w: String) -> Int { text.components(separatedBy: " " + w + " ").count - 1 }
        let common: Set = ["project", "projects", "app", "team", "the", "and", "for", "with", "new", "client", "meeting", "website", "dashboard"]
        let scored = projects.map { p -> (CloudSync.Project, Int) in
            let name = p.name.lowercased().replacingOccurrences(of: #"[^\p{L}\p{N}]+"#, with: " ", options: .regularExpression)
                .trimmingCharacters(in: .whitespaces)
            let words = name.split(separator: " ").map(String.init).filter { $0.count >= 4 && !common.contains($0) }
            // Each distinctive word it's said, plus a bonus when a two-word-or-longer name is said whole.
            return (p, words.map(count).reduce(0, +) + (name.contains(" ") ? count(name) * 2 : 0))
        }
        if let best = scored.max(by: { $0.1 < $1.1 }), best.1 > 0, scored.filter({ $0.1 == best.1 }).count == 1 {
            return (best.0.id, "It’s named in these minutes.")
        }
        if let id = picks.last, ids.contains(id) { return (id, "The project you used last.") }
        return nil
    }
}
