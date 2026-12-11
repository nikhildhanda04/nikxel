import Foundation
import Observation

/// The user's Nikxel account: the same one as the desktop app, on the same server. Sign in
/// with Google, or with a pairing code from the dashboard; either gives this iPhone a device
/// token. Mirrors CloudSync.swift (Mac), cloudSync.ts (Windows) and Account.kt (Android).
///
/// DATA BOUNDARY, same as the desktop: what leaves the phone is Google's ID token at sign-in,
/// and a meeting's minutes minus its Client Summary when the user picks Share to a Project.
/// Never the transcript or the audio.
@MainActor @Observable
final class Account {
    static let shared = Account()

    struct Project: Identifiable, Hashable { let id: String; let name: String }

    /// The server; Debug builds take `-accountServer http://<ip>:<port>` at launch, for a stand-in.
    static var server: String {
        #if DEBUG
        if let s = UserDefaults.standard.string(forKey: "accountServer"), !s.isEmpty {
            return s.hasSuffix("/") ? String(s.dropLast()) : s
        }
        #endif
        return Google.backend
    }

    static let notInOrg = "Your Google account isn't in an organization yet. Start one, or paste the invite link your admin sent you."
    private static let unreachable = "Couldn't reach the Nikxel server. Check your internet, then try again."
    private static let disconnected = "This iPhone was disconnected from your organization. Sign in again in Settings."

    private let d = UserDefaults.standard
    private var token: String? { didSet { Keychain.set(token, for: "nikxelDeviceToken") } }
    private(set) var email: String { didSet { d.set(email, forKey: "accountEmail") } }
    private(set) var orgName: String { didSet { d.set(orgName, forKey: "orgName") } }
    private(set) var orgId: String { didSet { d.set(orgId, forKey: "orgId") } }

    var signedIn: Bool { !(token ?? "").isEmpty }

    private init() {
        token = Keychain.get("nikxelDeviceToken")
        email = d.string(forKey: "accountEmail") ?? ""
        orgName = d.string(forKey: "orgName") ?? ""
        orgId = d.string(forKey: "orgId") ?? ""
    }

    // MARK: Sign in

    /// Google's ID token (who the user is): reuses the connected Google account, or connects it.
    /// Throws with what to tell the user.
    func googleIDToken() async throws -> String {
        let google = Google.shared
        if !google.isConnected {
            await google.connect()
        }
        do { return try await google.freshIDToken() } catch {
            throw AppError(google.lastError ?? error.localizedDescription)
        }
    }

    /// Google's ID token for a device token. nil when signed in, else what to tell the user
    /// (`Account.notInOrg` when the account has no organization yet).
    /// `extra` starts an organization (["org_name": …]) or joins one (["invite": …]).
    func signIn(idToken: String, extra: [String: String] = [:]) async -> String? {
        let body = extra.merging(["id_token": idToken]) { $1 }
        guard let r = await call("POST", "/api/auth/app", body, auth: false) else { return Self.unreachable }
        switch r.status {
        case 401: return "Google couldn't confirm who you are. Try signing in again."
        case 403: return Self.notInOrg
        case 404: return "That invite link doesn't work any more. Ask your admin for a new one."
        case 503: return "Your organization's server isn't set up for Google sign-in yet. Use a pairing code for now."
        default: break
        }
        guard r.ok, let tok = r.obj?["deviceToken"] as? String, !tok.isEmpty else {
            return "Sign-in didn't work" + ((r.obj?["error"] as? String).map { " (\($0))" } ?? "") + ". Try again."
        }
        save(tok, org: r.obj?["org"] as? String ?? "")
        let who = Self.profile(fromIDToken: idToken)
        email = who.email ?? ""
        if Settings.shared.userName.trimmingCharacters(in: .whitespaces).isEmpty, let name = who.name, !name.isEmpty {
            Settings.shared.userName = name
        }
        await fillOrg()
        return nil
    }

    /// A pairing code from the dashboard for a device token. nil when connected, else what to tell the user.
    func pair(code: String) async -> String? {
        let c = code.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !c.isEmpty else { return "Type the 6-digit code from Nikxel on your computer." }
        guard let r = await call("POST", "/api/pair", ["code": c], auth: false) else { return Self.unreachable }
        guard r.ok, let tok = r.obj?["deviceToken"] as? String, !tok.isEmpty else {
            return "That code didn't work. Each code works once, for 10 minutes: on your computer, Organization › Connect your phone › New code, then type the new one."
        }
        save(tok, org: "")
        email = ""
        await fillOrg()
        return nil
    }

    /// The invite code out of an invite link (…?join=<hex>), or what was pasted.
    static func inviteCode(_ pasted: String) -> String {
        if let r = pasted.range(of: #"join=[0-9a-f]+"#, options: .regularExpression) {
            return String(pasted[r].dropFirst(5))
        }
        return pasted.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func save(_ tok: String, org: String) {
        token = tok; orgId = ""; orgName = org
        d.removeObject(forKey: "accountProjects")
    }

    /// The organization's id and name, from GET /api/org.
    func fillOrg() async {
        guard let o = await call("GET", "/api/org")?.obj?["org"] as? [String: Any] else { return }
        if let id = o["id"] as? String, !id.isEmpty { orgId = id }
        if let name = o["name"] as? String, !name.isEmpty { orgName = name }
    }

    /// Sign out: the server drops this iPhone's token (the membership stays), then the iPhone forgets it.
    /// Offline, it only forgets.
    func logOut() async {
        if signedIn { _ = await call("POST", "/api/device/logout", [:]) }
        signOut()
    }

    /// Forgets the device token and the organization on this iPhone; the notes stay, and so does Google.
    func signOut() {
        token = nil; email = ""; orgName = ""; orgId = ""
        d.removeObject(forKey: "accountProjects")
    }

    // MARK: Projects and sharing

    /// The user's projects in the dashboard; the last good list when the server can't be reached.
    func projects() async throws -> [Project] {
        guard signedIn else { return [] }
        let r = await call("GET", "/api/device/projects")
        if r?.status == 401 { signOut(); throw AppError(Self.disconnected) }
        if let list = r?.json as? [[String: Any]] {
            if let data = try? JSONSerialization.data(withJSONObject: list) { d.set(data, forKey: "accountProjects") }
            return Self.parse(list)
        }
        let cached = d.data(forKey: "accountProjects").flatMap { try? JSONSerialization.jsonObject(with: $0) as? [[String: Any]] }
        return Self.parse(cached ?? [])
    }

    private static func parse(_ list: [[String: Any]]) -> [Project] {
        list.compactMap { o in
            guard let id = o["id"] as? String, let name = o["name"] as? String, !id.isEmpty, !name.isEmpty else { return nil }
            return Project(id: id, name: name)
        }
    }

    /// The minutes as shared to a project: everything but "## Client Summary" (up to the next "## "),
    /// capped at the server's 20000 characters. Never the transcript. CloudSync.meetingShareBody, word for word.
    static func shareBody(_ md: String) -> String {
        var skipping = false
        let kept = md.components(separatedBy: "\n").filter { line in
            if line.hasPrefix("## ") { skipping = line.dropFirst(3).trimmingCharacters(in: .whitespaces).lowercased() == "client summary" }
            return !skipping
        }.joined(separator: "\n")
        guard kept.utf16.count > 20000 else { return kept }
        return String(kept[..<kept.utf16.index(kept.utf16.startIndex, offsetBy: 20000)])
    }

    /// Sends a note's minutes to a project; sharing the same note again replaces it.
    /// nil when sent, else what to tell the user.
    func share(_ note: Note, to project: Project) async -> String? {
        // The note's time stamp, which survives a rename (its file name doesn't).
        let id = "ios-" + NoteName.stamp(note.stem)
        let md = note.markdown
        // An unnamed note's title is only "Meeting"; its "# " heading says what it was about.
        let heading = md.components(separatedBy: "\n").first(where: { $0.hasPrefix("# ") })
            .map { $0.dropFirst(2).trimmingCharacters(in: .whitespaces) }
        let title = NoteName.isUnnamed(note.stem) && !(heading ?? "").isEmpty ? heading! : note.title
        let day = DateFormatter()
        day.locale = Locale(identifier: "en_US_POSIX"); day.dateFormat = "yyyy-MM-dd"
        let body: [String: Any] = ["meeting_id": id, "title": title, "date": day.string(from: note.date), "body": Self.shareBody(md)]
        let path = "/api/projects/\(project.id.addingPercentEncoding(withAllowedCharacters: .alphanumerics.union(CharacterSet(charactersIn: "-._~"))) ?? project.id)/meetings"
        guard let r = await call("POST", path, body) else { return Self.unreachable }
        if r.status == 401 { signOut(); return Self.disconnected }
        if r.status == 404 { return "You're not on \(project.name) any more. Ask your admin to add you." }
        return r.ok ? nil : "It didn't send (error \(r.status)). Try again."
    }

    // MARK: HTTP

    struct Reply {
        let status: Int
        let json: Any?
        var ok: Bool { (200..<300).contains(status) }
        var obj: [String: Any]? { json as? [String: Any] }
    }

    /// One call to the server; nil when it can't be reached.
    func call(_ method: String, _ path: String, _ body: [String: Any]? = nil, auth: Bool = true) async -> Reply? {
        guard let url = URL(string: Self.server + path) else { return nil }
        var req = URLRequest(url: url, timeoutInterval: 20)
        req.httpMethod = method
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        if auth, let t = token, !t.isEmpty { req.setValue("Bearer \(t)", forHTTPHeaderField: "Authorization") }
        if let body {
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            req.httpBody = try? JSONSerialization.data(withJSONObject: body)
        }
        guard let result = try? await URLSession.shared.data(for: req) else { return nil }
        let (data, resp) = result
        return Reply(status: (resp as? HTTPURLResponse)?.statusCode ?? 0, json: try? JSONSerialization.jsonObject(with: data))
    }

    /// Email and name from a Google ID token's payload (no check needed: the server verifies it).
    nonisolated static func profile(fromIDToken token: String) -> (email: String?, name: String?) {
        let parts = token.split(separator: ".")
        guard parts.count > 1 else { return (nil, nil) }
        var b64 = String(parts[1]).replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        while b64.count % 4 != 0 { b64 += "=" }
        guard let data = Data(base64Encoded: b64),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return (nil, nil) }
        return (obj["email"] as? String, obj["name"] as? String)
    }
}
