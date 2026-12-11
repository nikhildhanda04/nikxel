import SwiftUI

struct HomeView: View {
    @State private var app = AppModel.shared
    @State private var settings = Settings.shared
    @State private var today = Today.shared
    @State private var library = Library.shared
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        ZStack(alignment: .bottom) {
            Theme.paper.ignoresSafeArea()
            // The dashboard's dithered clouds, as the ground Nikxel stands on.
            Color.clear
                .frame(maxWidth: .infinity)
                .frame(height: 220)
                .overlay(alignment: .bottom) {
                    Image("clouds").resizable().interpolation(.none).scaledToFill()
                }
                .clipped()
                .opacity(scheme == .dark ? 0.12 : 0.45)
                .allowsHitTesting(false)
                .ignoresSafeArea(edges: .bottom)

            ScrollViewReader { proxy in
            ScrollView {
                VStack(spacing: 18) {
                    header
                    stage
                    statusLine
                    RecordControl()
                    SetupBanner()
                    if let next = today.next { NextUpCard(item: next) }
                    if !app.isRecording { OrgCard() }
                    if !library.jobs.isEmpty { UnfinishedCard() }
                    if let n = library.notes.first, !app.isRecording { LatestCard(note: n) }
                    if !app.isRecording { ConnectedCard().id("connected") }
                }
                .padding(.horizontal, 20)
                .padding(.bottom, 32)
            }
            .scrollIndicators(.hidden)
            #if DEBUG
            .onReceive(NotificationCenter.default.publisher(for: .eyesScroll)) { _ in withAnimation { proxy.scrollTo("connected", anchor: .bottom) } }
            #endif
            }
        }
    }

    private var header: some View {
        HStack(alignment: .firstTextBaseline) {
            VStack(alignment: .leading, spacing: 2) {
                Text(greeting).font(Theme.font(26, .bold)).foregroundStyle(Theme.ink)
                Text(Date.now.formatted(.dateTime.weekday(.wide).day().month(.wide)))
                    .font(Theme.font(15)).foregroundStyle(Theme.muted)
            }
            Spacer()
        }
        .padding(.top, 12)
    }

    private var greeting: String {
        let h = Calendar.current.component(.hour, from: Date())
        let part = h < 5 ? "Up late" : h < 12 ? "Good morning" : h < 17 ? "Good afternoon" : "Good evening"
        let name = settings.userName.split(separator: " ").first.map(String.init) ?? ""
        return name.isEmpty ? part : "\(part), \(name)"
    }

    private var stage: some View {
        VStack(spacing: 6) {
            ZStack(alignment: .bottom) {
                Color.clear.frame(height: 112)
                if let b = app.bubble {
                    BubbleView(bubble: b, onTap: { app.tapBubble() }, onClose: { app.dismissBubble() })
                        .padding(.horizontal, 8)
                        .transition(.scale(scale: 0.85, anchor: .bottom).combined(with: .opacity))
                        .id(b.id)
                }
            }
            .animation(.spring(duration: 0.35, bounce: 0.3), value: app.bubble)

            AvatarView(pose: app.pose, level: app.recorder.level, size: 210,
                       onTap: {
                           app.flash(.petted, for: 2)
                           UIImpactFeedbackGenerator(style: .light).impactOccurred()
                       },
                       onDoubleTap: {
                           Task { app.isRecording ? await app.stopRecording() : await app.startRecording() }
                       })
                .padding(.top, 8)
        }
    }

    @ViewBuilder private var statusLine: some View {
        if app.isRecording, let start = app.recorder.startedAt {
            HStack(spacing: 8) {
                Circle().fill(Theme.red).frame(width: 8, height: 8)
                Text(start, style: .timer).monospacedDigit()
                Text("·")
                Text(app.recorder.interrupted ? "Paused by a call" : app.recorder.isMuted ? "Mic muted" : "Listening")
            }
            .font(Theme.font(15, .semibold)).foregroundStyle(Theme.ink2)
        } else if let (id, s) = app.status.first {
            VStack(spacing: 8) {
                Text(s).font(Theme.font(15, .semibold)).foregroundStyle(Theme.ink2)
                ProgressView(value: app.progress[id] ?? 0).tint(Theme.accent).frame(maxWidth: 220)
            }
        } else {
            Text("Double-tap me to record, or ask me anything in Chat.")
                .font(Theme.font(14)).foregroundStyle(Theme.muted).multilineTextAlignment(.center)
        }
    }
}

/// Idle: pick Meeting or Notes and record. Recording: the timer, Mute and Stop all
/// live inside one pill (Mac 1.2.4: the mic's mute sits inside the recording pill).
struct RecordControl: View {
    @State private var app = AppModel.shared
    @State private var settings = Settings.shared

    var body: some View {
        if app.isRecording {
            HStack(spacing: 10) {
                Button { app.toggleMute() } label: {
                    Label(app.recorder.isMuted ? "Unmute" : "Mute", systemImage: app.recorder.isMuted ? "mic.slash.fill" : "mic.fill")
                        .font(Theme.font(16, .semibold))
                        .frame(maxWidth: .infinity, minHeight: 52)
                }
                .buttonStyle(.plain)
                .foregroundStyle(app.recorder.isMuted ? Theme.red : Theme.ink)
                .background(Theme.paper2, in: Capsule())

                Button { Task { await app.stopRecording() } } label: {
                    Label("Stop", systemImage: "stop.fill")
                        .font(Theme.font(16, .bold))
                        .frame(maxWidth: .infinity, minHeight: 52)
                }
                .buttonStyle(.plain)
                .foregroundStyle(.white)
                .background(Theme.red, in: Capsule())
            }
            .padding(6)
            .background(Theme.card, in: Capsule())
            .overlay(Capsule().strokeBorder(Theme.line))
        } else {
            VStack(spacing: 10) {
                Picker("Mode", selection: $settings.captureMode) {
                    ForEach(CaptureMode.allCases) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented)
                .frame(maxWidth: 260)

                Button { Task { await app.startRecording() } } label: {
                    HStack(spacing: 10) {
                        Circle().fill(.white).frame(width: 12, height: 12)
                        Text("Record \(settings.captureMode == .meeting ? "a meeting" : "notes")")
                    }
                    .font(Theme.font(17, .bold))
                    .frame(maxWidth: .infinity, minHeight: 56)
                }
                .buttonStyle(.plain)
                .foregroundStyle(.white)
                .background(Theme.red, in: Capsule())

                Text(settings.captureMode.blurb)
                    .font(Theme.font(13)).foregroundStyle(Theme.muted).multilineTextAlignment(.center)
            }
        }
    }
}

struct NextUpCard: View {
    var item: Today.Item
    @State private var app = AppModel.shared

    var body: some View {
        let now = Date()
        let live = item.start <= now && item.end > now
        HStack(spacing: 14) {
            VStack(alignment: .leading, spacing: 4) {
                Text(live ? "Happening now" : "Next up").font(Theme.font(13, .semibold)).foregroundStyle(live ? Theme.accent : Theme.muted)
                Text(item.title).font(Theme.font(17, .bold)).foregroundStyle(Theme.ink).lineLimit(2)
                Text(live ? "until \(item.end.formatted(date: .omitted, time: .shortened))"
                          : "\(item.start.formatted(date: .omitted, time: .shortened)) · \(item.start, style: .relative)")
                    .font(Theme.font(14)).foregroundStyle(Theme.ink2)
            }
            Spacer()
            VStack(spacing: 8) {
                if let link = item.link {
                    Link(destination: link) {
                        Text("Join").font(Theme.font(14, .bold)).padding(.horizontal, 14).frame(height: 34)
                            .background(Theme.accent, in: Capsule()).foregroundStyle(.white)
                    }
                }
                if !app.isRecording {
                    Button { Task { await app.startRecording(mode: .meeting) } } label: {
                        Text("Record").font(Theme.font(14, .bold)).padding(.horizontal, 14).frame(height: 34)
                            .background(Theme.paper2, in: Capsule()).foregroundStyle(Theme.ink)
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .card()
    }
}

struct UnfinishedCard: View {
    @State private var library = Library.shared
    @State private var app = AppModel.shared
    @State private var deleting: Job?

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            SectionLabel(text: "Unfinished")
            ForEach(library.jobs) { job in
                HStack(spacing: 12) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("\(job.mode.title) · \(job.startedAt.formatted(date: .abbreviated, time: .shortened))")
                            .font(Theme.font(15, .semibold)).foregroundStyle(Theme.ink)
                        Text(app.status[job.id] ?? job.error ?? "Waiting")
                            .font(Theme.font(13)).foregroundStyle(job.stage == .failed && app.status[job.id] == nil ? Theme.red : Theme.muted)
                            .lineLimit(2)
                    }
                    Spacer()
                    if app.status[job.id] != nil {
                        ProgressView()
                    } else {
                        // Silence can't be summarized however often it's retried: only Delete.
                        if job.error != Summarizer.nothingHeard {
                            Button("Retry") { Task { await app.process(job) } }
                                .font(Theme.font(14, .bold))
                        }
                        Button { deleting = job } label: {
                            if job.error == Summarizer.nothingHeard { Text("Delete").font(Theme.font(14, .bold)) }
                            else { Image(systemName: "trash").font(.system(size: 15, weight: .semibold)) }
                        }
                        .foregroundStyle(Theme.red)
                        .accessibilityLabel("Delete this recording")
                    }
                }
                .buttonStyle(.borderless)
            }
        }
        .card()
        .confirmationDialog("Delete this recording?", isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }),
                            titleVisibility: .visible) {
            Button("Delete", role: .destructive) { if let j = deleting { library.discard(j) }; deleting = nil }
        } message: {
            Text("The audio is deleted from this iPhone. This can't be undone.")
        }
    }
}

struct LatestCard: View {
    var note: Note
    @State private var app = AppModel.shared

    var body: some View {
        Button {
            app.tab = .library
            app.openNote = note
        } label: {
            VStack(alignment: .leading, spacing: 6) {
                SectionLabel(text: "Latest \(note.mode == .meeting ? "minutes" : "notes")")
                Text(note.title).font(Theme.font(17, .bold)).foregroundStyle(Theme.ink)
                if !note.headline.isEmpty {
                    Text(note.headline).font(Theme.font(14)).foregroundStyle(Theme.ink2).lineLimit(3).multilineTextAlignment(.leading)
                }
                Text(note.date.formatted(date: .abbreviated, time: .shortened)).font(Theme.font(13)).foregroundStyle(Theme.muted)
            }
            .card()
        }
        .buttonStyle(.plain)
    }
}
