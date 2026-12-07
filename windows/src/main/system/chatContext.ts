import * as fs from "fs";
import * as path from "path";
import * as NoteName from "./noteName";
import { documentsRoot, HOME } from "../core/paths";
import { selfDir, documentsDir as selfDocumentsDir } from "./selfKnowledge";

/// Builds the text the avatar chat answers from: the last 14 days of daily summaries, meeting minutes and notes
/// under ~/Documents/nikxel, plus the dashboard project feed. Electron-free. Port of ChatContext.swift.

/// Characters of context sent to the agent (measured in Task 2: see report).
export const CAP = 250_000;

export interface Block { kind: string; date: string; name: string; text: string }

const ymd = (d: Date) => `${d.getFullYear()}-${String(d.getMonth() + 1).padStart(2, "0")}-${String(d.getDate()).padStart(2, "0")}`;
const daysAgo = (d: Date, n: number) => new Date(d.getFullYear(), d.getMonth(), d.getDate() - n);

/// Daily summaries, meeting minutes and notes dated within `days` days up to today, newest first
/// (daily, meeting, note within a day). Files whose first 10 characters aren't a date, or that don't end .md, are skipped.
export function localBlocks(root: string, today: Date, days = 14): Block[] {
  const end = ymd(today), start = ymd(daysAgo(today, days - 1));
  const out: Block[] = [];
  const dirs: [string, string][] = [["daily", "daily"], ["meeting", "meetings"], ["note", "notes"]];
  for (const [kind, sub] of dirs) {
    let files: string[] = [];
    try { files = fs.readdirSync(path.join(root, sub)); } catch { continue; }
    for (const f of files) {
      const date = NoteName.stamp(f.slice(0, -3)).slice(0, 10);  // "<name> <stamp>" once named
      if (!f.endsWith(".md") || !/^\d{4}-\d{2}-\d{2}$/.test(date) || date < start || date > end) continue;
      try { out.push({ kind, date, name: f.slice(0, -3), text: fs.readFileSync(path.join(root, sub, f), "utf8").trim() }); } catch { /* unreadable */ }
    }
  }
  const order: Record<string, number> = { daily: 0, meeting: 1, note: 2, project: 3 };
  return out.sort((a, b) => a.date !== b.date ? (a.date < b.date ? 1 : -1) : order[a.kind] - order[b.kind] || (a.name < b.name ? 1 : -1));
}

const hm = (m: number) => m >= 60 ? `${Math.floor(m / 60)}h` + (m % 60 ? ` ${m % 60}m` : "") : `${m}m`;
/// " · 2h coding, 5h at the computer, 3 meetings, 40 messages", or "" with no stats.
function measured(s: Record<string, number> | null | undefined): string {
  const x = s ?? {};
  const parts = [...([["coding", "coding"], ["computer", "at the computer"]] as const).filter(([k]) => typeof x[k] === "number").map(([k, l]) => `${hm(x[k])} ${l}`),
    ...["meetings", "messages"].filter(k => typeof x[k] === "number").map(k => `${x[k]} ${k}`)];
  return parts.length ? " · " + parts.join(", ") : "";
}

/// The team section of the chat's context, from CloudSync.teams: per organization, everyone with their role and
/// projects, what they sent each day and the measured time. Whoever sent nothing in the window says so, so the chat
/// reports them instead of guessing. Port of ChatContext.teamBlock.
export function teamBlock(teams: any[]): string {
  return (teams ?? []).map(t => {
    const lines = [`### team: ${t?.org ?? ""} (everyone in this organization, with the days they sent from Nikxel, last ${t?.days ?? 14} days. ` +
      "A day reaches you only when its owner sends it: no days means no data, not no work. Productivity: use the measured time and what they did; never guess)"];
    for (const p of t?.people ?? []) {
      const email = p.email ?? "", name = p.name || email, projects: string[] = p.projects ?? [], days: any[] = p.days ?? [];
      const head = `**${name}** (${email}, ${p.role ?? "member"}) · projects: ${projects.length ? projects.join(", ") : "none"}`;
      if (!days.length) { lines.push(head + " · sent no day in this window" + (p.last_sent ? ` (last sent ${p.last_sent})` : " (never sent one)")); continue; }
      const total: Record<string, number> = {};
      for (const d of days) for (const [k, v] of Object.entries(d.stats ?? {})) total[k] = (total[k] ?? 0) + (v as number);
      lines.push(head + ` · sent ${days.length} day${days.length === 1 ? "" : "s"}` + measured(total));
      for (const d of days) {
        lines.push(`- ${d.date ?? ""}` + measured(d.stats) + (d.headline ? ": " + d.headline : ""));
        for (const i of d.items ?? []) lines.push("  - " + (i.project ? `[${i.project}] ` : "") + (i.what ?? "") + (i.minutes > 0 ? ` (${hm(i.minutes)})` : ""));
      }
    }
    return lines.join("\n");
  }).join("\n\n");
}

/// One block per project per day from the device project feed.
export function projectBlocks(feed: any[]): Block[] {
  const out: Block[] = [];
  for (const p of feed ?? []) {
    if (typeof p?.name !== "string") continue;
    for (const d of p.days ?? []) {
      if (typeof d?.date !== "string") continue;
      const lines: string[] = [];
      for (const m of d.meetings ?? []) lines.push(`Meeting: ${m.title ?? ""}${m.name ? ` (${m.name})` : ""}\n${m.body ?? ""}`);
      for (const i of d.items ?? []) lines.push(`- ${i.what ?? ""}${i.name ? ` (${i.name})` : ""}`);
      if (lines.length) out.push({ kind: "project", date: d.date, name: p.name, text: lines.join("\n") });
    }
  }
  return out;
}

/// Why WhatsApp couldn't be read live, in words the chat passes on, with the fix. `connected`: WhatsApp was set up
/// here; `running`: Nikxel's WhatsApp window answers; `loggedIn`: it shows the chat list. Mirrors ChatContext.swift.
export function waUnreadable(connected: boolean, running: boolean, loggedIn: boolean): string {
  if (!connected) return "WhatsApp isn't connected to Nikxel. Connect it in the Nikxel window under WhatsApp → Connect, by scanning a QR code with your phone.";
  if (!running) return "Nikxel's WhatsApp window isn't running, so your chats can't be read right now. It starts about a minute after Nikxel opens; if it doesn't, open it under WhatsApp → WhatsApp window → Open in the Nikxel window, or quit and reopen Nikxel.";
  if (!loggedIn) return "WhatsApp has signed this computer out (it does that after a while, or when the device is removed from Linked devices on the phone). Reconnect in the Nikxel window under WhatsApp → Connect and scan the QR code.";
  return "WhatsApp is open and signed in, but no chats could be read just now. Try again in a minute; if it keeps happening, send the log from Settings → Logs.";
}

/// WhatsApp for the chat when it can't be read live: `why` first, then each chat's latest message from the day logs
/// (WhatsAppActivityLogger "chats" entries: name, t, preview), newest first.
export function waLogBlock(entries: any[], why: string, limit = 25): string {
  const latest = new Map<string, { t: number; preview: string }>();
  for (const e of entries) {
    if (typeof e?.name !== "string" || typeof e?.preview !== "string") continue;
    const t = typeof e.t === "number" ? e.t : 0;
    if (t >= (latest.get(e.name)?.t ?? -1)) latest.set(e.name, { t, preview: e.preview });
  }
  const when = (t: number) => new Date(t * 1000).toLocaleString("en-GB", { day: "numeric", month: "short", hour: "2-digit", minute: "2-digit" });
  const lines = [...latest].sort((a, b) => b[1].t - a[1].t).slice(0, limit)
    .map(([name, v]) => `- ${name} (${when(v.t)}): ${v.preview.slice(0, 300)}`);
  return `### whatsapp\nWhatsApp can't be read live right now. Why: ${why} When asked about WhatsApp, tell the user this reason and fix in plain words first.\n`
    + (lines.length ? "From Nikxel's WhatsApp log instead, each chat's latest message, newest first:\n" + lines.join("\n")
      : "Nothing from WhatsApp was logged today or yesterday either.");
}

/// Blocks newest first as "### kind · date · name" sections, at most `cap` characters. Over the cap,
/// daily summaries older than 2 days go first, then the oldest of anything; a lone block is cut to fit.
export function build(blocks: Block[], cap: number): string {
  const bs = [...blocks].sort((a, b) => a.date < b.date ? 1 : a.date > b.date ? -1 : 0); // stable
  const render = (b: Block) => `### ${b.kind} · ${b.date} · ${b.name}\n${b.text}`;
  const joined = () => bs.map(render).join("\n\n");
  const cutoff = ymd(daysAgo(new Date(), 2));
  // Each block's length once and a running total (plus "\n\n" between blocks): joining per drop was quadratic.
  const lens = bs.map(b => [...render(b)].length);
  let total = lens.reduce((a, n) => a + n, 0) + 2 * Math.max(bs.length - 1, 0);
  while (total > cap && bs.length > 1) {
    let i = bs.length - 1;
    for (let j = bs.length - 1; j >= 0; j--) if (bs[j].kind === "daily" && bs[j].date < cutoff) { i = j; break; }
    total -= lens[i] + 2;
    bs.splice(i, 1); lens.splice(i, 1);
  }
  return [...joined()].slice(0, cap).join("");
}

/// How the chat finds out about Nikxel itself and the user's files: it looks them up (selfKnowledge.ts)
/// rather than reading a fixed guide. Port of ChatContext.selfOrientation.
export function selfOrientation(selfDir: string, documentsDir: string): string {
  return `For any question about Nikxel itself (where something is, how to do something, whether it can do something), ` +
    `look it up in your description of yourself in ${selfDir} before answering: start with README.md. ` +
    `When the notes below don't answer a question (an older meeting, day or note, or where a file is), search ${documentsDir} ` +
    `and name the actual file and where to open it in the Nikxel window. If the notes already answer it, don't look. ` +
    `Point to the place in the Nikxel window first, and give a folder only as a second way or if they ask for files. ` +
    `You can also read any file and run read-only commands on this computer (git log, show, diff and status, ls, cat, ` +
    `head, tail, wc, ps, tasklist, date). Use that for anything about the user's own work, like their projects, repos, ` +
    `commits, files or what's running: find it and run it rather than asking them to paste output. If a lookup or ` +
    `command is blocked, say what you tried.`;
}

/// "open my latest meeting summary", "show me the Sarvam minutes": which of `entries` (newest first, as
/// summaryLibrary.scan gives them) to open, or null when the question isn't asking to open a summary.
/// Port of ChatContext.openTarget.
export function openTarget(question: string, entries: { kind: string; title: string }[]): number | null {
  const q = question.toLowerCase(), has = (re: RegExp) => re.test(q);
  if (!has(/\b(open|show me|pull up|bring up)\b/) || !has(/summar|minutes|\bmom\b|\bnotes?\b|meeting|\bcall\b|recap/)) return null;
  const kind = has(/meeting|minutes|\bmom\b|\bcall\b/) ? "meetings" : has(/\bweek/) ? "weekly"
    : has(/\b(day|daily)\b/) ? "daily" : has(/\bnotes?\b/) ? "notes" : null;
  const pool = entries.map((_, i) => i).filter(i => kind === null || entries[i].kind === kind);
  if (has(/\b(latest|last|most recent|newest|recent|just now)\b/)) return pool[0] ?? null;
  const generic = new Set(["open", "show", "pull", "bring", "summary", "summaries", "meeting", "meetings", "minutes", "notes",
    "note", "recap", "please", "call", "daily", "weekly", "today", "from", "with", "about", "that", "this", "file"]);
  const words = q.split(/[^\p{L}\p{N}]+/u).filter(w => w.length >= 4 && !generic.has(w));
  if (!words.length) return pool[0] ?? null;
  return pool.find(i => words.some(w => entries[i].title.toLowerCase().includes(w))) ?? null;
}

/// `selfInline` is Nikxel's description of itself for AI tools that can't look files up ("" when it can).
export function prompt(context: string, history: { q: string; a: string }[], question: string, today: Date, selfInline = ""): string {
  let p = `You are the user's desk avatar. Today is ${ymd(today)}. Answer from the notes below, and from what you look up as described next. ` +
    `If you can't find the answer, say so plainly; never guess. Reply in a few short lines or bullets, ` +
    `and name the meeting, person or date you got it from.\n\n` +
    (selfInline ? `For any question about Nikxel itself, answer from NIKXEL'S DESCRIPTION OF ITSELF below. Point to the place in the Nikxel window first; ` +
      `if it isn't described, say you're not sure and suggest What's new.`
      : selfOrientation(selfDir(), selfDocumentsDir())) + `\n` +
    (selfInline ? `\nNIKXEL'S DESCRIPTION OF ITSELF:\n${selfInline}\n` : "") +
    `\nNOTES:\n${context}\n`;
  for (const h of history) p += `\nUser: ${h.q}\nYou: ${h.a}\n`;
  return p + `\nUser: ${question}`;
}

/// A press-and-release on the avatar: under 4 px of travel with no second click opens (or closes) the chat.
/// 4 px or more was a drag; a second click is the recording double-click.
export function clickDecision(moved: number, secondClick: boolean): "chat" | "none" {
  return moved < 4 && !secondClick ? "chat" : "none";
}

/// What the chat says when the AI tool fails, instead of its raw stderr. The raw text goes to debug.log.
export function failureText(raw: string): string {
  const s = raw.toLowerCase();
  const offline = ["connection failed", "error sending request", "could not resolve", "enotfound", "econnrefused",
    "econnreset", "etimedout", "getaddrinfo", "network", "offline", "failed to connect", "unable to connect"];
  if (offline.some(w => s.includes(w))) return "I can't reach the AI right now. It looks like the internet is down. Try again once you're back online.";
  if (s.includes("did not finish within")) return "The AI took too long to answer. Try again in a moment.";
  return "Something went wrong getting an answer. Try again; if it keeps happening, send the log from Settings → Logs.";
}
