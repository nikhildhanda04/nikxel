import AppIntents
import Foundation

// Compiled into both the app and the widget extension: the Control Center button
// and the Live Activity's buttons live in the extension, but every perform() runs
// in the app (openAppWhenRun / LiveActivityIntent), where AppModel exists.

extension CaptureMode: AppEnum {
    static var typeDisplayRepresentation: TypeDisplayRepresentation { "Capture Mode" }
    static var caseDisplayRepresentations: [CaptureMode: DisplayRepresentation] {
        [.meeting: "Meeting", .notes: "Notes"]
    }
}

struct StartRecordingIntent: AppIntent {
    static let title: LocalizedStringResource = "Start Recording"
    static let description = IntentDescription("Nikxel starts recording and writes the notes when you stop.")
    static let openAppWhenRun = true

    @Parameter(title: "Mode", default: .meeting)
    var mode: CaptureMode

    init() {}
    init(mode: CaptureMode) { self.mode = mode }

    @MainActor
    func perform() async throws -> some IntentResult {
        #if !WIDGET_EXTENSION
        await AppModel.shared.startRecording(mode: mode)
        #endif
        return .result()
    }
}

struct StopRecordingIntent: LiveActivityIntent {
    static let title: LocalizedStringResource = "Stop Recording"
    static let description = IntentDescription("Stops the recording and has Nikxel write the notes.")

    init() {}

    @MainActor
    func perform() async throws -> some IntentResult {
        #if !WIDGET_EXTENSION
        await AppModel.shared.stopRecording()
        #endif
        return .result()
    }
}

struct ToggleMuteIntent: LiveActivityIntent {
    static let title: LocalizedStringResource = "Mute or Unmute Mic"
    static let description = IntentDescription("The recording keeps going; while muted the mic track is silent.")

    init() {}

    @MainActor
    func perform() async throws -> some IntentResult {
        #if !WIDGET_EXTENSION
        AppModel.shared.toggleMute()
        #endif
        return .result()
    }
}
