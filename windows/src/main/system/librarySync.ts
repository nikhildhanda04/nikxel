import * as crypto from "crypto";
import * as fs from "fs";
import * as path from "path";
import { shell } from "electron";
import { bus } from "../core/bus";
import { cblog } from "../core/diag";
import { nikxelPath, writeAtomic } from "../core/paths";
import { Sprites } from "../core/settings";
import { NotePage } from "../recording/notePage";
import * as ChatTasks from "../whatsapp/chatTasks";
import { CloudSync } from "./cloudSync";
import { DayPage } from "./dayPage";
import * as MeetingSource from "./meetingSource";
import * as NoteName from "./noteName";
import { activeProfile } from "./profiles";
import * as SummaryLibrary from "./summaryLibrary";

/// Port of LibrarySync.swift.
///
/// One Nikxel account, the same library on every device: meetings, notes, day reviews and to-dos go up to
/// /api/device/library, and what the Mac, iPhone or Android app made comes down into Documents\nikxel in this
/// PC's own format, so Library, Tasks, search and chat show it with nothing else changed.
///
/// What goes up: a meeting's or note's .md (never the transcript or audio), a day review's .md, a WhatsApp or
/// chat task's text, the custom avatar. Weekly reviews stay here. Only the current workspace's device token;
/// nothing signed out.
///
/// On this PC:
///   meetings/<stem>.md  = kind "meeting", id "windows-<stamp>", meta {mode, app, minutes}
///   notes/<stem>.md     = kind "note",    id "windows-<stamp>", meta {mode: "notes", app}
///   daily/<date>.md     = kind "day",     id "windows-day-<date>", meta {date}
///   chat-tasks.json     = kind "todo",    id "windows-todo-<uuid>", meta {done, due, owner, from}
///   ~/.nikxel/sprites.png = kind "avatar", id "avatar", body base64 (the custom sprite sheet; deleted = built-in)
/// A meeting's own action items stay in its .md (ticking one changes the meeting), as on the phones.
/// Pulled items keep their id: library-sync/ids.json maps the file they were written to back to it.

const ME = "windows";
let root = SummaryLibrary.libraryRoot();
let dir = nikxelPath("library-sync");
let avatarPath = Sprites.customPath;
/// For the checks: where the library, the sync state and the avatar live.
export function useDirs(library: string, state: string, avatar = path.join(state, "sprites.png")): void { root = library; dir = state; avatarPath = avatar; }

type Res = { status: number; data: any } | null;
/// The server call (tests swap it).
let net = async (method: string, p: string, body: unknown, bearer: string): Promise<Res> => {
  const res = await CloudSync.send(p, method === "GET" ? undefined : body, bearer, method);
  return res ? { status: res.status, data: await res.json().catch(() => null) } : null;
};
export function useNet(f: typeof net): void { net = f; }
/// After pulled items changed the library (main.ts: the dashboard's refresh).
let changed: () => void = () => {};
export function onChanged(f: () => void): void { changed = f; }

/// One thing in the library, as the server keeps it. `key` is where it lives here ("meetings/<stamp>",
/// "daily/<stem>", "todo/<task id>"); `mtime` (ms) dates a local edit.
export interface Item { id: string; kind: string; title: string; at: number; source: string; body: string; meta: Record<string, unknown>; key: string; mtime: number }
/// Per workspace: the pull cursor and, per item, the updated_at last pushed or pulled and the hash of what
/// was here then (absent: known on the server but not kept here, e.g. a phone's to-do that is a meeting's).
interface Seen { u: number; h?: string; k: string; s: string }
interface State { tok: string; since: number; items: Record<string, Seen> }
/// A pulled item's file -> its id, the device that made it and its meta.
interface Pulled { id: string; source: string; meta: string }

export const DEVICES: Record<string, string> = { ios: "iPhone", android: "Android", windows: "Windows", mac: "Mac" };

// --- when ------------------------------------------------------------------------------

let timer: NodeJS.Timeout | null = null, running: Promise<void> | null = null, again = false;

/// At launch: now, on a workspace switch or an avatar change, and every 5 minutes (main.ts also calls soon()
/// when Nikxel comes to the front).
export function start(): void {
  soon(1000);
  setInterval(() => soon(0), 300_000).unref();
  ChatTasks.onChanged(() => soon());
  bus.on("spritesChanged", () => soon());
}

/// Something in the library changed: sync in a few seconds (several changes in a row are one sync).
export function soon(delay = 3000): void {
  if (timer) return;
  timer = setTimeout(() => {
    timer = null;
    if (running) { again = true; return; }
    running = sync().catch(e => cblog(`LibrarySync: ${(e as Error).message}`)).finally(() => { running = null; if (again) { again = false; soon(0); } });
  }, delay);
}

// --- sync ------------------------------------------------------------------------------

const hex = (s: string, n: number) => crypto.createHash("sha256").update(s).digest("hex").slice(0, n);

/// Push what changed here, then pull what changed elsewhere. Failures just wait for the next run.
export async function sync(): Promise<void> {
  const p = activeProfile();
  if (!p) return;
  const file = path.join(dir, p.id + ".json");
  const tok = p.signedOut ? null : CloudSync.tokenFor(p.id);
  // Signed out: no sync, and the cursor is forgotten (the files stay).
  if (!tok) { try { fs.rmSync(file, { force: true }); } catch { /* none */ } return; }
  const tag = hex(tok, 12);
  let st: State = { tok: tag, since: 0, items: {} };
  try { const v = JSON.parse(fs.readFileSync(file, "utf8")) as State; if (v.tok === tag) st = v; } catch { /* first sync */ }
  const touched = new Set<string>();
  const save = () => { try { writeAtomic(file, JSON.stringify(st)); } catch { /* next time */ } };

  // Push: everything new or changed since it was last pushed or pulled, and what was deleted here.
  const local = localItems();
  const out: Record<string, unknown>[] = [], hashes: Record<string, string> = {};
  for (const it of local) {
    const h = hash(it);
    if (st.items[it.id]?.h === h) continue;
    hashes[it.id] = h;
    out.push(wire(it, Math.max(it.mtime, (st.items[it.id]?.u ?? 0) + 1)));
  }
  // Deleted here only when the library folder is there: a missing folder (moved, unmounted) deletes nothing.
  if (fs.existsSync(root)) {
    const ids = new Set(local.map(i => i.id)), now = Date.now();
    for (const [id, s] of Object.entries(st.items)) {
      if (s.h && !ids.has(id)) out.push({ id, kind: s.k, title: "", at: 0, source: s.s, body: "", meta: {}, deleted: true, updated_at: Math.max(now, s.u + 1) });
    }
  }
  for (const batch of batches(out)) {
    const r = await net("POST", "/api/device/library", { items: batch }, tok);
    if (!r || r.status < 200 || r.status >= 300 || !Array.isArray(r.data?.items)) return save();
    const sent = new Map(batch.map(b => [b.id as string, Number(b.updated_at)]));
    for (const x of r.data.items as any[]) {
      if (typeof x?.id !== "string") continue;
      if (Number(x.updated_at) === sent.get(x.id)) {
        if (x.deleted === true) delete st.items[x.id];
        else st.items[x.id] = { u: Number(x.updated_at), h: hashes[x.id], k: String(x.kind ?? ""), s: String(x.source ?? ME) };
      } else if (await take(x, st)) touched.add(x.id);   // the server's copy is newer: it wins
    }
  }

  // Pull: everything changed on the server since the last pull.
  for (;;) {
    const r = await net("GET", `/api/device/library?since=${Math.floor(st.since)}`, null, tok);
    if (!r || r.status < 200 || r.status >= 300 || !Array.isArray(r.data?.items)) break;
    const items = r.data.items as any[];
    for (const x of items) {
      if (typeof x?.id !== "string" || !(Number(x.updated_at) > (st.items[x.id]?.u ?? -1))) continue;
      if (await take(x, st)) touched.add(x.id);
    }
    st.since = Number(r.data.now) || st.since;
    if (items.length < 5000) break;
  }

  // What was just written here is what was pulled: remember its hash, so it isn't pushed back.
  if (touched.size) {
    for (const it of localItems()) if (touched.has(it.id) && st.items[it.id]) st.items[it.id].h = hash(it);
    cblog(`LibrarySync: ${touched.size} item(s) from other devices`);
    changed();
  }
  save();
}

/// Writes (or deletes) a server item here and records it. False when nothing here changed.
async function take(x: any, st: State): Promise<boolean> {
  const id = String(x.id), kind = String(x.kind ?? ""), source = String(x.source ?? "");
  if (x.deleted === true) { delete st.items[id]; return remove(id, kind); }
  const wrote = write(x);
  st.items[id] = { u: Number(x.updated_at), k: kind, s: source };
  return wrote;
}

/// At most 100 items and about 4 MB a call (the server takes 200 and 5 MB).
export function batches(items: Record<string, unknown>[]): Record<string, unknown>[][] {
  const out: Record<string, unknown>[][] = [];
  let cur: Record<string, unknown>[] = [], size = 0;
  for (const i of items) {
    const n = Buffer.byteLength(String(i.body ?? ""));
    if (cur.length && (cur.length >= 100 || size + n > 4_000_000)) { out.push(cur); cur = []; size = 0; }
    cur.push(i); size += n;
  }
  if (cur.length) out.push(cur);
  return out;
}

export function wire(it: Item, updated: number): Record<string, unknown> {
  return { id: it.id, kind: it.kind, title: it.title.slice(0, 300), at: Math.round(it.at), source: it.source,
    body: it.kind === "avatar" ? it.body : it.body.slice(0, 200_000), meta: it.meta, deleted: false, updated_at: Math.round(updated) };
}

/// JSON with sorted keys, so the same meta always hashes the same.
function sorted(v: unknown): string {
  if (Array.isArray(v)) return "[" + v.map(sorted).join(",") + "]";
  if (v && typeof v === "object") return "{" + Object.keys(v).sort().map(k => JSON.stringify(k) + ":" + sorted((v as any)[k])).join(",") + "}";
  return JSON.stringify(v);
}

export function hash(it: Item): string {
  return hex([it.kind, it.title, String(Math.round(it.at)), it.body].join("\u0001") + sorted(it.meta), 24);
}

// --- this PC's library as items --------------------------------------------------------

export function loadIds(): Record<string, Pulled> {
  try { return JSON.parse(fs.readFileSync(path.join(dir, "ids.json"), "utf8")) as Record<string, Pulled>; } catch { return {}; }
}
function saveIds(ids: Record<string, Pulled>): void { try { writeAtomic(path.join(dir, "ids.json"), JSON.stringify(ids)); } catch { /* next time */ } }

/// An id the server takes: [A-Za-z0-9_.:@-], up to 200.
export const safeId = (s: string) => s.replace(/[^A-Za-z0-9_.:@-]/g, "_").slice(0, 200);

const two = (n: number) => String(n).padStart(2, "0");
const dayOf = (d: Date) => `${d.getFullYear()}-${two(d.getMonth() + 1)}-${two(d.getDate())}`;
const stampOf = (d: Date) => `${dayOf(d)}-${two(d.getHours())}${two(d.getMinutes())}${two(d.getSeconds())}`;
const mtimeOf = (f: string) => { try { return fs.statSync(f).mtimeMs; } catch { return Date.now(); } };

export function localItems(): Item[] {
  const ids = loadIds();
  const meta = (key: string): Record<string, unknown> => { try { return ids[key] ? JSON.parse(ids[key].meta) : {}; } catch { return {}; } };
  const out: Item[] = [];
  for (const [folder, kind] of [["meetings", "meeting"], ["notes", "note"], ["daily", "day"]]) {
    for (const e of SummaryLibrary.scanKind(folder, path.join(root, folder))) {
      const md = e.file.replace(/\.[^.\\/]+$/, ".md");
      let body: string;
      try { body = fs.readFileSync(md, "utf8"); } catch { continue; }
      const stem = path.basename(md, ".md"), stamp = NoteName.stamp(stem);
      const key = folder + "/" + (kind === "day" ? stem : stamp), mtime = mtimeOf(md);
      const m = meta(key);
      let at: number;
      if (kind === "day") {
        const day = stem.slice(0, 10), d = /^\d{4}-\d{2}-\d{2}$/.test(day) ? new Date(+day.slice(0, 4), +day.slice(5, 7) - 1, +day.slice(8, 10)) : null;
        at = d ? d.getTime() : mtime;
        if (m.date === undefined) m.date = day;
      } else {
        at = MeetingSource.start(stamp)?.getTime() ?? mtime;
        m.mode = kind === "note" ? "notes" : "meeting";
        if (m.app === undefined && e.source && !e.source.startsWith("From ")) m.app = e.source;
        if (m.minutes === undefined) { const n = minutes(md.replace(/\.md$/, ".transcript.txt")); if (n) m.minutes = n; }
      }
      const id = ids[key]?.id ?? safeId(kind === "day" ? `${ME}-day-${stem}` : `${ME}-${stamp}`);
      out.push({ id, kind, title: e.title, at, source: ids[key]?.source ?? ME, body, meta: m, key, mtime });
    }
  }
  for (const t of ChatTasks.load()) {
    const m: Record<string, unknown> = { done: t.done, due: t.due ?? "", owner: t.owner ?? "" };
    if (t.contact) m.from = t.contact;
    out.push({ id: t.source ? t.id : safeId(`${ME}-todo-${t.id}`), kind: "todo", title: t.text, at: t.at * 1000, source: t.source ?? ME,
      body: t.text, meta: m, key: "todo/" + t.id, mtime: Date.now() });
  }
  // The custom avatar: the phones draw it, and another desktop uses it.
  try {
    const png = fs.readFileSync(avatarPath), mtime = mtimeOf(avatarPath);
    if (png.length <= 1_100_000) out.push({ id: "avatar", kind: "avatar", title: "Avatar", at: mtime, source: ME, body: png.toString("base64"), meta: {}, key: "avatar", mtime });
  } catch { /* the built-in one */ }
  return out;
}

/// How long the recording ran: the transcript's last "[m:ss]" or "[h:mm:ss]".
export function minutes(transcript: string): number | null {
  let tail: string;
  try {
    const fd = fs.openSync(transcript, "r");
    try {
      const size = fs.fstatSync(fd).size, buf = Buffer.alloc(Math.min(4096, size));
      fs.readSync(fd, buf, 0, buf.length, Math.max(0, size - 4096));
      tail = buf.toString("utf8");
    } finally { fs.closeSync(fd); }
  } catch { return null; }
  const all = [...tail.matchAll(/^\[(\d+):(\d\d)(?::(\d\d))?\]/gm)], m = all[all.length - 1];
  if (!m) return null;
  const secs = m[3] !== undefined ? +m[1] * 3600 + +m[2] * 60 + +m[3] : +m[1] * 60 + +m[2];
  return Math.max(1, Math.round(secs / 60));
}

// --- writing what other devices made ---------------------------------------------------

/// Where this PC's own id ("windows-<stamp>", "windows-day-<date>") puts it; null for any other id, which gets a
/// file of its own.
export function derived(id: string, kind: string): string | null {
  if (kind === "day") {
    const d = id.startsWith(`${ME}-day-`) ? id.slice(ME.length + 5) : "";
    return /^\d{4}-\d{2}-\d{2}$/.test(d) ? "daily/" + d : null;
  }
  const s = id.startsWith(`${ME}-`) ? id.slice(ME.length + 1) : "";
  return /^\d{4}-\d{2}-\d{2}-\d{4}(\d{2})?$/.test(s) ? (kind === "note" ? "notes/" : "meetings/") + s : null;
}

/// Where an item lives here: the file it was pulled into, or (made on this PC) where its id says.
export function keyFor(id: string, kind: string, ids: Record<string, Pulled>): string | null {
  const k = Object.keys(ids).find(x => ids[x].id === id);
  if (k) return k;
  if (kind === "todo") return id.startsWith(`${ME}-todo-`) ? "todo/" + id.slice(ME.length + 6) : "todo/" + id;
  return derived(id, kind);
}

/// "<stamp>.md" or "<name> <stamp>.transcript.txt" -> its stem, when the file is `tail`'s; null otherwise.
export function stemOf(name: string, tail: string, day: boolean): string | null {
  if (day) return name.startsWith(tail + ".") ? tail : null;
  const i = name.indexOf(tail + ".");
  return i >= 0 && (i === 0 || name[i - 1] === " ") ? name.slice(0, i) + tail : null;
}

/// The files of `key` ("meetings/<stamp>": every "<name> <stamp>.*"; "daily/<stem>": "<stem>.*").
export function files(key: string): string[] {
  const i = key.indexOf("/");
  if (i < 0) return [];
  const folder = path.join(root, key.slice(0, i)), tail = key.slice(i + 1);
  let names: string[] = [];
  try { names = fs.readdirSync(folder); } catch { /* none */ }
  return names.filter(n => stemOf(n, tail, key.startsWith("daily/")) !== null).map(n => path.join(folder, n));
}

export async function remove(id: string, kind: string): Promise<boolean> {
  if (kind === "avatar") {
    // Back to the built-in avatar.
    if (!fs.existsSync(avatarPath)) return false;
    try { fs.rmSync(avatarPath, { force: true }); } catch { return false; }
    bus.emit("spritesChanged");
    return true;
  }
  const ids = loadIds(), key = keyFor(id, kind, ids);
  if (!key) return false;
  if (kind === "todo") return ChatTasks.remove(key.slice(5));
  const gone = files(key);
  // To the Recycle Bin, like a delete in the Library, so it can be put back from there.
  for (const f of gone) await shell.trashItem(f).catch(() => { try { fs.rmSync(f, { force: true }); } catch { /* left */ } });
  if (ids[key]) { delete ids[key]; saveIds(ids); }
  return gone.length > 0;
}

/// Writes a server item into the library in this PC's format. False when it isn't kept here.
export function write(x: any): boolean {
  const id = String(x.id ?? ""), kind = String(x.kind ?? ""), source = String(x.source ?? "");
  const body = typeof x.body === "string" ? x.body : "", title = typeof x.title === "string" ? x.title : "";
  const meta: Record<string, any> = x.meta && typeof x.meta === "object" ? x.meta : {}, at = new Date(Number(x.at) || 0);
  if (!id || !kind) return false;

  if (kind === "avatar") {
    const png = Buffer.from(body, "base64");
    if (!png.length) return false;
    try { if (fs.readFileSync(avatarPath).equals(png)) return true; } catch { /* none yet */ }
    try { writeAtomic(avatarPath, png); } catch { return false; }
    bus.emit("spritesChanged");
    return true;
  }
  if (kind === "todo") {
    // A meeting's own action item is already in that meeting's notes, which come down with it.
    if (typeof meta.meeting === "string" && meta.meeting) return false;
    const own = id.startsWith(`${ME}-todo-`), nonEmpty = (v: unknown) => typeof v === "string" && v ? v : undefined;
    ChatTasks.upsert({ id: own ? id.slice(ME.length + 6) : id, contact: typeof meta.from === "string" ? meta.from : "", text: title || body,
      at: at.getTime() / 1000, done: meta.done === true, source: own ? undefined : source, due: nonEmpty(meta.due), owner: nonEmpty(meta.owner) });
    return true;
  }
  if (!["meeting", "note", "day"].includes(kind)) return false;
  const folder = kind === "day" ? "daily" : kind === "note" ? "notes" : "meetings";
  const dirPath = path.join(root, folder);
  fs.mkdirSync(dirPath, { recursive: true });
  const device = DEVICES[source] ?? source;
  const ids = loadIds();

  let key = keyFor(id, kind, ids);
  if (!key) {
    if (kind === "day") {
      // Never this PC's own "<date>": its day review would write over it. "<date> iPhone" instead.
      const day = typeof meta.date === "string" && /^\d{4}-\d{2}-\d{2}$/.test(meta.date) ? meta.date : dayOf(at);
      key = `daily/${day} ${device}`;
    } else {
      // A stamp no other meeting or note here has, from when it happened.
      let t = at.getTime(), stamp = stampOf(new Date(t));
      while (files("meetings/" + stamp).length || files("notes/" + stamp).length || ids["meetings/" + stamp] || ids["notes/" + stamp]) { t += 1000; stamp = stampOf(new Date(t)); }
      key = `${folder}/${stamp}`;
    }
  }
  if (derived(id, kind) !== key || ids[key]) { ids[key] = { id, source, meta: sorted(meta) }; saveIds(ids); }
  const tail = key.slice(key.indexOf("/") + 1);

  // The stem: "<title> <stamp>" for a titled meeting (as a rename here names it), the stamp alone otherwise.
  let stem = tail;
  if (kind !== "day") {
    // No "." in a stem (the Library reads "x.client.html" as part of x): a look-alike dot instead.
    const dots = (s: string) => s.replace(/\./g, "․");
    const name = dots(NoteName.clean(title)), heading = dots(NoteName.clean(SummaryLibrary.parse(body.slice(0, 4096)).heading));
    if (name && name !== heading && /[\p{L}\p{N}]/u.test(name)) stem = `${name} ${tail}`;
    // Renamed elsewhere: every file of it moves to the new name.
    for (const f of files(key)) {
      const old = stemOf(path.basename(f), tail, false);
      if (old && old !== stem) try { fs.renameSync(f, path.join(dirPath, stem + path.basename(f).slice(old.length))); } catch { /* kept */ }
    }
  }
  try {
    writeAtomic(path.join(dirPath, stem + ".md"), body);
    writeAtomic(path.join(dirPath, stem + ".html"), kind === "day" ? DayPage.html(body, null, false, true) : NotePage.html(body));
  } catch { return false; }
  // The Library's tag says where it came from.
  if (kind !== "day") {
    const app = typeof meta.app === "string" && meta.app ? meta.app : null;
    MeetingSource.set(source === ME ? app ?? "Recorded" : `From ${device}${app ? " · " + app : ""}`, tail);
  }
  return true;
}
