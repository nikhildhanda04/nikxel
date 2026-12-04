import * as crypto from "crypto";
import * as fs from "fs";
import * as os from "os";
import * as path from "path";
import { bus } from "../core/bus";
import { NIKXEL_DIR, writeAtomic } from "../core/paths";

/// A workspace: one organization the user is in (or "Just me" without one), the email they're in it as,
/// and the ERP that belongs to it. The user sees workspaces by org name; `name` is kept for old files only.
/// Stored in ~/.nikxel/profiles.json; credentials live under google/<email>.json,
/// erp/<host>/session and cloud/<id>. The Mac equivalent is src/Profiles.swift.
/// `lastUsed`: when it was last current. `signedOut`: "revoked" or "left", shown, not used.
export interface Profile {
  id: string; name: string; google?: string | null; erp?: string | null; orgId?: string | null; orgName?: string | null;
  lastUsed?: number | null; signedOut?: string | null;
}

/// What the user sees: the org's name, else "Just me".
export const workspaceTitle = (x: Profile): string => x.orgName ?? "Just me";

/// Where ~/.nikxel is; checks point it at a temp dir.
export const profileHome = { dir: NIKXEL_DIR };

/// `ownerNamed`: profiles that took their org's name have been given back the user's (once).
interface Store { active?: string | null; profiles: Profile[]; ownerNamed?: boolean }
const OUR_GOOGLE_CLIENT = "565089263477-94ghbjslgfp64b7pvgh69vcascqob8os";
const p = (...parts: string[]) => path.join(profileHome.dir, ...parts);

function load(): Store {
  try { return JSON.parse(fs.readFileSync(p("profiles.json"), "utf8")); } catch { return { profiles: [] }; }
}
/// Atomic: a torn profiles.json would load as no profiles, and migrate never runs again.
function save(s: Store): void {
  writeAtomic(p("profiles.json"), JSON.stringify(s, null, 2));
}
const rm = (f: string) => fs.rmSync(f, { recursive: true, force: true });

export function allProfiles(): Profile[] { return load().profiles; }

/// A profile is the user's, so one Nikxel names is named after them: the name set in
/// Nikxel's settings, else the Windows account's. The org shows beside it, never as it.
export function ownerName(): string {
  let set = "";
  try { const s = JSON.parse(fs.readFileSync(p("settings.json"), "utf8")); if (typeof s.userName === "string") set = s.userName.trim(); } catch { /* none yet */ }
  return set || os.userInfo().username || "Me";
}
export function activeProfile(): Profile | undefined { const s = load(); return s.profiles.find(x => x.id === s.active) ?? mostRecent(s.profiles); }
const mostRecent = (ps: Profile[]): Profile | undefined => ps.reduce<Profile | undefined>((a, x) => !a || (x.lastUsed ?? 0) > (a.lastUsed ?? 0) ? x : a, undefined);

export function setActive(id: string): void {
  const s = load(); s.active = id;
  const pr = s.profiles.find(x => x.id === id);
  if (pr) pr.lastUsed = Date.now() / 1000;
  save(s);
  bus.emit("profile-changed");
}

export function upsertProfile(pr: Profile): void {
  const s = load(); const i = s.profiles.findIndex(x => x.id === pr.id);
  if (i >= 0) s.profiles[i] = pr; else s.profiles.push(pr);
  save(s);
}

/// Returns the Google account whose token went with it (no other profile used it), so its instance can be evicted.
/// The current one falls back to the most recently used. `keepAccounts`: a merged duplicate, whose Google and ERP
/// logins stay for the workspace it merged into.
export function removeProfile(id: string, keepAccounts = false): string | null {
  const s = load(); const pr = s.profiles.find(x => x.id === id);
  if (!pr) return null;
  s.profiles = s.profiles.filter(x => x.id !== id);
  if (s.active === id) s.active = mostRecent(s.profiles)?.id ?? null;
  save(s);
  for (const f of [p("cloud", id), p(`projects-${id}.json`), p(`project-feed-${id}.json`)]) rm(f);
  if (keepAccounts) { bus.emit("profile-changed"); return null; }
  const gone = pr.google && !s.profiles.some(x => x.google === pr.google) ? pr.google : null;
  if (gone) rm(p("google", `${gone}.json`));
  if (pr.erp && !s.profiles.some(x => x.erp === pr.erp)) rm(p("erp", pr.erp));
  bus.emit("profile-changed");
  return gone;
}

/// A new, empty profile, made active.
export function createProfile(name: string): Profile {
  const pr: Profile = { id: crypto.randomBytes(4).toString("hex"), name, google: null, erp: null, orgId: null, orgName: null };
  upsertProfile(pr); setActive(pr.id);
  return pr;
}

/// Points profile `id` at this Google account.
export function setGoogle(email: string, id: string): void {
  const s = load(); const pr = s.profiles.find(x => x.id === id);
  if (pr) { pr.google = email; save(s); }
}

/// The workspaces writing as this email: asked about before it's disconnected, so none is left stranded.
export function usedBy(email: string): Profile[] { return allProfiles().filter(x => x.google === email); }

/// Marks a workspace signed out (`reason`), or signed in again (null).
export function setSignedOut(id: string, reason: string | null): void {
  const s = load(); const pr = s.profiles.find(x => x.id === id);
  if (!pr || (pr.signedOut ?? null) === reason) return;
  pr.signedOut = reason; save(s);
  bus.emit("profile-changed");
}

/// An ERP's login was disconnected: the workspaces that used it no longer have one.
export function unlinkERP(host: string): void {
  const s = load();
  for (const x of s.profiles) if (x.erp === host) x.erp = null;
  save(s);
}

/// Disconnects a Google account: its token file goes and every profile that used it is left without one.
export function unlinkGoogle(email: string): void {
  const s = load();
  for (const pr of s.profiles) if (pr.google === email) pr.google = null;
  save(s);
  rm(p("google", `${email}.json`));
}

/// "g:<email>" / "erp:<host>" -> the active profile when it uses it (two profiles can share one Google
/// account or ERP), else the first profile that does.
export function profileForSource(source: string): Profile | undefined {
  const uses = (x: Profile) => source.startsWith("g:") ? x.google === source.slice(2) : source.startsWith("erp:") ? x.erp === source.slice(4) : false;
  const act = activeProfile();
  return act && uses(act) ? act : allProfiles().find(uses);
}

/// Gives profile `id` (the one that started the sign-in) this Google account when it has none, so a
/// freshly added account becomes its account. A `_pending` profile is left alone: that is its own
/// account still learning its email, and replacing it would drop the token.
export function linkGoogle(email: string, id: string | null | undefined): void {
  const s = load();
  const pr = s.profiles.find(x => x.id === id);
  if (!pr || pr.google) return;
  pr.google = email;
  save(s);
}

/// Points the active profile at this ERP host (replacing its old one); the old host's
/// erp/<host>/ goes when no profile references it any more.
export function setActiveERP(host: string): void {
  const s = load();
  const pr = s.profiles.find(x => x.id === s.active) ?? s.profiles[0];
  if (!pr) return;
  const old = pr.erp;
  pr.erp = host;
  save(s);
  if (old && old !== host && !s.profiles.some(x => x.erp === old)) rm(p("erp", old));
}

export function fillGoogleEmail(email: string): void {
  const s = load();
  if (!s.profiles.some(x => x.google === "_pending")) return;
  for (const x of s.profiles) if (x.google === "_pending") x.google = email;
  save(s);
  if (fs.existsSync(p("google", "_pending.json"))) { rm(p("google", `${email}.json`)); fs.renameSync(p("google", "_pending.json"), p("google", `${email}.json`)); }
}

/// "https://erp.forklyft.in/odoo" -> "erp.forklyft.in" (same rule as erp.ts origin()).
function erpHost(input: string): string | null {
  let s = input.trim();
  if (!s || s.includes(" ")) return null;
  if (!s.includes("://")) s = "https://" + s;
  try {
    const u = new URL(s); const h = u.hostname.toLowerCase();
    return /^https?:$/.test(u.protocol) && (h.includes(".") || h === "localhost") ? h : null;
  } catch { return null; }
}

/// Turns the old single-account files into one profile. No-op once profiles.json exists.
export function migrateProfiles(): void {
  if (fs.existsSync(p("profiles.json"))) {
    // Profiles used to be renamed to their org; those go back to the user's name, once.
    const s = load();
    if (!s.ownerNamed) {
      for (const x of s.profiles) if (x.orgName && x.name === x.orgName) x.name = ownerName();
      save({ ...s, ownerNamed: true });
    }
    return;
  }
  const move = (from: string, to: string): boolean => {
    if (!fs.existsSync(p(from))) return false;
    try {
      fs.mkdirSync(path.dirname(p(to)), { recursive: true });
      rm(p(to));
      fs.renameSync(p(from), p(to));
      try { fs.chmodSync(p(to), 0o600); } catch { /* Windows ignores modes */ }
      return true;
    } catch { return false; }
  };
  let settings: any = {};
  try { settings = JSON.parse(fs.readFileSync(p("settings.json"), "utf8")); } catch { /* none yet */ }
  // No erpURL means the default ERP (erp.ts base()'s fallback), if one was ever connected.
  const host = (typeof settings.erpURL === "string" ? erpHost(settings.erpURL) : null)
    ?? (settings.erpConnected || fs.existsSync(p("erp_session")) || fs.existsSync(p("twin", "erp.md")) ? "erp.forklyft.in" : null);
  const id = crypto.randomBytes(4).toString("hex");
  const pr: Profile = { id, name: ownerName(), google: null, erp: host, orgId: null, orgName: null };

  // A leftover bring-your-own Google client: its token only works with that client.
  if (fs.existsSync(p("google_creds.json"))) {
    if (!fs.readFileSync(p("google_creds.json"), "utf8").includes(OUR_GOOGLE_CLIENT)) rm(p("google_token.json"));
    rm(p("google_creds.json"));
  }
  if (move("google_token.json", path.join("google", "_pending.json"))) pr.google = "_pending";
  if (host) { move("erp_session", path.join("erp", host, "session")); move(path.join("twin", "erp.md"), path.join("twin", `erp-${host}.md`)); }
  move("cloud-token", path.join("cloud", id));
  save({ active: id, profiles: [pr], ownerNamed: true });
}
