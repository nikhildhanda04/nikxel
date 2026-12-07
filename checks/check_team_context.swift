// The chat's team section: everyone in each org, their projects, sent days and measured time; who sent nothing says so.
// CloudSync.teams asks every signed-in org with a token. Mirrors teamContext.test.ts.
//   sed 's/^@main$//' src/NikxelApp.swift > /tmp/NikxelApp_tc.swift && swiftc -parse-as-library -target arm64-apple-macos15.0 \
//     -o /tmp/ctc $(ls src/*.swift | grep -v NikxelApp.swift) /tmp/NikxelApp_tc.swift checks/check_team_context.swift && /tmp/ctc
import Foundation

@main struct CheckTeamContext {
    static func main() {
        var fails = 0
        func check(_ ok: Bool, _ what: String) { if !ok { fails += 1; print("FAIL: \(what)") } else { print("ok: \(what)") } }
        let json = """
        {"org":"Forklyft","days":14,"people":[
          {"name":"Piyush","email":"p@f.in","role":"member","projects":["POS","ERP"],"last_sent":"2026-12-06","days":[
            {"date":"2026-12-06","headline":"Shipped POS sync","stats":{"coding":150,"computer":330,"messages":40},"items":[{"what":"Fixed sync","project":"POS","minutes":90},{"what":"Standup","project":"","minutes":0}]},
            {"date":"2026-12-05","headline":"","stats":{"coding":30},"items":[]}]},
          {"name":"","email":"prince@f.in","role":"admin","projects":[],"last_sent":"2026-11-20","days":[]},
          {"name":"Shakil","email":"s@f.in","role":"member","projects":["POS"],"last_sent":null,"days":[]}]}
        """
        let team = try! JSONSerialization.jsonObject(with: Data(json.utf8)) as! [String: Any]
        let b = ChatContext.teamBlock([team])
        check(b.hasPrefix("### team: Forklyft (everyone in this organization"), "header names the org")
        check(b.contains("**Piyush** (p@f.in, member) · projects: POS, ERP · sent 2 days · 3h coding, 5h 30m at the computer, 40 messages"), "person line with totals")
        check(b.contains("- 2026-12-06 · 2h 30m coding, 5h 30m at the computer, 40 messages: Shipped POS sync"), "day line")
        check(b.contains("  - [POS] Fixed sync (1h 30m)\n  - Standup\n- 2026-12-05 · 30m coding\n"), "items")
        check(b.contains("**prince@f.in** (prince@f.in, admin) · projects: none · sent no day in this window (last sent 2026-11-20)"), "no name: the email")
        check(b.contains("**Shakil** (s@f.in, member) · projects: POS · sent no day in this window (never sent one)"), "never sent")
        check(ChatContext.teamBlock([]) == "", "no teams, nothing")

        Profiles.home = NSTemporaryDirectory() + "team-\(UUID().uuidString)"
        let cloud = Profiles.home + "/.nikxel/cloud/"
        try? FileManager.default.createDirectory(atPath: cloud, withIntermediateDirectories: true)
        for (id, org) in [("A", "o1"), ("B", "o2"), ("C", nil), ("D", "o4")] as [(String, String?)] { Profiles.upsert(Profile(id: id, name: "N", google: nil, erp: nil, orgId: org, orgName: org)) }
        for id in ["A", "B", "C"] { FileManager.default.createFile(atPath: cloud + id, contents: Data("tok-\(id)".utf8)) }
        var asked: [String] = []
        let t = CloudSync.teams { p, bearer in asked.append("\(p) \(bearer ?? "")"); return bearer == "tok-A" ? Data(json.utf8) : nil }
        check(asked == ["/api/device/team?days=14 tok-A", "/api/device/team?days=14 tok-B"], "no org or no token: not asked")
        check(t.map { $0["org"] as? String } == ["Forklyft"], "refused ones left out")

        print(fails == 0 ? "ALL PASS" : "\(fails) FAILED")
        exit(fails == 0 ? 0 : 1)
    }
}
