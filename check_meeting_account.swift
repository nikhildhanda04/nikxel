// Checks the meeting -> account -> profile routing and the per-org sent/shared records. No network.
//
//   swiftc -parse-as-library -o /tmp/cma check_meeting_account.swift \
//     src/Profiles.swift src/OrgRecord.swift src/GoogleSync.swift src/GoogleAuth.swift src/CloudSync.swift src/NikxelSettings.swift \
//     src/NoteExporter.swift src/NotePage.swift src/MOMGenerator.swift src/UsageLog.swift src/CaptureMode.swift src/Diag.swift \
//     src/SummaryTemplates.swift src/TwinProfile.swift src/ErpContext.swift
//   /tmp/cma
import Foundation
import Cocoa

/// ChatbotEngine's logger, which GoogleSync calls; not compiled into this check.
func cblog(_ s: String) {}
/// NotePage embeds PageShare's widget; the real one drags in the whole app.
/// GoogleSync/GoogleAuth show cards through NikxelView; nothing is shown here.
enum NikxelView {
    static func ask(icon: String? = nil, title: String, lines: [String], bulleted: Bool = false, buttons: [(String, () -> Void)]) {}
    static func tell(icon: String? = nil, title: String, lines: [String], lifetime: TimeInterval = 20, action: (() -> Void)? = nil) {}
}
extension NSWorkspace { func openFile(_ url: URL) {} }
enum PageShare { static func widget(editable: Bool) -> String { "" } }

@main
struct CheckMeetingAccount {
    static var failed = false
    static func check(_ ok: Bool, _ what: String) { print(ok ? "ok: \(what)" : "FAIL: \(what)"); if !ok { failed = true } }

    static func main() {
        let home = NSTemporaryDirectory() + "cma-\(UUID().uuidString)"
        Profiles.home = home
        Profiles.upsert(Profile(id: "a", name: "Personal", google: "a@x.com", erp: nil, orgId: nil, orgName: nil))
        Profiles.upsert(Profile(id: "b", name: "Nikxel", google: "hi@nikxel.ai", erp: nil, orgId: nil, orgName: nil))
        Profiles.setActive("a")

        check(GoogleSync.meetingAccount("# Standup\naccount: hi@nikxel.ai\n[Google Meet] Joined: A\n") == "hi@nikxel.ai", "account line read")
        check(GoogleSync.meetingAccount("account: hi@nikxel.ai\n\n[Google Meet] Joined: A") == "hi@nikxel.ai", "header-first account line read")
        check(GoogleSync.meetingAccount("# Standup\nno line here\n") == nil, "no line -> nil")
        check(GoogleSync.profile(forNote: "# S\naccount: hi@nikxel.ai\n")?.id == "b", "note with account routes to its profile")
        check(GoogleSync.profile(forNote: "# S\n")?.id == "a", "note without account -> active")
        check(GoogleSync.profile(forNote: "# S\n", transcript: "account: hi@nikxel.ai\n\nhello")?.id == "b", "account found in the transcript header")
        check(GoogleSync.profile(forNote: "# S\naccount: gone@x.com\n")?.id == "a", "unknown account -> active")
        check(GoogleSync.profile(forNote: "# S\n", transcript: "[Google Meet] Joined: A\n\nThem: account: hi@nikxel.ai\n")?.id == "a", "an account: said in the transcript body is not the header")

        let old = Data(#"{"skip":["x"],"sentAt":1}"#.utf8)
        let read = OrgRecord.parse(old, legacyOrg: "o1")
        check((read["o1"]?["skip"] as? [String]) == ["x"] && (read["o1"]?["sentAt"] as? Int) == 1 && read.count == 1, "old shape read as the migrated org's")
        let two = OrgRecord.setting(read, org: "o2", to: ["skip": [String](), "sentAt": 2])
        check(two["o1"]?["sentAt"] as? Int == 1 && two["o2"]?["sentAt"] as? Int == 2, "writing o2 keeps o1")
        let keyed = try! JSONSerialization.data(withJSONObject: two)
        check(OrgRecord.parse(keyed, legacyOrg: "zzz").keys.sorted() == ["o1", "o2"], "keyed shape read as is")
        check(OrgRecord.parse(nil, legacyOrg: "o1").isEmpty, "no file -> empty")

        let url = URL(fileURLWithPath: home + "/m.shared.json")
        try? FileManager.default.createDirectory(atPath: home, withIntermediateDirectories: true)
        try? old.write(to: url)
        OrgRecord.write(url, org: OrgRecord.unknown, legacyOrg: OrgRecord.unknown, record: ["project": "p"])
        check(OrgRecord.read(url, org: "_", legacyOrg: "_")?["project"] as? String == "p"
              && OrgRecord.read(url, org: "_", legacyOrg: "_")?["skip"] == nil, "offline key _ round-trips")
        try? FileManager.default.removeItem(atPath: home)
        exit(failed ? 1 : 0)
    }
}
