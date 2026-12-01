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
/// and a Google Task. Works whether or not auto-replies are on. Port of ChatTasks.swift.
/// ponytail: reads each chat's latest message as the list previews it every 2 min, so of two asks sent within
/// one poll only the last is seen; read the open thread too if that misses real tasks.

export interface ChatTask { id: string; contact: string; text: string; at: number; done: boolean }

let file = path.join(HOME, ".nikxel", "chat-tasks.json");
export function setFile(f: string): void { file = f; }   // tests

/// Chat -> latest message last seen, and whether the first list (what was already there) was taken.
const seen = new Map<string, string>();
let seeded = false;

/// A message worth reading for a task: someone else's, and more than an "ok thanks".
export function candidate(p: WAChatPreview): { contact: string; text: string } | null {
  if (p.preview.startsWith("You: ") || p.preview.trim().split(/\s+/).length < 3) return null;
  return { contact: p.name, text: p.preview };
}

/// The chats whose latest message changed since the last list. The first list only records what's there.
export function fresh(chats: WAChatPreview[]): WAChatPreview[] {
  const changed = chats.filter(c => seen.get(c.name) !== c.preview);
  for (const c of chats) seen.set(c.name, c.preview);
  if (!seeded) { seeded = true; return []; }
  return changed;
}

export function prompt(msgs: { contact: string; text: string }[], user: string): string {
  return `These are the latest WhatsApp messages sent to ${user}. In a group, a message reads "Sender: text".
For each message that asks ${user} to DO something concrete (a request, a deadline, something to send, ` +
    `check, book or reply about), write one line exactly like this:
<number> | <short imperative task, under 12 words>
Keep any date or name they gave inside the task ("Send the deck to Priya by Friday"). Only asks aimed at ${user}: ` +
    `in a group, a message aimed at someone else or at everyone is not ${user}'s task. Greetings, chit-chat, news, ` +
    `"how are you", call invites and "join the call" are not tasks: an empty answer is better than an invented task. ` +
    `Never write a line for a message that isn't a task. Write nothing else, or NONE if there are no tasks.

Messages:
${msgs.map((m, i) => `${i + 1}. [${m.contact}] ${m.text}`).join("\n")}`;
}

/// "3 | Send the deck by Friday" lines -> (0-based index, task); anything else is ignored.
export function parse(raw: string, count: number): { index: number; task: string }[] {
  const out: { index: number; task: string }[] = [];
  for (const line of raw.split("\n")) {
    const bar = line.indexOf("|");
    if (bar < 0) continue;
    const i = Number(line.slice(0, bar).replace(/[.\s]/g, "")), task = line.slice(bar + 1).trim();
    if (Number.isInteger(i) && i >= 1 && i <= Math.max(1, count) && task && task.toUpperCase() !== "NONE" && !/not a task/i.test(task)) out.push({ index: i - 1, task: task.slice(0, 200) });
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
export function dicts(): Record<string, unknown>[] {
  const two = (n: number) => String(n).padStart(2, "0");
  const stamp = (s: number) => { const d = new Date(s * 1000); return `${d.getFullYear()}-${two(d.getMonth() + 1)}-${two(d.getDate())} ${two(d.getHours())}:${two(d.getMinutes())}`; };
  return load().map(t => ({ md: "chat:" + t.id, n: 0, text: t.text, owner: "", due: "", done: t.done, mine: true,
    meeting: { id: "", title: "WhatsApp · " + t.contact, date: stamp(t.at) } }));
}

/// Messages waiting for the next AI call: each chat's latest only.
let pending: { contact: string; text: string }[] = [];
let lastRun = 0;
/// One AI call at most this often. Every 2-min poll with a new message used to start one, and on a busy
/// WhatsApp (plus the fallback to every other installed AI tool when the first fails) that slowed the PC.
export const INTERVAL_MS = 600_000;

/// One poll's chat list: one AI call when anything new came in. `refresh` redraws the Tasks tab.
export async function scan(chats: WAChatPreview[], refresh: () => void): Promise<void> {
  for (const c of fresh(chats).map(candidate)) if (c) { pending = pending.filter(p => p.contact !== c.contact); pending.push(c); }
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
  try { raw = await new MOMGenerator().runPrompt(prompt(batch, Settings.userName), "chat-tasks", "haiku", 60); } catch { return; }
  let added = false;
  for (const { index, task } of parse(raw, batch.length)) {
    if (!add(batch[index].contact, task)) continue;
    added = true;
    cblog(`ChatTasks: '${task}' from ${batch[index].contact}`);
    void GoogleSync.createChatTask(task, batch[index].contact).catch(() => {});
  }
  if (added) refresh();
}
