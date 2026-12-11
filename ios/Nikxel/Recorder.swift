import AVFoundation
import Observation

/// Records the microphone to an AAC file. Mute keeps the recording going with a
/// silent track (the Mac's Mute Mic). Keeps recording with the screen locked
/// (background audio), and picks back up after a phone call interrupts it.
///
/// iOS has no way to capture another app's audio (a Zoom or Meet call on this same
/// phone), so Meeting mode here is for a meeting in the room, or a call on speaker.
@MainActor @Observable
final class Recorder {
    private(set) var isRecording = false
    private(set) var startedAt: Date?
    /// 0...1, smoothed, for the avatar's pulse.
    private(set) var level: Float = 0
    var isMuted = false { didSet { muteFlag.value = isMuted } }
    private(set) var interrupted = false

    private let engine = AVAudioEngine()
    private var file: AVAudioFile?
    private let muteFlag = AtomicBool()
    private var observers: [NSObjectProtocol] = []

    func start(to url: URL) throws {
        guard !isRecording else { return }
        let session = AVAudioSession.sharedInstance()
        try session.setCategory(.playAndRecord, mode: .default, options: [.defaultToSpeaker, .allowBluetoothHFP, .mixWithOthers])
        try session.setActive(true)

        let input = engine.inputNode
        let format = input.outputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0 else { throw AppError("No microphone is available.") }

        let settings: [String: Any] = [
            AVFormatIDKey: kAudioFormatMPEG4AAC,
            AVSampleRateKey: format.sampleRate,
            AVNumberOfChannelsKey: min(format.channelCount, 2),
            AVEncoderBitRateKey: 64_000,
        ]
        let out = try AVAudioFile(forWriting: url, settings: settings, commonFormat: .pcmFormatFloat32,
                                  interleaved: format.isInterleaved)
        file = out
        let muted = muteFlag
        input.installTap(onBus: 0, bufferSize: 4096, format: format) { [weak self] buffer, _ in
            if muted.value, let ch = buffer.floatChannelData {
                for c in 0..<Int(buffer.format.channelCount) { ch[c].update(repeating: 0, count: Int(buffer.frameLength)) }
            }
            try? out.write(from: buffer)
            let lvl = muted.value ? 0 : Recorder.rms(buffer)
            Task { @MainActor in self?.level = (self?.level ?? 0) * 0.6 + lvl * 0.4 }
        }
        engine.prepare()
        do { try engine.start() } catch {
            // Leave nothing behind, so trying again can install the tap afresh.
            input.removeTap(onBus: 0)
            file = nil
            try? FileManager.default.removeItem(at: url)
            throw error
        }
        isRecording = true
        startedAt = Date()
        observe()
    }

    /// Stops and closes the file. Returns how long it ran.
    @discardableResult
    func stop() -> TimeInterval {
        guard isRecording else { return 0 }
        engine.inputNode.removeTap(onBus: 0)
        engine.stop()
        file = nil // closing the AVAudioFile finalizes the AAC container
        observers.forEach(NotificationCenter.default.removeObserver)
        observers = []
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        let dur = startedAt.map { Date().timeIntervalSince($0) } ?? 0
        isRecording = false
        startedAt = nil
        level = 0
        isMuted = false
        interrupted = false
        return dur
    }

    private func observe() {
        let nc = NotificationCenter.default
        observers.append(nc.addObserver(forName: AVAudioSession.interruptionNotification, object: nil, queue: .main) { [weak self] note in
            guard let raw = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt,
                  let type = AVAudioSession.InterruptionType(rawValue: raw) else { return }
            Task { @MainActor in
                guard let self, self.isRecording else { return }
                if type == .began {
                    self.interrupted = true
                } else {
                    // A call ended: carry on into the same file.
                    try? AVAudioSession.sharedInstance().setActive(true)
                    try? self.engine.start()
                    self.interrupted = false
                }
            }
        })
        observers.append(nc.addObserver(forName: .AVAudioEngineConfigurationChange, object: engine, queue: .main) { [weak self] _ in
            // A headset plugged in or out: the engine stops itself; start it again.
            Task { @MainActor in
                guard let self, self.isRecording, !self.engine.isRunning else { return }
                try? self.engine.start()
            }
        })
    }

    nonisolated private static func rms(_ buffer: AVAudioPCMBuffer) -> Float {
        guard let ch = buffer.floatChannelData?[0] else { return 0 }
        let n = Int(buffer.frameLength)
        guard n > 0 else { return 0 }
        var sum: Float = 0
        for i in stride(from: 0, to: n, by: 4) { sum += ch[i] * ch[i] }
        let rms = (sum / Float(n / 4 + 1)).squareRoot()
        return min(1, rms * 12)
    }
}

/// The mute flag, read on the audio thread.
final class AtomicBool: @unchecked Sendable {
    private let lock = NSLock()
    private var v = false
    var value: Bool {
        get { lock.lock(); defer { lock.unlock() }; return v }
        set { lock.lock(); v = newValue; lock.unlock() }
    }
}
