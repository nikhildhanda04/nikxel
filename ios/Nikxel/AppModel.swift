import ActivityKit
import AVFoundation
import BackgroundTasks
import Foundation
import Observation
import Speech
import UIKit
import UserNotifications

/// A speech card above the avatar (the Mac's NikxelCard): one at a time, newest wins.
/// Ready cards fade; failures stay until tapped, because a failure shouldn't scroll past unseen.
struct Bubble: Identifiable, Equatable {
    enum Kind { case ready, info, failure }
    enum Action: Equatable { case openNote(URL), openLibrary, openSettings, retry(String) }
    let id = UUID()
    var kind: Kind
    var icon: String
    var title: String
    var body: String = ""
    var action: Action?
    var seconds: Double? = 25
}

enum AppTab: Hashable { case home, library, chat, today, settings }

@MainActor @Observable
final class AppModel {
    static let shared = AppModel()

    let recorder = Recorder()
    let library = Library.shared
    let settings = Settings.shared

    var tab: AppTab = .home
    var openNote: Note?
    private(set) var bubble: Bubble?
    /// Job id → what it's doing now, for the avatar's card and the Library rows.
    private(set) var status: [String: String] = [:]
    private(set) var progress: [String: Double] = [:]
    private var transient: (pose: AvatarPose, until: Date)?
    private var currentStamp: String?
    private var currentMode: CaptureMode = .meeting
    private var activity: Activity<RecordingActivityAttributes>?
    private var bubbleTask: Task<Void, Never>?
    private var bgTasks: [String: BGContinuedProcessingTask] = [:]

    var isRecording: Bool { recorder.isRecording }
    var isBusy: Bool { !status.isEmpty }

    /// What the avatar is doing right now, in the Mac's priority order.
    var pose: AvatarPose {
        if recorder.isRecording { return .recording }
        if let t = transient, t.until > Date() { return t.pose }
        if bubble?.kind == .failure { return .alert }
        if isBusy { return .typing }
        return .idle
    }

    func flash(_ pose: AvatarPose, for seconds: Double = 2) {
        transient = (pose, Date().addingTimeInterval(seconds))
        Task { try? await Task.sleep(for: .seconds(seconds + 0.05)); if transient?.until ?? .distantPast <= Date() { transient = nil } }
    }

    func say(_ b: Bubble) {
        bubble = b
        bubbleTask?.cancel()
        if let s = b.seconds {
            let id = b.id
            bubbleTask = Task { try? await Task.sleep(for: .seconds(s)); if bubble?.id == id { bubble = nil } }
        }
    }

    func dismissBubble() { bubble = nil }

    func tapBubble() {
        guard let b = bubble else { return }
        bubble = nil
        switch b.action {
        case .openNote(let url):
            library.reload()
            if let n = library.note(at: url) { tab = .library; openNote = n }
        case .openLibrary: tab = .library
        case .openSettings: tab = .settings
        case .retry(let id): if let j = library.jobs.first(where: { $0.id == id }) { Task { await process(j) } }
        case nil: break
        }
    }

    // MARK: Recording

    func startRecording(mode: CaptureMode? = nil) async {
        guard !recorder.isRecording else { return }
        let mode = mode ?? settings.captureMode
        guard await AVAudioApplication.requestRecordPermission() else {
            say(Bubble(kind: .failure, icon: "mic.slash", title: "Nikxel can't hear you",
                       body: "Allow the microphone in Settings › Nikxel, then try again.", action: .openSettings, seconds: nil))
            return
        }
        // Started from the widget, Control Center or Siri, the app is still coming to the front,
        // and iOS refuses the microphone until it's there ("Session activation failed").
        for _ in 0..<30 where UIApplication.shared.applicationState != .active {
            try? await Task.sleep(for: .milliseconds(100))
        }
        let stamp = Paths.stampFormatter.string(from: Date())
        let url = Paths.recordings.appendingPathComponent("\(stamp).m4a")
        do {
            do { try recorder.start(to: url) } catch {
                // Once more after a moment: another app (a call, a video) may just be letting go.
                try? await Task.sleep(for: .milliseconds(700))
                try recorder.start(to: url)
            }
        } catch {
            say(Bubble(kind: .failure, icon: "exclamationmark.triangle", title: "Recording didn't start",
                       body: "iPhone didn't give Nikxel the microphone. If you're on a call or something else is recording, finish that, then open Nikxel and tap Record.",
                       seconds: nil))
            return
        }
        currentStamp = stamp
        currentMode = mode
        tab = .home
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        say(Bubble(kind: .info, icon: "record.circle", title: "Recording \(mode.title.lowercased())",
                   body: "Lock the phone if you like. I'll keep listening.", seconds: 4))
        startActivity(mode: mode)
    }

    func stopRecording() async {
        guard recorder.isRecording, let stamp = currentStamp else { return }
        let started = recorder.startedAt ?? Date()
        let duration = recorder.stop()
        currentStamp = nil
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        let job = Job(stamp: stamp, mode: currentMode, startedAt: started, duration: duration, stage: .transcribing)
        library.upsert(job)
        if duration < 2 {
            library.discard(job)
            await endActivity(.failed, "Too short to keep.")
            say(Bubble(kind: .info, icon: "xmark.circle", title: "That was too short to keep", seconds: 4))
            return
        }
        await process(job)
    }

    func toggleMute() {
        guard recorder.isRecording else { return }
        recorder.isMuted.toggle()
        Task { await updateActivity(.recording, recorder.isMuted ? "Mic muted" : "Listening…") }
    }

    // MARK: Turning a recording into a note

    /// Recordings that stopped because the AI wasn't ready: finish them now that it is.
    func retryWaiting() {
        guard LLM.ready else { return }
        for j in library.jobs where j.stage == .failed && status[j.id] == nil && (j.error ?? "").hasPrefix("Waiting for the AI") {
            Task { await process(j) }
        }
    }

    func process(_ original: Job) async {
        var job = original
        guard status[job.id] == nil else { return }
        let bg = beginBackground(job)
        defer { endBackground(job, bg) }
        func set(_ s: String, _ p: Double) {
            status[job.id] = s
            progress[job.id] = p
            bgTasks[job.id]?.progress.completedUnitCount = Int64(p * 100)
        }
        do {
            if !job.hasTranscript {
                job.stage = .transcribing; job.error = nil; library.upsert(job)
                set("Listening back…", 0.02)
                await updateActivity(.transcribing, "Listening back…")
                let id = job.id
                let text = try await Transcriber.transcribe(job.audioURL, localeId: settings.speechLocale,
                                                            timestamps: job.mode == .meeting) { p in
                    Task { @MainActor in AppModel.shared.status[id] = "Listening back… \(Int(p * 100))%"; AppModel.shared.progress[id] = p * 0.6 }
                }
                try text.write(to: job.transcriptURL, atomically: true, encoding: .utf8)
            }
            guard let transcript = try? String(contentsOf: job.transcriptURL, encoding: .utf8) else {
                throw AppError("The transcript couldn't be read.")
            }
            job.stage = .summarizing; job.error = nil; library.upsert(job)
            if let why = LLM.notReadyReason {
                // Not a failure of the recording: it waits, and finishes when the AI is ready.
                job.stage = .failed; job.error = "Waiting for the AI: \(why)"; library.upsert(job)
                status[job.id] = nil; progress[job.id] = nil
                say(Bubble(kind: .info, icon: "sparkles", title: "Saved. I'll write it once the AI is ready",
                           body: why, action: .openSettings, seconds: 12))
                await endActivity(.failed, "Saved. Waiting for the AI.")
                return
            }
            set(job.mode == .meeting ? "Writing the minutes…" : "Writing the notes…", 0.65)
            await updateActivity(.summarizing, status[job.id] ?? "")
            let id = job.id
            let out = try await Summarizer.summarize(transcript: transcript, mode: job.mode, date: job.startedAt,
                                                     duration: job.duration) { s in
                AppModel.shared.status[id] = s
                AppModel.shared.progress[id] = min(0.95, (AppModel.shared.progress[id] ?? 0.65) + 0.05)
                Task { await AppModel.shared.updateActivity(.summarizing, s) }
            }
            let url = try save(job, markdown: out.markdown, title: out.title)
            library.finish(job)
            library.reload()
            status[job.id] = nil; progress[job.id] = nil
            let headline = Note.headline(of: out.markdown)
            flash(.momReady, for: 3)
            let title = job.mode == .meeting ? "Minutes ready" : "Notes ready"
            say(Bubble(kind: .ready, icon: "doc.text", title: title, body: headline, action: .openNote(url)))
            await endActivity(.ready, headline.isEmpty ? title : headline)
            notify(title: title, body: headline, url: url)
            Automations.shared.fire(job.mode, note: url)
        } catch {
            status[job.id] = nil; progress[job.id] = nil
            #if DEBUG
            print("Nikxel process error:", error)
            #endif
            let message = AppleLLM.describe(error)
            job.stage = .failed
            job.error = message
            library.upsert(job)
            say(Bubble(kind: .failure, icon: "exclamationmark.triangle",
                       title: job.hasTranscript ? "The summary didn't finish" : "Transcription didn't finish",
                       body: "\(message)\(job.hasTranscript ? " The transcript is saved, tap to try again." : " Tap to try again.")",
                       action: .retry(job.id), seconds: nil))
            await endActivity(.failed, message)
            notify(title: "Nikxel couldn't finish", body: message, url: nil)
        }
    }

    /// Writes "<stamp>.md" beside its transcript (and the audio, if kept), then names it.
    private func save(_ job: Job, markdown: String, title: String?) throws -> URL {
        let dir = Paths.folder(job.mode)
        let md = dir.appendingPathComponent("\(job.stamp).md")
        try markdown.write(to: md, atomically: true, encoding: .utf8)
        let fm = FileManager.default
        let tx = dir.appendingPathComponent("\(job.stamp).transcript.txt")
        try? fm.removeItem(at: tx)
        try? fm.moveItem(at: job.transcriptURL, to: tx)
        if settings.keepAudio {
            try? fm.moveItem(at: job.audioURL, to: dir.appendingPathComponent("\(job.stamp).m4a"))
        } else {
            try? fm.removeItem(at: job.audioURL)
        }
        if let t = title, !NoteName.clean(t).isEmpty, let renamed = try? NoteName.rename(md, to: t) { return renamed }
        return md
    }

    /// Regenerates a finished note from its transcript (e.g. after switching engine).
    func regenerate(_ note: Note, template: String? = nil) async throws -> Note? {
        guard let transcript = try? String(contentsOf: note.transcriptURL, encoding: .utf8) else {
            throw AppError("This note has no transcript beside it.")
        }
        let id = note.id
        status[id] = "Rewriting…"; defer { status[id] = nil }
        let duration = Self.audioDuration(note.audioURL)
        let out = try await Summarizer.summarize(transcript: transcript, mode: note.mode, date: note.date,
                                                 duration: duration, template: template) { s in AppModel.shared.status[id] = s }
        NoteEdit.backup(note)
        try out.markdown.write(to: note.url, atomically: true, encoding: .utf8)
        library.reload()
        return library.note(at: note.url)
    }

    static func audioDuration(_ url: URL) -> TimeInterval {
        guard let f = try? AVAudioFile(forReading: url) else { return 0 }
        return Double(f.length) / f.processingFormat.sampleRate
    }

    // MARK: Keeping it alive in the background

    /// Background task ids registered in this launch; iOS forbids registering one twice.
    private static var registeredBG: Set<String> = []

    private func beginBackground(_ job: Job) -> UIBackgroundTaskIdentifier {
        // Keeps the summary going after the user leaves the app (iOS 26 continued
        // processing, with the system's progress UI). Registered per task, right before
        // submitting: those registrations are exempt from register-at-launch, and
        // submitting an unregistered id is an uncatchable assertion, so only submit
        // when registration worked. Only possible while the app is in the foreground.
        let id = "com.nikxel.Nikxel.summary.\(job.stamp)"
        // Registering an id twice is also an uncatchable assertion (Retry on the same
        // recording, or a job picked up again after a relaunch): register each id once.
        let registered: Bool
        if Self.registeredBG.contains(id) {
            registered = UIApplication.shared.applicationState == .active
        } else {
            registered = UIApplication.shared.applicationState == .active
                && BGTaskScheduler.shared.register(forTaskWithIdentifier: id, using: .main) { task in
                    guard let t = task as? BGContinuedProcessingTask else { task.setTaskCompleted(success: false); return }
                    MainActor.assumeIsolated { AppModel.shared.adopt(t) }
                }
            if registered { Self.registeredBG.insert(id) }
        }
        let fallback = UIApplication.shared.beginBackgroundTask(withName: "summary-\(job.stamp)") {}
        guard registered else { return fallback }
        let request = BGContinuedProcessingTaskRequest(
            identifier: id,
            title: job.mode == .meeting ? "Writing the minutes" : "Writing the notes",
            subtitle: "Nikxel is turning your recording into \(job.mode == .meeting ? "minutes" : "notes")")
        request.strategy = .fail
        try? BGTaskScheduler.shared.submit(request)
        return fallback
    }

    private func endBackground(_ job: Job, _ id: UIBackgroundTaskIdentifier) {
        if let t = bgTasks.removeValue(forKey: job.id) { t.setTaskCompleted(success: status[job.id] == nil) }
        if id != .invalid { UIApplication.shared.endBackgroundTask(id) }
    }

    /// Called from the BGTaskScheduler launch handler registered in NikxelApp.
    func adopt(_ task: BGContinuedProcessingTask) {
        let stamp = String(task.identifier.split(separator: ".").last ?? "")
        task.progress.totalUnitCount = 100
        guard status[stamp] != nil else { task.setTaskCompleted(success: true); return }
        bgTasks[stamp] = task
        task.expirationHandler = { Task { @MainActor in AppModel.shared.bgTasks[stamp] = nil } }
    }

    // MARK: Live Activity

    private func startActivity(mode: CaptureMode) {
        guard ActivityAuthorizationInfo().areActivitiesEnabled else { return }
        for a in Activity<RecordingActivityAttributes>.activities { Task { await a.end(nil, dismissalPolicy: .immediate) } }
        let state = RecordingActivityAttributes.ContentState(phase: .recording, startedAt: Date(), muted: false, detail: "Listening…")
        activity = try? Activity.request(attributes: RecordingActivityAttributes(mode: mode),
                                         content: .init(state: state, staleDate: nil))
    }

    func updateActivity(_ phase: RecordingActivityAttributes.ContentState.Phase, _ detail: String) async {
        guard let a = activity else { return }
        var s = a.content.state
        s.phase = phase; s.detail = detail; s.muted = recorder.isMuted
        await a.update(.init(state: s, staleDate: nil))
    }

    private func endActivity(_ phase: RecordingActivityAttributes.ContentState.Phase, _ detail: String) async {
        guard let a = activity else { return }
        var s = a.content.state
        s.phase = phase; s.detail = detail
        await a.end(.init(state: s, staleDate: nil), dismissalPolicy: .after(Date().addingTimeInterval(phase == .ready ? 15 * 60 : 60 * 60)))
        activity = nil
    }

    // MARK: Notifications

    private func notify(title: String, body: String, url: URL?) {
        guard UIApplication.shared.applicationState != .active else { return }
        let c = UNMutableNotificationContent()
        c.title = title; c.body = body; c.sound = .default
        if let url { c.userInfo = ["note": url.path] }
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: UUID().uuidString, content: c, trigger: nil))
    }
}
