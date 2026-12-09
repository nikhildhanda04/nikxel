import Foundation
import ActivityKit
import WidgetKit

enum AppGroup {
    static let id = "group.com.nikxel.Nikxel"
    /// Falls back to the app's own defaults when the group isn't provisioned (an unsigned
    /// simulator build), so nothing crashes; the widget then just shows its placeholder.
    static var defaults: UserDefaults { UserDefaults(suiteName: id) ?? .standard }
}

/// What a recording is for. Same two modes as the Mac's Capture Mode.
enum CaptureMode: String, Codable, CaseIterable, Identifiable, Hashable, Sendable {
    case meeting, notes
    var id: String { rawValue }
    var title: String { self == .meeting ? "Meeting" : "Notes" }
    var folder: String { self == .meeting ? "meetings" : "notes" }
    var blurb: String {
        self == .meeting
            ? "Minutes with speakers, decisions and action items."
            : "For talks, lectures, videos: summary, key points, quotes."
    }
}

/// The Live Activity shown on the Lock Screen and in the Dynamic Island while
/// Nikxel records, and then while it writes the summary.
struct RecordingActivityAttributes: ActivityAttributes {
    struct ContentState: Codable, Hashable {
        enum Phase: String, Codable, Hashable { case recording, transcribing, summarizing, ready, failed }
        var phase: Phase
        var startedAt: Date
        var muted: Bool
        /// The line under the title: "Writing the minutes…", the note's headline, the error.
        var detail: String
    }
    var mode: CaptureMode
}

/// What the home-screen widget shows. The app writes it, the widget only reads.
struct WidgetSnapshot: Codable, Equatable {
    struct Event: Codable, Equatable {
        var title: String
        var start: Date
        var end: Date
        var hasVideoLink: Bool
    }
    var events: [Event] = []
    var lastNoteTitle: String?
    var lastNoteLine: String?
    var lastNoteDate: Date?
    var userName: String = ""

    private static let key = "widgetSnapshot"

    static func load() -> WidgetSnapshot {
        guard let data = AppGroup.defaults.data(forKey: key),
              let snap = try? JSONDecoder().decode(WidgetSnapshot.self, from: data) else { return WidgetSnapshot() }
        return snap
    }

    func save() {
        guard self != Self.load(), let data = try? JSONEncoder().encode(self) else { return }
        AppGroup.defaults.set(data, forKey: Self.key)
        WidgetCenter.shared.reloadAllTimelines()
    }
}
