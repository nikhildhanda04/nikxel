import AuthenticationServices
import CryptoKit
import Foundation
import Network
import Observation
import UIKit

/// Google sign-in with the same published "Desktop app" client as the Mac
/// (GoogleAuth.swift): its secret lives only on nikxel-api, which swaps codes and
/// refresh tokens, so nothing secret ships in the app.
///
/// A Desktop client only redirects to a loopback address, so while the sign-in sheet
/// is open the app listens on 127.0.0.1, catches the code, and closes the sheet.
@MainActor @Observable
final class Google: NSObject {
    static let shared = Google()

    static let clientId = "565089263477-94ghbjslgfp64b7pvgh69vcascqob8os.apps.googleusercontent.com"
    static let backend = "https://nikxel-api.viziontools.com"
    static let scopes = [
        "https://www.googleapis.com/auth/calendar.readonly",
        "https://www.googleapis.com/auth/calendar.events",
        "https://www.googleapis.com/auth/tasks",
    ]
    static let identity = ["openid", "email", "profile"]
    /// Optional: lets the chat read, draft and file mail (the Mac's avatar chat does the same).
    static let mailScope = "https://www.googleapis.com/auth/gmail.modify"

    private(set) var email: String?
    private(set) var busy = false
    var lastError: String?

    private var refreshToken: String? { didSet { Keychain.set(refreshToken, for: "googleRefresh") } }
    private var accessToken: String?
    private var expiry: Date?
    /// The scopes the user actually ticked.
    private(set) var granted: Set<String> = []
    /// Google's ID token (who the user is), for signing in to the organization dashboard.
    private var idToken: (value: String, until: Date)?
    private var listener: NWListener?
    private var authSession: ASWebAuthenticationSession?

    var isConnected: Bool { refreshToken != nil }
    var hasMail: Bool { isConnected && granted.contains(Self.mailScope) }

    private override init() {
        super.init()
        refreshToken = Keychain.get("googleRefresh")
        email = UserDefaults.standard.string(forKey: "googleEmail")
        granted = Set(UserDefaults.standard.stringArray(forKey: "googleScopes") ?? [])
    }

    func disconnect() {
        refreshToken = nil; accessToken = nil; expiry = nil; email = nil; granted = []; idToken = nil
        UserDefaults.standard.removeObject(forKey: "googleEmail")
        UserDefaults.standard.removeObject(forKey: "googleScopes")
    }

    // MARK: Sign in

    func connect() async {
        busy = true; lastError = nil
        defer { busy = false }
        do {
            let verifier = Self.randomURLSafe(64)
            let state = Self.randomURLSafe(24)
            let (listener, port) = try await bindLoopback()
            self.listener = listener
            let redirect = "http://127.0.0.1:\(port)"
            let code = try await withCheckedThrowingContinuation { (cont: CheckedContinuation<String, Error>) in
                var settled = false
                func settle(_ r: Result<String, Error>) {
                    guard !settled else { return }
                    settled = true
                    cont.resume(with: r)
                }
                listener.newConnectionHandler = { conn in
                    conn.start(queue: .main)
                    conn.receive(minimumIncompleteLength: 1, maximumLength: 16_384) { data, _, _, _ in
                        let req = data.flatMap { String(data: $0, encoding: .utf8) } ?? ""
                        let code = Self.queryParam(req, "code"), back = Self.queryParam(req, "state")
                        let ok = code != nil && back == state
                        let html = "<html><body style='font-family:-apple-system;text-align:center;padding:60px'><h2>\(ok ? "Nikxel: connected &#10003;" : "Authorization failed")</h2></body></html>"
                        let resp = "HTTP/1.1 200 OK\r\nContent-Type: text/html; charset=utf-8\r\nContent-Length: \(html.utf8.count)\r\nConnection: close\r\n\r\n\(html)"
                        conn.send(content: Data(resp.utf8), completion: .contentProcessed { _ in conn.cancel() })
                        Task { @MainActor in
                            Google.shared.authSession?.cancel()
                            if ok, let code { settle(.success(code)) }
                            else if req.contains("error=") { settle(.failure(AppError("Google sign-in was cancelled."))) }
                        }
                    }
                }
                let url = Self.authURL(redirect: redirect, challenge: Self.challenge(verifier), state: state)
                let session = ASWebAuthenticationSession(url: url, callback: .customScheme("nikxel")) { _, error in
                    Task { @MainActor in
                        // Cancelled by us once the code arrived, or by the user.
                        try? await Task.sleep(for: .milliseconds(400))
                        settle(.failure(AppError(error == nil ? "Sign-in ended." : "Google sign-in was cancelled.")))
                    }
                }
                session.presentationContextProvider = self
                session.prefersEphemeralWebBrowserSession = false
                self.authSession = session
                session.start()
            }
            listener.cancel(); self.listener = nil
            try await exchange(code: code, redirect: redirect, verifier: verifier)
        } catch {
            listener?.cancel(); listener = nil
            lastError = error.localizedDescription
        }
    }

    private func exchange(code: String, redirect: String, verifier: String) async throws {
        let obj = try await Self.swap("token", ["code": code, "redirect_uri": redirect, "code_verifier": verifier])
        guard let at = obj["access_token"] as? String else {
            throw AppError("Google sign-in failed: \(obj["error_description"] as? String ?? obj["error"] as? String ?? "no token").")
        }
        accessToken = at
        expiry = Date().addingTimeInterval((obj["expires_in"] as? Double ?? 3600) - 60)
        if let rt = obj["refresh_token"] as? String { refreshToken = rt }
        if let id = obj["id_token"] as? String, let mail = Self.email(fromIDToken: id) {
            email = mail
            UserDefaults.standard.set(mail, forKey: "googleEmail")
        }
        let granted = Set((obj["scope"] as? String ?? "").split(separator: " ").map(String.init))
        remember(granted: granted, obj)
        let missing = Self.scopes.filter { !granted.contains($0) }
        if !missing.isEmpty {
            lastError = "Connected, but some permissions were unticked. Reconnect and leave every box ticked for calendar and tasks."
        }
    }

    /// A valid access token, refreshed through nikxel-api when it has expired.
    func token() async throws -> String {
        if let at = accessToken, let exp = expiry, exp > Date() { return at }
        guard let rt = refreshToken else { throw AppError("Connect your Google account in Settings first.") }
        let obj = try await Self.swap("refresh", ["refresh_token": rt])
        guard let at = obj["access_token"] as? String else {
            if (obj["error"] as? String) == "invalid_grant" { disconnect() }
            throw AppError("Google sign-in expired. Reconnect in Settings.")
        }
        accessToken = at
        expiry = Date().addingTimeInterval((obj["expires_in"] as? Double ?? 3600) - 60)
        if let sc = obj["scope"] as? String { remember(granted: Set(sc.split(separator: " ").map(String.init)), obj) }
        else if let id = obj["id_token"] as? String { idToken = (id, Date().addingTimeInterval(50 * 60)) }
        return at
    }

    private func remember(granted g: Set<String>, _ obj: [String: Any]) {
        if !g.isEmpty {
            granted = g
            UserDefaults.standard.set(Array(g), forKey: "googleScopes")
        }
        if let id = obj["id_token"] as? String { idToken = (id, Date().addingTimeInterval(50 * 60)) }
    }

    /// A fresh Google ID token, refreshing for one when the last has aged.
    func freshIDToken() async throws -> String {
        if let t = idToken, t.until > Date() { return t.value }
        accessToken = nil
        _ = try await token()
        guard let t = idToken else { throw AppError("Google didn't say who you are. Disconnect and connect Google again.") }
        return t.value
    }

    private static func swap(_ kind: String, _ body: [String: String]) async throws -> [String: Any] {
        // Account.server: nikxel-api, or a Debug build's stand-in.
        var req = URLRequest(url: URL(string: Account.server + "/api/google/" + kind)!, timeoutInterval: 20)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = try JSONSerialization.data(withJSONObject: body)
        let (data, _) = try await URLSession.shared.data(for: req)
        return (try? JSONSerialization.jsonObject(with: data) as? [String: Any]) ?? [:]
    }

    // MARK: Calendar & Tasks

    struct Event: Identifiable, Hashable {
        var id: String
        var title: String
        var start: Date
        var end: Date
        var allDay: Bool
        var link: URL?
        var location: String?
    }

    /// Events on the primary calendar between now-ish and `days` ahead.
    func events(days: Int = 2, from start: Date? = nil) async throws -> [Event] {
        let tok = try await token()
        let iso = ISO8601DateFormatter()
        let from = start ?? Calendar.current.startOfDay(for: Date())
        let to = Calendar.current.date(byAdding: .day, value: days, to: from)!
        var c = URLComponents(string: "https://www.googleapis.com/calendar/v3/calendars/primary/events")!
        c.queryItems = [
            .init(name: "timeMin", value: iso.string(from: from)), .init(name: "timeMax", value: iso.string(from: to)),
            .init(name: "singleEvents", value: "true"), .init(name: "orderBy", value: "startTime"), .init(name: "maxResults", value: "50"),
        ]
        let obj = try await get(c.url!, tok)
        let items = obj["items"] as? [[String: Any]] ?? []
        let isoFrac = ISO8601DateFormatter(); isoFrac.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let day = ActionItem.day
        return items.compactMap { it in
            if it["status"] as? String == "cancelled" { return nil }
            // Declined by me: not on my day.
            if let att = it["attendees"] as? [[String: Any]],
               att.contains(where: { $0["self"] as? Bool == true && $0["responseStatus"] as? String == "declined" }) { return nil }
            let s = it["start"] as? [String: Any] ?? [:], e = it["end"] as? [String: Any] ?? [:]
            let allDay = s["date"] != nil
            func parse(_ d: [String: Any]) -> Date? {
                if let t = d["dateTime"] as? String { return iso.date(from: t) ?? isoFrac.date(from: t) }
                return (d["date"] as? String).flatMap { day.date(from: $0) }
            }
            guard let start = parse(s), let end = parse(e) else { return nil }
            let link = (it["hangoutLink"] as? String).flatMap(URL.init(string:))
                ?? ((it["conferenceData"] as? [String: Any])?["entryPoints"] as? [[String: Any]])?
                    .first { $0["entryPointType"] as? String == "video" }
                    .flatMap { ($0["uri"] as? String).flatMap(URL.init(string:)) }
            return Event(id: it["id"] as? String ?? UUID().uuidString, title: it["summary"] as? String ?? "(No title)",
                         start: start, end: end, allDay: allDay, link: link, location: it["location"] as? String)
        }
    }

    /// One task in the default Google Tasks list.
    func addTask(_ item: ActionItem, source: String) async throws {
        let tok = try await token()
        var body: [String: Any] = ["title": item.task,
                                   "notes": "Owner: \(item.owner)\nFrom: \(source) (Nikxel)"]
        if let due = item.due { body["due"] = "\(due)T00:00:00.000Z" }
        _ = try await send("POST", URL(string: "https://tasks.googleapis.com/tasks/v1/lists/@default/tasks")!, tok, body)
    }

    /// A calendar event with a Google Meet link.
    func addEvent(_ f: FollowUp, source: String) async throws {
        guard let start = f.when else { return }
        let tok = try await token()
        let iso = ISO8601DateFormatter()
        let body: [String: Any] = [
            "summary": f.title,
            "description": "Agreed in: \(source)\(f.with.isEmpty ? "" : "\nWith: \(f.with)")\n(Added by Nikxel)",
            "start": ["dateTime": iso.string(from: start)],
            "end": ["dateTime": iso.string(from: start.addingTimeInterval(TimeInterval(f.minutes * 60)))],
            "conferenceData": ["createRequest": ["requestId": UUID().uuidString, "conferenceSolutionKey": ["type": "hangoutsMeet"]]],
        ]
        _ = try await send("POST", URL(string: "https://www.googleapis.com/calendar/v3/calendars/primary/events?conferenceDataVersion=1")!, tok, body)
    }

    func get(_ url: URL, _ tok: String) async throws -> [String: Any] {
        try await send("GET", url, tok, nil)
    }

    func send(_ method: String, _ url: URL, _ tok: String, _ body: [String: Any]?) async throws -> [String: Any] {
        var req = URLRequest(url: url, timeoutInterval: 20)
        req.httpMethod = method
        req.setValue("Bearer \(tok)", forHTTPHeaderField: "Authorization")
        if let body {
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            req.httpBody = try JSONSerialization.data(withJSONObject: body)
        }
        let (data, resp) = try await URLSession.shared.data(for: req)
        let status = (resp as? HTTPURLResponse)?.statusCode ?? 0
        let obj = (try? JSONSerialization.jsonObject(with: data) as? [String: Any]) ?? [:]
        guard (200..<300).contains(status) else {
            if status == 401 { accessToken = nil }
            if status == 403 { throw AppError("Google refused: reconnect your account and leave every permission ticked.") }
            let msg = (obj["error"] as? [String: Any])?["message"] as? String
            throw AppError("Google error \(status)\(msg.map { ": \($0)" } ?? "").")
        }
        return obj
    }

    // MARK: Helpers

    static func authURL(redirect: String, challenge: String, state: String) -> URL {
        var c = URLComponents(string: "https://accounts.google.com/o/oauth2/v2/auth")!
        c.queryItems = [
            .init(name: "client_id", value: clientId), .init(name: "redirect_uri", value: redirect),
            .init(name: "response_type", value: "code"), .init(name: "scope", value: (identity + scopes + [mailScope]).joined(separator: " ")),
            .init(name: "access_type", value: "offline"), .init(name: "prompt", value: "consent"),
            .init(name: "state", value: state), .init(name: "code_challenge", value: challenge),
            .init(name: "code_challenge_method", value: "S256"),
        ]
        return c.url!
    }

    private func bindLoopback() async throws -> (NWListener, UInt16) {
        for port in (49100..<49200).shuffled().prefix(12) {
            let params = NWParameters.tcp
            params.allowLocalEndpointReuse = true
            params.requiredInterfaceType = .loopback
            guard let p = NWEndpoint.Port(rawValue: UInt16(port)), let l = try? NWListener(using: params, on: p) else { continue }
            l.newConnectionHandler = { $0.cancel() }
            let ready: Bool = await withCheckedContinuation { cont in
                let done = AtomicBool()
                l.stateUpdateHandler = { st in
                    guard !done.value else { return }
                    switch st {
                    case .ready: done.value = true; cont.resume(returning: true)
                    case .failed, .cancelled: done.value = true; cont.resume(returning: false)
                    default: break
                    }
                }
                l.start(queue: .main)
            }
            if ready { return (l, UInt16(port)) }
            l.cancel()
        }
        throw AppError("Couldn't open a local port for Google sign-in.")
    }

    nonisolated static func queryParam(_ request: String, _ key: String) -> String? {
        guard let first = request.split(separator: "\r\n", maxSplits: 1).first else { return nil }
        let parts = first.split(separator: " ")
        guard parts.count >= 2, let comps = URLComponents(string: "http://x" + parts[1]) else { return nil }
        return comps.queryItems?.first { $0.name == key }?.value
    }

    static func randomURLSafe(_ n: Int) -> String {
        var bytes = [UInt8](repeating: 0, count: n)
        _ = SecRandomCopyBytes(kSecRandomDefault, n, &bytes)
        return Data(bytes).base64EncodedString().replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
    }

    static func challenge(_ verifier: String) -> String {
        Data(SHA256.hash(data: Data(verifier.utf8))).base64EncodedString()
            .replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
    }

    static func email(fromIDToken token: String) -> String? {
        let parts = token.split(separator: ".")
        guard parts.count > 1 else { return nil }
        var b64 = String(parts[1]).replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        while b64.count % 4 != 0 { b64 += "=" }
        guard let data = Data(base64Encoded: b64),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        return obj["email"] as? String
    }
}

extension Google: ASWebAuthenticationPresentationContextProviding {
    nonisolated func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor {
        MainActor.assumeIsolated {
            let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
            return scenes.flatMap(\.windows).first { $0.isKeyWindow } ?? ASPresentationAnchor(windowScene: scenes[0])
        }
    }
}
