# Profiles (several Google accounts, ERPs and orgs) Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** One Nikxel holds several Google accounts, ERP logins and org memberships, grouped into switchable profiles, while all local data stays one.

**Architecture:**
- A local `~/.nikxel/profiles.json` names the profiles and which one is active.
- Credentials are stored per Google email, per ERP host and per profile (the org device token).
- Reads (calendar, Gmail search, ERP tasks for the summary) fan out over every account. Writes go to the active profile, or to the profile a meeting or item came from.
- No server change.

**Tech Stack:** Swift (macOS, `src/`), Electron + TypeScript (Windows, `windows/src/main/`).

**Spec:** `docs/superpowers/specs/2026-11-30-multi-account-profiles-design.md`

## Global Constraints

- Every `src/` change is mirrored in `windows/src/main/` in the same commit, with the same file paths on disk and the same wording (`windows/CONTRACTS.md`).
- Credential files are written 0600: `google/<email>.json`, `erp/<host>/session`, `cloud/<profileId>`.
- **Paths:**
  - `~/.nikxel/profiles.json`
  - `~/.nikxel/google/<email>.json`
  - `~/.nikxel/erp/<host>/session`
  - `~/.nikxel/erp/<host>/profile/`
  - `~/.nikxel/twin/erp-<host>.md`
  - `~/.nikxel/cloud/<profileId>`
- Migration is silent and idempotent, and no existing user reconnects anything.
- Tasks are created in the active profile's ERP, and new Google items in the active profile's account. The exceptions: a meeting's follow-ups go to the meeting's own profile, and an action on an existing email or event goes to the account that owns it.
- There are no server (`nikxel-api`) changes.
- **Swift checks:** a `check_*.swift` file at the repo root or in `checks/`, built with the `swiftc … -o /tmp/x && /tmp/x` line in its header, printing `ok:`/`FAIL:`.
- **Windows checks:** `windows/src/checks/<name>.test.ts`, run with `cd windows && npm run check`.

## Review Focus

1. **A user who updates with Google connected but no `openid` grant (an old token).** Migration must still create a working profile, and the email is filled in on the first refresh. Test in Task 1.
2. **The same meeting on two connected calendars** shows once, so it doesn't fire two reminders or get recorded twice. Test in Task 3.
3. **An ERP session expiry on a non-active ERP** marks only that ERP disconnected, and the active one keeps working. Test in Task 4.
4. **Switching profile while a summary is open in the Send preview.** The preview's default unticks and the "Send to <org>" label follow the profile that was active when it opened, and sending re-checks it. Test in Task 6.
5. **Removing a profile whose Google account another profile still uses.** The token file stays until no profile references that email. Test in Task 1.

---

### Task 1: Profiles store and migration

**Files:**
- Create: `src/Profiles.swift`, `windows/src/main/system/profiles.ts`
- Create: `check_profiles.swift`, `windows/src/checks/profiles.test.ts`

**Interfaces:**
- Produces (Swift):
  ```swift
  struct Profile: Codable, Equatable { var id: String; var name: String; var google: String?; var erp: String?; var orgId: String?; var orgName: String? }
  enum Profiles {
      static var home: String                      // NSHomeDirectory(); checks override
      static func all() -> [Profile]
      static var active: Profile?                  // the one named by "active", else the first
      static func setActive(_ id: String)          // posts Notification.Name("NikxelProfileChanged")
      static func upsert(_ p: Profile)
      static func remove(_ id: String)             // deletes cloud/<id>; deletes google/<email>.json and erp/<host>/ only when no other profile references them
      static func migrate()                        // idempotent; no-op when profiles.json exists
      static func owner(source: String) -> Profile? // "g:<email>" / "erp:<host>" → the first profile using it
      static func fillGoogleEmail(_ email: String) // sets google on profiles whose google == "_pending" and renames google/_pending.json
  }
  ```
- Produces (TS): `Profile` interface plus `allProfiles()`, `activeProfile()`, `setActive(id)`, `upsertProfile(p)`, `removeProfile(id)`, `migrateProfiles()`, `profileForSource(source)`, `fillGoogleEmail(email)`, and a `profileHome` override. Change events go through the existing app event emitter, `'profile-changed'`.

- [ ] **Step 1: Write the failing check.** In a temp home, create `.nikxel/google_token.json`, `.nikxel/erp_session` containing `"abc"`, `.nikxel/cloud-token` containing `"tok"`, `.nikxel/twin/erp.md`, and settings with `erpURL: "https://erp.forklyft.in"`. Then run `Profiles.migrate()` and assert:
  - `Profiles.all().count == 1`
  - `active.erp == "erp.forklyft.in"`
  - `active.google == "_pending"`
  - `active.name == "Personal"`
  - `.nikxel/google/_pending.json` exists
  - `.nikxel/erp/erp.forklyft.in/session` reads `"abc"`
  - `.nikxel/cloud/<active.id>` reads `"tok"`
  - `twin/erp-erp.forklyft.in.md` exists
  - the old files are gone
  - every credential file has mode 0600
  - a second `migrate()` leaves `all().count == 1`

  Then:
  - `fillGoogleEmail("a@x.com")` gives `active.google == "a@x.com"`, and `google/a@x.com.json` exists.
  - Add profile B with the same `google`. `remove(B.id)` leaves `google/a@x.com.json` in place. `remove(A.id)` then deletes it (Review Focus 5).
  - `owner(source: "erp:erp.forklyft.in")?.id == A.id`.
  - A home with no old files migrates to one empty "Personal" profile.
- [ ] **Step 2: Run** `swiftc -parse-as-library -target arm64-apple-macos15.0 -o /tmp/cpr src/Profiles.swift check_profiles.swift && /tmp/cpr`. **Expected:** it fails to compile because `Profiles` is undefined.
- [ ] **Step 3: Implement `src/Profiles.swift`.** The ids are a short random hex string. The profile name is the org name when `orgName` can be read from settings, else "Personal". Add `Profiles.migrate()` as the first line of app launch in `NikxelApp.swift`, before `GoogleAuth.start()`.
- [ ] **Step 4: Run the check.** **Expected:** all lines print `ok:`.
- [ ] **Step 5: Mirror to `profiles.ts` and `profiles.test.ts`,** with the same assertions, and call it at the start of `windows/src/main/main.ts`. Run `cd windows && npm run check`. **Expected:** `profiles.test.js` passes.
- [ ] **Step 6: Commit** with the message `feat: profiles store and silent migration (Mac + Windows)`.

### Task 2: GoogleAuth per account

**Files:**
- Modify: `src/GoogleAuth.swift` (the init with its token path, `startOAuthFlow`/`continueOAuthFlow` around :257-320, `exchangeCodeForToken` :381, and the `withAccessToken` refresh)
- Modify: `windows/src/main/google/googleAuth.ts`
- Modify every `GoogleAuth.shared` caller: GoogleSync, GoogleCalendarWatcher, DashboardWindow, ChatSession, Gmail, OnboardingWindow, MeetSpeakers (and the TS twins)
- Test: `check_google_accounts.swift`, `windows/src/checks/googleAccounts.test.ts`

**Interfaces:**
- Consumes: `Profiles.active`, `Profiles.all()`, `Profiles.fillGoogleEmail`.
- Produces:
  ```swift
  final class GoogleAuth {
      static func account(_ email: String) -> GoogleAuth   // cached instance; token at google/<email>.json
      static var all: [GoogleAuth]                         // one per google/*.json, _pending included
      static var active: GoogleAuth?                       // account(Profiles.active.google)
      let email: String
      func add(done: @escaping (String?) -> Void)          // static-like entry: OAuth with prompt=select_account consent; done(email) or nil
      static func emailFromIDToken(_ jwt: String) -> String?
      // unchanged per-instance API: isAuthorized, hasScope, withAccessToken, identityToken, invalidateAccessToken, reauthenticate
  }
  ```
  `GoogleAuth.shared` is deleted. Write callers use `.active`, and read callers are changed in Task 3. Until Task 3 lands, the read callers use `.active` as well.

- [ ] **Step 1: Write the failing check.**
  - `emailFromIDToken` of a hand-built unsigned JWT with payload `{"email":"Hi@Nikxel.ai"}` returns `"hi@nikxel.ai"`. Garbage returns nil.
  - With `home` set to a temp dir holding `google/a@x.com.json` and `google/b@y.com.json`: `GoogleAuth.all.map(\.email).sorted() == ["a@x.com","b@y.com"]`, and `GoogleAuth.account("a@x.com") === GoogleAuth.account("a@x.com")`.
  - The OAuth URL builder (pull the query items into `static func authURL(clientId:redirect:challenge:selectAccount:) -> URL`) includes `prompt=select_account consent` when `selectAccount` is true.
- [ ] **Step 2: Run** `swiftc -parse-as-library -target arm64-apple-macos15.0 -o /tmp/cga src/Profiles.swift src/GoogleAuth.swift check_google_accounts.swift && /tmp/cga`. **Expected:** it fails because `account`, `all` and `emailFromIDToken` are undefined.
- [ ] **Step 3: Implement the per-account changes.**
  - After a token exchange or refresh that returns an `id_token`, read its email.
  - If this instance is `_pending`, call `Profiles.fillGoogleEmail(email)` and re-key the instance (Review Focus 1). If the grant has no `openid`, it stays `_pending` until the next consent.
  - `add` saves to `google/<email>.json`. If that email already exists, it overwrites the token (a reconnect).
  - `google_creds.json` stays shared.
- [ ] **Step 4: Point every write caller at `GoogleAuth.active`,** and keep each caller's current "not connected" path when it's nil.
- [ ] **Step 5: Run the check, then build the app** (`./build.sh`, or the repo's usual build). **Expected:** all lines print `ok:` and it builds clean.
- [ ] **Step 6: Mirror to TS, with the matching test.** Run `cd windows && npm run check && npm run typecheck`. **Expected:** pass.
- [ ] **Step 7: Commit** with the message `feat: Google tokens per account; add another account (Mac + Windows)`.

### Task 3: Google reads across every account

**Files:**
- Modify: `src/GoogleCalendarWatcher.swift` (`checkUpcoming`/`fetchEvents` :59-110), `src/MeetSpeakers.swift` (:146-175), `src/Gmail.swift`, `src/ChatSession.swift` (the mail paths around :217-260)
- Modify: the TS twins `googleCalendarWatcher.ts`, `gmail.ts`, `chatSession.ts`, `meetSpeakers` (wherever the Windows lookup lives)
- Test: `check_google_merge.swift`, `windows/src/checks/googleMerge.test.ts`

**Interfaces:**
- Consumes: `GoogleAuth.all`, `GoogleAuth.account(_:)`.
- Produces:
  ```swift
  struct AccountEvent { let account: String; let event: [String: Any] }
  extension GoogleCalendarWatcher { static func merge(_ perAccount: [String: [[String: Any]]]) -> [AccountEvent] } // dedupe by iCalUID, first account (sorted) wins; events without iCalUID kept
  extension MeetSpeakers { static func emails(code: String, around: Date) -> (account: String?, emails: [String: String]) } // was emails only
  ```
  Gmail results carry `account: String`, and every Gmail action takes `account:`. `ChatSession` passes the account of the message being acted on, falling back to `GoogleAuth.active`.

- [ ] **Step 1: Write the failing check.**
  - `merge(["b@y.com": [ev(uid:"1"), ev(uid:"2")], "a@x.com": [ev(uid:"1")]])` returns 2 events. The one with uid "1" has `account == "a@x.com"` (Review Focus 2).
  - Two events with no iCalUID are both kept.
  - Gmail's result parser tags each message with the account it was fetched for.
- [ ] **Step 2: Run** `swiftc -parse-as-library -target arm64-apple-macos15.0 -o /tmp/cgm src/Profiles.swift src/GoogleAuth.swift src/GoogleCalendarWatcher.swift check_google_merge.swift && /tmp/cgm`. **Expected:** it fails because `merge` is undefined.
- [ ] **Step 3: Implement the fan-out.**
  - The watcher fetches from every account in parallel, merges, then runs the existing reminder logic. `firedEventIds` is keyed by iCalUID when there is one.
  - The MeetSpeakers lookup tries every account and returns the first hit along with its account.
  - Gmail search and inbox fan out over every account. Each line the chat sees is prefixed with `[<email>]` when more than one account is connected.
- [ ] **Step 4: Run the check, then build.** **Expected:** all lines print `ok:` and it builds clean.
- [ ] **Step 5: Mirror to TS, with the test.** Run `cd windows && npm run check && npm run typecheck`. **Expected:** pass.
- [ ] **Step 6: Commit** with the message `feat: calendar, Meet names and Gmail read every connected Google account (Mac + Windows)`.

### Task 4: ERP per connection

**Files:**
- Modify: `src/ERP.swift` (`base`/`host` :14-15, `profileDir` :43, `sessionFile` :47, `storedSession` :126-142, `isConnected`, `markDisconnected` :164, `post` :173), `src/ErpContext.swift` (the file :10), `src/ErpCrawl.swift`, `src/DayLogger.swift` (:659 and :675), `src/ChatSession.swift` (the open-tasks block)
- Modify: the TS twins `erp.ts`, `erpContext.ts`, `erpCrawl.ts`, `dayLogger.ts`, `chatSession.ts`
- Test: `check_erp_multi.swift`, `windows/src/checks/erpMulti.test.ts`

**Interfaces:**
- Consumes: `Profiles.active?.erp`, `Profiles.all()`.
- Produces:
  ```swift
  extension ERP {
      static var hosts: [String]                       // every erp/<host>/ with a session
      static func with<T>(host: String, _ body: () -> T) -> T  // runs body against that host (thread-local override of `base`)
      static var activeHost: String?                   // Profiles.active?.erp
      static func tasksTouchedAll(on day: Date) -> [(host: String, task: TouchedTask)]
      static func openTasksBlockAll(limit: Int) -> String     // one "### <host>" group per ERP when >1
  }
  ```
  `ERP.base` resolves in this order: the `with(host:)` override, then `activeHost`, then `NikxelSettings.erpURL`, then the forklyft fallback. `storedSession`, `profileDir` and `markDisconnected` act on the resolved host only. `ErpContext` reads and writes `twin/erp-<host>.md`, and its context block concatenates every host.

- [ ] **Step 1: Write the failing check.**
  - With temp `erp/a.com/session` and `erp/b.com/session`, `ERP.hosts.sorted() == ["a.com","b.com"]`.
  - `ERP.with(host: "b.com") { ERP.storedSession }` reads b's session.
  - Calling the session-expired path inside `with(host: "b.com")` deletes only `erp/b.com/session`, and a's file is untouched (Review Focus 3).
  - `DayLogger.erpTasksSection` (now given `[(host, task)]`) ends each bullet with ` {@erp:<host>}`.
- [ ] **Step 2: Run** `swiftc -parse-as-library -target arm64-apple-macos15.0 -o /tmp/cem src/Profiles.swift src/NikxelSettings.swift src/ERP.swift src/DayLogger.swift check_erp_multi.swift && /tmp/cem`. If more files are needed to compile, add them as `check_erp_task.swift` does. **Expected:** it fails because `hosts` and `with` are undefined.
- [ ] **Step 3: Implement the per-host changes.**
  - The override is a thread-local (`Thread.current.threadDictionary`), so the fan-outs can run concurrently.
  - The daily summary uses `tasksTouchedAll`. The nightly `ErpCrawl.ingest` loops over `hosts`.
  - Sign-in (`launch` and cookie capture) writes into the host being connected.
- [ ] **Step 4: Run the check, then build.** **Expected:** all lines print `ok:` and it builds clean.
- [ ] **Step 5: Mirror to TS, with the test.** In TS, the override is an explicit `host` argument threaded through, since there is no thread-local. Run `cd windows && npm run check && npm run typecheck`. **Expected:** pass.
- [ ] **Step 6: Commit** with the message `feat: one ERP login per host; summary reads every ERP (Mac + Windows)`.

### Task 5: Org login per profile

**Files:**
- Modify: `src/CloudSync.swift` (`tokenFile` :12, `save(token:)` :113-124, `unpair` :67, `signIn` :87, `switchOrg` :102, the projects/feed cache paths), `src/DashboardWindow.swift` (:290-310)
- Modify: `windows/src/main/system/cloudSync.ts`, `dashboardWindow.ts`
- Test: extend `check_cloud_sync.swift` and the Windows cloudSync test

**Interfaces:**
- Consumes: `Profiles.active`, `Profiles.upsert`, `Profiles.setActive`.
- Produces:
  ```swift
  extension CloudSync {
      static func token(for profileId: String) -> String?   // cloud/<id>
      static var token: String? { get }                     // token(for: Profiles.active.id)
      static func addOrgProfile(orgId: String, send: StatusPoster = httpSend) -> String? // picking another org of the same email: new Profile(google: same, erp: nil), its own device token via /api/auth/app with {org: orgId}; switches to it; nil on success
  }
  ```
  The projects and feed caches become `projects-<profileId>.json` and `project-feed-<profileId>.json`. `signIn` and `pair` store the token for the active profile and set its `orgId`/`orgName` from the response. In the dashboard's org list, picking an org that isn't this profile's calls `addOrgProfile`. If a profile for that org already exists, it calls `setActive` instead.

- [ ] **Step 1: Extend the check.**
  - With two profiles A and B, saving a token while A is active writes `cloud/A`, and `cloud/B` is untouched.
  - After `setActive(B)`, `CloudSync.token` reads B's token.
  - A fake `send` returning `{deviceToken:"t2", org:"Vizion"}` makes `addOrgProfile(orgId:"o2")` create a third profile with `orgId == "o2"`, `orgName == "Vizion"` and the same `google`, and make it active. A's `orgId` is unchanged.
  - `addOrgProfile` for an org that already has a profile creates none and switches to it.
- [ ] **Step 2: Run** the build line from the check's own header. **Expected:** the new assertions fail.
- [ ] **Step 3: Implement the per-profile token.** `addOrgProfile` gets the profile's `GoogleAuth.account(google).identityToken` and calls `signIn(idToken:extra: ["org": orgId])` with the new profile active. The server's `landIn` (nikxel-api/routes.js:48-61) already accepts `{org}` for an org the user is a member of. Never call `/me/switch` for this, because it revokes the current profile's device token.
- [ ] **Step 4: Run the check, then build.** **Expected:** all lines print `ok:` and it builds clean.
- [ ] **Step 5: Mirror to TS.** Run `cd windows && npm run check && npm run typecheck`. **Expected:** pass.
- [ ] **Step 6: Commit** with the message `feat: one org login per profile; another org adds a profile (Mac + Windows)`.

### Task 6: Source tags and Send defaults

**Files:**
- Modify: `src/CloudSync.swift` (`DayItem`, `dayItems` :255-315), `src/DayLogger.swift` (`aggregateMeetings`, `summaryPrompt`), `src/DayPage.swift` (:45, :117-178), `src/PageShare.swift` (:228-258)
- Modify: the TS twins
- Test: extend `check_cloud_sync.swift` and `check_day_page.swift`, plus the Windows equivalents

**Interfaces:**
- Consumes: `Profiles.owner(source:)`, `Profiles.active`, the ERP tag from Task 4, and `MeetSpeakers.emails(...).account` from Task 3.
- Produces:
  - `DayItem.source: String` (`""`, `"g:<email>"` or `"erp:<host>"`), parsed from and stripped off a trailing ` {@…}`.
  - `DayItem.id` is unchanged: it's computed from the text without the tag.
  - `/dashboard-state` adds `"defaultSkip": [id]` (items whose source owner isn't the active profile), `"profile": activeId` and `"org": orgName`.
  - `/dashboard` requires a `profile` query equal to the active id. If it doesn't match, it answers `{error: "You switched profile. Reopen this page to send to <org>."}`.
  - Stats sent = `{meetings: ticked meeting count, meetingMinutes: sum of ticked meeting minutes}`, plus `coding`/`computer` only when the new stats row is ticked (id `"stats"`).

- [ ] **Step 1: Write the failing assertions.**
  - `dayItems` on `"## ERP tasks\n- Fix bug — Done {@erp:a.com}\n## Meetings\n- Standup (30m) {@g:hi@nikxel.ai}\n"`: the sources are `["erp:a.com","g:hi@nikxel.ai"]`, the `what` text contains no `{@`, and the ids equal those for the same lines without tags.
  - The DayPage HTML never contains `{@`.
  - `defaultSkip` with active profile A (erp `a.com`) and profile B (google `hi@nikxel.ai`) is `[the Standup id]`.
  - A send with a mismatched `profile` returns the switched-profile error (Review Focus 4).
- [ ] **Step 2: Run** the check build lines. **Expected:** the new assertions fail.
- [ ] **Step 3: Implement the tags and defaults.**
  - The summary prompt's `## Meetings` input lines get a ` {@g:<email>}` suffix, read from the meeting note's `account:` line (Task 7). The prompt gains one rule: "Keep any {@…} tag at the end of a meeting bullet exactly as given."
  - The Send bar pre-unticks `defaultSkip` the first time a day is opened for this org, shows "Send to <org>", and adds a "Coding and computer time" row with id `stats`, ticked by default.
- [ ] **Step 4: Run the checks, then build.** **Expected:** all lines print `ok:` and it builds clean.
- [ ] **Step 5: Mirror to TS.** Run `cd windows && npm run check && npm run typecheck`. **Expected:** pass.
- [ ] **Step 6: Commit** with the message `feat: summary items know their company; Send starts with other companies unticked (Mac + Windows)`.

### Task 7: Meetings remember their account; follow-ups route by it; sent/shared per org

**Files:**
- Modify: `src/MeetingCoordinator.swift` (`meetHeader` :225-235), `src/GoogleSync.swift` (`offer` :212, `push` :271), `src/ProjectShare.swift` (:22-50), `src/PageShare.swift` (sent.json :231-256), `src/DashboardPage.swift` (Shared by me / Unshare, :1317, :1466)
- Modify: the TS twins
- Test: `check_meeting_account.swift`, plus extend `check_google_sync.swift` and the Windows equivalents

**Interfaces:**
- Consumes: `MeetSpeakers.emails(...).account`, `GoogleAuth.account(_:)`, `Profiles.owner(source:)`, `CloudSync.token(for:)`.
- Produces:
  - The meeting note header gains the line `account: <email>` when a calendar event matched. Zoom and Teams calls with no Meet code match the event overlapping `startedAt` across `GoogleAuth.all`.
  - `static func meetingAccount(_ md: String) -> String?` in `GoogleSync`.
  - `GoogleSync.offer` resolves `profile = Profiles.owner(source: "g:"+account) ?? Profiles.active`, writes through `GoogleAuth.account(profile.google)`, and the bubble says "Add to <profile.name>".
  - `ProjectShare.handle` and the unshare use that profile's `CloudSync.token(for:)` and projects.
  - `<day>.sent.json` and `<meeting>.shared.json` become `{"<orgId>": {old shape}}`. A file in the old shape is read as belonging to the migrated profile's `orgId`, and is rewritten keyed on the next save.

- [ ] **Step 1: Write the failing check.**
  - `meetingAccount("# Standup\naccount: hi@nikxel.ai\n…") == "hi@nikxel.ai"`, and it's nil without the line.
  - With profiles A (google `a@x.com`, active) and B (google `hi@nikxel.ai`), offer's profile resolution for that note picks B. For a note with no account it picks A.
  - The sent-state reader on the old-shape `{"skip":["x"],"sentAt":1}` with migrated org `o1` returns `{"o1": {skip:["x"], sentAt:1}}`. Writing for org `o2` keeps `o1`'s entry.
- [ ] **Step 2: Run** `swiftc -parse-as-library -target arm64-apple-macos15.0 -o /tmp/cma src/Profiles.swift src/GoogleSync.swift check_meeting_account.swift && /tmp/cma`, adding files as `check_google_sync.swift`'s header does. **Expected:** it fails because `meetingAccount` is undefined.
- [ ] **Step 3: Implement the routing,** as listed under Produces.
- [ ] **Step 4: Run the checks, then build.** **Expected:** all lines print `ok:` and it builds clean.
- [ ] **Step 5: Mirror to TS.** Run `cd windows && npm run check && npm run typecheck`. **Expected:** pass.
- [ ] **Step 6: Commit** with the message `feat: meetings remember their Google account; follow-ups and shares go to that company (Mac + Windows)`.

### Task 8: Profile switcher, Add profile, Connections, destination labels

**Files:**
- Modify: `src/DashboardPage.swift` (the org switcher around :1338 and :1725, the Connections page), `src/DashboardWindow.swift` (new bridge routes), `src/NikxelApp.swift` (the menu bar menu), `src/DayPage.swift`/`src/PageShare.swift` (the Assign label)
- Modify: the TS twins
- Test: extend `checks/check_dashboard_data.swift` and the Windows dashboardData test

**Interfaces:**
- Consumes: everything above.
- Produces:
  - The dashboard bridge routes are `GET /profiles` → `{active, profiles:[{id,name,google,erp,orgName}], accounts:[email], erps:[host]}`, `POST /profiles/switch {id}`, `POST /profiles/add {name}` → `{id}`, `POST /profiles/remove {id}`, `POST /google/add` → `{email}`, and `POST /google/remove {email}`.
  - The menu bar has a "Profile ▸" submenu listing the profiles, with ✓ on the active one, then "Add profile…".
  - Labels: Assign reads "Assign in <profile.name> ERP". The Send button reads "Send to <orgName>".

- [ ] **Step 1: Write the failing assertions.** The dashboard-data builder for `/profiles`, given two profiles and three token files, returns `accounts.count == 3`, `active` equal to the active id, and `profiles[1].orgName` matching.
- [ ] **Step 2: Run** the check's header build line. **Expected:** it fails.
- [ ] **Step 3: Implement the screens.**
  - **Switcher:** the profiles list, then "Add profile…", then this email's other orgs (Task 5 behaviour).
  - **Add profile:** a name, then Connect Google (pick an existing account or `GoogleAuth.add`), then an optional ERP address + sign in (Task 4), then an optional org sign-in or start (the existing flow, using that profile's account).
  - **Connections:** every Google account and every ERP, each with Disconnect.
  - On `NikxelProfileChanged`, reload the Organization side and the projects cache.
  - The wording follows the existing voice of the Organization page.
- [ ] **Step 4: Run the check, build, and launch the app** (`run` skill). Switch between two profiles and confirm that the Organization page, the Send label and the Assign label change, and that the meetings and daily lists don't.
- [ ] **Step 5: Mirror to TS.** Run `cd windows && npm run check && npm run typecheck`. **Expected:** pass.
- [ ] **Step 6: Add a `whatsnew.md` entry dated on release day,** with a short "Profiles" section and a `tour:` line for the switcher, following `docs/whats-new-and-tours.md`.
- [ ] **Step 7: Commit** with the message `feat: profile switcher, add profile, every account on Connections (Mac + Windows)`.
