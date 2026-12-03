// Runnable check for Profiles (migration, active, remove refcounts, owner, fillGoogleEmail).
//   swiftc -parse-as-library -target arm64-apple-macos15.0 -o /tmp/cpr src/Profiles.swift check_profiles.swift && /tmp/cpr
import Foundation

@main struct Check {
    static var fails = 0
    static func check(_ ok: Bool, _ what: String) { if !ok { fails += 1; print("FAIL: \(what)") } else { print("ok: \(what)") } }
    static func fresh() -> String {
        let h = NSTemporaryDirectory() + "nikxel-pr-" + UUID().uuidString
        try? FileManager.default.createDirectory(atPath: h + "/.nikxel/twin", withIntermediateDirectories: true)
        Profiles.home = h
        return h + "/.nikxel/"
    }
    static func w(_ p: String, _ s: String) { try? s.write(toFile: p, atomically: true, encoding: .utf8) }
    static func r(_ p: String) -> String? { try? String(contentsOfFile: p, encoding: .utf8) }
    static func ex(_ p: String) -> Bool { FileManager.default.fileExists(atPath: p) }
    static func mode(_ p: String) -> Int { ((try? FileManager.default.attributesOfItem(atPath: p))?[.posixPermissions] as? Int) ?? -1 }

    static func main() {
        var d = fresh()
        w(d + "google_token.json", "{}"); w(d + "erp_session", "abc"); w(d + "cloud-token", "tok"); w(d + "twin/erp.md", "x")
        w(d + "settings.json", "{\"erpURL\":\"https://erp.forklyft.in/odoo\",\"userName\":\"Asha\",\"orgName\":\"Acme\"}")
        Profiles.migrate()
        check(Profiles.all().count == 1, "one profile")
        let a = Profiles.active!
        check(a.erp == "erp.forklyft.in" && a.google == "_pending" && a.name == "Asha", "active fields, named after the user (not the org)")
        check(ex(d + "google/_pending.json"), "google moved")
        check(r(d + "erp/erp.forklyft.in/session") == "abc", "erp session moved")
        check(r(d + "cloud/" + a.id) == "tok", "cloud token moved")
        check(ex(d + "twin/erp-erp.forklyft.in.md"), "twin renamed")
        check(!ex(d + "google_token.json") && !ex(d + "erp_session") && !ex(d + "cloud-token") && !ex(d + "twin/erp.md"), "old files gone")
        check([d + "google/_pending.json", d + "erp/erp.forklyft.in/session", d + "cloud/" + a.id].allSatisfy { mode($0) == 0o600 }, "credentials 0600")
        Profiles.migrate()
        check(Profiles.all().count == 1, "idempotent")

        Profiles.fillGoogleEmail("a@x.com")
        check(Profiles.active?.google == "a@x.com" && ex(d + "google/a@x.com.json") && !ex(d + "google/_pending.json"), "fillGoogleEmail")
        var b = a; b.id = "bbbb"; b.name = "B"
        Profiles.upsert(b)
        Profiles.remove("bbbb")
        check(ex(d + "google/a@x.com.json"), "shared google survives removing B")
        check(Profiles.owner(source: "erp:erp.forklyft.in")?.id == a.id && Profiles.owner(source: "g:a@x.com")?.id == a.id, "owner")
        Profiles.remove(a.id)
        check(!ex(d + "google/a@x.com.json") && !ex(d + "erp/erp.forklyft.in") && !ex(d + "cloud/" + a.id), "removing last user deletes credentials")

        d = fresh()
        Profiles.migrate()
        check(Profiles.all().count == 1 && Profiles.active?.name == Profiles.ownerName && Profiles.active?.google == nil && Profiles.active?.erp == nil, "empty home -> empty profile named after the account")

        // A profile that took its org's name gets the user's back, once; a later rename sticks.
        d = fresh()
        w(d + "settings.json", "{\"userName\":\"Asha\"}")
        w(d + "profiles.json", "{\"active\":\"x\",\"profiles\":[{\"id\":\"x\",\"name\":\"Acme\",\"orgId\":\"o1\",\"orgName\":\"Acme\"},{\"id\":\"y\",\"name\":\"Work\",\"orgId\":\"o2\",\"orgName\":\"Beta\"}]}")
        Profiles.migrate()
        check(Profiles.all().map(\.name) == ["Asha", "Work"], "org-named profile renamed to the user; own name kept: \(Profiles.all().map(\.name))")
        var x = Profiles.all()[0]; x.name = "Acme"; Profiles.upsert(x); Profiles.migrate()
        check(Profiles.all()[0].name == "Acme", "renamed only once")

        d = fresh()
        w(d + "google_token.json", "{}"); w(d + "google_creds.json", "{\"client_id\":\"other.apps.googleusercontent.com\"}")
        Profiles.migrate()
        check(Profiles.active?.google == nil && !ex(d + "google/_pending.json") && !ex(d + "google_creds.json") && !ex(d + "google_token.json"), "foreign client: token dropped")

        d = fresh()
        w(d + "google_token.json", "{}"); w(d + "google_creds.json", "{\"client_id\":\"565089263477-94ghbjslgfp64b7pvgh69vcascqob8os.apps.googleusercontent.com\"}")
        Profiles.migrate()
        check(Profiles.active?.google == "_pending" && ex(d + "google/_pending.json") && !ex(d + "google_creds.json"), "our client: token kept")

        d = fresh()
        w(d + "erp_session", "abc"); w(d + "twin/erp.md", "x")
        Profiles.migrate()
        check(Profiles.active?.erp == "erp.forklyft.in" && r(d + "erp/erp.forklyft.in/session") == "abc" && ex(d + "twin/erp-erp.forklyft.in.md") && !ex(d + "erp_session"), "no erpURL: default ERP migrated")

        d = fresh()
        Profiles.migrate()
        let n = Profiles.create("Side")
        w(d + "google/x@y.com.json", "{}"); Profiles.setGoogle("x@y.com", for: n.id)
        check(Profiles.active?.id == n.id && Profiles.active?.google == "x@y.com", "create makes the profile active; setGoogle points it at an account")
        Profiles.unlinkGoogle("x@y.com")
        check(Profiles.active?.google == nil && !ex(d + "google/x@y.com.json"), "unlinkGoogle clears the profile and removes the token file")

        var posts = 0
        let obs = NotificationCenter.default.addObserver(forName: Notification.Name("NikxelProfileChanged"), object: nil, queue: nil) { _ in posts += 1 }
        let other = Profiles.create("Third"); Profiles.setActive(n.id)
        let before = posts
        Profiles.remove(other.id)
        check(posts == before + 1 && Profiles.active?.id == n.id, "removing an inactive profile still posts the change")
        NotificationCenter.default.removeObserver(obs)

        exit(fails == 0 ? 0 : 1)
    }
}
