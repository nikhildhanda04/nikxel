import * as fs from "fs";
import * as path from "path";
import { nikxelPath } from "../core/paths";
import * as NoteName from "./noteName";

/// Port of MeetingSource.swift.
///
/// Where a meeting or note came from ("Google Meet", "WhatsApp call", "Voice note", "Recorded"…), shown as a
/// tag in the Library. Kept in ~/.nikxel/meeting-sources.json by the summary's timestamp, so renaming it keeps
/// its tag. New recordings save what the detector saw; older ones are worked out once from their transcript.

let file = nikxelPath("meeting-sources.json");
/// For the checks.
export function useFile(f: string): void { file = f; }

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

export function load(): Record<string, string> {
  try { return JSON.parse(fs.readFileSync(file, "utf8")) as Record<string, string>; } catch { return {}; }
}

function save(all: Record<string, string>): void {
  try {
    const tmp = file + ".tmp";
    fs.writeFileSync(tmp, JSON.stringify(all, Object.keys(all).sort()));
    fs.renameSync(tmp, file);
  } catch { /* a tag is never worth failing over */ }
}

export function set(tag: string, stamp: string): void {
  const all = load(); all[stamp] = tag;
  save(all);
}

/// The tag for every meeting and note stem in `stems`, working out and saving the ones recorded before tags
/// existed. "" means no tag (nothing to tell from).
export function tags(stems: string[], dir: string): Record<string, string> {
  const all = load(), out: Record<string, string> = {};
  let changed = false;
  for (const stem of stems) {
    const stamp = NoteName.stamp(stem);
    if (all[stamp] === undefined) {
      let transcript = "";
      try { transcript = fs.readFileSync(path.join(dir, `${stem}.transcript.txt`), "utf8"); } catch { /* none */ }
      all[stamp] = guess(transcript);
      changed = true;
    }
    out[stem] = all[stamp];
  }
  if (changed) save(all);
  return out;
}

/// An older recording's source, from its transcript: a "[Google Meet]" header is Meet; anyone besides "Me"
/// talking is a call; only you for 3 minutes or less is a voice note, longer is in person.
export function guess(transcript: string): string {
  if (!transcript) return "";
  if (/^\[Google Meet\]/m.test(transcript)) return "Google Meet";
  let others = false, mine = false, last = 0;
  for (const line of transcript.split(/\r?\n/)) {
    const m = /^\[(\d+):(\d\d)(?::(\d\d))?\] ([^:]+):/.exec(line);
    if (!m) continue;
    last = m[3] !== undefined ? +m[1] * 3600 + +m[2] * 60 + +m[3] : +m[1] * 60 + +m[2];
    if (m[4].trim() === "Me") mine = true; else others = true;
  }
  if (others) return "Call";
  if (mine) return last <= 180 ? "Voice note" : "In person";
  return "";
}
