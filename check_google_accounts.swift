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
