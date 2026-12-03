import * as fs from "fs";
import * as path from "path";
import { nikxelPath, writeAtomic } from "../core/paths";

/// The chat, kept per day in ~/.nikxel/chats/<yyyy-MM-dd>.json: the user's messages, the replies, and what
/// automations posted with the tasks they suggest. One thread per day. Mirrors src/ChatLog.swift.
let dir = nikxelPath("chats");
export function setDir(d: string): void { dir = d; }   // checks

export interface Message { who: "me" | "bot"; text: string; t?: number; from?: string; tasks?: { text: string; state: string }[]; docs?: { name: string; path: string }[]; error?: boolean }

export function day(d = new Date()): string {
  const p = (n: number) => String(n).padStart(2, "0");
  return `${d.getFullYear()}-${p(d.getMonth() + 1)}-${p(d.getDate())}`;
}

export function load(d: string): any[] {   // eslint-disable-line @typescript-eslint/no-explicit-any
  try { const a = JSON.parse(fs.readFileSync(path.join(dir, d + ".json"), "utf8")); return Array.isArray(a) ? a : []; } catch { return []; }
}

function save(d: string, msgs: unknown[]): void {
  fs.mkdirSync(dir, { recursive: true });
  writeAtomic(path.join(dir, d + ".json"), JSON.stringify(msgs));
}

/// Adds a message to its day's thread. `from`: the automation that posted it; `tasks`: what it suggests adding
/// to Tasks; `docs`: paths of documents the reply made (chatFiles), drawn as cards; `error`: a failed answer,
/// shown but never the chat's memory.
export function append(m: { who: "me" | "bot"; text: string; from?: string; tasks?: string[]; docs?: string[]; error?: boolean }, at = new Date()): void {
  const msg: Message = { who: m.who, text: m.text, t: at.getTime() / 1000 };
  if (m.from) msg.from = m.from;
  if (m.docs?.length) msg.docs = m.docs.map(p => ({ name: path.basename(p, ".md"), path: p }));
  if (m.tasks?.length) msg.tasks = m.tasks.map(text => ({ text, state: "ask" }));
  if (m.error) msg.error = true;
  const d = day(at);
  save(d, [...load(d), msg]);
}

/// When the user last looked at the chat (seconds since 1970; 0 never), for the sidebar's unread badge.
export function seen(): number {
  try { return Number(fs.readFileSync(path.join(dir, "seen"), "utf8")) || 0; } catch { return 0; }
}
export function markSeen(): void {
  fs.mkdirSync(dir, { recursive: true });
  writeAtomic(path.join(dir, "seen"), String(Date.now() / 1000));
}
/// What Nikxel posted on its own (an automation's result) after `seen`: the badge's number.
export function unread(msgs: any[], since: number): number {   // eslint-disable-line @typescript-eslint/no-explicit-any
  return msgs.filter(m => m.from && Number(m.t ?? 0) > since).length;
}

/// Days with a chat, newest first.
export function days(): string[] {
  try { return fs.readdirSync(dir).filter(f => f.endsWith(".json")).map(f => f.slice(0, -5)).sort().reverse(); } catch { return []; }
}

/// Yes or No on a task message `m` suggested. Yes gives the task and the automation it came from;
/// null for No, or when it was already answered.
export function answer(d: string, m: number, i: number, add: boolean): { text: string; from: string } | null {
  const msgs = load(d), task = msgs[m]?.tasks?.[i];
  if (!task || task.state !== "ask") return null;
  task.state = add ? "added" : "no";
  save(d, msgs);
  return add ? { text: String(task.text ?? ""), from: String(msgs[m].from ?? "Nikxel") } : null;
}

/// The day's thread as the chat's memory: each question with the reply after it. An automation's post is a turn
/// of its own, so "draft a reply to the second one" can point at it. Failed answers are left out.
export function history(msgs: any[]): { q: string; a: string }[] {   // eslint-disable-line @typescript-eslint/no-explicit-any
  const out: { q: string; a: string }[] = [];
  let q = "";
  for (const m of msgs) {
    if (m.error) continue;
    const text = String(m.text ?? "");
    if (m.who === "me") q = text;
    else if (m.from) out.push({ q: `(Your automation “${m.from}” ran.)`, a: text });
    else { out.push({ q, a: text + docsNote((m.docs ?? []).map((d: { path: string }) => d.path)) }); q = ""; }
  }
  return out;
}

/// Where a reply's documents were saved, for the chat's memory: a revision reads the file back.
export function docsNote(paths: string[]): string {
  return paths.length ? "\n(Saved as " + paths.join(", ") + ".)" : "";
}

/// An automation's reply split into what it says and the tasks it suggests ("TASK: …" lines), at most 5.
export function splitTasks(reply: string): { text: string; tasks: string[] } {
  const keep: string[] = [], tasks: string[] = [];
  for (const line of reply.split("\n")) {
    let t = line.trim();
    if (t.startsWith("- ") || t.startsWith("* ")) t = t.slice(2);
    if (!t.toUpperCase().startsWith("TASK:")) { keep.push(line); continue; }
    const task = t.slice(5).trim();
    if (task && tasks.length < 5) tasks.push(task);
  }
  return { text: keep.join("\n").trim(), tasks };
}
