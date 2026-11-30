# Several Google accounts, ERPs and organizations in one Nikxel: design

Date: 2026-11-30

## Why

The user runs more than one company. For example, Forklyft has its own Odoo and its own Nikxel organization, and Vizion Tools has a different Odoo and organization. Each company has its own Google account (piyush@vizionerp.com, hi@nikxel.ai, …). Today a Nikxel install holds exactly one Google account, one ERP login and one organization at a time. The user wants one Nikxel that knows everything they do across all of them, and lets them switch which company they're acting for.

## Goals

- **One local memory.** Meetings, daily and weekly summaries, the twin profile, chat context, automations and WhatsApp stay as they are today: one set, never split by company.
- **Profiles.** A profile is a name plus one Google account, at most one ERP and at most one organization. Exactly one profile is active at a time, and the user switches with one click.
- **All Google accounts stay connected at once** (option A, picked by the user):
  - **Reads cover every account:** calendar watching (calls are detected and recorded on any calendar), Meet speaker lookup, and Gmail search and reading in chat.
  - **Writes go to the active profile's account:** new Google Tasks, calendar events (follow-ups, WhatsApp calls), Gmail drafts and sends, and archive or star. The exception is an action on an existing email or event, which goes to the account that owns it.
- **The ERP follows the active profile for writes.** Tasks created from Assign or from chat go to the active profile's ERP. Background reads cover every ERP, because the summary is one: the "ERP tasks" part of the daily summary, the nightly ERP crawl, and the open-tasks block in chat.
- **The organization follows the active profile.** Send day, Share meeting to project, the Organization page, the project feed and project tags all use the active profile's organization login.

## Non-goals

- Splitting local files per company, or any per-company copy of the twin, summaries or meetings.
- Linking several Google identities into one Nikxel account on the server (approach 2, rejected below).
- Using two organizations at the same moment, such as sending one day to both. Switch, then send.
- Several WhatsApp numbers.

## Anti-goals (a failure even if it works)

- Switching profile hides or loses local history.
- A Vizion call goes unrecorded because Forklyft is the active profile.
- A task or email is written into the wrong company's ERP or Google account without the user being able to tell which one it went to.
- Existing single-account users have to reconnect anything after updating.

## Constraints (from the code today)

- **Google.** `GoogleAuth` is a singleton built around one `~/.nikxel/google_token.json` (src/GoogleAuth.swift:10-17). It's used by GoogleSync (15 uses), GoogleCalendarWatcher (7), DashboardWindow (5), ChatSession (3), Gmail (2), OnboardingWindow (2) and MeetSpeakers (1). The OAuth URL sends no `prompt`/`login_hint` (src/GoogleAuth.swift:313), so adding a second account needs `prompt=select_account consent` or Google silently reuses the signed-in one. `google_creds.json` (the OAuth client) is shared by all accounts.
- **ERP.** `ERP` is a static enum with one `base` (from `NikxelSettings.erpURL`), one `erp_session` file and one browser profile `~/.nikxel/erp-profile` (src/ERP.swift:14,43,47). It's used by ChatSession, DashboardWindow, NikxelSettings, ErpCrawl, PageShare and NikxelApp. The crawl result lives in `~/.nikxel/twin/erp.md` (src/ErpContext.swift:10).
- **Organization.** `CloudSync` keeps one device token in `~/.nikxel/cloud-token` (src/CloudSync.swift:12). Saving a new token wipes the cached project names and feed (CloudSync.swift:113-124). The server already treats each Google email as its own user and issues device tokens per (user, org) through `/api/auth/app` and `/api/me/switch`. Two profiles with different emails therefore need **no server change**.
- **Windows** mirrors all of this in `windows/src/main/google/`, `windows/src/main/system/` (cloudSync, erp). Every change ships to both in the same commit (project rule).

## Approaches

1. **Profiles live only in the app, with one org login per profile (picked).** A local `profiles.json` holds the profiles. Each profile keeps its own Google token, ERP session and org device token. Switching changes which saved credentials are "active": it's instant, works offline and needs no server change. Trade-off: in the admin dashboard the same person appears once per email, which is fine because the orgs are different companies.
2. **Link emails into one account on the server.** The server would record that piyush@ and hi@ are one person, and the existing org switcher would list every org. This needs a database migration, a linking flow and merge rules for emails that already have data. It's more work and risk for the same result on screen. Rejected.
3. **A separate Nikxel copy per company** (separate `~/.nikxel`). This splits the memory, the one thing that must stay shared. Rejected.

## Design (approach 1)

### Storage

```
~/.nikxel/profiles.json          {"active": "<id>", "profiles": [{id, name, google: "<email>", erp: "<origin>"|null, orgId: "<id>"|null, orgName}]}
~/.nikxel/google/<email>.json    one token file per Google account (0600); replaces google_token.json
~/.nikxel/erp/<host>/session     one Odoo session per ERP (0600); replaces erp_session
~/.nikxel/erp/<host>/profile/    that ERP's sign-in browser profile; replaces erp-profile
~/.nikxel/twin/erp-<host>.md     one crawl summary per ERP; replaces twin/erp.md
~/.nikxel/cloud/<profileId>      one org device token per profile (0600); replaces cloud-token
```

Google accounts and ERPs are keyed by email and host, not by profile, so two profiles can share one Google account (for example the same email in two orgs, which the server's switcher already supports) or one ERP.

### Migration (first launch after update, silent)

If `profiles.json` is missing, build one profile from what exists today:
- the name is the org name if connected, else "Personal";
- the Google email comes from the current token's ID token or userinfo;
- the ERP is `NikxelSettings.erpURL`;
- the org is the current cloud token.

Move each file to its new path. Nothing has to be reconnected.

### Google

- `GoogleAuth` becomes one instance per account: `GoogleAuth.account(email)`, `GoogleAuth.all` (connected accounts), `GoogleAuth.active` (the active profile's account). Each instance keeps today's refresh logic, unchanged except for its token path.
- `GoogleAuth.add()` runs the OAuth flow with `prompt=select_account consent`. It reads the email from the returned ID token and saves to `google/<email>.json`. Re-adding an existing email just refreshes it.
- Callers that write switch to `.active`. Callers that read (the calendar watcher, MeetSpeakers, Gmail search and inbox) loop over `.all` and tag each result with its account. GoogleCalendarWatcher polls every account and merges the events. An action on an existing message or event (archive, star, send a draft, move or delete an event) uses the account the item came from.
- `identityToken` (org sign-in) is asked of the profile's own account.

### ERP

- `ERP` gains a current-connection parameter. Today's static API stays as a thin wrapper over the active profile's ERP, so the 6 calling files barely change. Reads that build the shared summary (`tasksTouched`, `openTasksBlock`, the crawl) get an "all ERPs" variant that loops over every connected one and labels the rows by ERP host.
- Each ERP has its own browser profile directory, so two Odoos that both use Google SSO don't share cookies.
- A session expiry marks only that ERP disconnected.

### Organization

- `CloudSync.token` reads `cloud/<activeProfileId>`. `signIn`, `pair` and `switchOrg` write to the active profile's file and update its `orgId`/`orgName`.
- The project-name and feed caches are per profile, or are cleared on switch, so tags never show the other company's projects.

### Switching (UI)

- The Organization page's existing org switcher (DashboardPage, `/api/me/orgs`) becomes the profile switcher. It lists every profile (name, email, ERP host, org), then "Add profile…", then the orgs this email can also reach (today's list).
- "Add profile…" asks for a name, then **Connect Google** (pick or add an account), then an optional **ERP address + sign in**, then an optional **sign in to or start an org** (today's flow, using that profile's account).
- The menu bar menu gets the same list as a submenu ("Profile ▸ Forklyft ✓ / Vizion Tools").
- Anything that writes outward names where it's going: the Assign button says "Assign in Forklyft ERP", Send says "Send to Vizion Tools", a created task's confirmation names the account. This guards against the "wrong company" anti-goal.
- The Connections page lists every Google account and every ERP, each with Disconnect.

### Sending a day: the other company's items start unticked (decided: A)

- Every daily-summary item carries where it came from:
  - an ERP task: its ERP host;
  - a meeting: the Google account whose calendar had it (stored on the meeting, see below);
  - work with no source (coding, browsing): untagged.
- DayLogger and the summary prompt keep that tag with each item. The source is written into the item's hidden data (the same place `data-id` lives), not shown in the text.
- In the Send preview, items tagged to another profile's ERP or Google account start **unticked**. Untagged items start ticked, as today. The user can still tick or untick anything.
- Whole-day stats are no longer sent as-is. They're computed only from the items being sent; meeting count and minutes from the ticked meetings. Coding and computer minutes go only if the user leaves them ticked, as a stats row in the preview.

### Meeting follow-ups go to the meeting's own company (decided: A)

- When a meeting is recorded, its note stores the Google account whose calendar event matched it (none if no event matched).
- `GoogleSync.offer` (tasks, follow-up events), the follow-up invites, and "Share to project" route by that account's profile, not the active one. The offer names it: "Add to Vizion Tools".
- A meeting with no matching event falls back to the active profile.

### Records of what was sent, per org (builder's call)

- `<day>.sent.json` and `<meeting>.shared.json` key their state by org id, so a day can be sent to Forklyft and later to Vizion. Each send starts from its own unticked set. Old files without an org id belong to the migrated profile's org.
- Unshare and retracting a day use the saved token of the org it went to, even when another profile is active.

### Org switcher: another org of the same email (builder's call)

Picking an org that the profile's email also belongs to **adds a new profile** (same Google account, new org, ERP left empty). It never repoints the current profile. If a profile for that org already exists, picking it just switches to that profile.

### What stays exactly the same

All local files outside the credential paths above. WhatsApp, the twin, recording, automations. Automations write to whichever profile is active when they run. Slack stays one workspace (builder's call; it isn't usable in the current build).

## Left to the builder

- Exact Swift/TS type shapes, and how the per-account `GoogleAuth` handles concurrent refreshes.
- Whether merged calendar events are de-duplicated when the same meeting is on two calendars (by iCalUID; recommended).
- Wording of the switcher and confirmations, matching the existing voice.
- The order of work. A sensible order: storage plus migration, then Google multi-account, then ERP, then org, then UI, mirrored to Windows at each step.
- Checks: one runnable check each for migration, account-tagged merging, and active-profile write routing.
