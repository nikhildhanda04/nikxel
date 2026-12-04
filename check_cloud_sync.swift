// Runnable check for CloudSync (pure parser, stable id, no-token no-op, pair stores 0600 token).
//   swiftc -parse-as-library -target arm64-apple-macos15.0 -o /tmp/ccs src/CloudSync.swift src/Profiles.swift check_cloud_sync.swift && /tmp/ccs
import Foundation

@main struct Check {
    static func main() {
        let tmp = NSTemporaryDirectory() + "nikxel-cs-" + UUID().uuidString
        try? FileManager.default.createDirectory(atPath: tmp, withIntermediateDirectories: true)
        setenv("HOME", tmp, 1); setenv("CFFIXED_USER_HOME", tmp, 1)
        var fails = 0
        func check(_ ok: Bool, _ what: String) { if !ok { fails += 1; print("FAIL: \(what)") } else { print("ok: \(what)") } }
        if NSHomeDirectory() != tmp { print("not sandboxed"); exit(1) }

        let md = "## Summary\nBig day on the dashboard.\n\n## What you worked on\n- [coding] **Fixed typing lag** — 1h 30m\n  - found the missing tap re-enable\n- Planning Q4 ~2h\n\n## Meetings\n- 10:30 — Standup 15m\n- None today.\n\n## WhatsApp\n- No calls today.\n- Ravi asked you to send the deck — open\n\n## Open tasks\n- Send deck — for Ravi — open"
        let (headline, items) = CloudSync.dayItems(fromDailySummary: md)
        check(headline == "Big day on the dashboard.", "headline")
        check(items.count == 3, "work + meetings only: \(items.count)")
        check(items.first == CloudSync.DayItem(id: items.first?.id ?? "", section: "what you worked on", what: "Fixed typing lag", type: "coding", minutes: 90, details: ["found the missing tap re-enable"], project: ""), "item 0")
        check(items.count > 1 && items[1].type == "other" && items[1].minutes == 120, "untagged -> other, 2h")
        check(items.contains { $0.section == "meetings" && $0.type == "meeting" }, "meeting type")
        check(!items.contains { ["whatsapp", "open tasks"].contains($0.section) }, "chats and open tasks never sent")
        check(items.first?.id.count == 12 && items == CloudSync.dayItems(fromDailySummary: md).items, "stable 12-hex id")
        check(CloudSync.itemID(section: "a", what: "X") == CloudSync.itemID(section: "a", what: "x") && CloudSync.itemID(section: "a", what: "x") != CloudSync.itemID(section: "b", what: "x"), "id per section, case-insensitive")

        check(CloudSync.itemID(section: "open tasks", what: "Send deck — for Ravi — open") == CloudSync.itemID(section: "open tasks", what: "Send deck — for Ravi — done"), "id ignores the status tail")
        let (h2, i2) = CloudSync.dayItems(fromDailySummary: "## Summary\nLine one\nline two.\n\nignored\n\n## What you worked on\n- [gaming] Played chess")
        check(h2 == "Line one line two.", "wrapped headline: \(h2)")
        check(i2.first?.what == "Played chess" && i2.first?.type == "other", "unknown tag stripped, type other")
        let pm = CloudSync.dayItems(fromDailySummary: "## What you worked on\n- [coding] [[Produce POS]] Fixed sign-out 1h\n- [other] No project here\n\n## ERP tasks\n- [[Produce POS]] Sign-out button — In Progress (due 2026-11-25)\n- [[A ]] weird]] name]] Task — Done").items
        check(pm.count == 4 && pm[0].project == "Produce POS" && pm[0].what == "Fixed sign-out" && pm[0].minutes == 60 && pm[0].type == "coding", "project tag after type tag")
        check(pm.count == 4 && pm[1].project == "", "no project -> empty")
        check(pm.count == 4 && pm[2].section == "erp tasks" && pm[2].type == "planning" && pm[2].project == "Produce POS" && pm[2].what == "Sign-out button — In Progress (due 2026-11-25)", "erp tasks item")
        check(pm.count == 4 && pm[3].project == "A", "odd project name: \(pm.count == 4 ? pm[3].project : "")")

        let est = CloudSync.dayItems(fromDailySummary: "## What you worked on\n- Debugged after the 2h meeting with Ravi (~45m)\n- Wrote report (~1h 20m).\n- Fixed login 30m — Done\n\n## ERP tasks\n- [[Produce POS]] Raise SLA to 2h — In Progress").items
        check(est.count == 4 && est[0].minutes == 45 && est[0].what == "Debugged after the 2h meeting with Ravi", "trailing estimate wins: \(est.first?.minutes ?? -1) \(est.first?.what ?? "")")
        check(est.count == 4 && est[1].minutes == 80 && est[1].what == "Wrote report.", "1h 20m estimate: \(est[1].minutes) \(est[1].what)")
        check(est.count == 4 && est[2].minutes == 30 && est[3].minutes == 0 && est[3].what == "Raise SLA to 2h — In Progress", "erp task names not parsed: \(est.last?.minutes ?? -1) \(est.last?.what ?? "")")

        Profiles.upsert(Profile(id: "A", name: "A", google: "a@x.com", erp: nil, orgId: nil, orgName: nil)); Profiles.setActive("A")
        var calls = 0
        check(!CloudSync.pushDay(token: CloudSync.token, summary: md, day: "2026-11-20", skip: [], post: { _, _, _ in calls += 1; return nil }) && calls == 0, "pushDay with no token is a no-op")

        check(!CloudSync.pair("123456", post: { _, _, _ in nil }), "pair fails quietly on network failure")
        let cache = tmp + "/.nikxel/projects-A.json"
        try? FileManager.default.createDirectory(atPath: tmp + "/.nikxel", withIntermediateDirectories: true)
        try? Data(#"[{"id":"old","name":"Old Org"}]"#.utf8).write(to: URL(fileURLWithPath: cache))
        check(!CloudSync.pair("123456", post: { _, _, _ in nil }) && FileManager.default.fileExists(atPath: cache), "failed pair keeps the cache")
        let nf = CloudSync.projectFeed(get: { _, _ in Data("[]".utf8) })
        check(nf.feed.isEmpty && !nf.offline, "no token -> ([], false)")
        let ok = CloudSync.pair("123456", post: { p, b, _ in
            (p == "/api/pair" && (b["code"] as? String) == "123456") ? Data(#"{"deviceToken":"tok123"}"#.utf8) : nil }, get: { _, _ in nil })
        check(ok && CloudSync.token == "tok123", "pair stores token")
        check(!FileManager.default.fileExists(atPath: cache), "pair clears this profile's previous project cache")
        let perm = (try? FileManager.default.attributesOfItem(atPath: tmp + "/.nikxel/cloud/A"))?[.posixPermissions] as? Int
        check(perm == 0o600, "token file is 0600")


        var sent: [String: Any]?; var bearer: String?
        let id0 = items[0].id
        let r = CloudSync.pushDay(token: CloudSync.token, summary: md, day: "2026-11-20", skip: [id0], post: { _, b, t in sent = b; bearer = t; return Data() })
        let sentItems = sent?["items"] as? [[String: Any]] ?? []
        check(r && bearer == "tok123" && (sent?["kind"] as? String) == "day" && (sent?["date"] as? String) == "2026-11-20", "push body kind/date, bearer")
        check(Set(sent?.keys.map { $0 } ?? []) == ["kind", "date", "headline", "items"], "push body keys")
        check(sentItems.count == 2 && !sentItems.contains { ($0["id"] as? String) == id0 }, "skip drops item")
        check(Set((sentItems.first ?? [:]).keys) == ["id", "section", "what", "type", "minutes", "details", "project"], "item keys")
        check(!CloudSync.pushDay(token: CloudSync.token, summary: md, day: "2026-11-20", skip: [], post: { _, _, _ in nil }), "failed POST -> false")
        let all = items.map(\.id)
        var hl: [String: Any]?, empty: [String: Any]?
        check(!CloudSync.pushDay(token: CloudSync.token, summary: md, day: "d", skip: Set(all), post: { _, _, _ in Data() }), "all skipped, never sent -> false")
        check(CloudSync.pushDay(token: CloudSync.token, summary: md, day: "d", skip: Set(all), allowEmpty: true, post: { _, b, _ in empty = b; return Data() }) && (empty?["items"] as? [[String: Any]])?.isEmpty == true, "allowEmpty retracts with items []")
        _ = CloudSync.pushDay(token: CloudSync.token, summary: md, day: "d", skip: ["headline"], post: { _, b, _ in hl = b; return Data() })
        check((hl?["headline"] as? String) == "" && (hl?["items"] as? [[String: Any]])?.count == 3, "skip headline blanks it, keeps items")

        // measured stats: owner markers parse to minutes/counts; pushDay carries them, omits when nil
        let sm = CloudSync.statsFromMarkers("# D\n<!--stat computer=17h 6m-->\n<!--stat coding=14h 2m-->\n<!--stat meetings=3-->")
        check(sm["computer"] == 1026 && sm["coding"] == 842 && sm["meetings"] == 3, "stat markers -> minutes/counts: \(sm)")
        check(CloudSync.statMinutes("45m") == 45 && CloudSync.statMinutes("2h") == 120 && CloudSync.statMinutes("9h 7m split") == 547, "statMinutes parses h/m")
        var ws: [String: Any]?
        _ = CloudSync.pushDay(token: CloudSync.token, summary: md, day: "d", skip: [], stats: ["coding": 842], post: { _, b, _ in ws = b; return Data() })
        check((ws?["stats"] as? [String: Int]) == ["coding": 842], "pushDay includes stats")
        check(sent?["stats"] == nil, "pushDay omits stats when none")
        var capBearer: String?
        _ = CloudSync.pushDay(token: "captured", summary: md, day: "d", skip: [], post: { _, _, t in capBearer = t; return Data() })
        check(capBearer == "captured" && CloudSync.token == "tok123", "pushDay sends with the token it was handed, not the live one")

        let mom = "# Meeting — 21 Nov\n\n## Summary\nShipped it.\n\n## Client Summary\nDear client, all good.\n### Next\n- more\n\n## Action Items\n- [ ] Ravi: fix login"
        let sb = CloudSync.meetingShareBody(mom)
        check(!sb.contains("Client Summary") && !sb.contains("Dear client") && !sb.contains("### Next"), "share body drops the client summary: \(sb)")
        check(sb.contains("## Summary\nShipped it.") && sb.contains("## Action Items\n- [ ] Ravi: fix login") && sb.hasPrefix("# Meeting"), "share body keeps the rest")
        check(CloudSync.meetingShareBody("## Client Summary\nonly") .trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, "client summary at the end")
        check(CloudSync.meetingShareBody(String(repeating: "é", count: 25000)).utf16.count == 20000, "share body capped at 20000")

        // projects(): token is "tok123" from the pair above.
        check(CloudSync.projects(get: { _, _ in nil }).isEmpty, "no cache, fetch fails -> []")
        var gotPath: String?, gotBearer: String?
        let fresh = CloudSync.projects(get: { p, t in gotPath = p; gotBearer = t; return Data(#"[{"id":"p1","name":"Produce POS"},{"id":"p2","name":"Nikxel"}]"#.utf8) })
        check(fresh == [CloudSync.Project(id: "p1", name: "Produce POS"), CloudSync.Project(id: "p2", name: "Nikxel")] && gotPath == "/api/device/projects" && gotBearer == "tok123", "projects fetched")
        check(CloudSync.projects(get: { _, _ in nil }) == fresh, "fetch fails -> cached list")
        var shared: [String: Any]?, sharePath: String?
        check(CloudSync.shareMeeting(projectID: "p1", meetingID: "2026-11-21-101500", title: "Meeting — 21 Nov", date: "2026-11-21", body: sb,
                                     post: { p, b, _ in sharePath = p; shared = b; return Data() }), "shareMeeting ok")
        check(sharePath == "/api/projects/p1/meetings" && Set(shared?.keys.map { $0 } ?? []) == ["meeting_id", "title", "date", "body"] && (shared?["body"] as? String) == sb, "share request")
        check(!CloudSync.shareMeeting(projectID: "p1", meetingID: "m", title: "t", date: "2026-11-21", body: "b", post: { _, _, _ in nil }), "failed share -> false")

        // projectFeed(): token "tok123".
        let feedCache = tmp + "/.nikxel/project-feed-A.json"
        check(CloudSync.projectFeed(get: { _, _ in nil }).offline, "no cache, fetch fails -> offline")
        var feedPath: String?
        let ff = CloudSync.projectFeed(get: { p, _ in feedPath = p; return Data(#"[{"id":"p1","name":"POS","days":[]}]"#.utf8) })
        check(ff.feed.count == 1 && !ff.offline && feedPath == "/api/device/projects/feed?days=14" && FileManager.default.fileExists(atPath: feedCache), "feed fetched and cached")
        let fc = CloudSync.projectFeed(get: { _, _ in nil })
        check(fc.feed.count == 1 && !fc.offline, "fetch fails -> cached feed, not offline")
        _ = CloudSync.pair("123456", post: { _, _, _ in Data(#"{"deviceToken":"tok123"}"#.utf8) }, get: { _, _ in nil })
        check(!FileManager.default.fileExists(atPath: feedCache), "pair clears the feed cache")

        // per-profile tokens, caches, and another org adding a profile
        Profiles.upsert(Profile(id: "B", name: "B", google: "b@x.com", erp: nil, orgId: nil, orgName: nil))
        let bCache = tmp + "/.nikxel/projects-B.json"; try? Data("[]".utf8).write(to: URL(fileURLWithPath: bCache))
        _ = CloudSync.pair("1", post: { _, _, _ in Data(#"{"deviceToken":"tokA2"}"#.utf8) }, get: { _, _ in nil })
        check(CloudSync.token(for: "A") == "tokA2" && CloudSync.token(for: "B") == nil, "save writes cloud/A, cloud/B untouched")
        check(FileManager.default.fileExists(atPath: bCache), "save leaves B's caches")
        Profiles.setActive("B")
        _ = CloudSync.pair("1", post: { _, _, _ in Data(#"{"deviceToken":"tokB"}"#.utf8) }, get: { _, _ in nil })
        check(CloudSync.token == "tokB" && CloudSync.token(for: "A") == "tokA2", "setActive(B): token reads B's")
        Profiles.setActive("A")
        var a = Profiles.all().first { $0.id == "A" }!; a.orgId = "o1"; Profiles.upsert(a)
        var asked: [String: Any]?
        let fakeSend: CloudSync.StatusPoster = { p, b, bearer in asked = b; return (200, Data(#"{"deviceToken":"t2","org":"Vizion"}"#.utf8)) }
        var res: String? = "pending"
        CloudSync.addOrgProfile(extra: ["org": "o2"], identity: { _, cb in cb("idtok") }, send: fakeSend, get: { _, _ in nil }, done: { res = $0 })
        let wait = Date().addingTimeInterval(5)
        while res == "pending" && Date() < wait { RunLoop.main.run(until: Date().addingTimeInterval(0.05)) }
        let np = Profiles.active
        check(res == nil && Profiles.all().count == 3 && np?.orgId == "o2" && np?.orgName == "Vizion" && np?.google == "a@x.com" && np?.erp == nil, "addOrgProfile adds a profile for o2 and activates it")
        check((asked?["org"] as? String) == "o2" && (asked?["id_token"] as? String) == "idtok" && (asked?["name"] as? String) == Profiles.ownerName, "sent {org, id_token, name}")
        check(np.flatMap { CloudSync.token(for: $0.id) } == "t2" && CloudSync.token(for: "A") == "tokA2", "new profile has its own token, A's kept")
        check(Profiles.all().first { $0.id == "A" }?.orgId == "o1", "A's orgId unchanged")
        res = "pending"
        CloudSync.addOrgProfile(extra: ["org": "o1"], identity: { _, _ in check(false, "no sign-in for an existing org") }, send: fakeSend, get: { _, _ in nil }, done: { res = $0 })
        var tries1 = 0; while res == "pending" && tries1 < 100 { tries1 += 1; RunLoop.main.run(until: Date().addingTimeInterval(0.05)) }
        check(res == nil && Profiles.all().count == 3 && Profiles.active?.id == "A", "existing org's profile: none created, switches to it")
        res = "pending"
        CloudSync.addOrgProfile(extra: ["org": "o3"], identity: { $1(nil) }, send: fakeSend, get: { _, _ in nil }, done: { res = $0 })
        var tries2 = 0; while res == "pending" && tries2 < 100 { tries2 += 1; RunLoop.main.run(until: Date().addingTimeInterval(0.05)) }
        check(res != nil && res != "pending" && Profiles.all().count == 3 && Profiles.active?.id == "A", "failed sign-in removes the new profile, restores A")
        // a token but no orgId (paired by code / migrated): filled from GET /api/org, then picking it creates nothing
        Profiles.setActive("B")
        var gotOrgPath: String?, gotOrgBearer: String?
        CloudSync.fillOrg("B", get: { p, t in gotOrgPath = p; gotOrgBearer = t; return Data(#"{"org":{"id":"o9","name":"Nine"},"me":{}}"#.utf8) })
        let bp = Profiles.all().first { $0.id == "B" }
        check(gotOrgPath == "/api/org" && gotOrgBearer == "tokB" && bp?.orgId == "o9" && bp?.orgName == "Nine", "token without orgId: org filled from GET /api/org")
        res = "pending"
        CloudSync.addOrgProfile(extra: ["org": "o9"], identity: { _, _ in check(false, "no sign-in for a filled org") }, send: fakeSend, get: { _, _ in nil }, done: { res = $0 })
        var tries3 = 0; while res == "pending" && tries3 < 100 { tries3 += 1; RunLoop.main.run(until: Date().addingTimeInterval(0.05)) }
        check(res == nil && Profiles.all().count == 3 && Profiles.active?.id == "B", "picking the filled org creates nothing")
        _ = CloudSync.pair("1", post: { _, _, _ in Data(#"{"deviceToken":"tokB3"}"#.utf8) }, get: { _, _ in Data(#"{"org":{"id":"o7","name":"Seven"}}"#.utf8) })
        check(Profiles.all().first { $0.id == "B" }?.orgId == "o7", "pair fills the org")
        // Credentials go to the profile that started the action, whatever is active when the answer comes.
        Profiles.setActive("A")
        _ = CloudSync.pair("1", for: "B", post: { _, _, _ in Data(#"{"deviceToken":"tokB4"}"#.utf8) }, get: { _, _ in nil })
        check(CloudSync.token(for: "B") == "tokB4" && CloudSync.token(for: "A") == "tokA2", "pair saves to the profile it was asked for, not the active one")
        check(CloudSync.signIn(idToken: "x", extra: [:], for: "B", send: { _, _, _ in (200, Data(#"{"deviceToken":"tokB5","org":"Bee"}"#.utf8)) }, get: { _, _ in nil }) == nil
              && CloudSync.token(for: "B") == "tokB5" && CloudSync.token(for: "A") == "tokA2" && Profiles.all().first { $0.id == "B" }?.orgName == "Bee", "signIn saves to the profile that started it")
        // Start (or join) an org from a profile that has one: a new profile, never /me/switch; a switch mid-sign-in can't move it.
        var paths: [String] = [], gotFor: String?
        let startSend: CloudSync.StatusPoster = { p, b, _ in paths.append(p); asked = b; return (200, Data(#"{"deviceToken":"tN","org":"Newco"}"#.utf8)) }
        res = "pending"
        let before = Profiles.all().count
        CloudSync.addOrgProfile(extra: ["org_name": "Newco"], identity: { pid, cb in gotFor = pid; Profiles.setActive("A"); cb("idtok") }, send: startSend, get: { _, _ in nil }, done: { res = $0 })
        var tries4 = 0; while res == "pending" && tries4 < 100 { tries4 += 1; RunLoop.main.run(until: Date().addingTimeInterval(0.05)) }
        let nc = Profiles.all().first { $0.id == gotFor }
        check(res == nil && Profiles.all().count == before + 1 && nc?.name == Profiles.ownerName && nc?.orgName == "Newco" && nc?.google == "a@x.com" && nc?.erp == nil, "start from a profile with an org: new profile named after the user, not the org")
        check(paths == ["/api/auth/app"] && (asked?["org_name"] as? String) == "Newco" && (asked?["id_token"] as? String) == "idtok", "signed in via /api/auth/app with {org_name, id_token}")
        check(gotFor.flatMap { CloudSync.token(for: $0) } == "tN" && CloudSync.token(for: "A") == "tokA2", "token lands on the new profile though A became active mid-sign-in")
        // Leave while in other orgs: the token moved, so the org id is cleared and read again.
        Profiles.setActive("B")
        CloudSync.orgMoved("B", get: { _, _ in Data(#"{"org":{"id":"o8","name":"Eight"}}"#.utf8) })
        check(Profiles.all().first { $0.id == "B" }?.orgId == "o8" && Profiles.all().first { $0.id == "B" }?.orgName == "Eight", "orgMoved re-reads the org")
        // A profile is the user's: reading its org never renames it.
        var bn = Profiles.all().first { $0.id == "B" }!; bn.name = "Personal"; Profiles.upsert(bn)
        CloudSync.orgMoved("B", get: { _, _ in Data(#"{"org":{"id":"o8","name":"Eight"}}"#.utf8) })
        check(Profiles.all().first { $0.id == "B" }?.name == "Personal" && Profiles.all().first { $0.id == "A" }?.name == "A", "fillOrg never renames a profile to its org")
        Profiles.setActive("A")
        CloudSync.unpair()
        check(CloudSync.token == nil && CloudSync.token(for: "B") == "tokB5", "unpair clears only the active profile")

        // Source tags: kept as `source`, never part of `what`, ids unchanged; defaultSkip = other profiles' items; sent stats follow the ticks.
        let tagMd = "## ERP tasks\n- Fix bug — Done {@erp:a.com}\n## Meetings\n- Standup (30m) {@g:hi@nikxel.ai}\n- Planning 1h\n"
        let plainMd = "## ERP tasks\n- Fix bug — Done\n## Meetings\n- Standup (30m)\n- Planning 1h\n"
        let tagged = CloudSync.dayItems(fromDailySummary: tagMd).items
        check(tagged.map(\.source) == ["erp:a.com", "g:hi@nikxel.ai", ""], "dayItems keeps the {@…} tag as source")
        check(tagged.allSatisfy { !$0.what.contains("{@") } && tagged.map(\.id) == CloudSync.dayItems(fromDailySummary: plainMd).items.map(\.id), "tag not in what; ids equal the untagged lines'")
        Profiles.upsert(Profile(id: "PA", name: "PA", google: nil, erp: "a.com", orgId: nil, orgName: nil))
        Profiles.upsert(Profile(id: "PB", name: "PB", google: "hi@nikxel.ai", erp: nil, orgId: nil, orgName: nil))
        Profiles.setActive("PA")
        check(CloudSync.defaultSkip(tagged) == [tagged[1].id], "defaultSkip: only the other profile's item (untagged and own stay)")
        let ghost = CloudSync.DayItem(id: "gh", section: "meetings", what: "Ghost", type: "meeting", minutes: 5, details: [], source: "g:nobody@x.com")
        check(CloudSync.defaultSkip([ghost]) == [], "a source no profile owns is not skipped")
        // A tag the model moved mid-line is still the source, and never shows in what.
        let mid = CloudSync.dayItems(fromDailySummary: "## Meetings\n- Standup {@g:hi@nikxel.ai} with Ravi (30m)\n").items
        check(mid.first?.source == "g:hi@nikxel.ai" && mid.first?.what == "Standup with Ravi", "mid-line tag: source kept, stripped from what: \(mid.first?.what ?? "")")
        // The app's meeting-sources line fails closed when the model dropped a meeting's tag.
        let marker = CloudSync.meetingSourcesMarker(["g:hi@nikxel.ai", "g:hi@nikxel.ai", "g:me@a.com"])
        check(marker == "\n<!--meeting-sources g:hi@nikxel.ai,g:me@a.com-->\n" && CloudSync.meetingSources("# D\n" + marker) == ["g:hi@nikxel.ai", "g:me@a.com"], "meeting-sources marker round-trips, deduped")
        check(CloudSync.meetingSourcesMarker([]) == "" && CloudSync.meetingSources("# D\n") == [], "no meetings with an account: no marker")
        let dropped = CloudSync.dayItems(fromDailySummary: "## Meetings\n- Vizion sync (30m)\n## What you worked on\n- Coding 1h\n").items
        check(CloudSync.defaultSkip(dropped, meetingSources: ["g:hi@nikxel.ai"]) == [dropped[0].id], "another profile's meeting that day: untagged meeting unticked, other work stays")
        check(CloudSync.defaultSkip(dropped, meetingSources: ["g:nobody@x.com"]) == [] && CloudSync.defaultSkip(dropped) == [], "unowned or no sources: nothing unticked")
        check(CloudSync.keepMeetingSources(from: "# D\n" + marker, in: "# D edited\n") == "# D edited\n" + marker
              && CloudSync.keepMeetingSources(from: "# D\n" + marker, in: "# D\n" + marker) == "# D\n" + marker, "an edit keeps the marker the model dropped")
        // Two profiles on one Google account: the active one owns its meetings.
        Profiles.upsert(Profile(id: "PB2", name: "PB2", google: "hi@nikxel.ai", erp: nil, orgId: nil, orgName: nil))
        Profiles.setActive("PB2")
        check(Profiles.owner(source: "g:hi@nikxel.ai")?.id == "PB2" && CloudSync.defaultSkip(tagged).contains(tagged[1].id) == false, "shared account: active profile owns it, its meeting stays ticked")
        check(CloudSync.defaultSkip(dropped, meetingSources: ["g:hi@nikxel.ai"]) == [], "shared account: its untagged meeting stays ticked")
        Profiles.setActive("PA")
        check(Profiles.owner(source: "g:hi@nikxel.ai")?.id == "PB", "not the active one's: first profile using it")
        let meetIds = tagged.filter { $0.section == "meetings" }.map(\.id)
        let today = ["coding": 30, "computer": 90, "messages": 4]
        let full = CloudSync.sentStats(markers: [:], items: tagged, skip: [], today: today)
        check(full == ["meetings": 2, "meetingMinutes": 90, "coding": 30, "computer": 90, "messages": 4], "stats: ticked meetings + today's stats")
        let part = CloudSync.sentStats(markers: [:], items: tagged, skip: [meetIds[0], "stats"], today: today)
        check(part == ["meetings": 1, "meetingMinutes": 60], "stats: unticked meeting and stats row leave only what's ticked")
        check(CloudSync.sentStats(markers: ["meetings": 7, "coding": 11], items: tagged, skip: [], today: today)["meetings"] == 7
              && CloudSync.sentStats(markers: ["coding": 11], items: tagged, skip: [], today: today)["coding"] == 11, "stat markers still override")

        print(fails == 0 ? "ALL PASS" : "\(fails) FAILED"); exit(fails == 0 ? 0 : 1)
    }
}
