import * as fs from "fs";
import * as path from "path";
import { nikxelPath } from "../core/paths";
import { MeetSpeakers } from "../recording/meetSpeakers";
import * as NoteName from "./noteName";

/// Port of MeetingSource.swift.
///
/// Where a meeting or note came from ("Google Meet", "WhatsApp call", "Voice note", "Recorded"…), shown as a
/// tag in the Library. Kept in ~/.nikxel/meeting-sources.json by the summary's timestamp, so renaming it keeps
/// its tag. New recordings save what the detector saw. Older ones are guessed once: from the transcript, then
/// a call the transcript can't place is looked up in the calendar. Guesses are saved with a leading "~" so a
/// better guess (a new VERSION) can redo them without touching what recordings saved.

let file = nikxelPath("meeting-sources.json");
/// Bump when `guess` improves: every guess is redone.
export const VERSION = "2";
let refined: () => void = () => {};
/// Calls still unplaced are looked up again once each launch: the calendar may not have been readable before.
let retried = false;
/// For the checks: where tags are kept.
export function useFile(f: string): void { file = f; }
/// After the calendar improved some guesses: show them (main.ts: the dashboard's refresh).
export function onRefined(f: () => void): void { refined = f; }

/// The detector's words ("a WhatsApp call", "Google Meet", "a call in your browser") as a tag; null (started by
/// hand) is "Recorded".
export function label(detected: string | null | undefined): string {
  let s = (detected ?? "").trim();
  if (!s) return "Recorded";
  if (s === "a call in your browser") return "Browser call";
  if (s === "a FaceTime call") return "Phone or FaceTime call";
  s = s.replace(/^(a|an) /, "");
  return s.charAt(0).toUpperCase() + s.slice(1);
}

/// A WhatsApp "call" with nothing from the other side was you recording a voice note: it holds the mic the same way.
export function isVoiceNote(detected: string | null | undefined, callWords: number): boolean {
  return (detected ?? "").includes("WhatsApp") && callWords === 0;
}

/// Every saved tag by timestamp, guesses still marked "~". Guesses from an older VERSION are dropped
/// (a file from before versions held nothing but guesses).
export function load(): Record<string, string> {
  let all: Record<string, string> = {};
  try { all = JSON.parse(fs.readFileSync(file, "utf8")) as Record<string, string>; } catch { /* none yet */ }
  if (all._v !== VERSION) all = all._v === undefined ? {} : Object.fromEntries(Object.entries(all).filter(([, v]) => !v.startsWith("~")));
  all._v = VERSION;
  return all;
}

function save(all: Record<string, string>): void {
  try {
    const tmp = file + ".tmp";
    fs.writeFileSync(tmp, JSON.stringify(all, Object.keys(all).sort()));
    fs.renameSync(tmp, file);
  } catch { /* a tag is never worth failing over */ }
}

/// What a recording saw: final, never guessed over.
export function set(tag: string, stamp: string): void {
  const all = load(); all[stamp] = tag;
  save(all);
}

/// The tag for every meeting and note stem in `stems`; "" means no tag. Ones recorded before tags are guessed
/// from their transcript now, and a "Call" it can't place is looked up in the calendar after.
export function tags(stems: string[], dir: string): Record<string, string> {
  const all = load(), out: Record<string, string> = {}, lookup: string[] = [];
  let changed = false;
  for (const stem of stems) {
    const stamp = NoteName.stamp(stem);
    if (all[stamp] === undefined) {
      let transcript = "";
      try { transcript = fs.readFileSync(path.join(dir, `${stem}.transcript.txt`), "utf8"); } catch { /* none */ }
      const g = guess(transcript);
      all[stamp] = "~" + g; changed = true;
      if (g === "Call") lookup.push(stamp);
    } else if (all[stamp] === "~Call" && !retried) lookup.push(stamp);
    out[stem] = all[stamp].replace(/^~/, "");
  }
  retried = true;
  if (changed) save(all);
  if (lookup.length) void fromCalendar(lookup);
  return out;
}

/// The calendar event running when each call started says which app it was on (MeetSpeakers.callApp).
async function fromCalendar(stamps: string[]): Promise<void> {
  const found: Record<string, string> = {};
  for (const stamp of stamps) {
    const date = start(stamp);
    const app = date ? await MeetSpeakers.callApp(date).catch(() => null) : null;
    if (app) found[stamp] = app;
  }
  if (!Object.keys(found).length) return;
  const all = load();
  for (const [stamp, app] of Object.entries(found)) if (all[stamp] === "~Call") all[stamp] = "~" + app;
  save(all);
  refined();
}

/// "2026-11-24-170838" (or the older "…-1708") as the local time the recording started.
export function start(stamp: string): Date | null {
  const m = /^(\d{4})-(\d\d)-(\d\d)-(\d\d)(\d\d)(\d\d)?$/.exec(stamp);
  return m ? new Date(+m[1], +m[2] - 1, +m[3], +m[4], +m[5], m[6] ? +m[6] : 0) : null;
}

/// An older recording's source, from its transcript. Meet's own speaker names ("Piyush Chandak", not just
/// "Me" and "Others") or its "[Google Meet]" header are Google Meet; "Others" alone is a call on some app;
/// only you for 3 minutes or less is a voice note, longer is in person.
export function guess(transcript: string): string {
  if (!transcript) return "";
  if (/^\[Google Meet\]/m.test(transcript)) return "Google Meet";
  let named = false, others = false, mine = false, last = 0;
  for (const line of transcript.split(/\r?\n/)) {
    const m = /^\[(\d+):(\d\d)(?::(\d\d))?\] ([^:]+):/.exec(line);
    if (!m) continue;
    last = m[3] !== undefined ? +m[1] * 3600 + +m[2] * 60 + +m[3] : +m[1] * 60 + +m[2];
    const who = m[4].trim();
    if (who === "Me") mine = true; else if (who === "Others") others = true; else named = true;
  }
  if (named) return "Google Meet";
  if (others) return "Call";
  if (mine) return last <= 180 ? "Voice note" : "In person";
  return "";
}
