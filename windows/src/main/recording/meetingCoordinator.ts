import * as fs from "fs";
import * as path from "path";
import { Notification } from "electron";
import { StateMachine } from "../core/stateMachine";
import { CaptureMode, Settings } from "../core/settings";
import { ui } from "../core/ui";
import { bus } from "../core/bus";
import { diag } from "../core/diag";
import { openFile, openUrl } from "../core/open";
import { AudioRecorder, AudioRecorderDelegate, RecorderError, RecordingArtifacts } from "./audioRecorder";
import { Transcriber, TranscriberError } from "./transcriber";
import * as TranscriptHealth from "./transcriptHealth";
import { TranscriptMerger } from "./transcriptMerger";
import { MOMGenerator } from "./momGenerator";
import { MeetResult, MeetSpeakers } from "./meetSpeakers";
import { TwinDistiller } from "../system/twinDistiller";
import { TwinProfile } from "../system/twinProfile";
import { GoogleSync } from "../google/googleSync";
import { Automations } from "../system/automations";
import * as MeetingSource from "../system/meetingSource";
import * as LibrarySync from "../system/librarySync";
import * as NoteName from "../system/noteName";

/// Port of MeetingCoordinator.swift.

export class MeetingCoordinator implements AudioRecorderDelegate {
  readonly recorder = new AudioRecorder();
  readonly transcriber = new Transcriber();
  readonly momGen = new MOMGenerator();
  /// What the meeting detector sees right now ("Google Meet", "a WhatsApp call"), null when nothing.
  detectedSource: () => string | null = () => null;
  /// What it saw when this recording started: the meeting's source tag (MeetingSource).
  private startedFrom: string | null = null;
  /// Started by a detected call or mic app rather than by the user: these stop themselves when the call does.
  autoStarted = false;

  /// Set while a recording is being transcribed/summarized. A double-click on
  /// the avatar used to start a fresh recording here, which buried the work in
  /// progress: the writingMOM animation got clobbered by recording, the new
  /// (near-empty) recording raised its own "generation failed" alert, and the
  /// two runs overwrote each other's logs.
  /// Meetings whose notes are still being written. A new call can record meanwhile: each recording
  /// has its own files and each summary its own folder, so they don't collide.
  private processing = 0;
  get isProcessing(): boolean { return this.processing > 0; }

  get isRecording(): boolean { return this.recorder.isRecording; }

  /// Between a toggle and the recorder confirming it.
  private switching = false;

  /// Shown notifications, held so they aren't garbage-collected before the
  /// user clicks them (Electron drops the click handler with the object).
  private notifications = new Set<Notification>();

  constructor(readonly stateMachine: StateMachine) {
    this.recorder.delegate = this;
  }

  /// `force` comes from the tray menu, which stays unguarded as the deliberate
  /// way to record while a summary is still being written. The avatar's
  /// double-click does not, because that is the accidental path.
  ///
  /// Starting takes a moment (capture spin-up) and stopping as long
  /// (teardown + closing the files), so the avatar switches at once and
  /// further toggles are ignored until the recorder catches up -- otherwise
  /// the double-click meant to stop it landed in that gap and started a
  /// second recording.
  /// Starts or stops recording. False when ignored (the recorder hasn't caught up with the last toggle).
  toggleRecording(auto = false): boolean {
    if (this.switching) return false;
    if (this.recorder.isRecording) {
      this.autoStarted = false;
      this.switching = true;
      this.stateMachine.stopRecording();
      ui.setRecordingStartedAt(null);
      this.recorder.stop();
      bus.emit("menuChanged");
      return true;
    }
    this.switching = true;
    this.autoStarted = auto;
    this.stateMachine.startRecording();
    ui.setRecordingStartedAt(Date.now());
    MeetSpeakers.shared.start();
    this.startedFrom = this.detectedSource();
    this.recorder.captureMode = Settings.captureMode;
    this.recorder.start();
    return true;
  }

  recorderDidStart(): void {
    diag("MeetingCoordinator", `recording started (${this.recorder.captureMode}, mic muted: ${this.recorder.isMicMuted})`);
    this.switching = false;
    this.stateMachine.startRecording();
    ui.setRecordingStartedAt(Date.now());
    bus.emit("menuChanged");
  }

  recorderMicUnavailable(reason: string, blocked: boolean): void {
    ui.showCard({
      icon: "🎙️",
      title: "Recording without your microphone",
      lines: blocked
        ? [reason, "Tap to allow microphone access for desktop apps in Settings. Your next recording will pick it up."]
        : [reason, "Recording system audio only."],
      kind: "warning",
      lifetime: blocked ? Infinity : 20,
      action: blocked ? () => openUrl("ms-settings:privacy-microphone") : undefined,
    });
  }

  recorderHearsNothing(micMuted: boolean): void {
    ui.showCard({
      icon: "🔇",
      title: "Nikxel can't hear this call",
      lines: micMuted
        ? ["No sound from the call for 90 seconds, and your mic is muted in Nikxel.",
          "If people are talking, play the call on this PC, or unmute the mic."]
        : ["No sound from the call or your mic for 90 seconds.",
          "If people are talking, stop and start the recording again."],
      kind: "warning",
      lifetime: 30,
    });
  }

  /// Words a whisper .srt/.txt actually heard: no timestamps, cue numbers,
  /// or [BLANK_AUDIO] / (music) tags. For the logs.
  /// A transcript too thin for the recording -- under 2 words a minute over
  /// more than 2 minutes -- is whisper having failed, not a silent meeting.
  /// Its audio is kept rather than deleted, so it can be transcribed again.
  /// Port of MeetingCoordinator.looksStuck.
  static looksStuck(words: number, durationSec: number): boolean {
    return durationSec >= 120 && words * 30 < durationSec;
  }

  /// How the transcript came out (TranscriptHealth), next to the recorder's
  /// sound stats in the log: a loop or a silent track shows here.
  static logHealth(track: string, file: string | null): void {
    if (!file) return;
    let text: string;
    try { text = fs.readFileSync(file, "utf8"); } catch { return; }
    diag("MeetingCoordinator", `${track} transcript — ${TranscriptHealth.describe(text)} (${path.basename(file)})`);
  }

  static spokenWords(file: string | null): number {
    if (!file) return 0;
    let text: string;
    try { text = fs.readFileSync(file, "utf8"); } catch { return 0; }
    return text.split(/\r?\n/)
      .filter(l => !l.includes("-->") && !/^\s*\d+\s*$/.test(l))
      .join(" ")
      .replace(/\[[^\]]*\]|\([^)]*\)/g, " ")
      .split(/\s+/).filter(Boolean).length;
  }

  recorderDidStop(artifacts: RecordingArtifacts | null, error: Error | null): void {
    this.switching = false;
    this.autoStarted = false;
    const meet = MeetSpeakers.shared.stop();
    this.stateMachine.stopRecording();
    ui.setRecordingStartedAt(null);
    bus.emit("menuChanged");

    if (error) {
      diag("MeetingCoordinator", `couldn't record: ${error.message}`);
      this.showRecordErrorCard(error);
      return;
    }

    if (!artifacts) {
      diag("MeetingCoordinator", "recording produced no audio file");
      this.notify("Recording failed", "No audio file produced.");
      return;
    }

    const startedAt = this.recorder.startedAt ?? new Date();
    const durationSec = Math.max(1, Math.trunc((Date.now() - startedAt.getTime()) / 1000));

    this.processing++;
    if (!this.recorder.isRecording) this.stateMachine.startWritingMOM();
    if (artifacts.kind === "merged") {
      void this.runNotesPipeline(artifacts.path, startedAt, durationSec);
    } else {
      void this.runMeetingPipeline(artifacts.mic, artifacts.sys, startedAt, durationSec, meet, this.startedFrom);
    }
  }

  /// The Mac pointed at the Screen Recording grant here. Windows needs no
  /// grant for loopback audio, so the likely causes are no output device or
  /// the capture being refused; point at the matching Settings page.
  private showRecordErrorCard(error: Error): void {
    const name = error instanceof RecorderError ? error.errorName : error.name;
    const refused = name === "NotAllowedError" || name === "SecurityError";
    const page = refused ? "ms-settings:privacy" : "ms-settings:sound";
    const hint = refused
      ? "Windows refused to share the computer's audio. Tap to check privacy settings, then try again."
      : "Tap to check your sound output device in Settings, then try again.";
    ui.showCard({
      icon: "⚠️",
      title: "Couldn't record",
      lines: [error.message.slice(0, 160), hint],
      kind: "error",
      lifetime: Infinity,
      action: () => openUrl(page),
    });
  }

  // MARK: - Notes pipeline

  private async runNotesPipeline(audioPath: string, startedAt: Date, durationSec: number): Promise<void> {
    let text: string, txtPath: string;
    try {
      txtPath = await this.transcriber.transcribe(audioPath, "txt");
      diag("MeetingCoordinator", `transcribed — ${MeetingCoordinator.spokenWords(txtPath)} words`);
      MeetingCoordinator.logHealth("notes", txtPath);
      try { text = await fs.promises.readFile(txtPath, "utf8"); }
      catch { throw new TranscriberError("failed", `could not read transcript at ${txtPath}`); }
    } catch (e) {
      this.reportTranscribeFailure(e);
      return;
    }
    if (MeetingCoordinator.looksStuck(MeetingCoordinator.spokenWords(txtPath), durationSec)) {
      diag("MeetingCoordinator", `transcript nearly empty for ${Math.round(durationSec / 60)} min`);
    }
    // Only the transcript and summary are kept, never the audio.
    fs.promises.rm(audioPath, { force: true }).catch(() => {});
    await this.generate(text, "notes", startedAt, durationSec, "");
  }

  // MARK: - Meeting pipeline

  private async runMeetingPipeline(micPath: string | null, sysPath: string, startedAt: Date, durationSec: number, meet: MeetResult, from: string | null): Promise<void> {
    // Both tracks transcribe at once; one failing still leaves the other.
    const [sys, mic] = await Promise.allSettled([
      this.transcriber.transcribe(sysPath, "srt"),
      micPath ? this.transcriber.transcribe(micPath, "srt") : Promise.resolve(null),
    ]);
    const sysSRT = sys.status === "fulfilled" ? sys.value : null;
    const micSRT = mic.status === "fulfilled" ? mic.value : null;
    const firstError = sys.status === "rejected" ? sys.reason : mic.status === "rejected" ? mic.reason : null;
    const words = (p: string | null, ok: boolean) => !ok ? "failed" : `${MeetingCoordinator.spokenWords(p)} words`;
    diag("MeetingCoordinator", `transcribed — call: ${words(sysSRT, sys.status === "fulfilled")}, mic: ${micPath ? words(micSRT, mic.status === "fulfilled") : "none"}`);
    MeetingCoordinator.logHealth("call", sysSRT);
    MeetingCoordinator.logHealth("mic", micSRT);
    if (firstError && !sysSRT && !micSRT) {
      this.reportTranscribeFailure(firstError);
      return;
    }
    const merged = (await MeetingCoordinator.meetHeader(meet, startedAt))
      + TwinProfile.correct(TranscriptMerger.merge(micSRT, sysSRT, meet.spans.filter(s => !MeetingCoordinator.isMe(s.name))));
    if (MeetingCoordinator.looksStuck(MeetingCoordinator.spokenWords(sysSRT) + MeetingCoordinator.spokenWords(micSRT), durationSec)) {
      diag("MeetingCoordinator", `transcript nearly empty for ${Math.round(durationSec / 60)} min; language ${Settings.transcriptionLanguage}`);
    }
    // Only the transcript and summary are kept, never the audio.
    if (micPath) fs.promises.rm(micPath, { force: true }).catch(() => {});
    fs.promises.rm(sysPath, { force: true }).catch(() => {});
    // Recording a WhatsApp voice note holds the mic like a call: with nothing from the other side, it's a note.
    const voiceNote = MeetingSource.isVoiceNote(from, MeetingCoordinator.spokenWords(sysSRT));
    if (voiceNote) diag("MeetingCoordinator", "a WhatsApp voice note, filed under notes");
    await this.generate(merged, voiceNote ? "notes" : "meeting", startedAt, durationSec, voiceNote ? "Voice note" : MeetingSource.label(from));
  }

  /// "[Google Meet]" lines listing who joined, with emails from the invite. The summary prompt treats
  /// them as fact. Starts with `account: <email>` when a calendar event matched: the Meet code's
  /// event, or for Zoom/Teams (no code) the event running at `date`. Empty when neither applies.
  static async meetHeader(meet: MeetResult, date: Date): Promise<string> {
    let account: string | null = null, emails: Record<string, string> = {};
    if (meet.code !== null) ({ account, emails } = await MeetSpeakers.emails(meet.code, date));
    else account = await MeetSpeakers.account(date);
    const acct = account ? `account: ${account}\n` : "";
    if (meet.code === null || meet.names.length === 0) return acct ? acct + "\n" : "";
    const people = meet.names.map(name => {
      if (MeetingCoordinator.isMe(name)) return `${name} (Me)`;
      const email = MeetSpeakers.email(name, emails);
      return email ? `${name} <${email}>` : name;
    });
    return acct + `[Google Meet] Joined: ${people.join(", ")}\n`
      + `[Google Meet] "Others" lines are labelled with whoever Meet showed talking at that moment.\n\n`;
  }

  /// The tile that is the user's own: same first name as Nikxel's setting.
  static isMe(name: string): boolean {
    const first = (s: string) => (s.trim().split(/\s+/)[0] ?? "").toLowerCase();
    const mine = first(Settings.userName);
    return mine !== "" && first(name) === mine;
  }

  // MARK: - Shared generate step

  /// `source`: the Library tag ("" for none).
  private async generate(transcript: string, mode: CaptureMode, startedAt: Date, durationSec: number, source: string): Promise<void> {
    let outPath: string;
    try {
      outPath = await this.momGen.generate(transcript, mode, startedAt, durationSec);
    } catch (err) {
      this.processing = Math.max(0, this.processing - 1);
      this.stateMachine.endWritingMOM();
      // A card rather than a modal: a failure here costs nothing -- the
      // transcript was written before generation ran and "Regenerate
      // Unfinished Summary" picks it back up -- so stealing focus mid-work
      // is the wrong trade. It stays put until clicked, and clicking opens
      // the run's logs.
      this.showFailureCard(
        mode === "notes" ? "Couldn't write your notes" : "Couldn't write the minutes",
        err,
        "Your transcript is saved — tray menu → Regenerate Unfinished Summary.");
      return;
    }
    this.processing = Math.max(0, this.processing - 1);
    MeetingSource.set(source, NoteName.stamp(path.basename(outPath, path.extname(outPath))));
    LibrarySync.soon();   // on your other devices too
    // endWritingMOM first: writingMOM is sticky in setState, so
    // triggerMomReady would be swallowed while it's held.
    this.stateMachine.endWritingMOM();
    this.stateMachine.triggerMomReady();
    this.notify(mode === "notes" ? "Notes ready" : "MOM ready", path.basename(outPath), outPath);
    this.showReadyCard(mode, outPath);
    // Meetings only -- a lecture or podcast has no owners and nothing to put
    // in anyone's calendar. No-ops unless the user has connected Google, and
    // always asks first.
    if (mode === "meeting") {
      GoogleSync.offer(outPath).catch(e => diag("MeetingCoordinator", `GoogleSync.offer failed: ${e}`));
      // Learn from what the user said; fire-and-forget, distill swallows its own failures.
      TwinDistiller.distill(TwinProfile.selfLines(transcript), TwinProfile.recentSentMessages(), "",
        (p, k) => this.momGen.runPrompt(p, k))
        .catch(e => diag("MeetingCoordinator", `twin distill failed: ${e}`));
    }
  }

  private reportTranscribeFailure(err: unknown): void {
    this.processing = Math.max(0, this.processing - 1);
    this.stateMachine.endWritingMOM();
    this.showFailureCard("Couldn't transcribe the recording", err,
      "Check that whisper is installed — Setup → Transcription tools.");
  }

  // MARK: - Cards

  /// "MOM ready" with the note's own action items as bullets -- the first
  /// thing anyone opens the note for, so it goes straight on the card.
  /// Reuses GoogleSync's parser rather than a second one.
  private showReadyCard(mode: CaptureMode, outPath: string): void {
    const mdPath = path.extname(outPath).toLowerCase() === ".md"
      ? outPath
      : path.join(path.dirname(outPath), `${path.basename(outPath, path.extname(outPath))}.md`);
    let md = "";
    try { md = fs.readFileSync(mdPath, "utf8"); } catch { /* card falls back below */ }

    let lines: string[];
    if (mode === "meeting") {
      lines = GoogleSync.parseActionItems(md).slice(0, 3).map(a => a.title);
      if (lines.length === 0) lines = ["No tasks came out of this one."];
    } else {
      lines = MeetingCoordinator.firstBullets(GoogleSync.section(md, "Key Points"), 3);
      if (lines.length === 0) lines = [path.basename(mdPath)];
    }

    ui.showCard({
      icon: "📄",
      title: mode === "notes" ? "Notes ready" : "Minutes ready",
      lines,
      bulleted: true,
      kind: "success",
      lifetime: 25,
      action: () => { void openFile(outPath); },
    });
    if (mode === "meeting") Automations.fire("meeting", mdPath);
  }

  private showFailureCard(title: string, error: unknown, hint: string): void {
    // Agent errors carry a "Logs: <path>" tail; pull it out so tapping the
    // card lands somewhere useful, and keep it out of the visible text.
    const full = error instanceof Error ? error.message : String(error);
    let logPath: string | null = null;
    const at = full.indexOf("Logs: ");
    if (at >= 0) logPath = full.slice(at + 6).split(/\r?\n/)[0].trim() || null;
    const reason = full.split("\n").map(l => l.trim()).find(l => l !== "" && !l.startsWith("Logs: ")) ?? "Unknown error.";
    diag("MeetingCoordinator", `${title}: ${full}`);

    ui.showCard({
      icon: "⚠️",
      title,
      lines: [reason.slice(0, 160), hint],
      kind: "error",
      lifetime: Infinity,   // stays until clicked
      action: () => { if (logPath) void openFile(logPath); },
    });
  }

  /// Leading "- " / "* " bullets from a Markdown section, trimmed of inline
  /// markers, for the notes card.
  static firstBullets(section: string, limit: number): string[] {
    const out: string[] = [];
    for (const raw of section.split(/\r?\n/)) {
      const line = raw.trim();
      if (!line.startsWith("- ") && !line.startsWith("* ")) continue;
      const text = line.slice(2).replace(/\*\*/g, "").replace(/`/g, "").trim();
      if (!text || text.toLowerCase() === "none." || text.toLowerCase() === "none") continue;
      out.push(text);
      if (out.length === limit) break;
    }
    return out;
  }

  // MARK: - Notifications

  /// Windows toast. Clicking it opens the note, as the Mac's did.
  private notify(title: string, body: string, openOnTap?: string): void {
    if (!Notification.isSupported()) return;
    const n = new Notification({ title, body });
    this.notifications.add(n);
    const release = () => { this.notifications.delete(n); };
    n.on("click", () => { if (openOnTap) void openFile(openOnTap); release(); });
    n.on("close", release);
    n.on("failed", release);
    // Toasts go to Action Center and can be clicked hours later; let go eventually.
    setTimeout(release, 6 * 60 * 60 * 1000).unref?.();
    n.show();
  }
}
