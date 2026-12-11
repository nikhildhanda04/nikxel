import * as crypto from "crypto";
import * as fs from "fs";
import * as path from "path";
import { HOME, writeAtomic } from "../core/paths";
import { Settings } from "../core/settings";
import { cblog } from "../core/diag";
import type { WAChatPreview } from "./chromeWhatsApp";

/// Things people ask of you in WhatsApp chats. Each poll's chat list (whatsAppActivityLogger, every 2 min)
/// is diffed against the last one; latest messages from someone else go to one small AI call per batch, and
/// a concrete ask becomes a task in ~/.nikxel/chat-tasks.json (listed in the Tasks tab, ticked back here)
/// and a Google Task. A later message in that chat showing it is done (your "sent it", their "got it") ticks it.
/// Works whether or not auto-replies are on. Port of ChatTasks.swift.
/// ponytail: reads each chat's latest message as the list previews it every 2 min, so of two asks sent within
/// one poll only the last is seen; read the open thread too if that misses real tasks.

export interface ChatTask { id: string; contact: string; text: string; at: number; done: boolean }

let file = path.join(HOME, ".nikxel", "chat-tasks.json");
export function setFile(f: string): void { file = f; }   // tests

/// Chat -> latest message last seen, and whether the first list (what was already there) was taken.
const seen = new Map<string, string>();
let seeded = false;

/// A message worth reading for a task: someone else's (not your chat with yourself), and more than an "ok thanks".
export function candidate(p: WAChatPreview): { contact: string; text: string } | null {
  if (p.preview.startsWith("You: ") || p.name === Settings.userName || p.preview.trim().split(/\s+/).length < 3) return null;
  return { contact: p.name, text: p.preview };
}

/// The chats whose latest message changed since the last list. The first list only records what's there.
export function fresh(chats: WAChatPreview[]): WAChatPreview[] {
  const changed = chats.filter(c => seen.get(c.name) !== c.preview);
  for (const c of chats) seen.set(c.name, c.preview);
  if (!seeded) { seeded = true; return []; }
  return changed;
}

export function prompt(msgs: { contact: string; text: string }[], user: string, open: ChatTask[] = []): string {
  const done = open.length ? `

Open tasks ${user} already has from these chats:
${open.map((t, i) => `T${i + 1}. [${t.contact}] ${t.text}`).join("\n")}
If a message above clearly shows one of these is done (${user} says it's sent or done, or the other person ` +
    `confirms they got it), also write a line exactly like this: DONE | T<number>` : "";
  return `These are the latest WhatsApp messages in ${user}'s chats. In a group, a message reads "Sender: text". ` +
    `A message starting "You:" is ${user}'s own: never a task.
Find only real to-dos: a message that directly asks ${user} to produce or deliver something specific ` +
    `(send a file or info, fix or build something, book, pay, decide, review something by a date). When in doubt, ` +
    `leave it out: an empty answer is far better than a weak task. These are never tasks:
- "reply to them" or "answer them": every message wants a reply; only a specific thing they asked for counts
- looking at, checking out or watching something they shared (a post, video, link, photo, update)
- joining a call or meeting, call invites, missed calls, voice notes
- greetings, thanks, news, chit-chat, questions about how ${user} is, deleted messages
- in a group, anything aimed at someone else or at everyone
For each real to-do, write one line exactly like this:
<number> | <short imperative task, under 12 words>
Keep any date or name they gave inside it ("Send the deck to Priya by Friday"). Write nothing else, and no ` +
    `line at all for a message without a to-do; write NONE if there are none.

Messages:
${msgs.map((m, i) => `${i + 1}. [${m.contact}] ${m.text}`).join("\n")}${done}`;
}

/// "3 | Send the deck by Friday" lines -> (0-based index, task); anything else is ignored.
export function parse(raw: string, count: number): { index: number; task: string }[] {
  const out: { index: number; task: string }[] = [];
  for (const line of raw.split("\n")) {
    const bar = line.indexOf("|");
    if (bar < 0) continue;
    const i = Number(line.slice(0, bar).replace(/[.\s]/g, "")), task = line.slice(bar + 1).trim();
    if (Number.isInteger(i) && i >= 1 && i <= Math.max(1, count) && task && task.toUpperCase() !== "NONE" &&
        !/not a task|no task|\(deleted/i.test(task)) out.push({ index: i - 1, task: task.slice(0, 200) });
  }
  return out;
}

/// "DONE | T2" lines -> 0-based indexes into the open tasks the prompt listed.
export function parseDone(raw: string, count: number): number[] {
  const out: number[] = [];
  for (const line of raw.split("\n")) {
    const m = line.trim().match(/^DONE\s*\|\s*T(\d+)\s*$/i);
    if (m && +m[1] >= 1 && +m[1] <= Math.max(1, count)) out.push(+m[1] - 1);
  }
  return out;
}

export function load(): ChatTask[] {
  try { const v = JSON.parse(fs.readFileSync(file, "utf8")); return Array.isArray(v) ? v : []; } catch { return []; }
}

function save(tasks: ChatTask[]): void { try { writeAtomic(file, JSON.stringify(tasks)); } catch { /* kept next time */ } }

/// Adds a task unless that contact already has the same one; true when added. The newest 500 are kept.
export function add(contact: string, text: string, at = Date.now()): boolean {
  const all = load();
  if (all.some(t => t.contact === contact && t.text.toLowerCase() === text.toLowerCase())) return false;
  all.push({ id: crypto.randomUUID(), contact, text, at: at / 1000, done: false });
  save(all.slice(-500));
  return true;
}

export function setDone(id: string, done: boolean): boolean {
  const all = load(), t = all.find(x => x.id === id);
  if (!t) return false;
  t.done = done;
  save(all);
  return true;
}

/// For the Tasks tab, shaped like a meeting's action item: "chat:<id>" stands where the .md would be.
/// "make a task to send Piyush the invoice" / "add a to-do: call Sam": adds it to the Tasks tab and says so.
/// null when it isn't a request for one of Nikxel's own tasks: an ERP task ("create an ERP task", or any
/// "task" when the ERP is connected and neither Nikxel nor a to-do is named) is the ERP's.
export function localRequest(text: string, erpConnected: boolean): string | null {
  const lower = text.toLowerCase();
  if (!/\b(make|create|add|new|log|raise|set ?up|put)\b[^.?!\n]{0,40}\b(tasks?|to-?dos?)\b/.test(lower) || lower.includes("erp")) return null;
  const own = lower.includes("nikxel") || /\bto-?dos?\b/.test(lower);
  if (erpConnected && !own) return null;
  const body = taskText(text);
  if (!body) return "What should the task say? Try “add a task to send Piyush the invoice by Friday”.";
  if (!add("Nikxel · You", body)) return `That's already in your Tasks: “${body}”.`;
  try { (require("../system/dashboardWindow") as typeof import("../system/dashboardWindow")).refresh(); } catch { /* window not built yet */ }
  return `Added to your Tasks: “${body}”.`;
}

/// What the task says in "make a task to X" / "add a to-do: X" (without a trailing "in Nikxel"); null when it names none.
export function taskText(request: string): string | null {
  const lead = /^.*?\b(?:tasks?|to-?dos?)\b(?:\s+in\s+(?:the\s+)?nikxel(?:\s+only)?)?\s*(?:to|for|called|named|that|saying|[:\-–])\s*(?=\S)/i;
  if (!lead.test(request)) return null;
  let t = request.replace(lead, "");
  t = t.replace(/\s+(?:in|on)\s+(?:the\s+)?(?:nikxel|tasks?)(?:\s+(?:only|section|tab))*\s*[.!]?$/i, "");
  t = t.replace(/^[ .!"“”]+|[ .!"“”]+$/g, "");
  if (t.length < 3) return null;
  t = t.slice(0, 200);
  return t.charAt(0).toUpperCase() + t.slice(1);
}

export function dicts(): Record<string, unknown>[] {
  const two = (n: number) => String(n).padStart(2, "0");
  const stamp = (s: number) => { const d = new Date(s * 1000); return `${d.getFullYear()}-${two(d.getMonth() + 1)}-${two(d.getDate())} ${two(d.getHours())}:${two(d.getMinutes())}`; };
  return load().map(t => ({ md: "chat:" + t.id, n: 0, text: t.text, owner: "", due: "", done: t.done, mine: true,
    meeting: { id: "", title: t.contact.startsWith("Nikxel · ") ? t.contact : "WhatsApp · " + t.contact, date: stamp(t.at) } }));
}

/// Messages waiting for the next AI call: each chat's latest only.
let pending: { contact: string; text: string }[] = [];
let lastRun = 0;
/// One AI call at most this often. Every 2-min poll with a new message used to start one, and on a busy
/// WhatsApp (plus the fallback to every other installed AI tool when the first fails) that slowed the PC.
export const INTERVAL_MS = 600_000;

/// One poll's chat list: one AI call when anything new came in. `refresh` redraws the Tasks tab.
export async function scan(chats: WAChatPreview[], refresh: () => void): Promise<void> {
  // Asks from others, plus anything new (your reply too) in a chat with an open task: it may show that task is done.
  const openFrom = new Set(load().filter(t => !t.done).map(t => t.contact));
  for (const p of fresh(chats)) {
    const c = candidate(p) ?? (openFrom.has(p.name) ? { contact: p.name, text: p.preview } : null);
    if (c) { pending = pending.filter(x => x.contact !== c.contact); pending.push(c); }
  }
  if (!Settings.waChatTasks) { pending = []; return; }
  if (pending.length === 0 || Date.now() - lastRun < INTERVAL_MS) return;
  const batch = pending.slice(-30);
  pending = []; lastRun = Date.now();
  // Loaded here, not at the top: the pure parts above are tested without Electron.
  // eslint-disable-next-line @typescript-eslint/no-var-requires
  const { MOMGenerator } = require("../recording/momGenerator") as typeof import("../recording/momGenerator");
  // eslint-disable-next-line @typescript-eslint/no-var-requires
  const { GoogleSync } = require("../google/googleSync") as typeof import("../google/googleSync");
  let raw: string;
  const inBatch = new Set(batch.map(b => b.contact));
  const open = load().filter(t => !t.done && inBatch.has(t.contact)).slice(-30);
  try { raw = await new MOMGenerator().runPrompt(prompt(batch, Settings.userName, open), "chat-tasks", "haiku", 60); } catch { return; }
  let added = false;
  for (const i of parseDone(raw, open.length)) {
    if (!setDone(open[i].id, true)) continue;
    added = true;
    cblog(`ChatTasks: ticked '${open[i].text}', done per the chat with ${open[i].contact}`);
  }
  for (const { index, task } of parse(raw, batch.length)) {
    if (batch[index].text.startsWith("You: ") || !add(batch[index].contact, task)) continue;
    added = true;
    cblog(`ChatTasks: '${task}' from ${batch[index].contact}`);
    void GoogleSync.createChatTask(task, batch[index].contact).catch(() => {});
  }
  if (added) refresh();
}
