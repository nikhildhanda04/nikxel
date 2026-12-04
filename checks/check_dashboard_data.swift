// swiftc src/NoteName.swift src/SummaryLibrary.swift src/DashboardData.swift src/TwinProfile.swift checks/check_dashboard_data.swift -o /tmp/cdd && /tmp/cdd
import Foundation

@main struct CheckDashboardData {
    static func main() throws {
        var fails = 0
        func check(_ ok: Bool, _ what: String) { if !ok { fails += 1; print("FAIL: \(what)") } else { print("ok: \(what)") } }

        let md = """
        # Meeting — 2026-11-24 21:33

        ## Attendees
        - Nikhil (Me): developer
        - **Ali Rajeh** — client
        - Others (1 or more participants)

        ## Action Items
        **Can start now**
        - [ ] **Reshare the WIC documents** — Owner: Ali Rajeh — Due: Not specified
        - [x] **Post the loyalty bug** — Owner: Ali Rajeh — Due: 28 Nov
        - [ ] None

        **Blocked**
        - [ ] **Start WIC testing** (blocked: waiting for docs) — Owner: Nikhil (Me) — Due: Friday

        ## Open Questions
        - [ ] not an action item
        """
        let items = DashboardData.actionItems(md)
        check(items.count == 3, "three action items, None and other sections skipped (got \(items.count))")
        check(items.map(\.n) == [1, 2, 3], "numbered like the page's checkboxes")
        check(items[0] == .init(n: 1, done: false, text: "Reshare the WIC documents", owner: "Ali Rajeh", due: ""), "text unbolded, unset due is empty")
        check(items[1].done && items[1].due == "28 Nov", "ticked item and its due")
        check(items[2].owner == "Nikhil (Me)" && DashboardData.isMe(items[2].owner), "my item")
        let marked = DashboardData.markItem(md, n: 3, done: true) ?? ""
        check(DashboardData.actionItems(marked)[2].done && !DashboardData.actionItems(marked)[0].done, "tick the third, only the third")
        check(marked.contains("- [ ] not an action item"), "other sections untouched")
        check(DashboardData.markItem(md, n: 9, done: true) == nil, "no such item")
        check(DashboardData.attendees(md) == ["Ali Rajeh"] && DashboardData.person("Piyush *(likely)*") == "Piyush" && DashboardData.person("Speaker 2") == nil && DashboardData.person("Nikhil's side") == nil, "attendees without me or others, names cleaned (got \(DashboardData.attendees(md)))")

        let fm = FileManager.default, tmp = fm.temporaryDirectory.appendingPathComponent("dd-\(UUID().uuidString)")
        try fm.createDirectory(at: tmp, withIntermediateDirectories: true)
        let a = tmp.appendingPathComponent("a.md"), b = tmp.appendingPathComponent("b.md")
        try md.write(to: a, atomically: true, encoding: .utf8)
        try "# Other\n- lunch with Priya".write(to: b, atomically: true, encoding: .utf8)
        let found = DashboardData.search("wic docs", in: [("A", a), ("B", b)])
        check(found.count == 1 && found[0]["id"] == "A", "every word must appear")
        check(found.first?["match"]?.contains("WIC") == true, "match is a readable line (got \(found.first?["match"] ?? ""))")
        try #"{"t":1,"name":"Ali","text":"hi"}"# .appending("\n").appending(#"{"t":2,"name":"Priya","text":"later"}"#)
            .write(to: tmp.appendingPathComponent("bot-2026-11-24.jsonl"), atomically: true, encoding: .utf8)
        let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd"
        let replies = DashboardData.botReplies(on: f.date(from: "2026-11-24")!, in: tmp)
        check(replies.map { $0["name"] as? String } == ["Priya", "Ali"], "bot replies newest first")
        try? fm.removeItem(at: tmp)

        let ps: [DashboardData.ProfileRow] = [("a1", "Work", "me@work.com", "erp.work.com", "Acme", "o1", nil), ("b2", "Side", "me@gmail.com", nil, nil, nil, "revoked")]
        let pl = DashboardData.profiles(active: "b2", profiles: ps, accounts: ["me@work.com", "me@gmail.com", "x@y.com", "_pending"], erps: ["erp.work.com"])
        check((pl["accounts"] as? [String])?.count == 3, "three accounts, the _pending one left out")
        check(pl["active"] as? String == "b2", "active is the active id")
        let rows = pl["profiles"] as? [[String: Any]] ?? []
        check(rows.count == 2 && rows[0]["title"] as? String == "Acme" && rows[1]["title"] as? String == "Just me" && rows[1]["erp"] is NSNull
              && rows[0]["google"] as? String == "me@work.com" && rows[0]["orgId"] as? String == "o1" && rows[1]["signedOut"] as? String == "revoked",
              "workspace rows carry their title (org, else Just me), email, ERP, org id and signed-out state")
        check((pl["erps"] as? [String]) == ["erp.work.com"], "erps listed")

        // The meeting page and the Tasks tab tick through one function: the .md and the page both change.
        let tdir = NSTemporaryDirectory() + "cdd-tick-" + UUID().uuidString
        try? FileManager.default.createDirectory(atPath: tdir, withIntermediateDirectories: true)
        let tmd = URL(fileURLWithPath: tdir + "/m.md"), thtml = URL(fileURLWithPath: tdir + "/m.html")
        try? "# M\n\n## Action Items\n- [ ] One\n- [ ] Two\n".write(to: tmd, atomically: true, encoding: .utf8)
        try? "<input type=\"checkbox\" id=\"task-1\"><input type=\"checkbox\" id=\"task-2\">".write(to: thtml, atomically: true, encoding: .utf8)
        check(DashboardData.tickMeetingTask(tmd, n: 2, done: true), "tick reports success")
        check((try? String(contentsOf: tmd, encoding: .utf8))?.contains("- [x] Two") == true, "tick lands in the .md")
        check((try? String(contentsOf: thtml, encoding: .utf8)) == "<input type=\"checkbox\" id=\"task-1\"><input type=\"checkbox\" id=\"task-2\" checked>", "and in the page")
        check(DashboardData.tickMeetingTask(tmd, n: 2, done: false) && (try? String(contentsOf: tmd, encoding: .utf8))?.contains("- [ ] Two") == true, "untick too")
        check(!DashboardData.tickMeetingTask(URL(fileURLWithPath: tdir + "/gone.md"), n: 1, done: true), "missing file -> false")

        // A person renamed on one page is one person, under the right name, everywhere.
        let twinDir = URL(fileURLWithPath: NSTemporaryDirectory() + "cdd-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: twinDir, withIntermediateDirectories: true)
        TwinProfile.file = twinDir.appendingPathComponent("profile.md").path
        TwinProfile.addCorrection("Speaker 2", "Ali")
        TwinProfile.addCorrection("Shakil", "Shakeel")
        TwinProfile.addCorrection("shakil", "Someone else")
        check(TwinProfile.corrections().map(\.wrong) == ["Shakil"], "a name is kept once; a speaker label isn't: \(TwinProfile.corrections())")
        var lib: [SummaryLibrary.Entry] = []
        for (i, who) in ["Shakil", "Shakeel"].enumerated() {
            let f = twinDir.appendingPathComponent("m\(i).md")
            try "# Meeting\n\n## Attendees\n- \(who): dev\n\n## Action Items\n- [ ] **Fix \(i)** — Owner: \(who) — Due: Friday\n".write(to: f, atomically: true, encoding: .utf8)
            lib.append(.init(kind: "meetings", title: "M\(i)", date: "2026-12-0\(i + 1)", snippet: "", file: f))
        }
        let ppl = DashboardData.tasksAndPeople(lib).people
        check(ppl.count == 1 && ppl.first?["name"] as? String == "Shakeel" && (ppl.first?["theirs"] as? [Any])?.count == 2,
              "Shakil and Shakeel are one person with both tasks: \(ppl.map { $0["name"] ?? "" })")

        print(fails == 0 ? "ALL OK" : "\(fails) FAILED"); exit(fails == 0 ? 0 : 1)
    }
}
