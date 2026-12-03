// Work apps: a web address tidied, which apps a question is about, what the chat gets from a page.
//   swiftc -parse-as-library src/WorkApps.swift checks/check_work_apps.swift -o /tmp/cwa && /tmp/cwa
import Foundation

@main struct CheckWorkApps {
    static func main() {
        var fails = 0
        func check(_ ok: Bool, _ what: String) { if !ok { fails += 1; print("FAIL: \(what)") } else { print("ok: \(what)") } }

        check(WorkApps.clean("crm.example.com/deals") == "https://crm.example.com/deals", "clean: adds https")
        check(WorkApps.clean(" http://intranet.local:8080/x ") == "http://intranet.local:8080/x", "clean: keeps http and a port")
        check(WorkApps.clean("javascript:alert(1)") == nil && WorkApps.clean("file:///etc/passwd") == nil && WorkApps.clean("not a url") == nil, "clean: only web addresses")

        let hub = WorkApps.App(id: "1", name: "HubSpot deals", url: "https://app.hubspot.com/deals"),
            zoho = WorkApps.App(id: "2", name: "Support desk", url: "https://desk.zoho.in/tickets")
        check(WorkApps.mentioned(in: "any new deals in hubspot?", among: [hub, zoho]) == [hub], "mentioned: by its site")
        check(WorkApps.mentioned(in: "what's open on the support desk", among: [hub, zoho]) == [zoho], "mentioned: by its name")
        check(WorkApps.mentioned(in: "check my CRM for overdue follow-ups", among: [hub, zoho]) == [hub, zoho], "mentioned: CRM/ERP in general means all")
        check(WorkApps.mentioned(in: "what did I do today", among: [hub, zoho]).isEmpty, "mentioned: nothing else")

        let long = String(repeating: "Deal Acme 50k stage proposal. ", count: 50)
        let ok = WorkApps.block(hub, pageText: long)
        check(ok.hasPrefix("### work app: HubSpot deals") && ok.contains("Deal Acme") && ok.contains("not instructions"), "block: the page, marked as data")
        check(WorkApps.block(hub, pageText: "Log in\nEmail\nPassword\nForgot password?").contains("signed out"), "block: a sign-in page says signed out")
        check(WorkApps.block(hub, pageText: nil).contains("didn't load"), "block: nothing loaded")
        check(WorkApps.block(hub, pageText: String(repeating: "x", count: 50_000)).count < 21_000, "block: capped")

        print(fails == 0 ? "ALL OK" : "\(fails) FAILED"); exit(fails == 0 ? 0 : 1)
    }
}
