// Runnable check for per-account GoogleAuth (id_token email, account cache, file listing, auth URL).
//   swiftc -parse-as-library -target arm64-apple-macos15.0 -o /tmp/cga src/Profiles.swift src/GoogleAuth.swift check_google_accounts.swift && /tmp/cga
import Foundation

// GoogleAuth also references these; stand-ins keep the check compiling with just two source files.
enum Diag { static func log(_ tag: String, _ msg: String) {} }
enum CloudSync { static let backendBase = "" }
enum NikxelView { static func tell(icon: String, title: String, lines: [String], lifetime: Double) {} }

@main struct Check {
    static var fails = 0
    static func check(_ ok: Bool, _ what: String) { if !ok { fails += 1; print("FAIL: \(what)") } else { print("ok: \(what)") } }
    static func jwt(_ payload: String) -> String {
        let b = Data(payload.utf8).base64EncodedString().replacingOccurrences(of: "=", with: "")
        return "eyJhbGciOiJub25lIn0.\(b).sig"
    }
    static func main() {
        check(GoogleAuth.emailFromIDToken(jwt("{\"email\":\"Hi@Nikxel.ai\"}")) == "hi@nikxel.ai", "email from id_token, lowercased")
        check(GoogleAuth.emailFromIDToken("garbage") == nil, "garbage is nil")
        check(GoogleAuth.emailFromIDToken(jwt("{\"sub\":\"1\"}")) == nil, "no email claim is nil")

        let h = NSTemporaryDirectory() + "nikxel-ga-" + UUID().uuidString
        let g = h + "/.nikxel/google"
        try? FileManager.default.createDirectory(atPath: g, withIntermediateDirectories: true)
        for e in ["a@x.com", "b@y.com"] { try? "{\"refresh_token\":\"r-\(e)\"}".write(toFile: "\(g)/\(e).json", atomically: true, encoding: .utf8) }
        Profiles.home = h
        check(GoogleAuth.all.map(\.email).sorted() == ["a@x.com", "b@y.com"], "all lists google/*.json")
        check(GoogleAuth.account("a@x.com") === GoogleAuth.account("a@x.com"), "account is cached")
        check(GoogleAuth.account("a@x.com").isAuthorized && !GoogleAuth.account("c@z.com").isAuthorized, "each reads its own file")

        // A profile with no Google gets the added account; a linked one is left alone.
        Profiles.upsert(Profile(id: "p1", name: "Personal", google: nil, erp: nil, orgId: nil, orgName: nil))
        Profiles.setActive("p1")
        check(GoogleAuth.active == nil, "no google, no active account")
        Profiles.linkGoogle("n@x.com", to: "p1")
        check(GoogleAuth.active?.email == "n@x.com", "link makes it the active account")
        Profiles.linkGoogle("other@x.com", to: "p1")
        check(GoogleAuth.active?.email == "n@x.com", "linked profile left alone")
        // Add profile → "Add another account": the profile being set up gets it, even when another is active.
        Profiles.upsert(Profile(id: "p2", name: "Side", google: nil, erp: nil, orgId: nil, orgName: nil))
        Profiles.linkGoogle("side@x.com", to: "p2")
        check(Profiles.all().first { $0.id == "p2" }?.google == "side@x.com" && GoogleAuth.active?.email == "n@x.com", "linkGoogle targets the profile that asked, not the active one")

        // A `_pending` profile (migrated, email not known yet) keeps its account and token file.
        Profiles.upsert(Profile(id: "pm", name: "Migrated", google: "_pending", erp: nil, orgId: nil, orgName: nil))
        try? "{\"refresh_token\":\"mig\"}".write(toFile: "\(g)/_pending.json", atomically: true, encoding: .utf8)
        Profiles.linkGoogle("new@x.com", to: "pm")
        check(Profiles.all().first { $0.id == "pm" }?.google == "_pending" && FileManager.default.fileExists(atPath: "\(g)/_pending.json"), "linkGoogle leaves a _pending profile and its token alone")

        // A pre-openid token never gets an id_token: the email comes from calendars/primary.
        GoogleAuth.primaryCalendar = { _, done in done(Data(#"{"id":"Mig@X.com","summary":"Mig"}"#.utf8)) }
        let pend = GoogleAuth.account("_pending")
        _ = pend.isAuthorized
        pend.resolvePendingEmail(accessToken: "at")
        check(pend.email == "mig@x.com" && Profiles.all().first { $0.id == "pm" }?.google == "mig@x.com", "rekey from calendars/primary fills the profile")
        check(GoogleAuth.account("mig@x.com") === pend && (try? String(contentsOfFile: "\(g)/mig@x.com.json", encoding: .utf8))?.contains("mig") == true
              && !FileManager.default.fileExists(atPath: "\(g)/_pending.json"), "and moves the instance and the token file")
        GoogleAuth.primaryCalendar = { _, done in done(Data(#"{"id":"primary"}"#.utf8)) }
        let pend2 = GoogleAuth.account("_pending")
        pend2.resolvePendingEmail(accessToken: "at")
        check(pend2.email == "_pending", "a calendar id that isn't an email leaves it pending")

        // Reconnect through add keeps the cached instance and gives it the new tokens.
        let old = GoogleAuth.account("r@x.com")
        try? "{\"refresh_token\":\"old\"}".write(toFile: "\(g)/r@x.com.json", atomically: true, encoding: .utf8)
        _ = old.isAuthorized
        try? "{\"refresh_token\":\"new\"}".write(toFile: "\(g)/_pending.json", atomically: true, encoding: .utf8)
        let fresh = GoogleAuth(email: "_pending")
        _ = fresh.isAuthorized
        let got = GoogleAuth.completeAdd(fresh, email: "r@x.com")
        check(got === old && GoogleAuth.account("r@x.com") === old, "reconnect keeps the instance")
        check((try? String(contentsOfFile: "\(g)/r@x.com.json", encoding: .utf8))?.contains("new") == true, "and its file has the new token")
        // A reconnect that returns no refresh token keeps the old one.
        try? "{\"access_token\":\"a2\"}".write(toFile: "\(g)/_pending.json", atomically: true, encoding: .utf8)
        _ = GoogleAuth.completeAdd(GoogleAuth(email: "_pending"), email: "r@x.com")
        check((try? String(contentsOfFile: "\(g)/r@x.com.json", encoding: .utf8))?.contains("\"new\"") == true, "adopt keeps the refresh token when the new one is nil")
        // Disconnect: the cached instance is evicted and inert, so it can't write the file back.
        let ev = GoogleAuth.account("ev@x.com")
        try? "{\"refresh_token\":\"e\"}".write(toFile: "\(g)/ev@x.com.json", atomically: true, encoding: .utf8)
        _ = ev.isAuthorized
        GoogleAuth.evict("ev@x.com")
        check(!ev.isAuthorized && GoogleAuth.account("ev@x.com") !== ev && GoogleAuth.account("ev@x.com").isAuthorized, "evict: the old instance is inert; a new one reads the file")

        func q(_ sel: Bool, _ hint: String? = nil) -> [String: String] {
            let u = GoogleAuth.authURL(clientId: "cid", redirect: "http://127.0.0.1:1/callback", challenge: "ch", selectAccount: sel, state: "st", loginHint: hint)
            var out: [String: String] = [:]
            for i in URLComponents(url: u, resolvingAgainstBaseURL: false)?.queryItems ?? [] { out[i.name] = i.value }
            return out
        }
        check(q(true)["prompt"] == "select_account consent", "add asks which account")
        check(q(false)["prompt"] == "consent" && q(false)["login_hint"] == nil, "reconnect is plain consent")
        check(q(false, "a@x.com")["login_hint"] == "a@x.com", "reconnect hints the email")
        check(q(true)["client_id"] == "cid" && q(true)["code_challenge"] == "ch" && q(true)["state"] == "st", "other params kept")
        exit(fails == 0 ? 0 : 1)
    }
}
