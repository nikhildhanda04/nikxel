import ActivityKit
import AppIntents
import SwiftUI
import WidgetKit

@main
struct NikxelWidgetsBundle: WidgetBundle {
    var body: some Widget {
        NextUpWidget()
        RecordingLiveActivity()
        RecordControl()
    }
}

private enum W {
    static let ink = Color(red: 0.04, green: 0.04, blue: 0.04)
    static let paper = Color(red: 0.965, green: 0.957, blue: 0.933)
    static let red = Color(red: 0.76, green: 0.25, blue: 0.05)
    static let accent = Color(red: 0.145, green: 0.373, blue: 0.659)
}

// MARK: - Live Activity

struct RecordingLiveActivity: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: RecordingActivityAttributes.self) { ctx in
            LockScreenActivity(ctx: ctx)
                .activityBackgroundTint(nil)
                .activitySystemActionForegroundColor(.primary)
        } dynamicIsland: { ctx in
            let s = ctx.state
            return DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    SpriteFrame(pose: pose(s.phase)).frame(width: 52, height: 52)
                }
                DynamicIslandExpandedRegion(.center) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(title(ctx.attributes.mode, s.phase)).font(.headline).lineLimit(1)
                        Text(s.detail).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                DynamicIslandExpandedRegion(.trailing) {
                    if s.phase == .recording {
                        Text(s.startedAt, style: .timer).monospacedDigit().font(.title3.weight(.semibold))
                            .frame(width: 72, alignment: .trailing)
                    }
                }
                DynamicIslandExpandedRegion(.bottom) {
                    if s.phase == .recording { RecordingButtons(muted: s.muted) }
                }
            } compactLeading: {
                SpriteFrame(pose: pose(s.phase)).frame(width: 22, height: 22)
            } compactTrailing: {
                if s.phase == .recording {
                    Text(s.startedAt, style: .timer).monospacedDigit().frame(width: 46).foregroundStyle(s.muted ? .orange : .red)
                } else if s.phase == .ready {
                    Image(systemName: "doc.text.fill").foregroundStyle(.green)
                } else if s.phase == .failed {
                    Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                } else {
                    ProgressView().tint(.white)
                }
            } minimal: {
                SpriteFrame(pose: pose(s.phase)).frame(width: 20, height: 20)
            }
            .widgetURL(URL(string: "nikxel://home"))
            .keylineTint(.red)
        }
    }
}

private func pose(_ p: RecordingActivityAttributes.ContentState.Phase) -> AvatarPose {
    switch p {
    case .recording: return .recording
    case .transcribing, .summarizing: return .typing
    case .ready: return .momReady
    case .failed: return .alert
    }
}

private func title(_ mode: CaptureMode, _ p: RecordingActivityAttributes.ContentState.Phase) -> String {
    switch p {
    case .recording: return "Recording \(mode == .meeting ? "meeting" : "notes")"
    case .transcribing: return "Listening back"
    case .summarizing: return mode == .meeting ? "Writing the minutes" : "Writing the notes"
    case .ready: return mode == .meeting ? "Minutes ready" : "Notes ready"
    case .failed: return "Couldn't finish"
    }
}

struct LockScreenActivity: View {
    let ctx: ActivityViewContext<RecordingActivityAttributes>
    var body: some View {
        let s = ctx.state
        VStack(spacing: 12) {
            HStack(spacing: 14) {
                SpriteFrame(pose: pose(s.phase)).frame(width: 56, height: 56)
                VStack(alignment: .leading, spacing: 3) {
                    Text(title(ctx.attributes.mode, s.phase)).font(.headline)
                    Text(s.detail).font(.subheadline).foregroundStyle(.secondary).lineLimit(2)
                }
                Spacer()
                if s.phase == .recording {
                    Text(s.startedAt, style: .timer).monospacedDigit().font(.title2.weight(.semibold))
                        .multilineTextAlignment(.trailing).frame(width: 90)
                }
            }
            if s.phase == .recording { RecordingButtons(muted: s.muted) }
        }
        .padding(16)
    }
}

/// Mute and Stop, right on the Lock Screen and in the expanded island.
struct RecordingButtons: View {
    var muted: Bool
    var body: some View {
        HStack(spacing: 10) {
            Button(intent: ToggleMuteIntent()) {
                Label(muted ? "Unmute" : "Mute", systemImage: muted ? "mic.slash.fill" : "mic.fill")
                    .frame(maxWidth: .infinity)
            }
            .tint(muted ? .orange : .gray)
            Button(intent: StopRecordingIntent()) {
                Label("Stop", systemImage: "stop.fill").frame(maxWidth: .infinity)
            }
            .tint(.red)
        }
        .buttonStyle(.borderedProminent)
        .font(.subheadline.weight(.semibold))
    }
}

// MARK: - Home screen widget

struct NextUpEntry: TimelineEntry {
    let date: Date
    let snapshot: WidgetSnapshot
}

struct NextUpProvider: TimelineProvider {
    func placeholder(in context: Context) -> NextUpEntry {
        NextUpEntry(date: .now, snapshot: WidgetSnapshot(events: [.init(title: "Design review", start: .now.addingTimeInterval(1800),
                                                                         end: .now.addingTimeInterval(3600), hasVideoLink: true)],
                                                         lastNoteTitle: "Q3 Budget Review", lastNoteLine: "Budget approved; hiring waits for Q4."))
    }

    func getSnapshot(in context: Context, completion: @escaping (NextUpEntry) -> Void) {
        completion(context.isPreview ? placeholder(in: context) : NextUpEntry(date: .now, snapshot: .load()))
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<NextUpEntry>) -> Void) {
        let snap = WidgetSnapshot.load()
        // A fresh entry whenever an event starts or ends, so "Next up" moves on by itself.
        var dates: [Date] = [.now]
        for e in snap.events { dates += [e.start, e.end] }
        let entries = Set(dates.filter { $0 >= .now.addingTimeInterval(-1) }).sorted().prefix(10).map { NextUpEntry(date: $0, snapshot: snap) }
        completion(Timeline(entries: entries, policy: .after(.now.addingTimeInterval(30 * 60))))
    }
}

struct NextUpWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "NextUp", provider: NextUpProvider()) { entry in
            NextUpView(entry: entry).containerBackground(for: .widget) { W.paper }
        }
        .configurationDisplayName("Nikxel")
        .description("Your next meeting and your latest notes, with a button to record.")
        .supportedFamilies([.systemSmall, .systemMedium, .accessoryRectangular])
    }
}

struct NextUpView: View {
    let entry: NextUpEntry
    @Environment(\.widgetFamily) private var family

    private var next: WidgetSnapshot.Event? { entry.snapshot.events.first { $0.end > entry.date } }

    var body: some View {
        switch family {
        case .accessoryRectangular:
            VStack(alignment: .leading, spacing: 1) {
                if let n = next {
                    Text(n.title).font(.headline).lineLimit(1)
                    Text(n.start <= entry.date ? "Now · until \(n.end.formatted(date: .omitted, time: .shortened))"
                                               : n.start.formatted(date: .omitted, time: .shortened))
                        .font(.caption)
                } else {
                    Text("Nikxel").font(.headline)
                    Text("Nothing else today").font(.caption)
                }
            }
            .widgetURL(URL(string: "nikxel://today"))
        case .systemSmall:
            VStack(alignment: .leading, spacing: 6) {
                HStack(alignment: .top) {
                    SpriteFrame(pose: next.map { $0.start <= entry.date } == true ? .recording : .idle)
                        .frame(width: 46, height: 46)
                    Spacer()
                    Link(destination: URL(string: "nikxel://record?mode=meeting")!) {
                        Image(systemName: "record.circle.fill").font(.system(size: 26)).foregroundStyle(W.red)
                    }
                }
                Spacer(minLength: 0)
                eventText
            }
            .foregroundStyle(W.ink)
            .widgetURL(URL(string: "nikxel://today"))
        default:
            HStack(spacing: 14) {
                VStack(alignment: .leading, spacing: 6) {
                    SpriteFrame(pose: .idle).frame(width: 52, height: 52)
                    Spacer(minLength: 0)
                    eventText
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .widgetURL(URL(string: "nikxel://today"))
                VStack(alignment: .leading, spacing: 6) {
                    if let t = entry.snapshot.lastNoteTitle {
                        Text("Latest").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                        Text(t).font(.subheadline.weight(.bold)).lineLimit(2)
                        if let l = entry.snapshot.lastNoteLine { Text(l).font(.caption).foregroundStyle(.secondary).lineLimit(3) }
                    }
                    Spacer(minLength: 0)
                    Link(destination: URL(string: "nikxel://record?mode=meeting")!) {
                        Label("Record", systemImage: "record.circle.fill")
                            .font(.subheadline.weight(.bold)).foregroundStyle(.white)
                            .padding(.horizontal, 12).padding(.vertical, 7)
                            .background(W.red, in: Capsule())
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .foregroundStyle(W.ink)
        }
    }

    @ViewBuilder private var eventText: some View {
        if let n = next {
            let live = n.start <= entry.date
            Text(live ? "Now" : "Next up").font(.caption.weight(.semibold)).foregroundStyle(live ? W.accent : .secondary)
            Text(n.title).font(.subheadline.weight(.bold)).lineLimit(2)
            Text(live ? "until \(n.end.formatted(date: .omitted, time: .shortened))" : n.start.formatted(date: .omitted, time: .shortened))
                .font(.caption).foregroundStyle(.secondary)
        } else {
            Text("Nothing else today").font(.subheadline.weight(.semibold))
            Text("Tap ● to record").font(.caption).foregroundStyle(.secondary)
        }
    }
}

// MARK: - Control Center / Lock Screen / Action button

struct RecordControl: ControlWidget {
    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: "com.nikxel.Nikxel.record") {
            ControlWidgetButton(action: StartRecordingIntent(mode: .meeting)) {
                Label("Record Meeting", systemImage: "record.circle")
            }
        }
        .displayName("Record with Nikxel")
        .description("Starts recording a meeting; Nikxel writes the minutes when you stop.")
    }
}
