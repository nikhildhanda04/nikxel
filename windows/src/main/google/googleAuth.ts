import * as crypto from "crypto";
import * as fs from "fs";
import * as http from "http";
import * as path from "path";
import { writeAtomic, ensureDir } from "../core/paths";
import { profileHome, fillGoogleEmail, linkGoogle, activeProfile, allProfiles } from "../system/profiles";
import { CloudSync } from "../system/cloudSync";
import { diag } from "../core/diag";
import { openUrl } from "../core/open";
import { ui } from "../core/ui";
import { bus } from "../core/bus";

/// Google OAuth, shared by everything in Nikxel that talks to Google: the
/// calendar watcher that reads upcoming events, GoogleSync, which writes
/// tasks and follow-up meetings out of a finished MOM, and (on Windows) the
/// ReminderWatcher, which reads Google Tasks.
///
/// One instance per Google account (`account(email)`), cached, because two copies of the
/// same account would each refresh the access token and clobber the other's. Its tokens
/// live in ~/.nikxel/google/<email>.json; `active` is the active profile's account.
export class GoogleAuth {
  private static cache = new Map<string, GoogleAuth>();
  /// The account `add` is connecting; held here since nothing else owns it until it has an email.
  private static adding: GoogleAuth | null = null;

  private static googleDir(): string { return path.join(profileHome.dir, "google"); }

  static account(email: string): GoogleAuth {
    let a = GoogleAuth.cache.get(email);
    if (!a) { a = new GoogleAuth(email); GoogleAuth.cache.set(email, a); }
    return a;
  }

  /// Disconnecting an account (or removing the last profile that used it): its instance leaves the cache and
  /// never writes its file again, so a refresh token still in memory can't bring the account back.
  static evict(email: string): void {
    const a = GoogleAuth.cache.get(email);
    GoogleAuth.cache.delete(email);
    if (a) { a.gone = true; a.refreshToken = null; a.accessToken = null; }
  }

  /// One per google/*.json, `_pending` included.
  static get all(): GoogleAuth[] {
    let names: string[] = [];
    try { names = fs.readdirSync(GoogleAuth.googleDir()); } catch { /* none yet */ }
    return names.filter(n => n.endsWith(".json")).map(n => GoogleAuth.account(n.slice(0, -5)));
  }

  static get active(): GoogleAuth | null {
    const g = activeProfile()?.google;
    return g ? GoogleAuth.account(g) : null;
  }

  /// A token from the active account; rejects when there is none.
  static activeToken(): Promise<string> {
    return GoogleAuth.active?.getAccessToken() ?? Promise.reject(new Error("Google account not connected"));
  }

  /// Everything Nikxel ever asks for, requested together on one consent
  /// screen. Asking per-feature would mean a second browser round-trip the
  /// first time a summary happened to produce a task.
  static readonly scopes = [
    "https://www.googleapis.com/auth/calendar.readonly",
    "https://www.googleapis.com/auth/calendar.events",
    "https://www.googleapis.com/auth/tasks",
    "https://www.googleapis.com/auth/gmail.modify",
  ];

  /// Who the user is, asked for with the rest so one consent also signs them in to their
  /// organization (identityToken). Google reports these as granted "openid" plus two userinfo
  /// URLs, so they're kept out of `scopes`, which the declined-permission check reads.
  static readonly identity = ["openid", "email", "profile"];

  /// Nikxel's published Google client ("Desktop app"). The ID is public by design; its secret
  /// lives only on nikxel-api, which swaps codes and refresh tokens for us (`/api/google/*`),
  /// so nothing secret ships in the public repo or the app.
  static readonly clientId = "565089263477-94ghbjslgfp64b7pvgh69vcascqob8os.apps.googleusercontent.com";

  email: string;
  private get tokenPath(): string { return path.join(GoogleAuth.googleDir(), `${this.email}.json`); }
  private server: http.Server | null = null;

  private accessToken: string | null = null;
  private refreshToken: string | null = null;
  private gone = false;
  /// ms since epoch.
  private accessTokenExpiry: number | null = null;
  /// The latest ID token from Google, in memory only; identityToken hands it to the org server.
  private idToken: string | null = null;
  private pendingIdentity: ((t: string | null) => void) | null = null;
  /// Scopes the stored refresh token was actually granted. Empty for tokens
  /// written by a build that predates write access -- those only ever had
  /// calendar.readonly, so a write has to send the user back through consent.
  private grantedScopes = new Set<string>();
  /// One refresh at a time: the calendar poll, a chat task and the Tasks
  /// watcher can all ask for a token in the same tick.
  private refreshing: Promise<string> | null = null;

  /// Fired after a successful authorization, so the calendar watcher can
  /// start polling without GoogleAuth knowing it exists.
  onAuthorized: (() => void) | null = null;
  /// Extra listeners for the same moment. onAuthorized is a single slot the
  /// calendar watcher owns; the Google Tasks watcher needs to hear it too.
  private authorizedListeners: Array<() => void> = [];
  /// Fires with every instance's `onAuthorized`, including accounts added later, so the
  /// calendar watcher hears all of them without hooking each one.
  static onAnyAuthorized: (() => void) | null = null;

  private constructor(email: string) { this.email = email; }

  // MARK: - State

  /// True once the user has authorized at least once.
  get isAuthorized(): boolean {
    if (this.refreshToken !== null) return true;
    return this.loadTokens();
  }

  /// Whether the stored grant covers `scope`. Writes check this before
  /// trying, so the user gets "reconnect your Google account" instead of a
  /// bare 403 from the API.
  hasScope(scope: string): boolean {
    this.loadTokens();
    return this.grantedScopes.has(scope);
  }

  /// Subscribe to successful authorizations (in addition to onAuthorized).
  addAuthorizedListener(fn: () => void): void {
    if (!this.authorizedListeners.includes(fn)) this.authorizedListeners.push(fn);
  }

  removeAuthorizedListener(fn: () => void): void {
    this.authorizedListeners = this.authorizedListeners.filter(f => f !== fn);
  }

  private fireAuthorized(): void {
    bus.emit("menuChanged");
    try { this.onAuthorized?.(); } catch (e) { diag("GoogleAuth", `onAuthorized threw: ${e}`); }
    try { GoogleAuth.onAnyAuthorized?.(); } catch (e) { diag("GoogleAuth", `onAnyAuthorized threw: ${e}`); }
    for (const fn of this.authorizedListeners) {
      try { fn(); } catch (e) { diag("GoogleAuth", `authorized listener threw: ${e}`); }
    }
  }

  /// A valid access token, refreshing first if the current one has expired.
  /// Rejects when there is nothing to refresh from, or the refresh failed.
  /// (Swift: withAccessToken, which handed back nil in those cases.)
  /// A `_pending` account always refreshes, so it learns its email on first use (launch's calendar poll).
  getAccessToken(): Promise<string> {
    const at = this.accessToken;
    if (this.email !== "_pending" && at && this.accessTokenExpiry !== null && this.accessTokenExpiry > Date.now()) {
      return Promise.resolve(at);
    }
    if (!this.loadTokens() || !this.refreshToken) {
      return Promise.reject(new Error("Google account not connected"));
    }
    if (this.refreshing) return this.refreshing;
    const rt = this.refreshToken;
    this.refreshing = (async () => {
      try {
        const res = await GoogleAuth.tokenRequest("refresh", { refresh_token: rt });
        const obj = await res.json().catch(() => null) as Record<string, unknown> | null;
        const token = obj?.access_token;
        if (typeof token !== "string") {
          const why = (obj?.error_description ?? obj?.error ?? `HTTP ${res.status}`) as string;
          diag("GoogleAuth", `refresh failed: ${why}`);
          throw new Error(`Couldn't refresh the Google login: ${why}`);
        }
        this.accessToken = token;
        if (typeof obj!.id_token === "string") this.idToken = obj!.id_token;
        this.rekeyIfPending();
        if (typeof obj!.expires_in === "number") {
          this.accessTokenExpiry = Date.now() + (obj!.expires_in - 60) * 1000;
        }
        // A refresh response repeats the granted scopes; keep them in sync
        // in case the user narrowed the grant from their Google account.
        if (typeof obj!.scope === "string") {
          this.grantedScopes = new Set(obj!.scope.split(" ").filter(Boolean));
        }
        this.saveTokens();
        void this.resolvePendingEmail(token);
        return token;
      } finally {
        this.refreshing = null;
      }
    })();
    return this.refreshing;
  }

  /// Google's signed statement of who the user is, for "Sign in with Google" to the organization
  /// (CloudSync.signIn). From a refresh when the grant already includes it, else through the
  /// consent screen, which also connects Gmail and Calendar. Only this ID token ever leaves
  /// the computer; the access and refresh tokens don't. Port of GoogleAuth.identityToken.
  identityToken(): Promise<string | null> {
    if (this.loadTokens() && this.grantedScopes.has("openid")) {
      this.invalidateAccessToken();
      return this.getAccessToken().then(() => this.idToken, () => null);
    }
    return new Promise(resolve => {
      this.pendingIdentity?.(null);
      this.pendingIdentity = resolve;
      this.reauthenticate();
      // ponytail: a sign-in abandoned in the browser never answers; give up after 5 minutes.
      setTimeout(() => { if (this.pendingIdentity === resolve) { this.pendingIdentity = null; resolve(null); } }, 5 * 60_000);
    });
  }
  private settleIdentity(t: string | null): boolean {
    const p = this.pendingIdentity;
    this.pendingIdentity = null;
    p?.(t);
    return !!p;
  }

  /// Forces the next `getAccessToken` to refresh -- call after a 401.
  invalidateAccessToken(): void { this.accessTokenExpiry = 0; }

  // MARK: - Entry points

  /// Resume an existing connection on launch. Google is optional, so this
  /// never nags or opens a sign-in -- connecting is the menu's "Connect
  /// Google Account…" (`reauthenticate`).
  start(): void {
    if (!this.loadTokens()) return;
    setImmediate(() => this.fireAuthorized());
  }

  /// Re-run consent from scratch -- the menu's "Connect Google Account", and
  /// the recovery path when a stored grant is missing a scope.
  reauthenticate(): void {
    void this.startOAuthFlow(false);
  }

  /// Connect another Google account: the sign-in asks which one, and the token lands in
  /// google/<email>.json (overwriting that account's old one, a reconnect). Resolves with the
  /// email, or null if it didn't finish.
  /// The account goes to profile `profileId` (the one that asked, captured now) when that profile has none.
  static add(profileId: string | null = activeProfile()?.id ?? null): Promise<string | null> {
    const a = new GoogleAuth("_pending");
    GoogleAuth.adding = a;
    a.addFor = profileId;
    return new Promise(resolve => {
      a.addDone = resolve;
      void a.startOAuthFlow(true);
      // ponytail: an add abandoned in the browser never answers; give up after 5 minutes.
      setTimeout(() => a.failAdd(), 5 * 60_000);
    });
  }
  /// Connect, wherever the button is: re-consent the active account, or add one when there is none.
  static connect(): void {
    const a = GoogleAuth.active;
    if (a) a.reauthenticate(); else void GoogleAuth.add();
  }

  /// Who profile `profileId` is, for signing it in to an organization: its own account's ID token, or,
  /// when it has no real account yet, one picked in the browser (and given to it). Never `_pending`,
  /// which may be another profile's old account.
  static async identityFor(profileId: string): Promise<string | null> {
    const g = allProfiles().find(x => x.id === profileId)?.google;
    if (g && g !== "_pending") return GoogleAuth.account(g).identityToken();
    const email = await GoogleAuth.add(profileId);
    return email && email !== "_pending" ? GoogleAuth.account(email).identityToken() : null;
  }

  /// Files an added account under `email`. An instance already cached for that email (held by
  /// the watchers) keeps its identity and takes the new tokens; otherwise `a` becomes it.
  static completeAdd(a: GoogleAuth, email: string): GoogleAuth {
    const existing = GoogleAuth.cache.get(email);
    const target = existing ?? a;
    if (target === a) { a.email = email; GoogleAuth.cache.set(email, a); } else target.adopt(a);
    if (GoogleAuth.adding === a) GoogleAuth.adding = null;
    target.saveTokens();
    return target;
  }
  private adopt(o: GoogleAuth): void {
    o.loadTokens();
    this.accessToken = o.accessToken; this.refreshToken = o.refreshToken ?? this.refreshToken; this.accessTokenExpiry = o.accessTokenExpiry;
    this.idToken = o.idToken; this.grantedScopes = o.grantedScopes;
  }
  private addDone: ((email: string | null) => void) | null = null;
  private addFor: string | null = null;
  private failAdd(): void {
    const done = this.addDone;
    if (!done) return;
    this.addDone = null;
    if (GoogleAuth.adding === this) GoogleAuth.adding = null;
    this.closeServer();
    done(null);
  }

  /// The account's email from a Google ID token (a JWT; the payload is read, not verified,
  /// since it only names a file and came straight from Google over TLS). Lowercased.
  static emailFromIDToken(jwt: string): string | null {
    const parts = jwt.split(".");
    if (parts.length < 2) return null;
    try {
      const e = JSON.parse(Buffer.from(parts[1], "base64url").toString("utf8"))?.email;
      return typeof e === "string" && e ? e.toLowerCase() : null;
    } catch { return null; }
  }

  /// A `_pending` account learns its email from the first ID token.
  private rekeyIfPending(): void {
    const e = this.email === "_pending" && this.idToken ? GoogleAuth.emailFromIDToken(this.idToken) : null;
    if (e) this.rekey(e);
  }

  /// GET calendars/primary with an access token; its `id` is the account's email. Swapped out by the check.
  static primaryCalendar = async (accessToken: string): Promise<{ id?: unknown } | null> => {
    try {
      const res = await fetch("https://www.googleapis.com/calendar/v3/calendars/primary", { headers: { Authorization: `Bearer ${accessToken}` }, signal: AbortSignal.timeout(20_000) });
      return res.ok ? await res.json() as { id?: unknown } : null;
    } catch { return null; }
  };

  /// A `_pending` account still without an email after a refresh (its grant predates openid, so no ID
  /// token ever comes) takes it from the primary calendar: calendar.readonly is the oldest scope it has.
  async resolvePendingEmail(accessToken: string): Promise<void> {
    if (this.email !== "_pending") return;
    const id = (await GoogleAuth.primaryCalendar(accessToken))?.id;
    if (this.email !== "_pending" || typeof id !== "string" || !id.includes("@")) return;
    this.rekey(id.toLowerCase());
    this.saveTokens();
  }

  /// The profiles and the file move to the account's email, and this instance moves in the cache.
  private rekey(e: string): void {
    fillGoogleEmail(e);
    const old = this.tokenPath;
    GoogleAuth.cache.delete("_pending");
    GoogleAuth.cache.set(e, this);
    this.email = e;
    if (old !== this.tokenPath) fs.rmSync(old, { force: true });
  }

  stop(): void {
    this.closeServer();
  }

  private closeServer(): void {
    const s = this.server;
    this.server = null;
    if (!s) return;
    s.close();
    s.closeAllConnections();
  }

  // MARK: - Persistence

  private loadTokens(): boolean {
    if (this.gone) return false;
    if (this.refreshToken !== null) return true;
    let obj: any;
    try { obj = JSON.parse(fs.readFileSync(this.tokenPath, "utf8")); } catch { return false; }
    if (!obj || typeof obj.refresh_token !== "string") return false;
    this.refreshToken = obj.refresh_token;
    this.accessToken = typeof obj.access_token === "string" ? obj.access_token : null;
    // Stored in seconds since 1970, like the Mac app writes it.
    if (typeof obj.expires_at === "number") this.accessTokenExpiry = obj.expires_at * 1000;
    if (typeof obj.scope === "string") this.grantedScopes = new Set(obj.scope.split(" ").filter(Boolean));
    return true;
  }

  private saveTokens(): void {
    if (this.gone) return;
    const obj: Record<string, unknown> = {};
    if (this.refreshToken) obj.refresh_token = this.refreshToken;
    if (this.accessToken) obj.access_token = this.accessToken;
    if (this.accessTokenExpiry !== null) obj.expires_at = this.accessTokenExpiry / 1000;
    if (this.grantedScopes.size > 0) obj.scope = [...this.grantedScopes].sort().join(" ");
    try {
      ensureDir(path.dirname(this.tokenPath));
      writeAtomic(this.tokenPath, JSON.stringify(obj, null, 2));
      fs.chmodSync(this.tokenPath, 0o600);
    } catch (e) { diag("GoogleAuth", `saving token failed: ${e}`); }
  }

  // MARK: - OAuth (Installed App / loopback redirect)

  private async startOAuthFlow(selectAccount: boolean): Promise<void> {
    const clientId = GoogleAuth.clientId;
    // Tear down any listener left over from a prior (aborted) attempt --
    // its request handler keeps the OLD `state` and any new auth would be
    // rejected as a state mismatch -> "Authorization failed".
    this.closeServer();

    const bound = await GoogleAuth.bindLoopbackServer();
    if (!bound) {
      this.failAdd();
      this.showAlert("Could not bind a local port for the OAuth callback.");
      return;
    }
    this.continueOAuthFlow(bound.server, bound.port, clientId, selectAccount);
  }

  private continueOAuthFlow(server: http.Server, port: number, clientId: string, selectAccount: boolean): void {
    this.server = server;
    const redirectURI = `http://127.0.0.1:${port}/callback`;
    const state = crypto.randomUUID().toUpperCase();
    // PKCE: the code only redeems with the verifier that started this
    // flow, so a local process that sniffs the loopback redirect can't
    // trade it for tokens. Google supports it for desktop clients.
    const verifier = GoogleAuth.randomVerifier();

    server.on("request", (req, res) => {
      const url = new URL(req.url ?? "/", redirectURI);
      // Browsers also ask for /favicon.ico; only the redirect itself counts.
      if (url.pathname !== "/callback") {
        res.writeHead(404, { Connection: "close" });
        res.end();
        return;
      }
      const code = url.searchParams.get("code");
      const returnedState = url.searchParams.get("state");
      let body: string;
      if (code && returnedState === state) {
        body = "<html><body style='font-family:system-ui,Segoe UI,sans-serif;text-align:center;padding:60px'><h2>Nikxel: connected &#10003;</h2><p>You can close this tab.</p></body></html>";
        void this.exchangeCodeForToken(code, redirectURI, verifier);
      } else {
        body = "<html><body style='font-family:system-ui,Segoe UI,sans-serif;text-align:center;padding:60px'><h2>Authorization failed</h2></body></html>";
      }
      res.writeHead(200, {
        "Content-Type": "text/html; charset=utf-8",
        "Content-Length": Buffer.byteLength(body),
        Connection: "close",
      });
      res.end(body);
      setTimeout(() => {
        if (this.server === server) this.closeServer();
      }, 300);
    });

    openUrl(GoogleAuth.authURL({
      clientId, redirect: redirectURI, challenge: GoogleAuth.challenge(verifier), selectAccount, state,
      loginHint: this.email === "_pending" ? undefined : this.email,
    }));
  }

  /// The consent URL. `selectAccount` makes Google ask which account (adding another);
  /// otherwise `loginHint` pre-selects the one being reconnected.
  static authURL(o: { clientId: string; redirect: string; challenge: string; selectAccount: boolean; state?: string; loginHint?: string }): string {
    const params = new URLSearchParams({
      client_id: o.clientId,
      redirect_uri: o.redirect,
      response_type: "code",
      scope: [...GoogleAuth.identity, ...GoogleAuth.scopes].join(" "),
      access_type: "offline",
      prompt: o.selectAccount ? "select_account consent" : "consent",
      state: o.state ?? "",
      code_challenge: o.challenge,
      code_challenge_method: "S256",
    });
    if (o.loginHint) params.set("login_hint", o.loginHint);
    return `https://accounts.google.com/o/oauth2/v2/auth?${params.toString()}`;
  }

  /// Listens on 127.0.0.1 only, on a random port in 49100-49199 -- a busy
  /// port reports EADDRINUSE asynchronously, so try the next one.
  private static bindLoopbackServer(): Promise<{ server: http.Server; port: number } | null> {
    const ports = Array.from({ length: 100 }, (_, i) => 49100 + i);
    for (let i = ports.length - 1; i > 0; i--) {
      const j = Math.floor(Math.random() * (i + 1));
      [ports[i], ports[j]] = [ports[j], ports[i]];
    }
    return new Promise(resolve => {
      const attempt = (idx: number) => {
        if (idx >= ports.length) { resolve(null); return; }
        const port = ports[idx];
        const server = http.createServer();
        const onError = (err: Error) => {
          diag("GoogleAuth", `OAuth bind port ${port} failed: ${err.message}`);
          server.close();
          attempt(idx + 1);
        };
        server.once("error", onError);
        server.listen(port, "127.0.0.1", () => {
          server.off("error", onError);
          server.on("error", e => diag("GoogleAuth", `OAuth listener error: ${e.message}`));
          resolve({ server, port });
        });
      };
      attempt(0);
    });
  }

  /// A POST to nikxel-api's Google swap (`token` for a code, `refresh` for a refresh token),
  /// which adds the client secret and hands back Google's own JSON answer.
  static tokenRequest(kind: "token" | "refresh", body: Record<string, string>): Promise<Response> {
    return fetch(CloudSync.backendBase() + "/api/google/" + kind, {
      method: "POST",
      headers: { "Content-Type": "application/json" },
      body: JSON.stringify(body),
      signal: AbortSignal.timeout(20_000),
    });
  }

  private async exchangeCodeForToken(code: string, redirectURI: string, verifier: string): Promise<void> {
    let obj: Record<string, unknown> | null = null;
    try {
      const res = await GoogleAuth.tokenRequest("token", { code, redirect_uri: redirectURI, code_verifier: verifier });
      obj = await res.json().catch(() => null) as Record<string, unknown> | null;
      if (!obj) { this.settleIdentity(null); this.failAdd(); this.showAlert(`Token exchange failed: no response`); return; }
    } catch (e) {
      this.settleIdentity(null);
      this.failAdd();
      this.showAlert(`Token exchange failed: ${(e as Error).message ?? "no response"}`);
      return;
    }
    if (typeof obj.access_token === "string") {
      this.accessToken = obj.access_token;
      if (typeof obj.expires_in === "number") {
        this.accessTokenExpiry = Date.now() + (obj.expires_in - 60) * 1000;
      }
      if (typeof obj.refresh_token === "string") this.refreshToken = obj.refresh_token;
      this.idToken = typeof obj.id_token === "string" ? obj.id_token : null;
      if (typeof obj.scope === "string") {
        this.grantedScopes = new Set(obj.scope.split(" ").filter(Boolean));
      }
      if (this.addDone) {
        // add: the account is whoever signed in; no openid means it waits as _pending.
        const email = (this.idToken && GoogleAuth.emailFromIDToken(this.idToken)) || "_pending";
        const done = this.addDone;
        this.addDone = null;
        const target = GoogleAuth.completeAdd(this, email);
        linkGoogle(email, this.addFor);
        target.fireAuthorized();
        done(email);
      } else {
        this.rekeyIfPending();
        this.saveTokens();
      }
      const missing = GoogleAuth.scopes.filter(s => !this.grantedScopes.has(s));
      this.fireAuthorized();
      // Signing in to the organization: its page says how that went.
      if (this.settleIdentity(this.idToken) && missing.length === 0) return;
      if (missing.length === 0) {
        this.showAlert("Google account connected ✓\n\nCalendar reminders, Google Tasks and follow-up meetings are all available.");
      } else {
        // Google lets the user untick individual permissions on the
        // consent screen. Say which ones, rather than failing mysteriously
        // later.
        this.showAlert(`Connected, but some permissions were declined:\n\n${missing.map(s => "• " + GoogleAuth.scopeLabel(s)).join("\n")}\n\nReconnect and leave every box ticked to enable those.`);
      }
    } else {
      const desc = (obj.error_description as string | undefined) ?? (obj.error as string | undefined) ?? "unknown error";
      this.settleIdentity(null);
      this.failAdd();
      this.showAlert(`Token exchange failed: ${desc}`);
    }
  }

  static scopeLabel(scope: string): string {
    switch (scope) {
      case "https://www.googleapis.com/auth/calendar.readonly": return "Read your calendar (meeting reminders)";
      case "https://www.googleapis.com/auth/calendar.events": return "Create calendar events (follow-up meetings)";
      case "https://www.googleapis.com/auth/tasks": return "Create tasks (action items in Google Tasks)";
      case "https://www.googleapis.com/auth/gmail.modify": return "Read, draft and organise your mail (avatar chat)";
      default: return scope;
    }
  }

  static randomVerifier(): string {
    return crypto.randomBytes(32).toString("base64url");
  }

  static challenge(verifier: string): string {
    return crypto.createHash("sha256").update(verifier, "utf8").digest("base64url");
  }

  // MARK: - UI

  /// A bubble over the avatar, not a modal: these arrive while you're in
  /// another app (after a sync, a sign-in) and a modal would open behind it.
  showAlert(message: string): void {
    ui.tell({
      icon: "🔗", title: "Google",
      lines: message.split("\n").filter(l => l.trim() !== ""),
      lifetime: 30,
    });
  }
}
