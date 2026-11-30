import * as fs from "fs";
import * as path from "path";
import * as NoteName from "./noteName";
import { Worker } from "worker_threads";
import { HOME, isWin, documentsDir, dayStamp, ensureDir, readText, nikxelPath, writeAtomic } from "../core/paths";
import { isNone } from "../recording/markdown";
import { ui } from "../core/ui";
import { Settings } from "../core/settings";
import { run, which } from "../core/proc";
import { diag, cblog } from "../core/diag";
import { bus } from "../core/bus";
import type { MOMGenerator } from "../recording/momGenerator";
import { WhatsAppActivityLogger } from "../whatsapp/whatsAppActivityLogger";
import { TwinDistiller } from "./twinDistiller";
import * as Learning from "./learning";
import type * as Suggestions from "./suggestions";
import { TwinProfile } from "./twinProfile";
import * as ErpCrawl from "./erpCrawl";
import * as ERP from "./erp";
import { DayPage } from "./dayPage";
import { CloudSync } from "./cloudSync";
import { GoogleSync } from "../google/googleSync";
import { desktopRequest } from "./desktopHelper";
import * as Slack from "./slack";

/// The handful of numbers worth putting in a bubble. Separate from the
/// narrative summary, which is prose and takes an agent run to produce.
export interface DayStats {
  codingSeconds: number;
  /// All sampled foreground time, coding or not.
  activeSeconds: number;
  meetings: number;
  messages: number;
}

export function emptyStats(s: Partial<DayStats> = {}): DayStats {
  return { codingSeconds: 0, activeSeconds: 0, meetings: 0, messages: 0, ...s };
}

const SAMPLE_INTERVAL = 15;
// Cap each sample's attributed duration so a sleep-through-the-night gap
// doesn't get charged to whatever app was foreground when the lid closed.
const DURATION_CAP = 5 * 60;
/// Sunday (0), 9am: the week in review. The open tasks: the first launch,
/// wake or unlock of the day from 5am on.
const WEEK_DAY = 0, WEEK_HOUR = 9, MORNING_HOUR = 5;
/// `aggregateGit` shells out to git once per repo under the projects root,
/// and a busy chat can ask for this several times a minute. Ten minutes is
/// still "what are you working on right now".
const LIVE_CACHE_TTL = 600_000;
/// Past this, the slow half of the live context (git, agent prompts) is too
/// old to call "right now" and is left out until the refresh lands.
const LIVE_STALE_LIMIT = 30 * 60_000;

const hhmm = (d: Date) => `${String(d.getHours()).padStart(2, "0")}:${String(d.getMinutes()).padStart(2, "0")}`;

/// Where the per-day sample logs live: the Mac's
/// ~/Library/Application Support/Nikxel/days, i.e. %APPDATA%\Nikxel\days.
function logDirectory(): string {
  if (isWin) return path.join(process.env.APPDATA ?? path.join(HOME, "AppData", "Roaming"), "Nikxel", "days");
  return path.join(HOME, "Library", "Application Support", "Nikxel", "days");
}

/// Runs `n` async jobs at most `limit` at a time. Swift used
/// concurrentPerform; spawning git for 30 repos x 5 calls at once is a
/// process storm on Windows, where each spawn is far dearer.
async function mapLimit<T, R>(items: T[], limit: number, fn: (t: T, i: number) => Promise<R>): Promise<R[]> {
  const out = new Array<R>(items.length);
  let next = 0;
  const worker = async () => {
    while (next < items.length) {
      const i = next++;
      out[i] = await fn(items[i], i);
    }
  };
  await Promise.all(Array.from({ length: Math.min(limit, items.length) }, worker));
  return out;
}

const truncate = (s: string, n: number) => {
  const chars = Array.from(s);
  return chars.length > n ? chars.slice(0, n).join("") + "…" : s;
};
const prefix = (s: string, n: number) => Array.from(s).slice(0, n).join("");

export class DayLogger {
  /// The one instance, so LLMResponder can ask what today looks like without
  /// main.ts threading a reference through MOMGenerator into the chatbot.
  static current: DayLogger | null = null;

  private readonly logDir: string;
  private readonly summaryDir: string;
  private readonly meetingsDir: string;
  private sampleTimer: NodeJS.Timeout | null = null;
  private summaryTimer: NodeJS.Timeout | null = null;
  private lastSample: { app: string; title: string } | null = null;
  private sampling = false;
  /// Days whose summary is being written right now, so the 10pm timer and a
  /// wake-time backfill can't both start one.
  private generating = new Set<string>();
  private weekTimer: NodeJS.Timeout | null = null;
  private morningTimer: NodeJS.Timeout | null = null;
  private weekRunning = false;
  private readonly onWake = () => { this.scheduleSummary(); this.scheduleWeek(); this.scheduleMorning(); this.backfillIfMissed(); };

  /// Fired right after an end-of-day summary is written, with the one-line
  /// digest for the avatar bubble and the file it came from.
  onSummaryReady: ((line: string, filePath: string) => void) | null = null;
  /// The same for the Sunday-morning week in review.
  onWeekReady: ((line: string, filePath: string) => void) | null = null;
  /// Each morning: the tasks the latest summary still has open, and its page.
  onMorningTasks: ((tasks: string[], page: string) => void) | null = null;

  constructor(private readonly momGenerator: MOMGenerator) {
    this.logDir = ensureDir(logDirectory());
    this.summaryDir = DayLogger.summaryDirectory;
    this.meetingsDir = documentsDir("meetings");
    DayLogger.current = this;
  }

  start(): void {
    this.sample();
    this.sampleTimer = setInterval(() => this.sample(), SAMPLE_INTERVAL * 1000);
    this.scheduleSummary();
    this.scheduleWeek();
    this.scheduleMorning();
    this.backfillIfMissed();
    this.upgradeDailyPages();
    // Wakes are when a missed 10pm is noticed, and when a timer that slept
    // through its fire time needs re-aiming.
    bus.on("wake", this.onWake);
    // Warm the slow half of the live context, so the bot's first reply of
    // the day already knows what's in hand -- only when there is a bot to
    // reply: it's a repo walk and dozens of git runs.
    setTimeout(() => {
      if (Settings.whatsappConnected && Settings.botEnabled && Settings.waWorkContext) this.refreshLiveSlow();
    }, 20_000);
  }

  stop(): void {
    if (this.sampleTimer) clearInterval(this.sampleTimer);
    for (const t of [this.summaryTimer, this.weekTimer, this.morningTimer]) if (t) clearTimeout(t);
    this.sampleTimer = null; this.summaryTimer = null; this.weekTimer = null; this.morningTimer = null;
    bus.off("wake", this.onWake);
  }

  generateSummaryNow(): void {
    this.generateSummary(new Date());
  }

  // MARK: - Digest

  /// Frontmost-app names that count as coding. Matched as lowercase
  /// substrings, so "Visual Studio Code", "Code - Insiders" and "VSCodium"
  /// all land on "code". The second half are the Windows names: the
  /// executable's file description ("Windows PowerShell", "IntelliJ IDEA")
  /// or, when it has none, the exe name ("idea64", "WindowsTerminal").
  static readonly codingAppHints = [
    "code", "xcode", "vscodium", "cursor", "zed", "windsurf", "fleet",
    "terminal", "iterm", "ghostty", "warp", "alacritty", "kitty", "hyper", "wezterm",
    "sublime", "nova", "textmate", "neovim", "emacs",
    "android studio", "intellij", "pycharm", "webstorm", "goland", "phpstorm",
    "rubymine", "clion", "rider", "datagrip",
    "antigravity", "kiro",
    // Windows
    "powershell", "pwsh", "command prompt", "windows command processor", "console window host",
    "visual studio", "devenv", "idea64", "notepad++", "mintty", "git bash", "wsl", "ubuntu",
  ];

  static isCodingApp(name: string): boolean {
    const n = name.toLowerCase();
    return DayLogger.codingAppHints.some(h => n.includes(h));
  }

  /// Formats stats into the bubble's single line. null when the day is empty
  /// enough that a bubble would say nothing -- better no bubble than
  /// "0 meetings". Pure; see checks/dayDigest.test.ts.
  static digestLine(s: DayStats): string | null {
    const parts: string[] = [];
    const codingMins = Math.round(s.codingSeconds / 60);
    if (codingMins >= 1) parts.push(`${DayLogger.humanDuration(codingMins)} coding`);
    if (s.meetings > 0) parts.push(`${s.meetings} meeting${s.meetings === 1 ? "" : "s"}`);
    if (s.messages > 0) parts.push(`${s.messages} message${s.messages === 1 ? "" : "s"}`);
    if (parts.length) return parts.join(" · ");

    // Nothing headline-worthy, but the PC was clearly in use -- say that
    // rather than showing an empty bubble. Under half an hour, say nothing.
    const activeMins = Math.floor(s.activeSeconds / 60);
    if (activeMins >= 30) return `${DayLogger.humanDuration(activeMins)} at the PC`;
    return null;
  }

  /// 200 -> "3h 20m", 45 -> "45m", 120 -> "2h".
  /// New messages seen in the chat log. It holds a preview snapshot of every
  /// chat on each poll, so counting lines counted snapshots (thousands a day).
  /// A chat's first sighting is what was already there; after that each
  /// preview it hadn't shown before is one new message. Seen-before, not just
  /// changed: previews flip between "typing…" and back all day.
  static countMessages(entries: { name?: unknown; preview?: unknown }[]): number {
    const seen = new Map<unknown, Set<unknown>>();
    let n = 0;
    for (const e of entries) {
      const s = seen.get(e.name);
      if (!s) { seen.set(e.name, new Set([e.preview])); continue; }
      if (!s.has(e.preview)) { s.add(e.preview); n += 1; }
    }
    return n;
  }

  static humanDuration(minutes: number): string {
    const h = Math.floor(minutes / 60), m = minutes % 60;
    if (h === 0) return `${m}m`;
    if (m === 0) return `${h}h`;
    return `${h}h ${m}m`;
  }

  private readSamples(date: Date): { t: number; app: string; title: string }[] {
    const content = readText(this.logFile(date));
    if (!content) return [];
    const samples: { t: number; app: string; title: string }[] = [];
    for (const line of content.split("\n")) {
      if (!line.trim()) continue;
      try {
        const obj = JSON.parse(line);
        if (typeof obj.t !== "number" || typeof obj.app !== "string") continue;
        samples.push({ t: obj.t, app: obj.app, title: typeof obj.title === "string" ? obj.title : "" });
      } catch { /* torn line */ }
    }
    return samples;
  }

  /// Counts the day's coding time, meetings and WhatsApp messages off the
  /// same logs the narrative summary is built from.
  dayStats(date: Date): DayStats {
    const stats = emptyStats();

    // Foreground time, attributed the same way aggregateAppUsage does it:
    // each sample owns the gap until the next one, capped so a lid-closed
    // overnight gap isn't charged to whatever was open.
    const samples = this.readSamples(date).sort((a, b) => a.t - b.t);
    samples.forEach((s, i) => {
      const dur = i + 1 < samples.length ? Math.min(samples[i + 1].t - s.t, DURATION_CAP) : SAMPLE_INTERVAL;
      stats.activeSeconds += dur;
      if (DayLogger.isCodingApp(s.app)) stats.codingSeconds += dur;
    });

    // Meetings: the day's generated MOMs. ".transcript.txt" is excluded by
    // the .md check, so a meeting is never counted twice.
    try {
      const key = dayStamp(date);
      stats.meetings = fs.readdirSync(this.meetingsDir).filter(f => f.endsWith(".md") && NoteName.stamp(f.slice(0, -3)).startsWith(key)).length;
    } catch { /* no meetings folder yet */ }

    stats.messages = DayLogger.countMessages(safeReadLog("chats", date));
    return stats;
  }

  // MARK: - Live context

  /// The slow half (git, agent prompts), refreshed in the background. The
  /// Mac computed everything inline on a background thread; here the API is
  /// synchronous and git is a process away, so the cheap lines are built on
  /// every call and the expensive ones come from this cache.
  private liveSlow: { lines: string[]; at: number } | null = null;
  private liveRefreshing: Promise<void> | null = null;

  /// What the user is doing right now and what today has looked like so far,
  /// as a few short lines. Fills the gap the end-of-day summaries leave: until
  /// 10pm, the whole current day is invisible to the WhatsApp bot, which is
  /// exactly the day someone is most likely to be asking about.
  liveContext(inMeeting: boolean): string {
    const now = Date.now();
    if (!this.liveSlow || now - this.liveSlow.at >= LIVE_CACHE_TTL) this.refreshLiveSlow();
    const slow = this.liveSlow && now - this.liveSlow.at < LIVE_STALE_LIMIT ? this.liveSlow.lines : [];
    return this.liveFast(inMeeting).concat(slow).join("\n");
  }

  /// liveContext, but waits for the git/prompt half to be fresh first. For
  /// callers that can await; the bot's first reply after a quiet spell gets
  /// the whole picture this way.
  async liveContextAsync(inMeeting: boolean): Promise<string> {
    if (!this.liveSlow || Date.now() - this.liveSlow.at >= LIVE_CACHE_TTL) await this.refreshLiveSlow();
    return this.liveContext(inMeeting);
  }

  /// The meeting flag is computed fresh every time, not cached: a meeting can
  /// start or end inside the TTL, and "in a meeting right now" is the one
  /// line in here the bot is allowed to repeat out loud.
  private liveFast(inMeeting: boolean): string[] {
    const lines: string[] = [];
    lines.push(inMeeting ? "- In a meeting right now." : "- Not in a meeting right now.");

    if (this.lastSample) {
      const title = this.lastSample.title.trim();
      lines.push(title === ""
        ? `- Currently in: ${this.lastSample.app}`
        : `- Currently in: ${this.lastSample.app} — "${prefix(title, 90)}"`);
    }

    const digest = DayLogger.digestLine(this.dayStats(new Date()));
    if (digest) lines.push(`- Today so far: ${digest}`);

    const windows = this.recentWindows(8);
    if (windows.length) {
      lines.push("- Recently open (newest first):\n" + windows.map(w => "  " + w).join("\n"));
    }
    return lines;
  }

  private refreshLiveSlow(): Promise<void> {
    if (this.liveRefreshing) return this.liveRefreshing;
    this.liveRefreshing = (async () => {
      try {
        const lines: string[] = [];
        const repos = await this.findRepos();
        // The two git passes one after the other, 3 git processes at a time: side by side they
        // started up to 12 at once, a CPU and antivirus spike on Windows.
        const [claude, opencode] = await Promise.all([this.aggregateClaudeSessions(new Date()), this.aggregateOpencodeSessions(new Date())]);
        const edits = await this.todaysEdits(repos);
        const week = await this.recentWork(repos, 7);
        if (edits) {
          lines.push("- Code today, most recently touched project first:\n" +
            edits.split("\n").slice(0, 50).map(l => "  " + l).join("\n"));
        }
        if (week) {
          lines.push("- Projects active this week (latest commits first):\n" +
            week.split("\n").slice(0, 60).map(l => "  " + l).join("\n"));
        }
        // The literal asks made to coding agents today -- the clearest record
        // of which feature or bug is in hand, and the one thing git can't show
        // until it's committed.
        const asks = (claude + "\n" + opencode).split("\n").filter(l => l !== "").slice(-15)
          .map(l => "  " + DayLogger.redactSecrets(truncate(l, 180)));
        if (asks.length) lines.push("- Asked AI agents today (latest last):\n" + asks.join("\n"));
        this.liveSlow = { lines, at: Date.now() };
      } catch (e) {
        diag("DayLogger", `live context refresh failed: ${e}`);
      } finally {
        this.liveRefreshing = null;
      }
    })();
    return this.liveRefreshing;
  }

  /// Prompts get pasted tokens and keys; none of that belongs in a prompt that
  /// writes messages to other people. Long unbroken alphanumeric runs (API
  /// tokens, keys, hashes) and the paste wrapper tag are dropped.
  static redactSecrets(s: string): string {
    return s.replace(/<pasted_content[^>]*>/g, "").replace(/[A-Za-z0-9_\-]{16,}/g, "[redacted]");
  }

  /// The last few distinct windows from today's samples, newest first --
  /// documents, PRs, tickets, whatever the titles name.
  private recentWindows(limit: number): string[] {
    const samples = this.readSamples(new Date());
    const seen = new Set<string>(), out: string[] = [];
    for (let i = samples.length - 1; i >= 0; i--) {
      const title = samples[i].title.trim();
      const entry = title === "" ? samples[i].app : `${samples[i].app} — ${prefix(title, 90)}`;
      if (!seen.has(entry)) { seen.add(entry); out.push(entry); }
      if (out.length === limit) break;
    }
    return out;
  }

  // MARK: - Sampling

  /// Foreground app + window title, from a long-lived PowerShell helper so the
  /// 15 s sampler doesn't start a process each tick. Windows needs no
  /// permission for either (the Mac needed Accessibility for titles).
  private async sample(): Promise<void> {
    if (this.sampling) return;
    this.sampling = true;
    try {
      const fg = await this.foreground();
      if (!fg) return;
      if (this.lastSample && this.lastSample.app === fg.app && this.lastSample.title === fg.title) return;
      this.lastSample = fg;
      this.appendLog({ t: Date.now() / 1000, app: fg.app, title: fg.title });
    } finally {
      this.sampling = false;
    }
  }

  private async foreground(): Promise<{ app: string; title: string } | null> {
    if (!isWin) return null;
    const out = await desktopRequest("fg", 20_000);
    if (!out) return null;
    try {
      const obj = JSON.parse(out);
      const app = typeof obj.app === "string" && obj.app.trim() ? obj.app.trim() : "";
      if (!app) return null;
      return { app, title: typeof obj.title === "string" ? obj.title : "" };
    } catch {
      return null;
    }
  }

  private appendLog(entry: { t: number; app: string; title: string }): void {
    fs.promises.appendFile(this.logFile(new Date()), JSON.stringify(entry) + "\n")
      .catch(e => diag("DayLogger", `couldn't append sample: ${e}`));
  }

  private logFile(date: Date): string {
    return path.join(this.logDir, `${dayStamp(date)}.jsonl`);
  }

  /// Re-renders the last week's daily pages that predate the Send bar, so
  /// they can be crossed out and sent too. Their .md is untouched.
  upgradeDailyPages(): void {
    for (let back = 0; back < 7; back++) {
      const now = new Date(), date = new Date(now.getFullYear(), now.getMonth(), now.getDate() - back, 12);
      const md = this.summaryFile(date), page = md.replace(/\.md$/, ".html");
      const text = readText(md), html = readText(page);
      if (text == null || html == null || html.includes("data-tick")) continue;
      try { writeAtomic(page, DayPage.html(text, this.dayStats(date), false, true)); } catch { /* leave the old page */ }
    }
  }

  private summaryFile(date: Date): string {
    return path.join(this.summaryDir, `${dayStamp(date)}.md`);
  }

  /// Where the end-of-day summaries live. Static so the WhatsApp bot can
  /// read them back without owning a DayLogger.
  static get summaryDirectory(): string {
    return documentsDir("daily");
  }

  /// The most recent `days` end-of-day summaries, newest first, skipping
  /// days with no summary (the app wasn't running, or it's before 10pm).
  ///
  /// Each is truncated: a full day's summary runs to a few KB, and this gets
  /// prepended to every WhatsApp reply prompt, where it would otherwise
  /// dominate the actual message and slow every response down.
  /// `directory` and `now` are injectable so this can be checked against a
  /// temp folder and a fixed date -- see checks/botMemory.test.ts.
  static recentSummaryEntries(days: number, maxCharsPerDay = 1200, directory?: string, now: Date = new Date()): { day: string; text: string }[] {
    if (!(days > 0)) return [];
    let dir: string;
    try { dir = directory ?? DayLogger.summaryDirectory; } catch { return []; }
    const out: { day: string; text: string }[] = [];
    // Start at yesterday: today's summary doesn't exist until 10pm, and
    // looking back `days` from today would silently give one day fewer.
    for (let offset = 1; offset <= days; offset++) {
      const date = new Date(now.getFullYear(), now.getMonth(), now.getDate() - offset, now.getHours());
      const key = dayStamp(date);
      const raw = readText(path.join(dir, `${key}.md`));
      if (raw === null) continue;
      const text = raw.trim();
      if (text === "") continue;
      out.push({ day: key, text: truncate(text, maxCharsPerDay) });
    }
    return out;
  }

  /// The same summaries as one block, ready to drop into a prompt: each day
  /// under a `--- yyyy-MM-dd ---` header, newest first, exactly as
  /// LLMResponder.recentContextBlock laid out the Mac's tuples. "" when there
  /// are none.
  static recentSummaries(days: number): string {
    return DayLogger.recentSummaryEntries(days).map(e => `--- ${e.day} ---\n${e.text}\n\n`).join("");
  }

  // MARK: - Scheduling

  /// The day a summary written at `fire` covers: the day before when the summary time is in
  /// the early hours (Settings.summaryMinutes past 1440).
  private static summaryDay(fire: Date): Date {
    return new Date(fire.getTime() - Math.floor(Settings.summaryMinutes / 1440) * 86_400_000);
  }

  private nextSummaryFireDate(after: Date): Date {
    const m = Settings.summaryMinutes % 1440;
    const today = new Date(after.getFullYear(), after.getMonth(), after.getDate(), 0, m, 0);
    if (today > after) return today;
    return new Date(after.getFullYear(), after.getMonth(), after.getDate() + 1, 0, m, 0);
  }

  /// After the summary time changes.
  reschedule(): void { this.scheduleSummary(); }

  /// The activity samples of the last `days` days, for habits.dayEnds.
  recentSamples(days = 15, now = new Date()): { t: number; app: string }[] {
    const out: { t: number; app: string }[] = [];
    for (let back = 0; back <= days; back++) {
      const d = new Date(now.getFullYear(), now.getMonth(), now.getDate() - back, 12);
      for (const line of (readText(this.logFile(d)) ?? "").split("\n")) {
        try { const o = JSON.parse(line); if (typeof o.t === "number" && typeof o.app === "string") out.push({ t: o.t, app: o.app }); }
        catch { /* blank or torn line */ }
      }
    }
    return out;
  }

  /// The week's activity samples with their window titles -- the seven days before `end`, as the week in review reads them.
  weekSamples(end: Date): Suggestions.Sample[] {
    const out: Suggestions.Sample[] = [];
    for (let back = 1; back <= 7; back++) out.push(...this.readSamples(new Date(end.getFullYear(), end.getMonth(), end.getDate() - back, 12)));
    return out;
  }

  private scheduleSummary(): void {
    if (this.summaryTimer) clearTimeout(this.summaryTimer);
    const fire = this.nextSummaryFireDate(new Date());
    const interval = Math.max(1000, fire.getTime() - Date.now());
    this.summaryTimer = setTimeout(() => {
      this.generateSummary(DayLogger.summaryDay(new Date()));
      this.scheduleSummary();
    }, interval);
  }

  /// Idempotent: writes today's summary if past the summary hour and the
  /// file isn't there yet. Safe to call from app launch, wake-from-sleep,
  /// and external triggers.
  backfillIfMissed(): void {
    this.weekBackfill();
    this.morningBackfill();
    // The latest day whose summary time has passed: today after 10pm, or yesterday at 3am
    // when the summary is set for 2:30am.
    const now = new Date(), m = Settings.summaryMinutes;
    const day = new Date(now.getTime() - m * 60_000);
    if (m < 1440 && dayStamp(day) !== dayStamp(now)) return;
    if (fs.existsSync(this.summaryFile(day))) return;
    this.generateSummary(day);
  }

  // MARK: - Open tasks

  /// The bullets under "## Open tasks", without their "— open" tail. The
  /// summary prompt carries this list from day to day, dropping what a later
  /// day shows done, so the latest summary's list is the whole backlog.
  static openTasks(markdown: string): string[] {
    const out: string[] = [];
    let inside = false;
    for (const raw of markdown.split(/\r?\n/)) {
      if (raw.startsWith("## ")) { inside = raw.slice(3).trim().toLowerCase() === "open tasks"; continue; }
      if (!inside || !(raw.startsWith("- ") || raw.startsWith("* "))) continue;
      const t = raw.slice(2).trim();
      if (isNone(t) || t.toLowerCase().startsWith("nothing")) continue;
      if (/\s+[—–-]\s*\**done\**\.?\s*$/i.test(t)) continue; // ticked on the day page
      out.push(t.replace(/\s+[—–-]\s*\**(open|unclear)\**\.?\s*$/i, ""));
    }
    return out;
  }

  /// The open tasks, once a day: the first launch, wake or unlock from 5am
  /// on, whenever the day actually starts. 5, not midnight, so a late-night
  /// unlock doesn't use up the next day's reminder. Missed (asleep, off) -> the first
  /// launch or wake after it, the same day.
  private scheduleMorning(): void {
    if (this.morningTimer) clearTimeout(this.morningTimer);
    const now = new Date();
    let fire = new Date(now.getFullYear(), now.getMonth(), now.getDate(), MORNING_HOUR, 0, 0);
    if (fire <= now) fire = new Date(now.getFullYear(), now.getMonth(), now.getDate() + 1, MORNING_HOUR, 0, 0);
    this.morningTimer = setTimeout(() => { this.morningBackfill(); this.scheduleMorning(); }, Math.max(1000, fire.getTime() - Date.now()));
  }

  private morningBackfill(): void {
    const now = new Date(), today = dayStamp(now);
    const marker = nikxelPath("open_tasks_shown");
    if (now.getHours() < MORNING_HOUR || readText(marker)?.trim() === today) return;
    writeAtomic(marker, today);
    const latest = DayLogger.recentSummaryEntries(7, Number.MAX_SAFE_INTEGER, undefined, now)[0];
    if (!latest) return;
    const tasks = DayLogger.openTasks(latest.text);
    if (tasks.length) this.onMorningTasks?.(tasks, path.join(this.summaryDir, `${latest.day}.html`));
  }

  // MARK: - Week in review

  /// Sunday, 9am: the week that ended last night, written from its daily
  /// summaries rather than the raw logs -- seven short files, not a week of
  /// samples, so it costs one ordinary agent run.
  static get weekDirectory(): string {
    return documentsDir("weekly");
  }

  private static lastWeekFire(now: Date): Date {
    const d = new Date(now.getFullYear(), now.getMonth(), now.getDate() - ((now.getDay() - WEEK_DAY + 7) % 7), WEEK_HOUR, 0, 0);
    return d > now ? new Date(d.getFullYear(), d.getMonth(), d.getDate() - 7, WEEK_HOUR, 0, 0) : d;
  }

  private scheduleWeek(): void {
    if (this.weekTimer) clearTimeout(this.weekTimer);
    const last = DayLogger.lastWeekFire(new Date());
    const fire = new Date(last.getFullYear(), last.getMonth(), last.getDate() + 7, WEEK_HOUR, 0, 0);
    // setTimeout tops out at ~24.8 days; a week is well inside it.
    this.weekTimer = setTimeout(() => { this.generateWeek(fire); this.scheduleWeek(); }, Math.max(1000, fire.getTime() - Date.now()));
  }

  /// The last Sunday 9am that has passed, if its week was never written
  /// (the PC was off or asleep through Sunday morning). Only until Tuesday
  /// morning: by midweek, last week's review is noise.
  private weekBackfill(): void {
    const last = DayLogger.lastWeekFire(new Date());
    if (Date.now() - last.getTime() >= 2 * 86_400_000) return;
    if (fs.existsSync(this.weekFile(last))) return;
    this.generateWeek(last);
  }

  generateWeekNow(): void {
    this.generateWeek(new Date(), true);
  }

  private weekFile(sunday: Date): string {
    return path.join(DayLogger.weekDirectory, `${dayStamp(sunday)}.md`);
  }

  /// `end` is the morning it's written; the week is the seven days before.
  private generateWeek(end: Date, force = false): void {
    if (this.weekRunning) return;
    this.weekRunning = true;
    (async () => {
      try {
        const days = DayLogger.recentSummaryEntries(7, 6000, undefined, end).reverse();
        // A fresh install has nothing to look back on; a backfill with no
        // days would otherwise retry on every wake.
        if (!days.length) {
          if (force) ui.tell({ icon: "☀️", title: "No week to sum up yet", lines: ["The week in review is written from the daily summaries, and there are none for the last seven days."] });
          return;
        }
        const stats = emptyStats();
        for (let offset = 1; offset <= 7; offset++) {
          const s = this.dayStats(new Date(end.getFullYear(), end.getMonth(), end.getDate() - offset, 12));
          stats.codingSeconds += s.codingSeconds; stats.activeSeconds += s.activeSeconds;
          stats.meetings += s.meetings; stats.messages += s.messages;
        }
        const report = days.map(d => `### ${d.day}\n${d.text}`).join("\n\n");
        let output = await this.momGenerator.runPrompt(this.weekPrompt(report, end), "weekly-summary");
        // Keyed by the week's Sunday 9am, so "write my week now" midweek shares that week's one AI run.
        const ideas = await Learning.weekly(this, this.momGenerator, dayStamp(DayLogger.lastWeekFire(end)));
        if (ideas) output += (output.endsWith("\n") ? "\n" : "\n\n") + ideas;
        const file = this.weekFile(end);
        ensureDir(DayLogger.weekDirectory);
        await fs.promises.writeFile(file, output, "utf8");
        const page = file.replace(/\.md$/, ".html");
        await fs.promises.writeFile(page, DayPage.html(output, stats, true), "utf8");
        this.onWeekReady?.(DayLogger.digestLine(stats) ?? `${days.length} day${days.length === 1 ? "" : "s"} summed up`, page);
      } catch (e) {
        diag("DayLogger", `week summary failed: ${e instanceof Error ? e.message : e}`);
      } finally {
        this.weekRunning = false;
      }
    })();
  }

  private weekPrompt(report: string, sunday: Date): string {
    const day = dayStamp(sunday);
    return `You are writing the user's week in review, read on Sunday morning. Below are the end-of-day summaries Nikxel wrote for each day of the past week (some days may be missing -- the Mac was off). They are your only source.

${Settings.languageInstruction}
${this.roleGuidance() ? `\n${this.roleGuidance()}\n` : ""}${Settings.userContextBlock ? `\n${Settings.userContextBlock}\n` : ""}
Write it warm, specific and short enough to read over coffee. Not "worked on several projects" but "shipped the Datacap certification fixes for Produce POS and got the car-wash invoice bug to prod".

Output this exact Markdown structure:

# ${day} — Week in review

## Summary
2-3 sentences: the shape of the week -- what it was mostly about, the biggest win, and how it felt (steady, scattered, a crunch).

## Highlights
- 3-6 bullets: the things worth remembering -- shipped work, decisions, milestones. Name the day in each ("Tue:").

## What you worked on
- One bullet per project, biggest first: what moved this week and where it stands now. Indent 1-3 sub-bullets for detail.

## Meetings
- The meetings that mattered, one bullet each: "<Day>: <who/what> — <outcome>". Skip routine stand-ups unless something came out of them. If none, write "- None this week."

## Open tasks
- Things people asked of the user during the week (WhatsApp, Slack, meetings) that the daily summaries left open and that no later day shows done. One short line each, merged across days, usually 0-6. End each with " — open". If none, write "- Nothing left open."

## Patterns
- 2-4 observations from across the days: when focus was best, what kept interrupting, late nights, a day that got lost. Only what the summaries support.

## Next week
- 2-4 suggestions that follow from the open tasks and in-flight work. Concrete, not motivational.

Rules:
- Never invent anything not in the daily summaries. Keep who-asked-whom exactly as the daily summaries have it.
- Output ONLY the Markdown — no preamble, no closing remarks.

---
DAILY SUMMARIES:
${report}`;
  }

  // MARK: - Aggregation

  private generateSummary(date: Date): void {
    const key = dayStamp(date);
    if (this.generating.has(key)) return;
    this.generating.add(key);
    (async () => {
      try {
        const report = await this.buildReport(date);
        if (report === "") return;
        // The dashboard's projects (last good list when it's unreachable; none when unpaired).
        const projects = (await CloudSync.projects()).map(p => p.name);
        const prompt = this.summaryPrompt(report, date, projects);
        const output = TwinProfile.correct(await this.momGenerator.runPrompt(prompt, "daily-summary"))
          + DayLogger.erpTasksSection(await ERP.tasksTouchedAll(date).catch(() => []))
          + CloudSync.meetingSourcesMarker(await this.meetingSources(date));
        const file = this.summaryFile(date);
        await fs.promises.writeFile(file, output, "utf8");
        // The .md stays: it's what the WhatsApp bot's memory reads back.
        const stats = this.dayStats(date);
        const page = file.replace(/\.md$/, ".html");
        await fs.promises.writeFile(page, DayPage.html(output, stats, false, true), "utf8");
        const line = DayLogger.digestLine(stats);
        if (line) this.onSummaryReady?.(line, page);
        await TwinDistiller.distill([], TwinProfile.recentSentMessages(),
          output + Learning.editsBlock(new Date(date.getTime() - 86_400_000)),
          (p, k) => this.momGenerator.runPrompt(p, k));
        // Once the digest bubble has gone: anything learned worth asking about.
        setTimeout(() => { void Learning.daily(this, this.momGenerator); }, 15 * 60_000);
        // Fold the day's ERP picture into the sealed profile too (skips if not connected).
        await ErpCrawl.ingest((p, k) => this.momGenerator.runPrompt(p, k));
      } catch (e) {
        diag("DayLogger", `summary generation failed: ${e instanceof Error ? e.message : e}`);
      } finally {
        this.generating.delete(key);
      }
    })();
  }

  private async buildReport(date: Date): Promise<string> {
    const parts: string[] = [];
    const usage = this.aggregateAppUsage(date);
    if (usage) parts.push("## App usage (sampled every 15s)\n" + usage);
    const meetings = await this.aggregateMeetings(date);
    if (meetings) parts.push("## Meetings\n" + meetings);
    const git = await this.aggregateGit(date);
    if (git) parts.push("## Git activity\n" + git);
    const claudePrompts = await this.aggregateClaudeSessions(date);
    if (claudePrompts) parts.push("## Claude Code sessions (your prompts today)\n" + claudePrompts);
    const opencodePrompts = await this.aggregateOpencodeSessions(date);
    if (opencodePrompts) parts.push("## Opencode sessions (your prompts today)\n" + opencodePrompts);
    const waChats = this.aggregateWhatsAppChats(date);
    if (waChats) parts.push("## WhatsApp chats (preview snapshots through the day)\n" + waChats);
    const waCalls = this.aggregateWhatsAppCalls(date);
    if (waCalls) parts.push("## WhatsApp calls\n" + waCalls);
    const prev = DayLogger.recentSummaryEntries(7, Number.MAX_SAFE_INTEGER, undefined, date)[0];
    const open = prev ? DayLogger.openTasks(prev.text) : [];
    if (open.length) parts.push(`## Still open from before (from the ${prev.day} summary)\n` + open.map(t => "- " + t).join("\n"));
    const slack = await Slack.messages(dayStamp(date));
    if (slack.length) parts.push("## Slack messages\n" + slack.join("\n"));
    return parts.join("\n\n");
  }

  private aggregateAppUsage(date: Date): string | null {
    const samples = this.readSamples(date);
    if (samples.length === 0) return null;
    samples.sort((a, b) => a.t - b.t);

    const appDurations = new Map<string, number>();
    const appTitles = new Map<string, Map<string, number>>();
    samples.forEach((s, i) => {
      const dur = i + 1 < samples.length ? Math.min(samples[i + 1].t - s.t, DURATION_CAP) : SAMPLE_INTERVAL;
      appDurations.set(s.app, (appDurations.get(s.app) ?? 0) + dur);
      if (s.title !== "") {
        const titles = appTitles.get(s.app) ?? new Map<string, number>();
        titles.set(s.title, (titles.get(s.title) ?? 0) + dur);
        appTitles.set(s.app, titles);
      }
    });

    const lines: string[] = [];
    for (const [app, dur] of [...appDurations].sort((a, b) => b[1] - a[1])) {
      const mins = Math.floor(dur / 60);
      if (mins < 1) continue;
      lines.push(`- ${app}: ${mins} min`);
      const titles = appTitles.get(app);
      if (titles) {
        for (const [title, td] of [...titles].sort((a, b) => b[1] - a[1]).slice(0, 3)) {
          const tm = Math.floor(td / 60);
          if (tm < 1) continue;
          lines.push(`  - "${title}" (${tm} min)`);
        }
      }
    }
    return lines.join("\n");
  }

  /// "g:<email>" for each of the day's meetings with a known Google account, for the Send preview's
  /// fail-closed check (CloudSync.defaultSkip): written by the app, so it can't be lost by the model.
  private async meetingSources(date: Date): Promise<string[]> {
    let files: string[];
    try { files = await fs.promises.readdir(this.meetingsDir); } catch { return []; }
    const key = dayStamp(date);
    return files.filter(f => path.extname(f) === ".md" && NoteName.stamp(path.basename(f, ".md")).startsWith(key))
      .map(f => GoogleSync.accountForNoteAt(path.join(this.meetingsDir, f))).filter((a): a is string => !!a).map(a => "g:" + a);
  }

  private async aggregateMeetings(date: Date): Promise<string> {
    let files: string[];
    try { files = await fs.promises.readdir(this.meetingsDir); } catch { return ""; }
    const key = dayStamp(date);
    const stamp = (f: string) => NoteName.stamp(path.basename(f, ".md"));
    const today = files.filter(f => path.extname(f) === ".md" && stamp(f).startsWith(key)).sort((a, b) => stamp(a).localeCompare(stamp(b)));
    if (today.length === 0) return "";
    const lines: string[] = [];
    for (const f of today) {
      const stem = path.basename(f, ".md");
      // Stem format: yyyy-MM-dd-HHmmss (or the Windows-safe
      // yyyy-MM-dd_HH-mm-ss that fileStamp() produces).
      const m = NoteName.stamp(stem).match(/^\d{4}-\d{2}-\d{2}[-_](\d{2})-?(\d{2})-?\d{2}/);
      const time = m ? `${m[1]}:${m[2]}` : "?";
      // Pull the Summary section out of the MOM, if present, to give the LLM something to anchor on.
      let blurb = "";
      try {
        const content = await fs.promises.readFile(path.join(this.meetingsDir, f), "utf8");
        blurb = extractSection(content, "Summary") ?? "";
      } catch { /* unreadable: list it bare */ }
      const acct = GoogleSync.accountForNoteAt(path.join(this.meetingsDir, f)), tag = acct ? ` {@g:${acct}}` : ""; // which company's meeting this was
      lines.push(blurb === "" ? `- ${time} — ${f}${tag}` : `- ${time} — ${f}${tag}\n  ${blurb.replace(/\n/g, "\n  ")}`);
    }
    return lines.join("\n");
  }

  /// Directory names never worth walking into when hunting for repos. Without
  /// this the scan descends every `node_modules` in full -- hundreds of
  /// thousands of files across a handful of JS projects -- and surfaces
  /// vendored `.git` directories as if they were the user's own work.
  static readonly skipWhileScanning = new Set([
    "node_modules", "Pods", "DerivedData", "vendor", "target",
    "build", "dist", ".build", ".next", ".nuxt", ".cache",
    "venv", ".venv", "__pycache__", "Library", "Applications",
    // Windows
    "AppData", "$RECYCLE.BIN", "System Volume Information", "bin", "obj",
  ]);

  private reposCache: { root: string; repos: string[]; at: number } | null = null;

  /// The tree walk is the slow half of every git pass, and new clones are
  /// rare: an hour-old list is fine.
  private async findRepos(): Promise<string[]> {
    const root = Settings.projectsRoot;
    const c = this.reposCache;
    if (c && c.root === root && Date.now() - c.at < 3_600_000) return c.repos;
    const repos = await this.scanRepos();
    this.reposCache = { root, repos, at: Date.now() };
    return repos;
  }

  private async scanRepos(): Promise<string[]> {
    const scanRoot = Settings.projectsRoot;
    const repoDirs: string[] = [];
    // `.git` is itself hidden, so hidden entries are checked for it before
    // being skipped. It's a directory in a clone and a file in a worktree or
    // submodule; both mark a repo. Links/junctions aren't followed, like the
    // Mac's enumerator.
    const walk = async (dir: string, depth: number): Promise<void> => {
      if (depth > 12) return;
      let entries: fs.Dirent[];
      try { entries = await fs.promises.readdir(dir, { withFileTypes: true }); } catch { return; }
      // Keep walking inside a repo: one nested in another
      // (projects/nikxel/website/nikxel-site) is still its own project.
      if (entries.some(e => e.name === ".git")) repoDirs.push(dir);
      await Promise.all(entries
        .filter(e => e.isDirectory() && !e.name.startsWith(".") && !DayLogger.skipWhileScanning.has(e.name))
        .map(e => walk(path.join(dir, e.name), depth + 1)));
    };
    await walk(scanRoot, 0);
    if (repoDirs.length === 0) {
      // Distinguishable in the log from "found repos, nothing happened
      // today". An empty scan usually means the root is wrong (see
      // `projectsRoot`), or that Windows Security's Controlled folder
      // access is refusing to let Nikxel list that folder.
      cblog(`DayLogger: no git repos under ${scanRoot} — check projectsRoot in ~/.nikxel/settings.json`);
    } else {
      cblog(`DayLogger: scanned ${scanRoot} — ${repoDirs.length} repo(s)`);
    }
    return repoDirs.sort();
  }

  /// Repos committed to in the last `days` days, quiet today or not: the
  /// current branch, the branches most recently worked on, and the last few
  /// commits. Today's git activity alone can't answer "any update on the
  /// Datacap task?" when that work sat on a branch two days ago.
  private async recentWork(repos: string[], days: number): Promise<string> {
    const blocks = await mapLimit(repos, 3, async repo => {
      const commits = await this.runGit(repo, ["log", "--branches", "--remotes", "-6", `--since=${days}.days`, "--pretty=format:%cr: %s"]);
      if (!commits) return "";
      const branch = await this.runGit(repo, ["branch", "--show-current"]);
      const branches = (await this.runGit(repo, ["for-each-ref", "--sort=-committerdate", "--count=4",
        "--format=%(refname:short)", "refs/heads"])).split("\n").filter(Boolean).join(", ");
      return `### ${path.basename(repo)} (on ${branch || "?"}; recent branches: ${branches})\n` +
        commits.split("\n").map(l => "  " + l).join("\n");
    });
    return blocks.filter(b => b !== "").join("\n");
  }

  /// Files that churn without being anyone's work.
  static isNoiseFile(p: string): boolean {
    const name = p.split(/[\\/]/).pop() ?? p;
    return name === ".DS_Store" || name === "Thumbs.db" || name === "desktop.ini"
      || name.endsWith(".lock") || name.endsWith("-lock.json")
      || name === "pnpm-lock.yaml" || name === "yarn.lock";
  }

  /// The function or block a `git diff` hunk sits in, from its `@@` header:
  /// `@@ -1,2 +1,3 @@ export function buildSaleBody(` -> `export function buildSaleBody(`.
  static hunkContexts(diff: string, limit = 4): string[] {
    const out: string[] = [];
    for (const line of diff.split("\n")) {
      if (!line.startsWith("@@")) continue;
      const parts = line.split("@@");
      if (parts.length < 3) continue;
      const ctx = parts.slice(2).join("@@").trim();
      if (ctx !== "" && !out.includes(ctx)) out.push(prefix(ctx, 80));
      if (out.length === limit) break;
    }
    return out;
  }

  /// For the bot: what was actually worked on today, per repo -- commits
  /// since midnight, and uncommitted files whose modification time is today
  /// (a raw `git status` also lists week-old leftovers and lockfiles), each
  /// with the functions its diff touches. Repos sort by latest edit, so the
  /// thing in hand right now is what survives the prompt cap.
  private async todaysEdits(repos: string[]): Promise<string> {
    const now = new Date();
    const dayStart = new Date(now.getFullYear(), now.getMonth(), now.getDate()).getTime();
    const blocks = await mapLimit(repos, 3, async repo => {
      // Every branch, local and remote: work committed and pushed from a
      // branch other than the checked-out one is still today's work.
      const commits = await this.runGit(repo, ["log", "--branches", "--remotes", "--since=midnight", "--pretty=format:%ct %h %s"]);
      const files: { at: number; path: string }[] = [];
      for (const line of (await this.runGit(repo, ["status", "--porcelain", "--untracked-files=all"])).split("\n")) {
        if (line.length <= 3) continue;
        const raw = line.slice(3);
        const p = raw.split(" -> ").pop() ?? raw;
        if (DayLogger.isNoiseFile(p)) continue;
        try {
          const m = (await fs.promises.stat(path.join(repo, p))).mtimeMs;
          if (m >= dayStart) files.push({ at: m, path: p });
        } catch { /* deleted, or a quoted path */ }
      }
      if (!commits && files.length === 0) return null;
      files.sort((a, b) => b.at - a.at);
      const commitLines = commits ? commits.split("\n") : [];
      const firstTs = commitLines.length ? parseFloat(commitLines[0].split(" ")[0]) : NaN;
      const lastCommit = Number.isFinite(firstTs) ? firstTs * 1000 : dayStart;
      const branch = await this.runGit(repo, ["branch", "--show-current"]);
      const out = [`### ${path.basename(repo)} (on ${branch || "?"})`];
      if (commitLines.length) {
        out.push("Committed today (newest first):");
        for (const line of commitLines.slice(0, 8)) {
          const sp = line.indexOf(" ");
          const hashAndSubject = sp >= 0 ? line.slice(sp + 1) : "";
          const hash = hashAndSubject.split(" ")[0];
          const remotes = (await this.runGit(repo, ["branch", "-r", "--contains", hash, "--format=%(refname:short)"]))
            .split("\n").filter(r => r !== "" && !r.endsWith("/HEAD"));
          out.push("  " + hashAndSubject + (remotes.length === 0 ? " — local only, not pushed"
            : " — pushed to " + remotes.slice(0, 3).join(", ")));
        }
      }
      if (files.length) {
        out.push("Edited today, not committed yet (newest first):");
        for (const fl of files.slice(0, 8)) {
          const ctx = DayLogger.hunkContexts(await this.runGit(repo, ["diff", "-U0", "HEAD", "--", fl.path]));
          out.push(`  [${hhmm(new Date(fl.at))}] ${fl.path}` + (ctx.length ? " — in: " + ctx.join("; ") : ""));
        }
        if (files.length > 8) out.push(`  …and ${files.length - 8} more`);
      }
      const latest = Math.max(files[0]?.at ?? dayStart, lastCommit);
      return { latest, text: out.join("\n") };
    });
    return blocks.filter((b): b is { latest: number; text: string } => b !== null)
      .sort((a, b) => b.latest - a.latest).map(b => b.text).join("\n");
  }

  private async aggregateGit(date: Date): Promise<string> {
    const repoDirs = await this.findRepos();
    if (repoDirs.length === 0) return "";
    const day = dayStamp(date);
    // One block per repo, filled concurrently: serially, ~30 repos of git
    // calls took ~12s, which a WhatsApp reply was waiting on.
    const blocks = await mapLimit(repoDirs, 3, async repo => {
      const lines: string[] = [];
      const commits = await this.runGit(repo, ["log", `--since=${day} 00:00:00`, `--until=${day} 23:59:59`,
        "--shortstat", "--pretty=format:%h %s"]);
      // Uncommitted work: tracked changes (working tree vs HEAD) + untracked files.
      // Captures in-flight features the user hasn't pushed/committed yet.
      const status = await this.runGit(repo, ["status", "--short"]);
      // Idle repo: stop at two git calls rather than five.
      if (!commits && !status) return lines;
      const uncommitted = await this.runGit(repo, ["diff", "--shortstat", "HEAD"]);
      const branch = await this.runGit(repo, ["branch", "--show-current"]);
      // Recent commit messages give the LLM context on what feature line is currently active.
      const recent = await this.runGit(repo, ["log", "-5", "--pretty=format:%h %s"]);
      lines.push(`### ${path.basename(repo)}`);
      if (branch) lines.push(`On branch: ${branch}`);
      if (commits) { lines.push("Committed today:"); lines.push(commits); }
      if (uncommitted || status) {
        lines.push("Uncommitted right now:");
        if (uncommitted) lines.push(uncommitted);
        if (status) lines.push(status);
      }
      if (recent) {
        lines.push("Recent commits (for context, may be older than today):");
        lines.push(recent);
      }
      return lines;
    });
    return blocks.flat().join("\n");
  }

  // MARK: - Claude Code session prompts

  private async aggregateClaudeSessions(date: Date): Promise<string> {
    const projectsDir = path.join(HOME, ".claude", "projects");
    let projects: fs.Dirent[];
    try { projects = await fs.promises.readdir(projectsDir, { withFileTypes: true }); } catch { return ""; }
    const dayStart = new Date(date.getFullYear(), date.getMonth(), date.getDate()).getTime();
    const dayEnd = new Date(date.getFullYear(), date.getMonth(), date.getDate() + 1).getTime();

    const prompts: { ts: number; project: string; text: string }[] = [];
    for (const proj of projects) {
      if (!proj.isDirectory()) continue;
      const projectName = humanizeClaudeProjectDir(proj.name);
      // Nikxel's own agent runs (chat replies, summaries) from before they
      // stopped being saved -- prompts Nikxel wrote, not the user.
      if (proj.name.includes("nikxel-momworkspace")) continue;
      const projDir = path.join(projectsDir, proj.name);
      let sessions: string[];
      try { sessions = await fs.promises.readdir(projDir); } catch { continue; }
      for (const s of sessions) {
        if (path.extname(s) !== ".jsonl") continue;
        const file = path.join(projDir, s);
        try { if ((await fs.promises.stat(file)).mtimeMs < dayStart) continue; } catch { continue; }
        let content: string;
        try { content = await fs.promises.readFile(file, "utf8"); } catch { continue; }
        for (const line of content.split("\n")) {
          // Cheap prefilter: most bytes are assistant and tool lines,
          // and JSON-parsing them all took ~10s on a busy day.
          if (!line.includes("\"type\":\"user\"")) continue;
          let obj: any;
          try { obj = JSON.parse(line); } catch { continue; }
          if (obj?.type !== "user" || obj.isMeta === true) continue;
          const raw = obj.message?.content;
          if (typeof raw !== "string") continue;
          // Filter slash commands, system reminders, and tool-result chunks.
          const trimmed = raw.trim();
          if (trimmed.startsWith("<command-name>") || trimmed.startsWith("<local-command-")
            || trimmed.startsWith("<system-reminder>") || trimmed === "") continue;
          const ts = typeof obj.timestamp === "string" ? Date.parse(obj.timestamp) : NaN;
          if (!Number.isFinite(ts) || ts < dayStart || ts >= dayEnd) continue;
          prompts.push({ ts, project: projectName, text: trimmed });
        }
        // Let the event loop breathe between session files.
        await new Promise<void>(r => setImmediate(r));
      }
    }

    if (prompts.length === 0) return "";
    prompts.sort((a, b) => a.ts - b.ts);
    // Cap each prompt to 300 chars so a single long paste doesn't blow the LLM context.
    // Cap total to 80 prompts so a heavy session day still fits.
    return prompts.slice(-80).map(p => {
      const oneLine = truncate(p.text, 300).replace(/\r?\n/g, " ");
      return `- [${hhmm(new Date(p.ts))}] (${p.project}) ${oneLine}`;
    }).join("\n");
  }

  // MARK: - Opencode session prompts

  /// Where opencode keeps its database. It uses xdg-basedir, which on Windows
  /// too resolves to ~/.local/share unless XDG_DATA_HOME is set; the AppData
  /// folders are checked in case a build ever follows Windows conventions.
  static opencodeDbCandidates(): string[] {
    const c: string[] = [];
    if (process.env.XDG_DATA_HOME) c.push(path.join(process.env.XDG_DATA_HOME, "opencode", "opencode.db"));
    c.push(path.join(HOME, ".local", "share", "opencode", "opencode.db"));
    if (isWin) {
      const local = process.env.LOCALAPPDATA ?? path.join(HOME, "AppData", "Local");
      const roaming = process.env.APPDATA ?? path.join(HOME, "AppData", "Roaming");
      c.push(path.join(local, "opencode", "opencode.db"), path.join(roaming, "opencode", "opencode.db"));
    }
    return c;
  }

  private async aggregateOpencodeSessions(date: Date): Promise<string> {
    const db = DayLogger.opencodeDbCandidates().find(p => fs.existsSync(p));
    if (!db) return "";
    // Untouched since before that day (db and its WAL): nothing to find,
    // and a cold query over a ~1 GB db costs seconds.
    const dayStart = new Date(date.getFullYear(), date.getMonth(), date.getDate()).getTime();
    const touched = Math.max(...[db, db + "-wal"].map(p => { try { return fs.statSync(p).mtimeMs; } catch { return 0; } }));
    if (touched > 0 && touched < dayStart) return "";
    const rows = await queryOpencode(db, dayStamp(date));
    // Cap each prompt to 300 chars, return time + text + session id (so the LLM can group by session).
    return rows.map(r => `- [${r.hm}] (ses ${r.sid}) ${String(r.text).replace(/\r?\n/g, " ")}`).join("\n");
  }

  // MARK: - WhatsApp

  private aggregateWhatsAppChats(date: Date): string {
    const lines: string[] = [], seen = new Set<string>();
    for (const e of safeReadLog("chats", date)) {
      if (typeof e?.t !== "number" || typeof e.name !== "string" || typeof e.preview !== "string") continue;
      // A preview that flips back is the same message: say it once.
      const key = e.name + "\0" + e.preview;
      if (seen.has(key)) continue;
      seen.add(key);
      lines.push(`- [${hhmm(new Date(e.t * 1000))}] ${e.name}: ${e.preview.replace(/\n/g, " ")}`);
    }
    return lines.join("\n");
  }

  private aggregateWhatsAppCalls(date: Date): string {
    const lines: string[] = [];
    for (const e of safeReadLog("calls", date)) {
      if (typeof e?.t !== "number" || typeof e.name !== "string") continue;
      const info = typeof e.info === "string" ? e.info : "";
      const waTime = typeof e.timeText === "string" ? e.timeText : "";
      lines.push(`- ${e.name} — ${info}${waTime ? ` (${waTime})` : ""} [seen ${hhmm(new Date(e.t * 1000))}]`);
    }
    return lines.join("\n");
  }

  private gitMissingLogged = false;

  private async runGit(repo: string, args: string[]): Promise<string> {
    const bin = which("git");
    if (!bin) {
      if (!this.gitMissingLogged) { this.gitMissingLogged = true; cblog("DayLogger: git not found — install Git for Windows for the Git sections"); }
      return "";
    }
    const r = await run(bin, ["-C", repo, ...args], { timeoutMs: 30_000, env: { GIT_TERMINAL_PROMPT: "0", GCM_INTERACTIVE: "never" } });
    return r.code === 0 ? r.stdout.trim() : "";
  }

  /// Role-specific emphasis for the daily/weekly summary, from the chosen
  /// summary-template slug (the user's role, asked once). Empty for "default".
  /// Mirrors DayLogger.roleGuidance in src/DayLogger.swift.
  roleGuidance(): string {
    switch (Settings.summaryTemplate) {
      case "developer":
        return "Shape this for a DEVELOPER. Make code the spine: lead with what was built, fixed or shipped, tied to the session prompts and Git (commits, files/lines changed, which repos and branches). Keep the technical specifics — bug causes, modules, endpoints. Meetings and chats are secondary.";
      case "project-manager":
        return "Shape this for a PRODUCT / PROJECT MANAGER. Make people and progress the spine: lead with meetings — who was met, what was discussed, decisions and updates taken — and what moved or slipped on each project. Emphasize asks, owners and dates across WhatsApp/Slack/meetings. Keep code to a one-line \"shipped X\".";
      case "co-founder":
        return "Shape this for a CO-FOUNDER. Keep it high-level and decision-first: lead with the decisions, numbers and commitments that mattered, surface anything waiting on them, and record money figures exactly as stated. Be concise — skip routine app-usage and browsing detail unless it changed something.";
      case "hr":
        return "Shape this for an HR / PEOPLE lead. Centre it on people: who was spoken with, hiring and people conversations, commitments made to candidates or staff, and follow-ups owed to people. Keep code and technical detail minimal.";
      default:
        return "";
    }
  }

  /// The "## ERP tasks" section appended after the model's output: one bullet per task
  /// the user touched today, project-tagged like the work bullets. "" when there are none.
  static erpTasksSection(tasks: { host: string; task: ERP.TouchedTask }[]): string {
    if (!tasks.length) return "";
    return "\n## ERP tasks\n" + tasks.map(({ host, task: t }) => "- " + (t.project ? `[[${t.project}]] ` : "") + t.name
      + (t.stage ? ` — ${t.stage}` : "") + (t.deadline ? ` (due ${t.deadline})` : "") + ` {@erp:${host}}\n`).join("");
  }

  private summaryPrompt(report: string, date: Date, projects: string[] = []): string {
    const day = dayStamp(date);
    return `You are generating an end-of-day journal entry for the user, based on raw activity data captured throughout the day:
- Foreground app + window-title samples (every 15s) — shows what was on screen.
- Meetings they recorded today (with the MOM summaries).
- Git activity per project: commits today, uncommitted changes, current branch, recent commit history.
- Claude Code session prompts: the user's actual messages to Claude today, timestamped, with project name.
- Opencode session prompts: the user's actual messages to opencode today, timestamped.
- Still open from before: the open-task list from the previous summary, carried forward (may be absent).
- WhatsApp chats: periodic preview-text snapshots of each chat through the day (name + a short text excerpt), NOT full conversations.
  Who wrote each line: "<chat>: You: …" is a message the USER sent to that chat. "<chat>: <Sender>: …" in a group is from that sender. A line with no sender in a one-to-one chat is from the contact the chat is named after. Never flip these: a "You:" line is the user asking or telling the other person, not the other way round.
- WhatsApp calls: call-log entries (caller, missed/incoming/outgoing, WhatsApp's own time label) — no call content/audio is available unless that call happened to be recorded as a meeting (in which case it shows up under Meetings too).
- Slack messages: the day's messages from channels and DMs the user can see (channel or "DM", sender, text). Their own messages appear under their own Slack name.

The session prompts are the most informative signal: they tell you LITERALLY what bug or feature the user was working on, in their own words. Use them as the spine of the narrative.

What counts as a task for the user (WhatsApp, Slack, meetings) — be strict, the user wants a short list of real asks, not everything that was said:
- A task is a clear request for the USER to do a specific thing ("can you send the deck", "please fix the login bug", "need the invoice by Friday"), from a named person, aimed at the user: a one-to-one chat, or in a group addressed to them by name or replying to them. In a meeting, an Action Item owned by the user ("Me").
- NOT tasks: chit-chat, greetings, FYIs and status updates, questions already answered in the chat, group messages aimed at someone else or at everyone, forwards, links shared without an ask, things the user asked OTHER people to do, ideas and "we should…" with no one agreeing to do it, and anything the user already did.
- WhatsApp data is short preview snapshots, not full conversations. If you can't tell whether something is really an ask for the user, leave it out — a missed vague ask costs less than a list full of noise.
- The same ask seen twice (two snapshots, or a chat and a meeting) is ONE task.
- Only call a task "done" if there's later evidence in the same data (a reply, a relevant commit, a later message) that it was acted on.

${Settings.languageInstruction}
${this.roleGuidance() ? `\n${this.roleGuidance()}\n` : ""}${Settings.userContextBlock ? `\n${Settings.userContextBlock}\n` : ""}
Write a friendly, personal, specific narrative. Not generic ("worked on coding") but specific ("fixed the typing-animation lag bug in Nikxel — diagnosed it as a missing CGEventTap re-enable, then added day-of-week logging").

Date: ${day}

Output this exact Markdown structure:

# ${day} — Day in review

## Summary
2-4 sentences capturing the overall shape of the day: which projects dominated, what specific features/bugs you worked on (use the session-prompt data!), what kind of day it was.

## What you worked on
- Per-feature/bug bullets. Anchor each one to a real ask from the session prompts when possible: "Fixed the typing-linger bug (asked at ~3pm, shipped commit abc123, ~50 line diff)." Group related prompts into one bullet — don't list every prompt verbatim.
- Note both shipped work (commits) and in-flight work (uncommitted diff).
- End each top-level bullet with the time it took, estimated from the session-prompt timestamps, commits and app usage, as "(~1h 20m)" or "(~45m)". This is the only time written on the bullet.

## Meetings
- One bullet per meeting: time, who/what (use the MOM summary if present), key outcome if obvious.
- If none, write "- None today."

## WhatsApp
- Calls: one bullet per call (who, missed/incoming/outgoing, when). If none, write "- No calls today."
- Tasks assigned in chats: one bullet per real task (rules above) — "<Who> asked you to <what> (~<time>) — <done/open>". If none, write "- No tasks assigned today."
- Anything else notable from chats worth a quick mention. If nothing, write "- Nothing else notable."

## Slack
- Only if there is a "Slack messages" section in the data; otherwise leave this whole section out.
- Tasks asked of you: one bullet per real task (rules above) — "<Who> asked you to <what> in <#channel or DM> (~<time>) — <done/open>". If none, write "- No tasks assigned today."
- The main threads or decisions in channels you took part in, briefly. Skip channel chatter you weren't part of.

## Open tasks
- What the user still owes people — short and real. Usually 0-6 items; a long list means you are including things that aren't tasks (rules above).
- Start from "Still open from before": keep an item unless today's data shows it done (a reply, a commit, a message saying it's done) -- then drop it. Also drop a carried item asked more than 7 days ago that nothing in today's data mentions again.
- Add each real task asked of the user today (WhatsApp, Slack, meeting Action Items owned by the user) that isn't done yet. Merge duplicates into one item, keeping the earliest asked-date.
- One short line each, starting with a verb: "<what> — for <who> (asked <weekday or date>) — open". Under ~12 words before the dash. Keep the original asked-date for carried items.
- Only things asked of the user. Never list something the user asked someone else to do, and never add a task the data doesn't show someone asking for.
- If nothing is open, write "- Nothing open."

## Browsing & Reading
- Time in browser/reading apps, summarized ("~45 min in Chrome — mostly docs"). Don't list every URL.

## Other
- Anything else worth flagging: long focus blocks, fragmented mornings, unusual late-night activity, repeated context switches, etc.

Rules:
- Never invent activity not in the data. Inferring is OK ("session prompts mention 'typing lag' and you committed to StateMachine.swift, so you were fixing the typing bug") — flag uncertain inferences.
- When session prompts and git activity disagree, prefer what the session prompts say the user was trying to do.
- Start every top-level bullet in What you worked on, Meetings, Browsing & Reading and Other with one tag from [coding] [shipped] [meeting] [research] [learning] [writing] [review] [planning] [comms] [other], e.g. \`- [research] Compared three OCR libraries…\`. Pick [shipped] for a push, release or deploy.${projects.length ? "\n- After the type tag, add the project the bullet belongs to as `[[<exact name from the Projects list>]] `, only when it clearly belongs to one; otherwise add nothing." : ""}
- Keep any {@…} tag at the end of a meeting bullet exactly as given.
- Output ONLY the Markdown — no preamble, no closing remarks.

---
RAW ACTIVITY DATA:
${report}
${projects.length ? "\nProjects:\n" + projects.map(p => `- ${p}`).join("\n") + "\n" : ""}`;
  }
}

function extractSection(markdown: string, heading: string): string | null {
  let capturing = false;
  const out: string[] = [];
  for (const line of markdown.split("\n")) {
    const t = line.trim();
    if (t.startsWith("## ")) {
      if (capturing) break;
      if (t.slice(3).trim() === heading) { capturing = true; continue; }
    } else if (capturing) {
      out.push(line);
    }
  }
  const joined = out.join("\n").trim();
  return joined === "" ? null : joined;
}

/// Claude Code encodes cwds like "C--Users-nikhil-Desktop-projects-nikxel"
/// (or "-Users-nikhildhanda-..." on a Mac). The last segment is the human
/// project name.
function humanizeClaudeProjectDir(raw: string): string {
  const parts = raw.split("-").filter(p => p !== "");
  return parts[parts.length - 1] ?? raw;
}

/// The WhatsApp logger is another module's; a log it can't read must not
/// take the day report down with it.
function safeReadLog(file: "chats" | "calls", day: Date): any[] {
  try {
    const r = WhatsAppActivityLogger.readLog(file, day);
    return Array.isArray(r) ? r : [];
  } catch {
    return [];
  }
}

/// Queries opencode's SQLite database read-only with node:sqlite, in a worker
/// thread: the query is synchronous and a cold one over a ~1 GB database
/// takes seconds, which the main process can't spend frozen.
function queryOpencode(db: string, day: string): Promise<{ hm: string; sid: string; text: string }[]> {
  const code = `
const { parentPort, workerData } = require("worker_threads");
let rows = [];
try {
  const { DatabaseSync } = require("node:sqlite");
  const db = new DatabaseSync(workerData.db, { readOnly: true });
  try {
    rows = db.prepare(\`
      SELECT strftime('%H:%M', m.time_created/1000, 'unixepoch', 'localtime') AS hm,
             substr(m.session_id, 1, 12) AS sid,
             substr(json_extract(p.data, '$.text'), 1, 300) AS text
      FROM message m
      JOIN part p ON p.message_id = m.id
      WHERE json_extract(m.data, '$.role') = 'user'
        AND json_extract(p.data, '$.type') = 'text'
        AND date(m.time_created/1000, 'unixepoch', 'localtime') = ?
      ORDER BY m.time_created ASC
      LIMIT 80\`).all(workerData.day);
  } finally { db.close(); }
  parentPort.postMessage({ rows });
} catch (e) {
  parentPort.postMessage({ rows: [], error: String(e && e.message || e) });
}
`;
  return new Promise(resolve => {
    let done = false;
    const finish = (rows: { hm: string; sid: string; text: string }[]) => { if (!done) { done = true; resolve(rows); } };
    let w: Worker;
    try {
      w = new Worker(code, { eval: true, workerData: { db, day } });
    } catch (e) {
      diag("DayLogger", `opencode query worker failed to start: ${e}`);
      finish([]);
      return;
    }
    const timer = setTimeout(() => { w.terminate().catch(() => {}); finish([]); }, 60_000);
    w.on("message", (m: { rows: any[]; error?: string }) => {
      clearTimeout(timer);
      if (m.error) diag("DayLogger", `opencode query failed: ${m.error}`);
      finish((m.rows ?? []).filter(r => r && r.text != null)
        .map(r => ({ hm: String(r.hm ?? "?"), sid: String(r.sid ?? ""), text: String(r.text) })));
      w.terminate().catch(() => {});
    });
    w.on("error", e => { clearTimeout(timer); diag("DayLogger", `opencode query worker error: ${e}`); finish([]); });
    w.on("exit", () => { clearTimeout(timer); finish([]); });
  });
}

