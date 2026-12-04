// Workspaces (Profiles + CloudSync): the current one falls back to the most recently used, a 401 signs a workspace
// out (and signing in again clears it), two workspaces on one org merge keeping its ERP and token, removing a
// workspace tells the server, and ERP disconnect / email removal never leave a workspace pointing at nothing.
//   swiftc -parse-as-library -target arm64-apple-macos15.0 -o /tmp/cws src/CloudSync.swift src/Profiles.swift checks/check_workspaces.swift && /tmp/cws
import Foundation

@main struct CheckWorkspaces {
    static func main() {
        var fails = 0
        func check(_ ok: Bool, _ what: String) { if !ok { fails += 1; print("FAIL: \(what)") } else { print("ok: \(what)") } }
        Profiles.home = NSTemporaryDirectory() + "ws-\(UUID().uuidString)"
        let cloud = Profiles.home + "/.nikxel/cloud/"
        try? FileManager.default.createDirectory(atPath: cloud, withIntermediateDirectories: true)
        func tok(_ id: String, _ t: String) { FileManager.default.createFile(atPath: cloud + id, contents: Data(t.utf8)) }
        func ws(_ id: String, org: String?, erp: String? = nil, google: String? = "a@x.com") {
            Profiles.upsert(Profile(id: id, name: "N", google: google, erp: erp, orgId: org, orgName: org.map { "Org " + $0 }))
        }

        ws("f", org: "F", erp: "erp.f"); ws("v", org: "V"); tok("f", "tf"); tok("v", "tv")
        Profiles.setActive("v"); Thread.sleep(forTimeInterval: 0.01); Profiles.setActive("f")
        check(Profiles.active?.title == "Org F", "a workspace shows its org's name")
        check(Profile(id: "x", name: "N", google: nil, erp: nil, orgId: nil, orgName: nil).title == "Just me", "no org: Just me")

        CloudSync.signedOut(token: "tv")
        check(Profiles.all().first { $0.id == "v" }?.signedOut == "revoked", "a 401 signs that workspace out")
        Profiles.setActive("v")
        check(CloudSync.token == nil, "a signed-out workspace has no token to use")
        Profiles.setSignedOut("v", nil); Profiles.setActive("f")

        // A duplicate of F (a pairing code on top of a sign-in): merges into the one with the ERP; logins kept.
        ws("f2", org: "F", google: "b@x.com"); tok("f2", "tf2"); Profiles.setActive("f2")
        CloudSync.mergeDuplicates()
        check(Profiles.all().map(\.id).sorted() == ["f", "v"], "duplicates on one org merge: \(Profiles.all().map(\.id))")
        check(Profiles.active?.id == "f" && CloudSync.token == "tf", "the kept one is current, with its own token")

        var sent: [String] = []
        CloudSync.removeWorkspace("f") { path, _, bearer in sent.append("\(path) \(bearer ?? "")"); return (200, nil) }
        check(sent == ["/api/device/logout tf"], "removing a workspace tells the server: \(sent)")
        check(Profiles.active?.id == "v", "the most recent one becomes current")

        ws("w", org: "W", erp: "erp.f")
        Profiles.unlinkERP("erp.f")
        check(Profiles.all().allSatisfy { $0.erp == nil }, "ERP disconnect leaves no workspace pointing at it")
        check(Profiles.usedBy(google: "a@x.com").map(\.id).sorted() == ["v", "w"], "who writes as an email is known before it's removed")

        print(fails == 0 ? "ALL PASS" : "\(fails) FAILED")
        exit(fails == 0 ? 0 : 1)
    }
}
