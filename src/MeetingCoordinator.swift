import Foundation
import Cocoa
import UserNotifications

class MeetingCoordinator: AudioRecorderDelegate {
    let stateMachine: StateMachine
    let recorder = AudioRecorder()
    let transcriber = Transcriber()
    let momGen = MOMGenerator()
    weak var nikxelView: NikxelView?
    /// What the meeting detector sees right now ("Google Meet", "a WhatsApp call"), nil when nothing.
    var detectedSource: () -> String? = { nil }
    /// What it saw when this recording started: the meeting's source tag (MeetingSource).
    private var startedFrom: String?
    /// Started by a detected call or mic app rather than by the user: these stop themselves when the call does.
    private(set) var autoStarted = false

    /// Set while a recording is being transcribed/summarized. A double-click on
    /// the avatar used to start a fresh recording here, which buried the work in
    /// progress: the .writingMOM animation got clobbered by .recording, the new
    /// (near-empty) recording raised its own "generation failed" alert, and the
    /// two runs overwrote each other's logs.
    /// Meetings whose notes are still being written. A new call can record meanwhile: each recording
    /// has its own files and each summary its own folder, so they don't collide.
    private var processing = 0
    var isProcessing: Bool { processing > 0 }

    var isRecording: Bool { recorder.isRecording }

    init(stateMachine: StateMachine) {
        self.stateMachine = stateMachine
        recorder.delegate = self
        requestNotificationPermission()
    }

    /// `force` comes from the menu bar, which stays unguarded as the deliberate
    /// way to record while a summary is still being written. The avatar's
    /// double-click does not, because that is the accidental path.
    ///
    /// Starting takes 1-2 s (screen capture spin-up) and stopping as long
    /// (teardown + mix), so the avatar switches at once and further toggles are
    /// ignored until the recorder catches up -- otherwise the double-click meant
    /// to stop it landed in that gap and started a second recording.
    /// Starts or stops recording. False when ignored (the recorder hasn't caught up with the last toggle).
    @discardableResult
    func toggleRecording(auto: Bool = false) -> Bool {
        guard !switching else { return false }
        if recorder.isRecording {
            autoStarted = false
            switching = true
            stateMachine.stopRecording()
            nikxelView?.recordingStartedAt = nil
            recorder.stop()
            return true
        }
        switching = true
        autoStarted = auto
        stateMachine.startRecording()
        nikxelView?.recordingStartedAt = CACurrentMediaTime()
        MeetSpeakers.shared.start()
        startedFrom = detectedSource()
        recorder.captureMode = CaptureMode.current
        recorder.start()
        return true
    }

    /// Between a toggle and the recorder confirming it.
    private var switching = false

    func recorderDidStart() {
        cblog("MeetingCoordinator: recording started (\(recorder.captureMode.rawValue), mic muted: \(recorder.isMicMuted))")
        switching = false
        stateMachine.startRecording()
        nikxelView?.recordingStartedAt = CACurrentMediaTime()
    }

    func recorderDidStop(artifacts: RecordingArtifacts?, error: Error?) {
        switching = false
        autoStarted = false
        let meet = MeetSpeakers.shared.stop()
        stateMachine.stopRecording()
        nikxelView?.recordingStartedAt = nil

        if let error = error {
            cblog("MeetingCoordinator: couldn't record — \(error.localizedDescription)")
            DispatchQueue.main.async {
                self.nikxelView?.showCard(
                    icon: "⚠️",
                    title: "Couldn't record",
                    lines: [String(error.localizedDescription.prefix(160)),
                            "Tap to allow screen recording, switch Nikxel on, then choose Quit & Reopen."],
                    kind: .error,
                    lifetime: .infinity,
                    action: { Permissions.request(["ScreenCapture"]) })
            }
            return
        }

        guard let artifacts = artifacts else {
            cblog("MeetingCoordinator: recording produced no audio file")
            notify(title: "Recording failed", body: "No audio file produced.")
            return
        }

        let startedAt = recorder.startedAt ?? Date()
        let durationSec = max(1, Int(Date().timeIntervalSince(startedAt)))

        processing += 1
        if !recorder.isRecording { stateMachine.startWritingMOM() }
        switch artifacts {
        case .merged(let audioURL):
            runNotesPipeline(audioURL: audioURL, startedAt: startedAt, durationSec: durationSec)
        case .split(let mic, let sys):
            runMeetingPipeline(micURL: mic, sysURL: sys, startedAt: startedAt, durationSec: durationSec, meet: meet, from: startedFrom)
        }
    }

    func recorderHearsNothing(micMuted: Bool) {
        DispatchQueue.main.async {
            self.nikxelView?.showCard(
                icon: "🔇",
                title: "Nikxel can't hear this call",
                lines: micMuted
                    ? ["No sound from the call for 90 seconds, and your mic is muted in Nikxel.",
                       "If people are talking, play the call on this Mac, or unmute the mic in the menu bar."]
                    : ["No sound from the call or your mic for 90 seconds.",
                       "If people are talking, stop and start the recording again (⌘R in the menu bar)."],
                kind: .warning,
                lifetime: 30)
        }
    }

    /// Words a whisper .srt/.txt actually heard: no timestamps, cue numbers,
    /// or [BLANK_AUDIO] / (music) tags. For the logs.
    /// A transcript too thin for the recording -- under 2 words a minute over
    /// more than 2 minutes -- is whisper having failed, not a silent meeting.
    /// Its audio is kept rather than deleted, so it can be transcribed again.
    static func looksStuck(words: Int, durationSec: Int) -> Bool {
        durationSec >= 120 && words * 30 < durationSec
    }

    /// How the transcript came out (TranscriptHealth), next to the
    /// recorder's sound stats in chatbot.log: a loop or a silent track shows here.
    static func logHealth(_ track: String, _ url: URL?) {
        guard let url, let text = try? String(contentsOf: url, encoding: .utf8) else { return }
        cblog("MeetingCoordinator: \(track) transcript — \(TranscriptHealth.describe(text)) (\(url.lastPathComponent))")
    }

    static func spokenWords(_ url: URL?) -> Int {
        guard let url = url, let text = try? String(contentsOf: url, encoding: .utf8) else { return 0 }
        return text.components(separatedBy: .newlines)
            .filter { !$0.contains("-->") && Int($0.trimmingCharacters(in: .whitespaces)) == nil }
            .joined(separator: " ")
            .replacingOccurrences(of: #"\[[^\]]*\]|\([^)]*\)"#, with: " ", options: .regularExpression)
            .split(whereSeparator: { $0.isWhitespace }).count
    }

    // MARK: - Notes pipeline

    private func runNotesPipeline(audioURL: URL, startedAt: Date, durationSec: Int) {
        transcriber.transcribe(audioURL: audioURL, outputFormat: .txt) { [weak self] result in
            guard let self = self else { return }
            switch result {
            case .failure(let err):
                self.reportTranscribeFailure(err)
            case .success(let txtURL):
                cblog("MeetingCoordinator: transcribed — \(Self.spokenWords(txtURL)) words")
                Self.logHealth("notes", txtURL)
                guard let text = try? String(contentsOf: txtURL, encoding: .utf8) else {
                    self.reportTranscribeFailure(Transcriber.TranscriberError.failed("could not read transcript at \(txtURL.path)"))
                    return
                }
                if Self.looksStuck(words: Self.spokenWords(txtURL), durationSec: durationSec) {
                    cblog("MeetingCoordinator: transcript nearly empty for \(durationSec / 60) min")
                }
                // Only the transcript and summary are kept, never the audio.
                try? FileManager.default.removeItem(at: audioURL)
                self.generate(transcript: text, mode: .notes, startedAt: startedAt, durationSec: durationSec, source: "")
            }
        }
    }

    // MARK: - Meeting pipeline

    private func runMeetingPipeline(micURL: URL?, sysURL: URL, startedAt: Date, durationSec: Int, meet: MeetSpeakers.Result, from: String?) {
        let group = DispatchGroup()
        var micSRT: URL?
        var sysSRT: URL?
        var firstError: Error?

        group.enter()
        transcriber.transcribe(audioURL: sysURL, outputFormat: .srt) { result in
            switch result {
            case .success(let url): sysSRT = url
            case .failure(let err): if firstError == nil { firstError = err }
            }
            group.leave()
        }
        if let micURL = micURL {
            group.enter()
            transcriber.transcribe(audioURL: micURL, outputFormat: .srt) { result in
                switch result {
                case .success(let url): micSRT = url
                case .failure(let err): if firstError == nil { firstError = err }
                }
                group.leave()
            }
        }

        group.notify(queue: .global(qos: .userInitiated)) { [weak self] in
            guard let self = self else { return }
            cblog("MeetingCoordinator: transcribed — call: \(sysSRT == nil ? "failed" : "\(Self.spokenWords(sysSRT)) words"), mic: \(micURL == nil ? "none" : micSRT == nil ? "failed" : "\(Self.spokenWords(micSRT)) words")")
            Self.logHealth("call", sysSRT)
            Self.logHealth("mic", micSRT)
            if let err = firstError, sysSRT == nil && micSRT == nil {
                self.reportTranscribeFailure(err)
                return
            }
            let merged = Self.meetHeader(meet, at: startedAt)
                + TwinProfile.correct(TranscriptMerger.merge(micSRT: micSRT, sysSRT: sysSRT, speakers: meet.spans.filter { !Self.isMe($0.name) }))
            if Self.looksStuck(words: Self.spokenWords(sysSRT) + Self.spokenWords(micSRT), durationSec: durationSec) {
                cblog("MeetingCoordinator: transcript nearly empty for \(durationSec / 60) min; model \(WhisperModel.installedPath().map { URL(fileURLWithPath: $0).lastPathComponent } ?? "none"), " +
                      "language \(NikxelSettings.transcriptionLanguage)")
            }
            // Only the transcript and summary are kept, never the audio.
            let fm = FileManager.default
            if let url = micURL { try? fm.removeItem(at: url) }
            try? fm.removeItem(at: sysURL)
            // Recording a WhatsApp voice note holds the mic like a call: with nothing from the other side, it's a note.
            let voiceNote = MeetingSource.isVoiceNote(detected: from, callWords: Self.spokenWords(sysSRT))
            if voiceNote { cblog("MeetingCoordinator: a WhatsApp voice note, filed under notes") }
            self.generate(transcript: merged, mode: voiceNote ? .notes : .meeting, startedAt: startedAt, durationSec: durationSec,
                          source: voiceNote ? "Voice note" : MeetingSource.label(detected: from))
        }
    }

    /// "[Google Meet]" lines listing who joined, with emails from the invite. The summary prompt treats
    /// them as fact. Starts with `account: <email>` when a calendar event matched: the Meet code's
    /// event, or for Zoom/Teams (no code) the event running at `date`. Empty when neither applies.
    /// Blocks on the calendar; call off main.
    static func meetHeader(_ meet: MeetSpeakers.Result, at date: Date) -> String {
        var account: String?, emails: [String: String] = [:]
        if let code = meet.code { (account, emails) = MeetSpeakers.emails(code: code, around: date) }
        else { account = MeetSpeakers.account(at: date) }
        let acct = account.map { "account: \($0)\n" } ?? ""
        guard meet.code != nil, !meet.names.isEmpty else { return acct.isEmpty ? "" : acct + "\n" }
        let people = meet.names.map { name -> String in
            if isMe(name) { return "\(name) (Me)" }
            return MeetSpeakers.email(for: name, in: emails).map { "\(name) <\($0)>" } ?? name
        }
        return acct + "[Google Meet] Joined: \(people.joined(separator: ", "))\n"
            + "[Google Meet] \"Others\" lines are labelled with whoever Meet showed talking at that moment.\n\n"
    }

    /// The tile that is the user's own: same first name as Nikxel's setting.
    static func isMe(_ name: String) -> Bool {
        let mine = NikxelSettings.userName.split(separator: " ").first?.lowercased() ?? ""
        return !mine.isEmpty && name.split(separator: " ").first?.lowercased() == mine
    }

    // MARK: - Shared generate step

    /// `source`: the Library tag ("" for none).
    private func generate(transcript: String, mode: CaptureMode, startedAt: Date, durationSec: Int, source: String) {
        momGen.generate(transcript: transcript, mode: mode, startedAt: startedAt, durationSec: durationSec) { [weak self] result in
            guard let self = self else { return }
            DispatchQueue.main.async {
                switch result {
                case .failure(let err):
                    self.processing = max(0, self.processing - 1)
                    self.stateMachine.endWritingMOM()
                    // A card rather than a modal: a failure here costs nothing
                    // -- the transcript was written before generation ran and
                    // "Regenerate Unfinished Summary" picks it back up -- so
                    // stealing focus mid-work is the wrong trade. It stays put
                    // until clicked, and clicking opens the run's logs.
                    self.showFailureCard(
                        title: mode == .notes ? "Couldn't write your notes" : "Couldn't write the minutes",
                        error: err,
                        hint: "Your transcript is saved — menu bar → Regenerate Unfinished Summary.")
                case .success(let outURL):
                    self.processing = max(0, self.processing - 1)
                    MeetingSource.set(source, stamp: NoteName.stamp(outURL.deletingPathExtension().lastPathComponent))
                    LibrarySync.soon()   // on your other devices too
                    // endWritingMOM first: .writingMOM is sticky in setState,
                    // so triggerMomReady would be swallowed while it's held.
                    self.stateMachine.endWritingMOM()
                    self.stateMachine.triggerMomReady()
                    let title = mode == .notes ? "Notes ready" : "MOM ready"
                    self.notify(title: title, body: outURL.lastPathComponent, openOnTap: outURL)
                    self.showReadyCard(mode: mode, outURL: outURL)
                    // Meetings only -- a lecture or podcast has no owners and
                    // nothing to put in anyone's calendar. No-ops unless the
                    // user has connected Google, and always asks first.
                    if mode == .meeting {
                        GoogleSync.offer(noteURL: outURL)
                        // Learn from what the user said. Blocking LLM call, so
                        // off main; distill swallows its own failures.
                        DispatchQueue.global(qos: .utility).async {
                            TwinDistiller.distill(meetingSelfLines: TwinProfile.selfLines(fromTranscript: transcript),
                                                  sentMessages: TwinProfile.recentSentMessages(), daySummary: "",
                                                  runPrompt: { try self.momGen.runPrompt($0, kind: $1) })
                        }
                    }
                }
            }
        }
    }

    private func reportTranscribeFailure(_ err: Error) {
        DispatchQueue.main.async {
            self.processing = max(0, self.processing - 1)
            self.stateMachine.endWritingMOM()
            self.showFailureCard(title: "Couldn't transcribe the recording",
                                 error: err,
                                 hint: "Check that whisper is installed and working in a terminal.")
        }
    }

    // MARK: - Cards

    /// "MOM ready" with the note's own action items as bullets -- the first
    /// thing anyone opens the note for, so it goes straight on the card.
    /// Reuses GoogleSync's parser rather than a second one.
    private func showReadyCard(mode: CaptureMode, outURL: URL) {
        let mdURL = outURL.pathExtension.lowercased() == "md"
            ? outURL
            : outURL.deletingPathExtension().appendingPathExtension("md")
        let md = (try? String(contentsOf: mdURL, encoding: .utf8)) ?? ""

        var lines: [String] = []
        if mode == .meeting {
            lines = GoogleSync.parseActionItems(md).prefix(3).map(\.title)
            if lines.isEmpty { lines = ["No tasks came out of this one."] }
        } else {
            lines = Self.firstBullets(in: GoogleSync.section(md, heading: "Key Points"), limit: 3)
            if lines.isEmpty { lines = [mdURL.lastPathComponent] }
        }

        nikxelView?.showCard(
            icon: "📄",
            title: mode == .notes ? "Notes ready" : "Minutes ready",
            lines: lines,
            bulleted: true,
            kind: .success,
            lifetime: 25,
            action: { NSWorkspace.shared.openFile(outURL) })
        if mode == .meeting { Automations.shared.fire("meeting", file: mdURL) }
    }

    private func showFailureCard(title: String, error: Error, hint: String) {
        // Agent errors carry a "Logs: /path" tail; pull it out so tapping the
        // card lands somewhere useful, and keep it out of the visible text.
        let full = "\(error)"
        var logPath: String?
        if let r = full.range(of: "Logs: ") {
            logPath = String(full[r.upperBound...])
                .components(separatedBy: .newlines).first?
                .trimmingCharacters(in: .whitespaces)
        }
        let reason = full.components(separatedBy: "\n")
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .first { !$0.isEmpty && !$0.hasPrefix("Logs: ") } ?? "Unknown error."
        cblog("MeetingCoordinator: \(title) — \(String(full.prefix(300)).replacingOccurrences(of: "\n", with: " | "))")

        nikxelView?.showCard(
            icon: "⚠️",
            title: title,
            lines: [String(reason.prefix(160)), hint],
            kind: .error,
            lifetime: .infinity,   // stays until clicked
            action: {
                if let p = logPath { NSWorkspace.shared.open(URL(fileURLWithPath: p)) }
            })
    }

    /// Leading "- " / "* " bullets from a Markdown section, trimmed of inline
    /// markers, for the notes card.
    static func firstBullets(in section: String, limit: Int) -> [String] {
        var out: [String] = []
        for raw in section.components(separatedBy: .newlines) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            guard line.hasPrefix("- ") || line.hasPrefix("* ") else { continue }
            let text = String(line.dropFirst(2))
                .replacingOccurrences(of: "**", with: "")
                .replacingOccurrences(of: "`", with: "")
                .trimmingCharacters(in: .whitespaces)
            guard !text.isEmpty, text.lowercased() != "none." , text.lowercased() != "none" else { continue }
            out.append(text)
            if out.count == limit { break }
        }
        return out
    }

    // MARK: - Notifications

    private func requestNotificationPermission() {
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, _ in }
    }

    private func notify(title: String, body: String, openOnTap: URL? = nil) {
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        if let url = openOnTap {
            content.userInfo = ["openPath": url.path]
        }
        let req = UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil)
        UNUserNotificationCenter.current().add(req, withCompletionHandler: nil)
    }
}
