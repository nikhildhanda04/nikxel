// Runnable check for DayPage's daily mode (tags hidden, data-id = CloudSync's id, Send bar).
//   DayPage pulls in most of the app, so it compiles against all of src/ with NikxelApp's @main removed:
//   sed 's/^@main$//' src/NikxelApp.swift > /tmp/NikxelApp.swift && swiftc -parse-as-library -target arm64-apple-macos15.0 \
//     -D NIKXEL_PRIVATE -o /tmp/cdp $(ls src/*.swift | grep -v NikxelApp.swift) /tmp/NikxelApp.swift private/*.swift check_day_page.swift && /tmp/cdp
import Foundation

@main struct CheckDayPage {
    static func main() {
        let tmp = NSTemporaryDirectory() + "nikxel-dp-" + UUID().uuidString   // Profiles and PageShare's token live in the home dir
        try? FileManager.default.createDirectory(atPath: tmp + "/.nikxel", withIntermediateDirectories: true)
        setenv("HOME", tmp, 1); setenv("CFFIXED_USER_HOME", tmp, 1)
        var fails = 0
        func check(_ ok: Bool, _ what: String) { if !ok { fails += 1; print("FAIL: \(what)") } else { print("ok: \(what)") } }

        let md = "## Summary\nBig day on the dashboard.\n\n## What you worked on\n- [coding] **Fixed typing lag** — 1h 30m\n  - found the missing tap re-enable\n- Planning Q4 ~2h\n\n## Meetings\n- 10:30 — Standup 15m\n- None today.\n\n## WhatsApp\n- No calls today.\n- Ravi asked you to send the deck — open\n\n## Open tasks\n- Send deck — for Ravi — open\n\n## Other\n- [other] Long focus block after lunch\n"
        let html = DayPage.html(from: md, daily: true)
        check(!html.contains("[coding]") && !html.contains("[other]"), "tags hidden")
        check(html.contains("data-id=\"\(CloudSync.itemID(section: "what you worked on", what: "Fixed typing lag"))\""), "bold + duration bullet id")
        let ids = CloudSync.dayItems(fromDailySummary: md).items.map(\.id)
        check(ids.count == 3 && ids.allSatisfy { html.contains("data-id=\"\($0)\"") }, "every dayItems id on the page")
        check(html.components(separatedBy: "data-id=\"").count - 1 == ids.count + 2 && html.contains("<h1 data-id=\"headline\">"), "none-ish bullets get no id; headline crossable; stats row has one")
        check(html.contains("class=\"nx-send\""), "send bar")
        check(html.contains("class=\"nx-todo\""), "open-task checkbox")

        let task = CloudSync.itemID(section: "open tasks", what: "Send deck — for Ravi — open")
        let ticked = DayPage.markTask(in: md, index: 0, done: true) ?? ""
        check(ticked.contains("Ravi — done") && !html.contains("data-id=\"\(task)\""), "open tasks tick but are never crossable or sent")

        if let r = html.range(of: #"(?<=id="nx-day">).*?(?=</script>)"#, options: .regularExpression),
           let day = try? JSONSerialization.jsonObject(with: Data(html[r].utf8)) as? [String: Any],
           let items = day["items"] as? [[String: Any]] {
            let sent = CloudSync.dayItems(fromDailySummary: md)
            check(day["headline"] as? String == sent.headline && items.map { $0["id"] as? String } == sent.items.map { $0.id }
                  && items.map { $0["type"] as? String } == sent.items.map { $0.type }, "embedded day = what pushDay sends")
        } else { check(false, "embedded day") }
        check(html.contains("<dialog class=\"nx-pv\"") && html.contains("class=\"nx-prev\""), "preview dialog + button")
        let plain = DayPage.html(from: md)
        check(!plain.contains("data-id=") && !plain.contains("class=\"nx-send\"") && !plain.contains("<dialog class=\"nx-pv\"") && !plain.contains("id=\"nx-day\"") && !plain.contains("[coding]"), "not daily: no ids, no bar, no tags")
        check(plain.contains("class=\"nx-todo\""), "not daily: checkbox")
        let pmd = "## What you worked on\n- [coding] [[Produce POS]] Fixed sign-out 1h\n\n## ERP tasks\n- [[Produce POS]] Sign-out button — In Progress (due 2026-11-25)\n"
        let ph = DayPage.html(from: pmd, daily: true)
        check(!ph.contains("[[Produce POS]]") && !ph.contains("[coding]"), "project tags hidden")
        if let r = ph.range(of: #"(?<=id="nx-day">).*?(?=</script>)"#, options: .regularExpression),
           let day = try? JSONSerialization.jsonObject(with: Data(ph[r].utf8)) as? [String: Any],
           let items = day["items"] as? [[String: Any]] {
            check(items.first?["project"] as? String == "Produce POS", "embedded item carries project")
        } else { check(false, "embedded day (project)") }
        check(ph.contains("pv-proj"), "preview shows project pill")
        let tasks = [(host: "erp.x.com", task: ERP.TouchedTask(name: "Sign-out button", project: "Produce POS", stage: "In Progress", deadline: "2026-11-25")),
                     (host: "erp.x.com", task: ERP.TouchedTask(name: "X", project: "", stage: "Done", deadline: ""))]
        check(DayLogger.erpTasksSection(tasks) == "\n## ERP tasks\n- [[Produce POS]] Sign-out button — In Progress (due 2026-11-25) {@erp:erp.x.com}\n- X — Done {@erp:erp.x.com}\n", "erpTasksSection")
        check(DayLogger.erpTasksSection([] as [(host: String, task: ERP.TouchedTask)]) == "", "erpTasksSection empty")
        // Source tags: hidden on the page, the Send bar has the stats row, and /dashboard refuses a page opened under another profile.
        let tagMd = "## ERP tasks\n- Fix bug — Done {@erp:a.com}\n## Meetings\n- Standup (30m) {@g:hi@nikxel.ai}\n"
        let tagHtml = DayPage.html(from: tagMd, daily: true)
        check(!tagHtml.contains("{@"), "DayPage never shows {@…} tags")
        let midHtml = DayPage.html(from: "## Meetings\n- Standup {@g:hi@nikxel.ai} with Ravi (30m)\n- Sync (15m)\n<!--meeting-sources g:hi@nikxel.ai-->\n", daily: true)
        check(!midHtml.contains("{@") && !midHtml.contains("meeting-sources") && midHtml.contains("Standup with Ravi"), "a mid-line tag and the meeting-sources line never show")
        check(tagHtml.contains("class=\"nx-stats\" data-id=\"stats\"") && tagHtml.contains("Coding and computer time"), "send bar has the stats row (id stats)")
        check(!DayPage.html(from: tagMd).contains("class=\"nx-stats\""), "not daily: no stats row")
        let mdDir = tmp + "/Documents/nikxel/meetings"
        try? FileManager.default.createDirectory(atPath: mdDir, withIntermediateDirectories: true)
        let noteURL = URL(fileURLWithPath: mdDir + "/2026-11-30-103000.md")
        try? "## Summary\nx\n".write(to: noteURL, atomically: true, encoding: .utf8)
        check(GoogleSync.account(forNoteAt: noteURL) == nil, "meeting with no account line: no tag")
        try? "[Google Meet]\naccount: hi@nikxel.ai\n".write(to: noteURL.deletingPathExtension().appendingPathExtension("transcript.txt"), atomically: true, encoding: .utf8)
        check(GoogleSync.account(forNoteAt: noteURL) == "hi@nikxel.ai", "meeting account read from the transcript header")
        let dailyDir = tmp + "/Documents/nikxel/daily"
        try? FileManager.default.createDirectory(atPath: dailyDir, withIntermediateDirectories: true)
        try? "<html></html>".write(toFile: dailyDir + "/2026-11-30.html", atomically: true, encoding: .utf8)
        Profiles.upsert(Profile(id: "PA", name: "PA", google: nil, erp: "a.com", orgId: "o1", orgName: "Acme"))
        Profiles.setActive("PA")
        let req = { (extra: String) in "GET /dashboard?t=\(PageShare.token)&path=\(dailyDir)/2026-11-30.html\(extra) HTTP/1.1\r\n\r\n" }
        let bad = PageShare.handle(req("&profile=PB"), later: { _ in })
        check((bad?["error"] as? String) == "You switched profile. Reopen this page to send to Acme.", "send from another profile's page: switched-profile error")
        let none = PageShare.handle(req(""), later: { _ in })
        check((none?["error"] as? String)?.hasPrefix("You switched profile.") == true, "send without a profile: same error")
        let assign = { (extra: String) in PageShare.handle("GET /assign?t=\(PageShare.token)&path=\(dailyDir)/2026-11-30.html&title=Do%20it\(extra) HTTP/1.1\r\n\r\n", later: { _ in }) }
        check((assign("&profile=PB")?["error"] as? String) == "You switched profile. Reopen this page to assign in PA ERP.", "assign from another profile's page: switched-profile error")
        check((assign("&profile=PA")?["error"] as? String)?.hasPrefix("You switched profile.") == false, "assign from the active profile's page passes the profile check")

        print(fails == 0 ? "ALL PASS" : "\(fails) FAILED"); exit(fails == 0 ? 0 : 1)
    }
}
