import Foundation

/// A workspace: one organization the user is in (or "Just me" without one), the email they're in it as,
/// and the ERP that belongs to it. The user sees workspaces by org name; `name` is kept for old files only.
/// Stored in ~/.nikxel/profiles.json; credentials live under google/<email>.json,
/// erp/<host>/session and cloud/<id>. Mirrors windows/src/main/system/profiles.ts.
struct Profile: Codable, Equatable {
    var id: String
    var name: String
    var google: String?
    var erp: String?
    var orgId: String?
    var orgName: String?
    /// When it was last the current workspace: removing the current one falls back to the most recent.
    var lastUsed: Double? = nil
    /// "revoked" (the server stopped knowing this computer) or "left" (no longer in the org): shown, not used.
    var signedOut: String? = nil

    /// What the user sees: the org's name, else "Just me".
    var title: String { orgName ?? "Just me" }
}

enum Profiles {
    static var home: String = NSHomeDirectory()
    private static var dir: String { home + "/.nikxel" }
    private static var file: String { dir + "/profiles.json" }
    private static let ourGoogleClient = "565089263477-94ghbjslgfp64b7pvgh69vcascqob8os"

    /// `ownerNamed`: profiles that took their org's name have been given back the user's (once).
    private struct Store: Codable { var active: String?; var profiles: [Profile]; var ownerNamed: Bool? = nil }
    private static var store: Store {
        get { (try? JSONDecoder().decode(Store.self, from: Data(contentsOf: URL(fileURLWithPath: file)))) ?? Store(active: nil, profiles: []) }
        set {
            try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
            if let d = try? JSONEncoder().encode(newValue) { try? d.write(to: URL(fileURLWithPath: file), options: .atomic) }
        }
    }

    static func all() -> [Profile] { store.profiles }

    /// A profile is the user's, so one Nikxel names is named after them: the name set in
    /// Nikxel's settings, else the Mac account's full name. The org shows beside it, never as it.
    static var ownerName: String {
        let s = (try? JSONSerialization.jsonObject(with: Data(contentsOf: URL(fileURLWithPath: dir + "/settings.json")))) as? [String: Any]
        let set = (s?["userName"] as? String)?.trimmingCharacters(in: .whitespaces) ?? ""
        return !set.isEmpty ? set : (NSFullUserName().isEmpty ? "Me" : NSFullUserName())
    }
    static var active: Profile? { let s = store; return s.profiles.first { $0.id == s.active } ?? mostRecent(s.profiles) }
    private static func mostRecent(_ ps: [Profile]) -> Profile? { ps.max { ($0.lastUsed ?? 0) < ($1.lastUsed ?? 0) } ?? ps.first }

    static func setActive(_ id: String) {
        var s = store; s.active = id
        if let i = s.profiles.firstIndex(where: { $0.id == id }) { s.profiles[i].lastUsed = Date().timeIntervalSince1970 }
        store = s
        NotificationCenter.default.post(name: Notification.Name("NikxelProfileChanged"), object: nil)
    }

    static func upsert(_ p: Profile) {
        var s = store
        if let i = s.profiles.firstIndex(where: { $0.id == p.id }) { s.profiles[i] = p } else { s.profiles.append(p) }
        store = s
    }

    /// Returns the Google account whose token went with it (no other profile used it), so its instance can be evicted.
    /// The current one falls back to the most recently used. `keepAccounts`: a merged duplicate, whose Google and ERP
    /// logins stay for the workspace it merged into.
    @discardableResult static func remove(_ id: String, keepAccounts: Bool = false) -> String? {
        var s = store
        guard let p = s.profiles.first(where: { $0.id == id }) else { return nil }
        s.profiles.removeAll { $0.id == id }
        if s.active == id { s.active = mostRecent(s.profiles)?.id }
        store = s
        let fm = FileManager.default
        for f in ["/cloud/" + id, "/projects-\(id).json", "/project-feed-\(id).json"] { try? fm.removeItem(atPath: dir + f) }
        if keepAccounts { NotificationCenter.default.post(name: Notification.Name("NikxelProfileChanged"), object: nil); return nil }
        let gone = p.google.flatMap { g in s.profiles.contains(where: { $0.google == g }) ? nil : g }
        if let g = gone { try? fm.removeItem(atPath: dir + "/google/\(g).json") }
        if let e = p.erp, !s.profiles.contains(where: { $0.erp == e }) { try? fm.removeItem(atPath: dir + "/erp/" + e) }
        NotificationCenter.default.post(name: Notification.Name("NikxelProfileChanged"), object: nil)
        return gone
    }

    /// A new, empty profile, made active.
    @discardableResult static func create(_ name: String) -> Profile {
        let p = Profile(id: String(UUID().uuidString.replacingOccurrences(of: "-", with: "").prefix(8)).lowercased(),
                        name: name, google: nil, erp: nil, orgId: nil, orgName: nil)
        upsert(p); setActive(p.id)
        return p
    }

    /// Points profile `id` at this Google account.
    static func setGoogle(_ email: String, for id: String) {
        guard var p = all().first(where: { $0.id == id }) else { return }
        p.google = email; upsert(p)
    }

    /// The workspaces writing as this email: asked about before it's disconnected, so none is left stranded.
    static func usedBy(google email: String) -> [Profile] { all().filter { $0.google == email } }

    /// Marks a workspace signed out (`reason`), or signed in again (nil).
    static func setSignedOut(_ id: String, _ reason: String?) {
        guard var p = all().first(where: { $0.id == id }), p.signedOut != reason else { return }
        p.signedOut = reason; upsert(p)
        NotificationCenter.default.post(name: Notification.Name("NikxelProfileChanged"), object: nil)
    }

    /// An ERP's login was disconnected: the workspaces that used it no longer have one.
    static func unlinkERP(_ host: String) {
        for var p in all() where p.erp == host { p.erp = nil; upsert(p) }
    }

    /// Disconnects a Google account: its token file goes and every profile that used it is left without one.
    static func unlinkGoogle(_ email: String) {
        for var p in all() where p.google == email { p.google = nil; upsert(p) }
        try? FileManager.default.removeItem(atPath: dir + "/google/\(email).json")
    }

    /// "g:<email>" / "erp:<host>" -> the active profile when it uses it (two profiles can share one Google
    /// account or ERP), else the first profile that does.
    static func owner(source: String) -> Profile? {
        func uses(_ p: Profile) -> Bool {
            if source.hasPrefix("g:") { return p.google == String(source.dropFirst(2)) }
            if source.hasPrefix("erp:") { return p.erp == String(source.dropFirst(4)) }
            return false
        }
        if let a = active, uses(a) { return a }
        return all().first(where: uses)
    }

    /// Gives profile `id` (the one that started the sign-in) this Google account when it has none, so a
    /// freshly added account becomes its account. A `_pending` profile is left alone: that is its own
    /// account still learning its email, and replacing it would drop the token.
    static func linkGoogle(_ email: String, to id: String?) {
        var s = store
        guard let i = s.profiles.firstIndex(where: { $0.id == id }), s.profiles[i].google == nil else { return }
        s.profiles[i].google = email
        store = s
    }

    /// Points the active profile at this ERP host (replacing its old one); the old host's
    /// erp/<host>/ goes when no profile references it any more.
    static func setActiveERP(_ host: String) {
        var s = store
        guard let id = (s.profiles.first { $0.id == s.active } ?? s.profiles.first)?.id,
              let i = s.profiles.firstIndex(where: { $0.id == id }) else { return }
        let old = s.profiles[i].erp
        s.profiles[i].erp = host
        store = s
        if let o = old, o != host, !s.profiles.contains(where: { $0.erp == o }) { try? FileManager.default.removeItem(atPath: dir + "/erp/" + o) }
    }

    static func fillGoogleEmail(_ email: String) {
        var s = store
        guard s.profiles.contains(where: { $0.google == "_pending" }) else { return }
        for i in s.profiles.indices where s.profiles[i].google == "_pending" { s.profiles[i].google = email }
        store = s
        let fm = FileManager.default, from = dir + "/google/_pending.json", to = dir + "/google/\(email).json"
        if fm.fileExists(atPath: from) { try? fm.removeItem(atPath: to); try? fm.moveItem(atPath: from, toPath: to) }
    }

    /// Turns the old single-account files into one profile. No-op once profiles.json exists.
    static func migrate() {
        let fm = FileManager.default
        guard !fm.fileExists(atPath: file) else {
            // Profiles used to be renamed to their org; those go back to the user's name, once.
            var s = store
            if s.ownerNamed != true {
                for i in s.profiles.indices where s.profiles[i].orgName != nil && s.profiles[i].name == s.profiles[i].orgName { s.profiles[i].name = ownerName }
                s.ownerNamed = true; store = s
            }
            return
        }
        func move(_ from: String, _ to: String) -> Bool {
            guard fm.fileExists(atPath: dir + "/" + from) else { return false }
            try? fm.createDirectory(atPath: (dir + "/" + to as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
            try? fm.removeItem(atPath: dir + "/" + to)
            guard (try? fm.moveItem(atPath: dir + "/" + from, toPath: dir + "/" + to)) != nil else { return false }
            chmod(dir + "/" + to, 0o600)
            return true
        }
        let settings = (try? JSONSerialization.jsonObject(with: Data(contentsOf: URL(fileURLWithPath: dir + "/settings.json")))) as? [String: Any]
        // No erpURL means the default ERP (ERP.base's fallback), if one was ever connected.
        let host = (settings?["erpURL"] as? String).flatMap { ERPAddress.host($0) }
            ?? (fm.fileExists(atPath: dir + "/erp_session") || fm.fileExists(atPath: dir + "/twin/erp.md") ? "erp.forklyft.in" : nil)
        let id = String(UUID().uuidString.replacingOccurrences(of: "-", with: "").prefix(8)).lowercased()
        var p = Profile(id: id, name: ownerName,
                        google: nil, erp: host, orgId: nil, orgName: nil)

        // A leftover bring-your-own Google client: its token only works with that client.
        if let creds = try? String(contentsOfFile: dir + "/google_creds.json", encoding: .utf8) {
            if !creds.contains(ourGoogleClient) { try? fm.removeItem(atPath: dir + "/google_token.json") }
            try? fm.removeItem(atPath: dir + "/google_creds.json")
        }
        if move("google_token.json", "google/_pending.json") { p.google = "_pending" }
        if let h = host { _ = move("erp_session", "erp/\(h)/session"); _ = move("twin/erp.md", "twin/erp-\(h).md") }
        _ = move("cloud-token", "cloud/\(id)")
        store = Store(active: id, profiles: [p], ownerNamed: true)
    }
}

/// Same host rule as ERP.origin: "https://erp.forklyft.in/odoo" -> "erp.forklyft.in".
/// Kept here so this file stands alone; ERP.address is the source of truth.
private enum ERPAddress {
    static func host(_ input: String) -> String? {
        var s = input.trimmingCharacters(in: .whitespacesAndNewlines)
        if s.isEmpty || s.contains(" ") { return nil }
        if !s.contains("://") { s = "https://" + s }
        guard let u = URL(string: s), let h = u.host?.lowercased(), h.contains(".") || h == "localhost" else { return nil }
        return h
    }
}
