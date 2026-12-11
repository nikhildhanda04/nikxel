import * as fs from "fs";
import * as crypto from "crypto";
import * as path from "path";
import { writeAtomic, readText } from "../core/paths";
import { activeProfile, allProfiles, profileForSource, upsertProfile, removeProfile, setActive, setSignedOut, profileHome, ownerName, type Profile } from "./profiles";

/// Pairs this PC with the org dashboard and pushes the derived work summary.
/// DATA BOUNDARY: the only things that ever leave are {kind, date, headline, items:[{id,section,what,type,minutes,details,project}]}, sent on the user's Send click
/// (items include ERP task names, stages, deadlines and project names), and a meeting's minutes minus its Client Summary, sent on Share to project
/// (never the transcript or audio), plus the device token as bearer. Never logs, twin, erp.md, raw activity or email.
/// Port of CloudSync.swift.

export interface DayItem { id: string; section: string; what: string; type: string; minutes: number; details: string[]; project: string; source: string }
/// Resolves the parsed JSON body on 2xx, null on any failure.
export type Poster = (path: string, body: unknown, bearer: string | null) => Promise<any | null>;
/// Resolves the parsed JSON body on 2xx, null on any failure.
export type Getter = (path: string, bearer: string | null) => Promise<any | null>;
/// The status and parsed body of a POST, null when the server can't be reached.
export type StatusPoster = (path: string, body: unknown, bearer: string | null) => Promise<{ status: number; data: any } | null>;
export interface Project { id: string; name: string }

/// The sections that are sent (work and meetings; never chats or open tasks),
/// and the type an untagged bullet in each gets.
const SECTION_TYPES: Record<string, string> = { "what you worked on": "other", "meetings": "meeting", "browsing & reading": "research", "erp tasks": "planning" };

export class CloudSync {
  /// Production dashboard API; set NIKXEL_BACKEND to point at a local dev server.
  static backendBase(): string { return process.env.NIKXEL_BACKEND || "https://api.nikxel.ai"; }
  static tokenFile(id: string): string { return path.join(profileHome.dir, "cloud", id); }

  /// One device token per profile (cloud/<id>); null when that profile isn't connected to an org.
  static tokenFor(profileId: string): string | null {
    const t = (readText(CloudSync.tokenFile(profileId)) ?? "").trim();
    return t === "" ? null : t;
  }
  /// The current workspace's device token; null when it has none or was signed out (a 401 said so).
  static token(): string | null { const p = activeProfile(); return p && !p.signedOut ? CloudSync.tokenFor(p.id) : null; }

  /// The server no longer accepts this token (removed, org dissolved, computer removed elsewhere): its workspace
  /// shows "signed out" with Sign in again, instead of looking connected while every call fails.
  static signedOut(token: string): void {
    for (const p of allProfiles()) if (CloudSync.tokenFor(p.id) === token) setSignedOut(p.id, "revoked");
  }

  static httpSend: StatusPoster = async (p, body, bearer) => {
    const res = await CloudSync.send(p, body, bearer);
    return res ? { status: res.status, data: await res.json().catch(() => null) } : null;
  };

  /// The raw response, null when the server can't be reached. A 401 for a workspace's token signs it out.
  static async send(p: string, body: unknown, bearer: string | null, method = "POST"): Promise<Response | null> {
    try {
      const res = await fetch(CloudSync.backendBase() + p, {
        method,
        headers: { "Content-Type": "application/json", ...(bearer ? { Authorization: `Bearer ${bearer}` } : {}) },
        body: JSON.stringify(body),
        signal: AbortSignal.timeout(20000),
      });
      if (res.status === 401 && bearer) CloudSync.signedOut(bearer);
      return res;
    } catch { return null; }
  }

  static httpPost: Poster = async (p, body, bearer) => {
    const res = await CloudSync.send(p, body, bearer);
    if (!res?.ok) return null;
    return await res.json().catch(() => ({}));
  };

  /// Pairs profile `profileId` (the active one when the code was typed, captured then).
  static async pair(code: string, post: Poster = CloudSync.httpPost, get: Getter = CloudSync.httpGet, profileId: string | null = activeProfile()?.id ?? null): Promise<boolean> {
    const c = code.trim();
    if (!c || !profileId) return false;
    const r = await post("/api/pair", { code: c }, null);
    if (!r || typeof r.deviceToken !== "string" || !r.deviceToken) return false;
    if (!CloudSync.save(r.deviceToken, profileId)) return false;
    await CloudSync.fillOrg(profileId, get);
    return true;
  }

  /// "Sign in with Google" in the Organization side: Google's ID token (who the user is) for a
  /// device token, in place of a pairing code. The ID token is all that's sent; the Gmail and
  /// Calendar tokens it came with stay in ~/.nikxel. null when connected, else what to tell them.
  /// Port of CloudSync.signIn. `extra` starts an organization ({org_name}) or joins one ({invite}).
  /// The token goes to profile `profileId`: the one that started the sign-in, not whichever is active when it answers.
  static async signIn(idToken: string, extra: Record<string, string>, profileId: string, send: StatusPoster = CloudSync.httpSend, get: Getter = CloudSync.httpGet): Promise<string | null> {
    const r = await send("/api/auth/app", { ...extra, id_token: idToken, name: ownerName() }, null);
    if (!r) return "Couldn’t reach your organization’s server. Check your internet, then try again.";
    const { status, data: obj } = r;
    if (status === 403) return "Your Google account isn’t in an organization yet. Start one below, or paste an invite link from your admin.";
    if (status === 404) return "That invite link doesn’t work any more. Ask your admin for a new one.";
    if (status === 503) return "Your organization’s server isn’t set up for Google sign-in yet. Use a pairing code for now.";
    if (status >= 200 && status < 300 && typeof obj?.deviceToken === "string" && CloudSync.save(obj.deviceToken, profileId, typeof obj.org === "string" ? obj.org : undefined, extra.org)) { await CloudSync.fillOrg(profileId, get); return null; }
    return "Sign-in didn’t work" + (typeof obj?.error === "string" ? ` (${obj.error})` : "") + ". Try again.";
  }

  /// Stores the token for profile `profileId` and records which org it is for. orgId is null when unknown
  /// (a pairing code, or a new or joined org: the server returns only the name).
  private static save(token: string, profileId: string, org?: string, orgId?: string): boolean {
    const p = allProfiles().find(x => x.id === profileId);
    if (!token || !p) return false;
    try {
      writeAtomic(CloudSync.tokenFile(p.id), token);
      fs.chmodSync(CloudSync.tokenFile(p.id), 0o600); // best-effort on Windows
    } catch { /* chmod unsupported */ }
    for (const f of [CloudSync.projectsFile(p.id), CloudSync.projectFeedFile(p.id)]) try { fs.rmSync(f, { force: true }); } catch { /* best-effort */ } // this profile's last org's project names; others keep theirs
    if (CloudSync.tokenFor(p.id) !== token) return false;
    upsertProfile({ ...p, orgId: orgId ?? null, orgName: org ?? p.orgName, signedOut: null });
    return true;
  }

  // Workspaces

  /// Before choosing: the orgs this Google account is in ([{id, name, role_name}]), so joining offers them.
  /// null when the server can't be reached or doesn't know the token.
  static async orgs(idToken: string, send: StatusPoster = CloudSync.httpSend): Promise<{ email: string; orgs: any[] } | null> {
    const r = await send("/api/auth/app/orgs", { id_token: idToken }, null);
    if (!r || r.status < 200 || r.status >= 300 || !r.data) return null;
    return { email: (r.data as any).email ?? "", orgs: Array.isArray((r.data as any).orgs) ? (r.data as any).orgs : [] };
  }

  /// "Remove from this computer": the server forgets this computer's token (the membership stays), then the
  /// workspace goes, even when the server can't be reached. Returns the Google account whose token went with it.
  static async removeWorkspace(id: string, send: StatusPoster = CloudSync.httpSend): Promise<string | null> {
    const tok = CloudSync.tokenFor(id);
    if (tok) await send("/api/device/logout", {}, tok);
    return removeProfile(id);
  }

  /// A declined invite stops working on the server too.
  static async declineInvite(token: string, send: StatusPoster = CloudSync.httpSend): Promise<void> {
    if (/^[0-9a-f]{16,128}$/.test(token)) await send(`/api/invites/${token}/decline`, {}, null);
  }

  /// The user's name, edited in Nikxel, reaches every org they're signed in to.
  static async pushName(name: string): Promise<void> {
    const n = name.trim();
    if (!n) return;
    for (const p of allProfiles()) {
      const tok = p.signedOut ? null : CloudSync.tokenFor(p.id);
      if (tok) await CloudSync.send("/api/device/me", { name: n }, tok, "PUT");
    }
  }

  /// Two workspaces on one org (a pairing code on top of a sign-in, or an older build) become one: the one with an
  /// ERP, else the current, else the most recent stays, taking the other's token if it has none. Logins are kept.
  static mergeDuplicates(): void {
    const groups = new Map<string, Profile[]>();
    for (const p of allProfiles()) if (p.orgId) groups.set(p.orgId, [...(groups.get(p.orgId) ?? []), p]);
    for (const g of groups.values()) {
      if (g.length < 2) continue;
      const keep = g.find(x => x.erp) ?? g.find(x => x.id === activeProfile()?.id) ?? g.reduce((a, x) => (x.lastUsed ?? 0) > (a.lastUsed ?? 0) ? x : a);
      for (const p of g) {
        if (p.id === keep.id) continue;
        if (!CloudSync.tokenFor(keep.id) && CloudSync.tokenFor(p.id)) fs.renameSync(CloudSync.tokenFile(p.id), CloudSync.tokenFile(keep.id));
        const k = allProfiles().find(x => x.id === keep.id);
        if (k && !k.google && p.google) upsertProfile({ ...k, google: p.google });
        if (activeProfile()?.id === p.id) setActive(keep.id);
        removeProfile(p.id, true);
      }
    }
  }

  /// Fills orgId/orgName from GET /api/org with this profile's device token when it has a token but no orgId
  /// (paired by code, org_name, invite, or migrated).
  static async fillOrg(profileId: string, get: Getter = CloudSync.httpGet): Promise<void> {
    // Also refreshes a known org's name, so a renamed org's workspace shows its new name.
    const p = allProfiles().find(x => x.id === profileId), tok = CloudSync.tokenFor(profileId);
    if (!p || p.signedOut || !tok) return;
    const o = (await get("/api/org", tok))?.org;
    if (typeof o?.id !== "string") return;
    const orgName = typeof o.name === "string" ? o.name : p.orgName;
    if (o.id !== p.orgId || orgName !== p.orgName) upsertProfile({ ...p, orgId: o.id, orgName });
  }

  /// The server moved this profile's device token to another org (Leave while in others): the old org id,
  /// and that org's cached project names, go; the new org is read.
  static async orgMoved(profileId: string, get: Getter = CloudSync.httpGet): Promise<void> {
    const p = allProfiles().find(x => x.id === profileId);
    if (!p) return;
    for (const f of [CloudSync.projectsFile(p.id), CloudSync.projectFeedFile(p.id)]) try { fs.rmSync(f, { force: true }); } catch { /* best-effort */ }
    upsertProfile({ ...p, orgId: null });
    await CloudSync.fillOrg(profileId, get);
  }

  /// Joins or opens a workspace as `email` (null: the current workspace's): one of the user's orgs (`extra` {org}),
  /// a new ({org_name}) or joined ({invite}) one, or (none of those) the org the account used last. An org that
  /// already has a workspace just becomes current. The current workspace signs in itself when it's "Just me" with
  /// nothing signed in (and no other email), and a signed-out one signs in again to its own org; otherwise a new
  /// workspace is made, with its own device token (never /me/switch). `identity` hands over that workspace's Google
  /// ID token (GoogleAuth.identityFor); on failure a new workspace goes and the previous one is current again. Two
  /// workspaces on one org merge, and an empty "Just me" goes. Port of CloudSync.addOrgProfile. null, else what to say.
  static async addOrgProfile(extra: Record<string, string>, identity: (profileId: string) => Promise<string | null>, send: StatusPoster = CloudSync.httpSend, get: Getter = CloudSync.httpGet, email: string | null = null): Promise<string | null> {
    for (const x of allProfiles()) await CloudSync.fillOrg(x.id, get); // so an org entered by code, invite or migration is recognised
    const have = extra.org ? allProfiles().find(x => x.orgId === extra.org && !x.signedOut) : undefined;
    if (have) { if (have.id !== activeProfile()?.id) setActive(have.id); return null; }
    const prev = activeProfile();
    if (!prev) return "Connect this computer to your organization first.";
    const as = email ?? (prev.google === "_pending" ? null : prev.google ?? null);
    const tidy = () => {
      CloudSync.mergeDuplicates();
      // An empty "Just me" goes once they're in an org; its email stays connected.
      for (const x of allProfiles()) if (!x.orgId && !x.erp && !CloudSync.tokenFor(x.id) && x.id !== activeProfile()?.id) removeProfile(x.id, true);
    };
    const again = extra.org ? allProfiles().find(x => x.orgId === extra.org && x.signedOut) : undefined;
    const fresh = !prev.orgId && !CloudSync.tokenFor(prev.id) && (!prev.google || prev.google === as) ? prev : undefined;
    const w = again ?? fresh;
    if (w) {
      if (!w.google && as) upsertProfile({ ...w, google: as });
      if (w.id !== prev.id) setActive(w.id);
      const t = await identity(w.id);
      if (!t) return "Google sign-in didn’t finish. Try again.";
      const err = await CloudSync.signIn(t, extra, w.id, send, get);
      if (!err) tidy();
      return err;
    }
    const id = crypto.randomUUID().replace(/-/g, "").slice(0, 8);
    upsertProfile({ id, name: ownerName(), google: as, erp: null, orgId: null, orgName: null });
    setActive(id);
    const fail = (msg: string) => { removeProfile(id); setActive(prev.id); return msg; };
    const t = await identity(id);
    if (!t) return fail("Google sign-in didn’t finish. Try again.");
    const err = await CloudSync.signIn(t, extra, id, send, get);
    if (err) return fail(err);
    tidy();
    return null;
  }

  static readonly types = new Set(["coding", "shipped", "meeting", "research", "learning", "writing", "review", "planning", "comms", "other"]);

  /// First 12 hex of SHA-256(section + "\n" + what.toLowerCase()). The daily page uses it for data-id.
  /// A trailing "— open/done/unclear" is left out, so ticking a task doesn't change its id.
  static itemID(section: string, what: string): string {
    what = what.replace(/\s+[—–-]\s*\**(done|open|unclear)\**\.?\s*$/i, "");
    return crypto.createHash("sha256").update(section + "\n" + what.toLowerCase()).digest("hex").slice(0, 12);
  }

  /// Sends the day (minus `skip` ids; "headline" drops the headline) as kind "day" with `tok`: the device token of the
  /// org it was opened for, taken when the request started. False on no token, no items (unless allowEmpty: retracts a sent day) or failed POST.
  static async pushDay(tok: string | null, summary: string, day: string, skip: Set<string>, stats: Record<string, number> | null = null, post: Poster = CloudSync.httpPost, allowEmpty = false): Promise<boolean> {
    if (!tok) return false;
    const { headline, items: all } = CloudSync.dayItems(summary);
    const items = all.filter((i) => !skip.has(i.id)).map(({ source: _s, ...rest }) => rest); // source is local, never sent
    if (items.length === 0 && !allowEmpty) return false;
    const body: Record<string, unknown> = { kind: "day", date: day, headline: skip.has("headline") ? "" : headline, items };
    if (stats && Object.keys(stats).length) body.stats = stats; // measured tiles, so the dashboard matches the day page
    return (await post("/api/summaries", body, tok)) !== null;
  }

  /// Minutes from an owner stat value like "17h 6m", "14h", "45m" (null if none).
  static statMinutes(s: string): number | null {
    const h = /(\d+)\s*h/i.exec(s), m = /(\d+)\s*m/i.exec(s);
    const total = (h ? +h[1] : 0) * 60 + (m ? +m[1] : 0);
    return total > 0 ? total : null;
  }

  /// Owner `<!--stat key=value-->` tile overrides (coding/computer in minutes,
  /// meetings/messages as counts) — sent so the dashboard tiles match the page's.
  static statsFromMarkers(md: string): Record<string, number> {
    const out: Record<string, number> = {};
    const re = /<!--stat\s+(coding|computer|meetings|messages)\s*=\s*([^>]*?)-->/gi;
    for (let m = re.exec(md); m; m = re.exec(md)) {
      const key = m[1].toLowerCase(), val = m[2].trim();
      if (key === "meetings" || key === "messages") { const n = parseInt(val, 10); if (Number.isFinite(n)) out[key] = n; }
      else { const mins = CloudSync.statMinutes(val); if (mins !== null) out[key] = mins; }
    }
    return out;
  }

  /// httpGet with its own timeout: the chat box's feed fetch gives up after a few seconds (the cache covers it).
  static getter(ms: number): Getter {
    return async (p, bearer) => {
      try {
        const res = await fetch(CloudSync.backendBase() + p, { headers: bearer ? { Authorization: `Bearer ${bearer}` } : {}, signal: AbortSignal.timeout(ms) });
        if (res.status === 401 && bearer) CloudSync.signedOut(bearer);
        return res.ok ? await res.json() : null;
      } catch { return null; }
    };
  }

  static httpGet: Getter = CloudSync.getter(20000);

  /// The Nikxel window's Organization side: one call to the org API as this device, any method.
  /// Only these routes; the page can't reach anything else with the token. Status 0 when unreachable.
  static readonly orgRoutes = /^\/api\/(org(\/leave|\/owner)?|me\/orgs|roles(\/[\w-]+)?|members(\/[\w-]+)?|invites|projects(\/[\w-]+(\/members\/[\w-]+|\/meetings\/[^/?#]+)?)?|shared\/mine|summaries\/mine\/\d{4}-\d\d-\d\d|pairing-code)$/;
  static async orgRequest(method: string, path: string, body: unknown): Promise<{ status: number; data: unknown }> {
    const tok = CloudSync.token();
    if (!tok || !["GET", "POST", "PATCH", "PUT", "DELETE"].includes(method) || !CloudSync.orgRoutes.test(path)) return { status: 0, data: null };
    try {
      const res = await fetch(CloudSync.backendBase() + path, {
        method, signal: AbortSignal.timeout(20_000),
        headers: { Authorization: `Bearer ${tok}`, ...(body != null ? { "Content-Type": "application/json" } : {}) },
        body: body != null ? JSON.stringify(body) : undefined,
      });
      if (res.status === 401) CloudSync.signedOut(tok);
      return { status: res.status, data: await res.json().catch(() => null) };
    } catch { return { status: 0, data: null }; }
  }

  /// Forgets the active profile's pairing and the team's names cached for tags; other profiles keep theirs.
  static unpair(): void {
    const p = activeProfile();
    if (!p) return;
    for (const f of [CloudSync.tokenFile(p.id), CloudSync.projectsFile(p.id), CloudSync.projectFeedFile(p.id)]) try { fs.rmSync(f, { force: true }); } catch { /* already gone */ }
    upsertProfile({ ...p, orgId: null, orgName: null });
  }

  static projectsFile(id = activeProfile()?.id ?? ""): string { return path.join(profileHome.dir, `projects-${id}.json`); }

  /// The user's dashboard projects (for [[Project]] tags and Share to project). The last good list
  /// (projects-<profileId>.json) when the dashboard can't be reached; [] when unpaired or never fetched.
  /// `profileId` picks another profile's org than the active one.
  static async projects(get: Getter = CloudSync.httpGet, profileId?: string): Promise<Project[]> {
    const pid = profileId ?? activeProfile()?.id ?? "";
    const tok = CloudSync.tokenFor(pid);
    if (!tok) return [];
    const parse = (v: unknown): Project[] | null => Array.isArray(v)
      ? v.filter((r) => r && typeof r.id === "string" && typeof r.name === "string").map((r) => ({ id: r.id, name: r.name }))
      : null;
    const fresh = parse(await get("/api/device/projects", tok));
    if (fresh) {
      try { writeAtomic(CloudSync.projectsFile(pid), JSON.stringify(fresh)); } catch { /* cache is best-effort */ }
      return fresh;
    }
    try { return parse(JSON.parse(readText(CloudSync.projectsFile(pid)) ?? "null")) ?? []; } catch { return []; }
  }

  static projectFeedFile(id = activeProfile()?.id ?? ""): string { return path.join(profileHome.dir, `project-feed-${id}.json`); }

  /// The chat's team context: GET /api/device/team from every organization signed in here. Only roles that read
  /// teammates' days (the owner always) get one; the rest answer 403 and are left out. Each is {org, days, people}.
  static async teams(get: Getter = CloudSync.httpGet): Promise<any[]> {
    const out: any[] = [];
    for (const p of allProfiles().filter(x => x.orgId && !x.signedOut)) {
      const tok = CloudSync.tokenFor(p.id);
      const t = tok ? await get("/api/device/team?days=14", tok) : null;
      if (t && typeof t === "object" && Array.isArray(t.people)) out.push(t);
    }
    return out;
  }

  /// The last 14 days of the user's project work (chat context). Cached to project-feed-<profileId>.json; the cache when the
  /// dashboard can't be reached. offline is true only when neither is available; { feed: [], offline: false } when unpaired.
  static async projectFeed(get: Getter = CloudSync.httpGet): Promise<{ feed: any[]; offline: boolean }> {
    const tok = CloudSync.token();
    if (!tok) return { feed: [], offline: false };
    const fresh = await get("/api/device/projects/feed?days=14", tok);
    if (Array.isArray(fresh)) {
      try { writeAtomic(CloudSync.projectFeedFile(), JSON.stringify(fresh)); } catch { /* cache is best-effort */ }
      return { feed: fresh, offline: false };
    }
    try { const c = JSON.parse(readText(CloudSync.projectFeedFile()) ?? "null"); if (Array.isArray(c)) return { feed: c, offline: false }; } catch { /* no cache */ }
    return { feed: [], offline: true };
  }

  /// The meeting minutes as shared to a project: everything but the "## Client Summary" section
  /// (up to the next "## "), capped at the server's 20000 characters. Never the transcript.
  static meetingShareBody(md: string): string {
    let skipping = false;
    return md.split("\n").filter((line) => {
      if (line.startsWith("## ")) skipping = line.slice(3).trim().toLowerCase() === "client summary";
      return !skipping;
    }).join("\n").slice(0, 20000);
  }

  /// Sends a meeting's minutes to one of the user's projects; re-sharing the same meeting replaces it.
  /// False on no token or failed POST (404 when the user isn't on that project).
  /// `profileId` sends it to that profile's org instead of the active one.
  static async shareMeeting(projectID: string, meetingID: string, title: string, date: string, body: string, post: Poster = CloudSync.httpPost, profileId?: string): Promise<boolean> {
    const tok = profileId ? CloudSync.tokenFor(profileId) : CloudSync.token();
    if (!tok) return false;
    return (await post(`/api/projects/${encodeURIComponent(projectID)}/meetings`, { meeting_id: meetingID, title, date, body }, tok)) !== null;
  }

  /// Top-level bullets of every "## " section but Summary; indented bullets become details.
  /// Minutes from "1h 30m" / "45 min" / "2h" (0 if none). Headline = first paragraph of Summary.
  static dayItems(md: string): { headline: string; items: DayItem[] } {
    const body = String.raw`(?:(\d+)\s*h(?:ours?|rs?)?(?:\s*(\d+)\s*m(?:in(?:ute)?s?)?)?|(\d+)\s*m(?:in(?:ute)?s?)?)`;
    const dur = new RegExp(String.raw`\b${body}\b`, "i");
    // A trailing "(~45m)" estimate (optionally before a " — Done" tail or a final ".") beats any duration mentioned earlier in the text.
    const est = new RegExp(String.raw`\(\s*~?\s*${body}\s*\)(?=\s*(?:[—–-].*)?\.?\s*$)`, "i");
    let section = "", headline = "", headlineDone = false, open = false; // open: last top-level bullet was kept
    const out: DayItem[] = [];
    for (const line of md.split("\n")) {
      if (line.startsWith("## ")) { section = line.slice(3).toLowerCase().trim(); open = false; continue; }
      if (section === "summary") {
        const t = line.trim();
        if (!t) { if (headline) headlineDone = true; } else if (!headlineDone) headline += (headline ? " " : "") + t;
        continue;
      }
      const base = SECTION_TYPES[section];
      if (!base) continue;
      if (line.startsWith("- ") || line.startsWith("* ")) {
        open = false;
        let text = line.slice(2).replace(/\*\*/g, "");
        const tg = /\{@([^}]*)\}/.exec(text); // a {@…} tag, wherever the model left it, is kept as `source`, not part of what
        const source = tg ? tg[1] : "";
        text = text.replace(/[ \t]*\{@[^}]*\}/g, "");
        let type = base;
        // Any [word] tag is hidden on the daily page, so strip it here; unknown ones keep the default type.
        const tag = /^\[([a-z]+)\]\s*/.exec(text);
        if (tag) { if (CloudSync.types.has(tag[1])) type = tag[1]; text = text.slice(tag[0].length); }
        // Then an optional [[ERP project]] tag.
        const pj = /^\[\[([^\]]+?)\]\]\s*/.exec(text);
        const project = pj ? pj[1].trim() : "";
        if (pj) text = text.slice(pj[0].length);
        let minutes = 0;
        const m = section === "erp tasks" ? null : est.exec(text) ?? dur.exec(text);
        if (m) {
          minutes = Number(m[1] ?? 0) * 60 + Number(m[2] ?? 0) + Number(m[3] ?? 0);
          text = text.slice(0, m.index) + text.slice(m.index + m[0].length);
        }
        const what = text.replace(/~/g, "").replace(/\(\)/g, "").replace(/\s+/g, " ").replace(/ \.$/, ".")
          .replace(/^[ —\-–:,;]+|[ —\-–:,;]+$/g, "");
        const low = what.toLowerCase();
        if (what.length < 3 || CloudSync.isNone(low) || ["none today", "nothing", "no calls", "no tasks"].some((p) => low.startsWith(p))) continue;
        out.push({ id: CloudSync.itemID(section, what), section, what, type, minutes, details: [], project, source });
        open = true;
      } else if (open && /^\s+[-*] /.test(line)) {
        out[out.length - 1].details.push(line.trim().slice(2).replace(/\*\*/g, ""));
      }
    }
    return { headline, items: out };
  }

  /// Items whose source the active profile doesn't own but another profile does: unticked the first time a day is sent to
  /// this org. `meetingSources` (the day's `<!--meeting-sources-->` marker) fails closed: when any of the day's meetings
  /// was another profile's, untagged meeting items start unticked too (the model may have dropped their tag).
  /// Other untagged items, and sources no profile owns, stay ticked.
  static defaultSkip(items: DayItem[], meetingSources: string[] = [], me: string | undefined = activeProfile()?.id): string[] {
    const other = (s: string) => { const o = s ? profileForSource(s) : undefined; return !!o && o.id !== me; };
    const unsure = meetingSources.some(other);
    return items.filter(i => other(i.source) || (unsure && i.section === "meetings" && !i.source)).map(i => i.id);
  }

  /// The hidden line DayLogger adds to a day's .md: every Google account the day's meetings came from
  /// ("g:<email>"), written by the app, not the model. Empty when no meeting had one.
  static meetingSourcesMarker(sources: string[]): string {
    const u = [...new Set(sources)];
    return u.length ? `\n<!--meeting-sources ${u.join(",")}-->\n` : "";
  }

  /// An edited day keeps the meeting-sources line the model may have dropped.
  static keepMeetingSources(old: string, edited: string): string {
    return CloudSync.meetingSources(edited).length ? edited : edited + CloudSync.meetingSourcesMarker(CloudSync.meetingSources(old));
  }

  static meetingSources(md: string): string[] {
    const m = /<!--meeting-sources ([^>]*)-->/.exec(md);
    return m ? m[1].split(",").map(s => s.trim()).filter(Boolean) : [];
  }

  /// The tiles sent with a day: meetings and their minutes from the ticked meeting items (an owner <!--stat--> marker
  /// still wins for the count); coding/computer/messages (`today`) only while the "stats" row is ticked.
  static sentStats(markers: Record<string, number>, items: DayItem[], skip: Set<string>, today: Record<string, number>): Record<string, number> {
    const s = { ...markers };
    const meets = items.filter(i => i.section === "meetings" && !skip.has(i.id));
    if (meets.length) { s.meetings = markers.meetings ?? meets.length; s.meetingMinutes = meets.reduce((a, i) => a + i.minutes, 0); }
    if (skip.has("stats")) { delete s.coding; delete s.computer; delete s.messages; }
    else for (const [k, v] of Object.entries(today)) if (s[k] === undefined) s[k] = v;
    return s;
  }

  /// Same rule as NoteExporter.isNone (kept local so this file stands alone).
  private static isNone(low: string): boolean {
    return low === "none" || low === "none." || low.startsWith("none —") || low.startsWith("none -");
  }
}
