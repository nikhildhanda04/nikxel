import * as path from "path";
import * as NoteName from "./noteName";
import { cblog } from "../core/diag";
import { nikxelPath, readText, writeAtomic } from "../core/paths";
import { CloudSync } from "./cloudSync";
import { GoogleSync } from "../google/googleSync";
import { allProfiles, Profile, workspaceTitle } from "./profiles";
import * as OrgRecord from "./orgRecord";

/// A profile's org id for OrgRecord keys: filled from /api/org when missing; "_" when it still can't be resolved (offline).
export async function orgKey(p: Profile | undefined): Promise<string> {
  if (!p) return OrgRecord.unknown;
  await CloudSync.fillOrg(p.id);
  return allProfiles().find(x => x.id === p.id)?.orgId ?? OrgRecord.unknown;
}

/// The org an old-shape sent/shared file belongs to: the migrated (first) profile's.
export function legacyOrgKey(): Promise<string> { return orgKey(allProfiles()[0]); }

/// "Share to project" on a meeting page (pageShare /projects and /share-project).
/// Sends the minutes beside the page (<stem>.md, minus its Client Summary) to one
/// of the user's dashboard projects. Port of ProjectShare.swift.

/// What a share of the minutes page `file` sends: the stem is the meeting id,
/// the "# " line the title, the stem's first 10 characters the date.
/// null when the page isn't saved meeting minutes.
export function meeting(file: string): { id: string; title: string; date: string; body: string } | null {
  if (path.basename(path.dirname(file)) !== "meetings") return null;
  const md = readText(file.replace(/\.html$/i, ".md"));
  if (md == null) return null;
  const stem = path.basename(file).replace(/\.html$/i, "");
  const title = (md.split("\n").find((l) => l.startsWith("# ")) ?? "").slice(2).trim();
  return { id: stem, title: (title || "Meeting").slice(0, 200), date: NoteName.stamp(stem).slice(0, 10), body: CloudSync.meetingShareBody(md) };
}

/// `project` null: {paired, orgs, org, body}: every organization signed in here ({id, name, projects, suggested, why,
/// sent}), `org` the one to show first (the meeting's own calendar account's, else the first), body exactly what
/// Push sends. Otherwise sends to that project in workspace `orgId` (null: the meeting's own). Port of ProjectShare.handle.
export async function handle(project: string | null, file: string, orgId: string | null = null): Promise<Record<string, unknown>> {
  const m = meeting(file);
  if (!m) return { error: "Only saved meeting minutes can be shared to a project." };
  const sentFile = file.replace(/\.html$/i, ".shared.json");
  // The meeting's own profile (its calendar account's), not whichever is open now.
  const own = GoogleSync.profileForNoteAt(file.replace(/\.html$/i, ".md"));
  const legacy = await legacyOrgKey();
  const signedIn = allProfiles().filter(p => p.orgId && !p.signedOut && CloudSync.tokenFor(p.id));
  if (project === null) {
    const picks = loadPicks();
    const orgs = [];
    for (const p of signedIn) {
      const projects = await CloudSync.projects(undefined, p.id);
      const sent = OrgRecord.read(sentFile, await orgKey(p), legacy);
      const pick = suggest(projects, m.title, m.body, picks);
      orgs.push({ id: p.id, name: workspaceTitle(p), projects, suggested: (sent?.project as string | undefined) ?? pick?.id ?? null, why: sent ? "" : pick?.why ?? "", sent });
    }
    const first = signedIn.find(p => p.id === own?.id) ?? signedIn[0];
    return { paired: signedIn.length > 0, orgs, org: first?.id ?? null, body: m.body };
  }
  const profile = signedIn.find(p => p.id === (orgId ?? own?.id));
  if (!profile) return { error: "Sign in to that organization first, under Organization in the Nikxel window." };
  if (!project) return { error: "Pick a project." };
  const ok = await CloudSync.shareMeeting(project, m.id, m.title, m.date, m.body, undefined, profile.id);
  cblog(`ProjectShare: ${m.id} → ${project}: ${ok ? "sent" : "failed"}`);
  if (!ok) return { error: "Couldn't push it. Check you're still on that project, then try again." };
  // Where it went (this page shows it), and what to suggest next time.
  const name = (await CloudSync.projects(undefined, profile.id)).find(p => p.id === project)?.name ?? "";
  const sent = { project, name, at: Date.now() / 1000 };
  OrgRecord.write(sentFile, await orgKey(profile), legacy, sent);
  const picks = loadPicks(); picks.last = project; picks.titles[seriesKey(m.title)] = project;
  try { writeAtomic(picksFile.path, JSON.stringify(picks)); } catch { /* next time just won't remember */ }
  return { ok: true, sent };
}

// MARK: - Which project a meeting is from

/// What the user picked before: the last project, and one per meeting title (a weekly call goes
/// where it went last week). ~/.nikxel/project-picks.json; settable so checks can move it.
export interface Picks { last?: string; titles: Record<string, string> }
export const picksFile = { path: nikxelPath("project-picks.json") };
export function loadPicks(): Picks {
  try { const p = JSON.parse(readText(picksFile.path) ?? "{}"); return { last: p.last, titles: p.titles ?? {} }; } catch { return { titles: {} }; }
}

/// A meeting title without its dates and numbers, so "Weekly sync 12 Nov" and "Weekly sync 19 Nov" match.
export function seriesKey(title: string): string {
  return title.toLowerCase().replace(/[^a-z]+/g, " ").replace(/\b(jan|feb|mar|apr|may|jun|jul|aug|sep|oct|nov|dec)[a-z]*\b/g, " ")
    .split(" ").filter(Boolean).join(" ");
}

/// The project these minutes are most likely about, and why: where a meeting with this title went
/// before (the user's own pick wins); else the one named most in the title and minutes (the title
/// counts three times); else the last project used. null: no idea, the user picks.
/// ponytail: name matching, not a model; ask the agent if suggestions miss too often.
export function suggest(projects: { id: string; name: string }[], title: string, body: string, picks: Picks): { id: string; why: string } | null {
  const ids = new Set(projects.map(p => p.id));
  const series = picks.titles[seriesKey(title)];
  if (series && ids.has(series)) return { id: series, why: "Where this meeting went last time." };
  const norm = (x: string) => x.toLowerCase().replace(/[^\p{L}\p{N}]+/gu, " ").trim();
  const text = " " + norm([title, title, title, body].join(" ")) + " ";
  const count = (w: string) => text.split(" " + w + " ").length - 1;
  const common = new Set(["project", "projects", "app", "team", "the", "and", "for", "with", "new", "client", "meeting", "website", "dashboard"]);
  const scored = projects.map(p => {
    const name = norm(p.name), words = name.split(" ").filter(w => w.length >= 4 && !common.has(w));
    // Each distinctive word it's said, plus a bonus when a two-word-or-longer name is said whole.
    return { p, n: words.reduce((a, w) => a + count(w), 0) + (name.includes(" ") ? count(name) * 2 : 0) };
  });
  const best = Math.max(0, ...scored.map(x => x.n));
  const top = scored.filter(x => x.n === best);
  if (best > 0 && top.length === 1) return { id: top[0].p.id, why: "It’s named in these minutes." };
  if (picks.last && ids.has(picks.last)) return { id: picks.last, why: "The project you used last." };
  return null;
}
