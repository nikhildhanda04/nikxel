// Runnable check for one ERP login per host (ERP.hosts / with(host:) / per-host expiry, DayLogger's source tag,
// ErpContext per host, Profiles.linkERP). ERP and DayLogger pull in most of the app, so compile against all of src/
// with NikxelApp's @main removed:
//   sed 's/^@main$//' src/NikxelApp.swift > /tmp/NikxelApp_em.swift && swiftc -parse-as-library -target arm64-apple-macos15.0 \
//     -o /tmp/cem $(ls src/*.swift | grep -v NikxelApp.swift) /tmp/NikxelApp_em.swift check_erp_multi.swift && /tmp/cem
import Foundation

@main struct CheckErpMulti {
    static func main() {
        var fails = 0
        func check(_ ok: Bool, _ what: String) { if !ok { fails += 1; print("FAIL: \(what)") } else { print("ok: \(what)") } }
        let fm = FileManager.default
        let h = NSTemporaryDirectory() + "nikxel-em-" + UUID().uuidString
        let e = h + "/.nikxel/erp"
        for (host, sid) in [("a.com", "sid-a"), ("b.com", "sid-b")] {
            try? fm.createDirectory(atPath: e + "/" + host, withIntermediateDirectories: true)
            try? sid.write(toFile: e + "/\(host)/session", atomically: true, encoding: .utf8)
        }
        Profiles.home = h
        Profiles.upsert(Profile(id: "p1", name: "P", google: nil, erp: nil, orgId: nil, orgName: nil))
        Profiles.setActive("p1")

        check(ERP.hosts.sorted() == ["a.com", "b.com"], "hosts lists every erp/<host> with a session")
        check(ERP.with(host: "b.com") { ERP.storedSession } == "sid-b", "with(host:) reads that host's session")
        check(ERP.with(host: "b.com") { ERP.with(host: "a.com") { ERP.host } + ERP.host } == "a.comb.com", "with nests and restores")
        check(ERP.activeHost == nil, "a profile with no ERP has no active host")
        Profiles.linkERP("a.com")
        check(ERP.activeHost == "a.com" && ERP.storedSession == "sid-a", "linkERP sets the active profile's ERP; base follows it")
        Profiles.linkERP("b.com")
        check(ERP.activeHost == "a.com", "linkERP keeps an existing ERP")

        ERP.with(host: "b.com") { ERP.markDisconnected() }
        check(!fm.fileExists(atPath: e + "/b.com/session") && fm.fileExists(atPath: e + "/a.com/session"), "expiry inside with(host: b) deletes only b's session")
        check(ERP.hosts == ["a.com"], "hosts drops the expired one")
        ERP.disconnect()
        check(!fm.fileExists(atPath: e + "/a.com/session"), "disconnect forgets the resolved host")

        // old single browser profile moves to the host being used, once.
        try? fm.createDirectory(atPath: h + "/.nikxel/erp-profile", withIntermediateDirectories: true)
        check(ERP.profileDir == e + "/a.com/profile" && fm.fileExists(atPath: e + "/a.com/profile") && !fm.fileExists(atPath: h + "/.nikxel/erp-profile"), "erp-profile moves into erp/<host>/profile")

        // the source tag.
        let t = ERP.TouchedTask(name: "Fix login", project: "Web", stage: "Doing", deadline: "")
        let sec = DayLogger.erpTasksSection([(host: "a.com", task: t), (host: "b.com", task: t)])
        check(sec.contains("— Doing {@erp:a.com}\n") && sec.contains("{@erp:b.com}\n"), "each bullet ends with {@erp:<host>}")
        let md = "## What you worked on\n- Coded\n\n## ERP tasks\n- [[Web]] Fix login — Doing {@erp:a.com}\n"
        check(CloudSync.dayItems(fromDailySummary: md).items.contains { $0.what == "Fix login — Doing" }, "the tag is not part of an item's what")
        check(!DayPage.html(from: md, daily: true).contains("{@erp"), "the daily page doesn't show the tag")

        // ErpContext per host.
        ErpContext.setFacts("A facts", host: "a.com"); ErpContext.setFacts("B facts", host: "b.com")
        check(ErpContext.facts("a.com") == "A facts" && ErpContext.facts("b.com") == "B facts", "facts live in twin/erp-<host>.md")
        let ib = ErpContext.injectedBlock
        check(ib.contains("A facts") && ib.contains("B facts") && ib.contains("### b.com"), "block concatenates every host")
        check(ERP.openTasksBlockAll(limit: 5) == "", "no sessions, no open-tasks block")

        if fails > 0 { exit(1) }
    }
}
