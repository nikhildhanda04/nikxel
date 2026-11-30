import Foundation
import Cocoa
import Network
import CryptoKit

/// Google OAuth, shared by everything in Nikxel that talks to Google: the
/// calendar watcher that reads upcoming events, and GoogleSync, which writes
/// tasks and follow-up meetings out of a finished MOM.
///
/// One instance per Google account (`account(email)`), cached, because two copies of the
/// same account would each refresh the access token and clobber the other's. Its tokens
/// live in ~/.nikxel/google/<email>.json; `active` is the active profile's account.
///
/// Lifted wholesale out of GoogleCalendarWatcher, which owned all of this when
/// reading the calendar was the only thing Nikxel did with a Google account.
final class GoogleAuth {
    private static var cache: [String: GoogleAuth] = [:]
    private static let lock = NSLock()
    /// The account `add` is connecting; held here since nothing else owns it until it has an email.
    private static var adding: GoogleAuth?

    private static var googleDir: String { Profiles.home + "/.nikxel/google" }

    static func account(_ email: String) -> GoogleAuth {
        lock.lock(); defer { lock.unlock() }
        if let a = cache[email] { return a }
        let a = GoogleAuth(email: email); cache[email] = a; return a
    }

    /// Disconnecting an account (or removing the last profile that used it): its instance leaves the cache and
    /// never writes its file again, so a refresh token still in memory can't bring the account back.
    static func evict(_ email: String) {
        lock.lock(); let a = cache.removeValue(forKey: email); lock.unlock()
        a?.gone = true; a?.refreshToken = nil; a?.accessToken = nil
    }

    /// One per google/*.json, `_pending` included.
    static var all: [GoogleAuth] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: googleDir)) ?? []
        return names.filter { $0.hasSuffix(".json") }.map { account(String($0.dropLast(5))) }
    }

    static var active: GoogleAuth? { Profiles.active?.google.map { account($0) } }

    /// `body` with the active account's token, or nil when there is no active account.
    static func withActiveToken(_ body: @escaping (String?) -> Void) {
        if let a = active { a.withAccessToken(body) } else { body(nil) }
    }

    /// Everything Nikxel ever asks for, requested together on one consent
    /// screen. Asking per-feature would mean a second browser round-trip the
    /// first time a summary happened to produce a task.
    static let scopes = [
        "https://www.googleapis.com/auth/calendar.readonly",
        "https://www.googleapis.com/auth/calendar.events",
        "https://www.googleapis.com/auth/tasks",
        "https://www.googleapis.com/auth/gmail.modify",
    ]

    /// Who the user is, asked for with the rest so one consent also signs them in to their
    /// organization (identityToken). Google reports these as granted "openid" plus two userinfo
    /// URLs, so they're kept out of `scopes`, which the declined-permission check reads.
    static let identity = ["openid", "email", "profile"]

    /// Nikxel's published Google client ("Desktop app"). The ID is public by design; its secret
    /// lives only on nikxel-api, which swaps codes and refresh tokens for us (`/api/google/*`),
    /// so nothing secret ships in the public repo or the app.
    static let clientId = "565089263477-94ghbjslgfp64b7pvgh69vcascqob8os.apps.googleusercontent.com"

    private(set) var email: String
    private var tokenPath: URL { URL(fileURLWithPath: Self.googleDir + "/\(email).json") }
    private var listener: NWListener?

    private var accessToken: String?
    private var refreshToken: String?
    private var gone = false
    private var accessTokenExpiry: Date?
    /// The latest ID token from Google, in memory only; identityToken hands it to the org server.
    private var idToken: String?
    private var pendingIdentity: ((String?) -> Void)?
    private var identityAttempt = 0
    /// Scopes the stored refresh token was actually granted. Empty for tokens
    /// written by a build that predates write access -- those only ever had
    /// calendar.readonly, so a write has to send the user back through consent.
    private var grantedScopes: Set<String> = []

    /// Fired after a successful authorization, so the calendar watcher can
    /// start polling without GoogleAuth knowing it exists.
    var onAuthorized: (() -> Void)?
    /// Fires with every instance's `onAuthorized`, including accounts added later, so the
    /// calendar watcher hears all of them without hooking each one.
    static var onAnyAuthorized: (() -> Void)?
    private func fireAuthorized() { onAuthorized?(); Self.onAnyAuthorized?() }

    init(email: String) { self.email = email }

    // MARK: - State

    /// True once the user has authorized at least once.
    var isAuthorized: Bool {
        if refreshToken != nil { return true }
        return loadTokens()
    }

    /// Whether the stored grant covers `scope`. Writes check this before
    /// trying, so the user gets "reconnect your Google account" instead of a
    /// bare 403 from the API.
    func hasScope(_ scope: String) -> Bool {
        _ = loadTokens()
        return grantedScopes.contains(scope)
    }

    /// Runs `body` with a valid access token, refreshing first if the current
    /// one has expired. Hands back nil when there is nothing to refresh from.
    /// A `_pending` account always refreshes, so it learns its email on first use (launch's calendar poll).
    func withAccessToken(_ body: @escaping (String?) -> Void) {
        if email != "_pending", let at = accessToken, !at.isEmpty, let exp = accessTokenExpiry, exp > Date() {
            body(at); return
        }
        guard loadTokens(), let rt = refreshToken else { body(nil); return }

        URLSession.shared.dataTask(with: Self.tokenRequest("refresh", ["refresh_token": rt])) { [weak self] data, _, _ in
            guard let self = self,
                  let data = data,
                  let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
                  let at = obj["access_token"] as? String else {
                body(nil); return
            }
            self.accessToken = at
            self.idToken = obj["id_token"] as? String ?? self.idToken
            self.rekeyIfPending()
            if let expIn = obj["expires_in"] as? Double {
                self.accessTokenExpiry = Date().addingTimeInterval(expIn - 60)
            }
            // A refresh response repeats the granted scopes; keep them in sync
            // in case the user narrowed the grant from their Google account.
            if let s = obj["scope"] as? String {
                self.grantedScopes = Set(s.split(separator: " ").map(String.init))
            }
            self.saveTokens()
            self.resolvePendingEmail(accessToken: at)
            body(at)
        }.resume()
    }

    /// Google's signed statement of who the user is, for "Sign in with Google" to the organization
    /// (CloudSync.signIn). From a refresh when the grant already includes it, else through the
    /// consent screen, which also connects Gmail and Calendar. Only this ID token ever leaves
    /// the computer; the access and refresh tokens don't. `done` runs on the main thread.
    func identityToken(_ done: @escaping (String?) -> Void) {
        let main: (String?) -> Void = { t in DispatchQueue.main.async { done(t) } }
        if loadTokens(), grantedScopes.contains("openid") {
            invalidateAccessToken()
            withAccessToken { [weak self] at in main(at == nil ? nil : self?.idToken) }
            return
        }
        pendingIdentity?(nil)
        var answered = false
        let once: (String?) -> Void = { t in if !answered { answered = true; main(t) } }
        pendingIdentity = once
        reauthenticate()
        // ponytail: a sign-in abandoned in the browser never answers; give up after 5 minutes.
        identityAttempt += 1
        let attempt = identityAttempt
        DispatchQueue.main.asyncAfter(deadline: .now() + 300) { [weak self] in
            if self?.identityAttempt == attempt { self?.pendingIdentity = nil }
            once(nil)
        }
    }

    /// Forces the next `withAccessToken` to refresh -- call after a 401.
    func invalidateAccessToken() { accessTokenExpiry = Date(timeIntervalSince1970: 0) }

    // MARK: - Entry points

    /// Resume an existing connection on launch. Google is optional, so this
    /// never nags or opens a sign-in -- connecting is the menu's "Connect
    /// Google Account…" (`reauthenticate`).
    func start() {
        guard loadTokens() else { return }
        DispatchQueue.main.async { [weak self] in self?.fireAuthorized() }
    }

    /// Re-run consent from scratch -- the menu's "Connect Google Account", and
    /// the recovery path when a stored grant is missing a scope.
    func reauthenticate() {
        startOAuthFlow(selectAccount: false)
    }

    /// Connect another Google account: the sign-in asks which one, and the token lands in
    /// google/<email>.json (overwriting that account's old one, a reconnect). `done` gets the
    /// email on the main thread, or nil if it didn't finish. The account goes to profile `profileId` (the one
    /// that asked, captured now) when that profile has none.
    static func add(for profileId: String? = Profiles.active?.id, done: @escaping (String?) -> Void) {
        let a = GoogleAuth(email: "_pending")
        a.addDone = done
        a.addFor = profileId
        lock.lock(); adding = a; lock.unlock()
        a.startOAuthFlow(selectAccount: true)
        // ponytail: an add abandoned in the browser never answers; give up after 5 minutes.
        DispatchQueue.main.asyncAfter(deadline: .now() + 300) { [weak a] in a?.failAdd() }
    }
    /// Connect, wherever the button is: re-consent the active account, or add one when there is none.
    static func connect() {
        if let a = active { a.reauthenticate() } else { add { _ in } }
    }

    /// Who profile `profileId` is, for signing it in to an organization: its own account's ID token, or,
    /// when it has no real account yet, one picked in the browser (and given to it). Never `_pending`,
    /// which may be another profile's old account. `done` runs on the main thread.
    static func identity(for profileId: String, done: @escaping (String?) -> Void) {
        if let g = Profiles.all().first(where: { $0.id == profileId })?.google, g != "_pending" {
            return account(g).identityToken(done)
        }
        add(for: profileId) { email in
            guard let email, email != "_pending" else { return done(nil) }
            account(email).identityToken(done)
        }
    }

    /// Files an added account under `email`. An instance already cached for that email (held by
    /// the watchers) keeps its identity and takes the new tokens; otherwise `a` becomes it.
    static func completeAdd(_ a: GoogleAuth, email: String) -> GoogleAuth {
        lock.lock()
        let target = cache[email] ?? a
        if target === a { a.email = email; cache[email] = a } else { target.adopt(a) }
        if adding === a { adding = nil }
        lock.unlock()
        target.saveTokens()
        return target
    }
    private func adopt(_ o: GoogleAuth) {
        _ = o.loadTokens()
        accessToken = o.accessToken; refreshToken = o.refreshToken ?? refreshToken; accessTokenExpiry = o.accessTokenExpiry
        idToken = o.idToken; grantedScopes = o.grantedScopes
    }
    private var addDone: ((String?) -> Void)?
    private var addFor: String?
    private func failAdd() {
        guard let done = addDone else { return }
        addDone = nil
        Self.lock.lock(); if Self.adding === self { Self.adding = nil }; Self.lock.unlock()
        stop()
        DispatchQueue.main.async { done(nil) }
    }

    /// The account's email from a Google ID token (a JWT; the payload is read, not verified,
    /// since it only names a file and came straight from Google over TLS). Lowercased.
    static func emailFromIDToken(_ jwt: String) -> String? {
        let parts = jwt.split(separator: ".")
        guard parts.count >= 2 else { return nil }
        var b = String(parts[1]).replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        while b.count % 4 != 0 { b += "=" }
        guard let d = Data(base64Encoded: b),
              let e = ((try? JSONSerialization.jsonObject(with: d)) as? [String: Any])?["email"] as? String,
              !e.isEmpty else { return nil }
        return e.lowercased()
    }

    /// A `_pending` account learns its email from the first ID token.
    private func rekeyIfPending() {
        guard email == "_pending", let e = idToken.flatMap(Self.emailFromIDToken) else { return }
        rekey(to: e)
    }

    /// GET calendars/primary with an access token; its `id` is the account's email. Swapped out by the check.
    static var primaryCalendar: (_ accessToken: String, _ done: @escaping (Data?) -> Void) -> Void = { at, done in
        var req = URLRequest(url: URL(string: "https://www.googleapis.com/calendar/v3/calendars/primary")!, timeoutInterval: 20)
        req.setValue("Bearer \(at)", forHTTPHeaderField: "Authorization")
        URLSession.shared.dataTask(with: req) { d, r, _ in done((r as? HTTPURLResponse)?.statusCode == 200 ? d : nil) }.resume()
    }

    /// A `_pending` account still without an email after a refresh (its grant predates openid, so no ID
    /// token ever comes) takes it from the primary calendar: calendar.readonly is the oldest scope it has.
    func resolvePendingEmail(accessToken at: String) {
        guard email == "_pending" else { return }
        Self.primaryCalendar(at) { [weak self] data in
            guard let self, self.email == "_pending",
                  let id = (data.flatMap { try? JSONSerialization.jsonObject(with: $0) } as? [String: Any])?["id"] as? String,
                  id.contains("@") else { return }
            self.rekey(to: id.lowercased())
            self.saveTokens()
        }
    }

    /// The profiles and the file move to the account's email, and this instance moves in the cache.
    private func rekey(to e: String) {
        Profiles.fillGoogleEmail(e)
        let old = tokenPath
        Self.lock.lock(); Self.cache["_pending"] = nil; Self.cache[e] = self; Self.lock.unlock()
        email = e
        if old != tokenPath { try? FileManager.default.removeItem(at: old) }
    }

    func stop() {
        listener?.cancel(); listener = nil
    }

    // MARK: - Persistence

    @discardableResult
    private func loadTokens() -> Bool {
        if gone { return false }
        if refreshToken != nil { return true }
        guard let data = try? Data(contentsOf: tokenPath),
              let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let rt = obj["refresh_token"] as? String else { return false }
        self.refreshToken = rt
        self.accessToken = obj["access_token"] as? String
        if let exp = obj["expires_at"] as? Double {
            self.accessTokenExpiry = Date(timeIntervalSince1970: exp)
        }
        if let s = obj["scope"] as? String {
            self.grantedScopes = Set(s.split(separator: " ").map(String.init))
        }
        return true
    }

    private func saveTokens() {
        if gone { return }
        var obj: [String: Any] = [:]
        if let rt = refreshToken { obj["refresh_token"] = rt }
        if let at = accessToken { obj["access_token"] = at }
        if let exp = accessTokenExpiry { obj["expires_at"] = exp.timeIntervalSince1970 }
        if !grantedScopes.isEmpty { obj["scope"] = grantedScopes.sorted().joined(separator: " ") }
        if let data = try? JSONSerialization.data(withJSONObject: obj, options: .prettyPrinted) {
            try? FileManager.default.createDirectory(at: tokenPath.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? data.write(to: tokenPath)
            try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: tokenPath.path)
        }
    }

    // MARK: - OAuth (Installed App / loopback redirect)

    private func startOAuthFlow(selectAccount: Bool) {
        let clientId = Self.clientId
        // Tear down any listener left over from a prior (aborted) attempt --
        // its newConnectionHandler keeps the OLD `state` UUID and any new auth
        // would be rejected as a state mismatch -> "Authorization failed".
        listener?.cancel()
        listener = nil

        bindLoopbackListenerAsync { [weak self] result in
            guard let self = self else { return }
            guard let (listener, port) = result else {
                self.failAdd()
                DispatchQueue.main.async { self.showAlert("Could not bind a local port for the OAuth callback.") }
                return
            }
            self.continueOAuthFlow(listener: listener, port: port, clientId: clientId, selectAccount: selectAccount)
        }
    }

    private func continueOAuthFlow(listener: NWListener, port: Int, clientId: String, selectAccount: Bool) {
        self.listener = listener
        let redirectURI = "http://127.0.0.1:\(port)/callback"
        let state = UUID().uuidString
        // PKCE: the code only redeems with the verifier that started this
        // flow, so a local process that sniffs the loopback redirect can't
        // trade it for tokens. Google supports it for desktop clients.
        let verifier = Self.randomVerifier()

        listener.newConnectionHandler = { [weak self] conn in
            conn.start(queue: .main)
            conn.receive(minimumIncompleteLength: 1, maximumLength: 16384) { data, _, _, _ in
                defer { conn.cancel() }
                guard let data = data, let req = String(data: data, encoding: .utf8) else { return }
                let code = Self.queryParam(request: req, key: "code")
                let returnedState = Self.queryParam(request: req, key: "state")
                let body: String
                if let code = code, returnedState == state {
                    body = "<html><body style='font-family:-apple-system;text-align:center;padding:60px'><h2>Nikxel: connected &#10003;</h2><p>You can close this tab.</p></body></html>"
                    self?.exchangeCodeForToken(code: code, redirectURI: redirectURI, verifier: verifier)
                } else {
                    body = "<html><body style='font-family:-apple-system;text-align:center;padding:60px'><h2>Authorization failed</h2></body></html>"
                }
                let response = "HTTP/1.1 200 OK\r\nContent-Type: text/html; charset=utf-8\r\nContent-Length: \(body.utf8.count)\r\nConnection: close\r\n\r\n\(body)"
                conn.send(content: response.data(using: .utf8), completion: .contentProcessed { _ in })
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                    self?.listener?.cancel()
                    self?.listener = nil
                }
            }
        }

        let hint = email == "_pending" ? nil : email
        let url = Self.authURL(clientId: clientId, redirect: redirectURI, challenge: Self.challenge(for: verifier), selectAccount: selectAccount, state: state, loginHint: hint)
        NSWorkspace.shared.open(url)
    }

    /// The consent URL. `selectAccount` makes Google ask which account (adding another);
    /// otherwise `loginHint` pre-selects the one being reconnected.
    static func authURL(clientId: String, redirect: String, challenge: String, selectAccount: Bool, state: String = "", loginHint: String? = nil) -> URL {
        var components = URLComponents(string: "https://accounts.google.com/o/oauth2/v2/auth")!
        components.queryItems = [
            URLQueryItem(name: "client_id", value: clientId),
            URLQueryItem(name: "redirect_uri", value: redirect),
            URLQueryItem(name: "response_type", value: "code"),
            URLQueryItem(name: "scope", value: (identity + scopes).joined(separator: " ")),
            URLQueryItem(name: "access_type", value: "offline"),
            URLQueryItem(name: "prompt", value: selectAccount ? "select_account consent" : "consent"),
            URLQueryItem(name: "state", value: state),
            URLQueryItem(name: "code_challenge", value: challenge),
            URLQueryItem(name: "code_challenge_method", value: "S256")
        ] + (loginHint.map { [URLQueryItem(name: "login_hint", value: $0)] } ?? [])
        return components.url!
    }

    private func bindLoopbackListenerAsync(completion: @escaping ((NWListener, Int)?) -> Void) {
        // NWListener init doesn't actually try to bind -- bind happens on start(),
        // and failure is reported asynchronously via stateUpdateHandler. So we
        // have to wait for .ready (success) or .failed (try the next port).
        let ports = Array(49100..<49200).shuffled()
        func attempt(_ idx: Int) {
            if idx >= ports.count { completion(nil); return }
            let port = ports[idx]
            guard let nwPort = NWEndpoint.Port(rawValue: UInt16(port)) else { attempt(idx + 1); return }
            let params = NWParameters.tcp
            params.allowLocalEndpointReuse = true
            params.acceptLocalOnly = true
            let listener: NWListener
            do { listener = try NWListener(using: params, on: nwPort) } catch {
                attempt(idx + 1); return
            }
            var settled = false
            listener.stateUpdateHandler = { state in
                if settled { return }
                switch state {
                case .ready:
                    settled = true
                    completion((listener, port))
                case .failed(let err):
                    settled = true
                    Diag.log("GoogleAuth", "OAuth bind port \(port) failed: \(err)")
                    listener.cancel()
                    attempt(idx + 1)
                case .cancelled:
                    settled = true
                default:
                    break
                }
            }
            // macOS requires a newConnectionHandler before start() -- install a
            // placeholder that drops connections. continueOAuthFlow replaces it
            // with the real handler before opening the browser.
            listener.newConnectionHandler = { conn in conn.cancel() }
            listener.start(queue: .main)
        }
        attempt(0)
    }

    static func queryParam(request: String, key: String) -> String? {
        guard let firstLine = request.split(separator: "\r\n", maxSplits: 1).first else { return nil }
        let parts = firstLine.split(separator: " ")
        guard parts.count >= 2 else { return nil }
        let path = String(parts[1])
        guard let queryPart = path.split(separator: "?", maxSplits: 1).last, queryPart != Substring(path) else { return nil }
        for pair in queryPart.split(separator: "&") {
            let kv = pair.split(separator: "=", maxSplits: 1)
            if kv.count == 2 && kv[0] == Substring(key) {
                // Query values are form-encoded (URLSearchParams): "+" is a space.
                return String(kv[1]).replacingOccurrences(of: "+", with: " ").removingPercentEncoding
            }
        }
        return nil
    }

    /// A POST to nikxel-api's Google swap (`token` for a code, `refresh` for a refresh token),
    /// which adds the client secret and hands back Google's own JSON answer.
    static func tokenRequest(_ kind: String, _ body: [String: String]) -> URLRequest {
        var req = URLRequest(url: URL(string: CloudSync.backendBase + "/api/google/" + kind)!, timeoutInterval: 20)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = try? JSONSerialization.data(withJSONObject: body)
        return req
    }

    private func exchangeCodeForToken(code: String, redirectURI: String, verifier: String) {
        let req = Self.tokenRequest("token", ["code": code, "redirect_uri": redirectURI, "code_verifier": verifier])
        URLSession.shared.dataTask(with: req) { [weak self] data, _, err in
            guard let self = self else { return }
            guard let data = data,
                  let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
                self.pendingIdentity?(nil); self.pendingIdentity = nil
                self.failAdd()
                DispatchQueue.main.async { self.showAlert("Token exchange failed: \(err?.localizedDescription ?? "no response")") }
                return
            }
            if let at = obj["access_token"] as? String {
                self.accessToken = at
                if let expIn = obj["expires_in"] as? Double {
                    self.accessTokenExpiry = Date().addingTimeInterval(expIn - 60)
                }
                if let rt = obj["refresh_token"] as? String { self.refreshToken = rt }
                self.idToken = obj["id_token"] as? String
                if let s = obj["scope"] as? String {
                    self.grantedScopes = Set(s.split(separator: " ").map(String.init))
                }
                if let done = self.addDone {
                    // add: the account is whoever signed in; no openid means it waits as _pending.
                    let email = self.idToken.flatMap(Self.emailFromIDToken) ?? "_pending"
                    self.addDone = nil
                    let target = Self.completeAdd(self, email: email)
                    Profiles.linkGoogle(email, to: self.addFor)
                    DispatchQueue.main.async { target.fireAuthorized(); done(email) }
                } else {
                    self.rekeyIfPending()
                    self.saveTokens()
                }
                let missing = Self.scopes.filter { !self.grantedScopes.contains($0) }
                let pending = self.pendingIdentity
                self.pendingIdentity = nil
                DispatchQueue.main.async {
                    self.fireAuthorized()
                    // Signing in to the organization: its page says how that went.
                    if let pending { pending(self.idToken); if missing.isEmpty { return } }
                    if missing.isEmpty {
                        self.showAlert("Google account connected \u{2713}\n\nCalendar reminders, Google Tasks and follow-up meetings are all available.")
                    } else {
                        // Google lets the user untick individual permissions on
                        // the consent screen. Say which ones, rather than
                        // failing mysteriously later.
                        self.showAlert("Connected, but some permissions were declined:\n\n\(missing.map { "\u{2022} " + Self.scopeLabel($0) }.joined(separator: "\n"))\n\nReconnect and leave every box ticked to enable those.")
                    }
                }
            } else {
                self.pendingIdentity?(nil); self.pendingIdentity = nil
                self.failAdd()
                let desc = (obj["error_description"] as? String) ?? (obj["error"] as? String) ?? "unknown error"
                DispatchQueue.main.async { self.showAlert("Token exchange failed: \(desc)") }
            }
        }.resume()
    }

    static func scopeLabel(_ scope: String) -> String {
        switch scope {
        case "https://www.googleapis.com/auth/calendar.readonly": return "Read your calendar (meeting reminders)"
        case "https://www.googleapis.com/auth/calendar.events": return "Create calendar events (follow-up meetings)"
        case "https://www.googleapis.com/auth/tasks": return "Create tasks (action items in Google Tasks)"
        case "https://www.googleapis.com/auth/gmail.modify": return "Read, draft and organise your mail (avatar chat)"
        default: return scope
        }
    }

    static func randomVerifier() -> String {
        var bytes = [UInt8](repeating: 0, count: 32)
        _ = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        return base64URL(Data(bytes))
    }

    static func challenge(for verifier: String) -> String {
        base64URL(Data(SHA256.hash(data: Data(verifier.utf8))))
    }

    private static func base64URL(_ d: Data) -> String {
        d.base64EncodedString().replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
    }

    static func formEncode(_ params: [String: String]) -> String {
        var cs = CharacterSet.urlQueryAllowed
        cs.remove(charactersIn: "+&=")
        return params.map { k, v in
            let ek = k.addingPercentEncoding(withAllowedCharacters: cs) ?? k
            let ev = v.addingPercentEncoding(withAllowedCharacters: cs) ?? v
            return "\(ek)=\(ev)"
        }.joined(separator: "&")
    }

    // MARK: - UI

    /// A bubble over the avatar, not a modal: these arrive while you're in
    /// another app (after a sync, a sign-in) and a modal would open behind it.
    func showAlert(_ text: String) {
        NikxelView.tell(icon: "🔗", title: "Google",
                        lines: text.components(separatedBy: "\n").filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty },
                        lifetime: 30)
    }
}
