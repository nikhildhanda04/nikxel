// The Nikxel window describes every screen as Markdown (nx.selfMap), for the chat's self folder.
//   sed 's/^@main$//' src/NikxelApp.swift > /tmp/NikxelApp_sm.swift && swiftc -parse-as-library -target arm64-apple-macos15.0 \
//     -o /tmp/csm $(ls src/*.swift | grep -v NikxelApp.swift) /tmp/NikxelApp_sm.swift checks/check_self_map.swift && /tmp/csm
import Cocoa
import WebKit

/// A state shaped like DashboardWindowController.state(), with just enough in it for every screen to draw.
let sample = #"""
{"section":"home","library":[{"file":"/x/m.md","title":"PRIVATE MEETING TITLE","date":"2026-11-30 10:00","kind":"meetings"}],"tabs":[],"active":null,"sideCollapsed":false,"recording":false,"micMuted":false,"visible":true,
 "templateShipped":true,"openInApp":true,"appearance":"system","tour":false,"whatsNew":[{"id":"2026-11-30","items":[{"title":"Profiles","body":"Switch between Google accounts.","tour":[]}]}],
 "whatsNewUnseen":[],"update":null,"tasks":[{"text":"PRIVATE TASK","done":false,"file":"/x/m.md","n":0,"mine":true}],"people":[{"name":"PRIVATE PERSON","count":1}],"today":{},"recordingSince":0,"captureLabel":"Meeting","botReplies":[],"neverReply":[],
 "usageDays":[],"automations":[],"automationRuns":{},"automationRunning":"","nikxelSuggested":[],"ideas":[],"editor":null,
 "erp":{"connected":false,"waiting":false,"problem":"","url":""},"profiles":{"active":"a","profiles":[{"id":"a","title":"Just me"}],"accounts":[],"erps":[]},
 "templateEditor":null,"hour":10,"name":"Sam","waOwnName":"Sam","userContext":"","language":"auto","transcriptionLanguage":"en","avatarSize":"medium",
 "agent":"claude","agents":[{"id":"claude","name":"Claude Code"}],"captureMode":"meeting","noteFormat":"md","noteFormats":[{"id":"md","name":"Markdown"}],
 "autoRecordCalls":false,"forceMeeting":false,"summaryMinutes":1260,"summaryTemplate":"default","templates":[{"id":"default","name":"Default"}],
 "googleSyncEnabled":true,"botEnabled":false,"waBotMode":"meeting","waModes":[{"id":"meeting","name":"During meetings"}],"waUnattendedMinutes":10,
 "waGroupReplies":false,"botMemoryDays":3,"waDraftOnly":false,"status":{"google":false,"slack":false,"reminders":false,"dashboard":false,"whatsapp":false}}
"""#

final class Loader: NSObject, WKNavigationDelegate, WKScriptMessageHandler {
    var loaded = false
    func webView(_ w: WKWebView, didFinish n: WKNavigation!) { loaded = true }
    func userContentController(_ c: WKUserContentController, didReceive m: WKScriptMessage) {}   // the page's posts go nowhere here
}

@main struct CheckSelfMap {
    static func main() {
        _ = NSApplication.shared
        var fails = 0
        func check(_ ok: Bool, _ what: String) { if !ok { fails += 1; print("FAIL: \(what)") } else { print("ok: \(what)") } }
        let loader = Loader(), config = WKWebViewConfiguration()
        config.userContentController.add(loader, name: "nx")
        let web = WKWebView(frame: NSRect(x: 0, y: 0, width: 1120, height: 780), configuration: config)
        web.navigationDelegate = loader
        web.loadHTMLString(DashboardPage.html, baseURL: nil)
        func spin(_ until: () -> Bool) { let end = Date().addingTimeInterval(15); while !until() && Date() < end { RunLoop.main.run(until: Date().addingTimeInterval(0.05)) } }
        spin { loader.loaded }
        check(loader.loaded, "page loads")
        var result: Any?, done = false
        web.evaluateJavaScript("try { nx.state(\(sample)) } catch (e) {}; [nx.selfMap(), window.nxSelfMapErrors.join('\\n')]") { r, e in result = r; if let e { print("js error: \(e)") }; done = true }
        spin { done }
        let pair = result as? [String] ?? ["", ""], md = pair[0]
        if !pair[1].isEmpty { print("screens that didn't draw:\n" + pair[1]) }
        check(pair[1].isEmpty, "every screen draws")
        check(md.contains("## Connections"), "sidebar sections become headings")
        check(md.contains("### Your emails") && md.contains("Disconnect") && md.contains("## Organizations"), "emails in Connections, organizations listed")
        check(md.contains("**Day summary time**"), "setting titles listed")
        check(md.contains("When I write up your day"), "setting help listed")
        check(md.contains("# Organization") && md.contains("## Shared by me"), "organization side included")
        check(md.contains("## Join or create an organization"), "join-or-create screen included")
        check(!md.contains("undefined") && !md.contains("[object"), "no JS junk")
        check(md.count > 4000, "substantial map (\(md.count) chars)")
        check(!md.contains("PRIVATE"), "the user's own meetings, tasks and people stay out of the map")
        if CommandLine.arguments.count > 1 { try? md.write(toFile: CommandLine.arguments[1], atomically: true, encoding: .utf8) }
        exit(fails > 0 ? 1 : 0)
    }
}
