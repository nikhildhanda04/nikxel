import AVFoundation
import SwiftUI

struct LibraryView: View {
    @State private var app = AppModel.shared
    @State private var library = Library.shared
    @State private var filter: CaptureMode?
    @State private var query = ""
    @State private var path: [Note] = []

    private var shown: [Note] {
        library.notes.filter { n in
            (filter == nil || n.mode == filter) &&
            (query.isEmpty || n.title.localizedCaseInsensitiveContains(query) || n.markdown.localizedCaseInsensitiveContains(query))
        }
    }

    var body: some View {
        NavigationStack(path: $path) {
            List {
                if !library.jobs.isEmpty {
                    Section("Unfinished") {
                        ForEach(library.jobs) { job in JobRow(job: job) }
                    }
                }
                ForEach(grouped, id: \.0) { day, notes in
                    Section(day) {
                        ForEach(notes) { n in
                            NavigationLink(value: n) { NoteRow(note: n) }
                                .swipeActions {
                                    Button("Delete", role: .destructive) { library.delete(n) }
                                }
                        }
                    }
                }
            }
            .listStyle(.insetGrouped)
            .scrollContentBackground(.hidden)
            .background(Theme.paper)
            .overlay {
                if library.notes.isEmpty && library.jobs.isEmpty {
                    ContentUnavailableView {
                        Label("No notes yet", systemImage: "doc.text")
                    } description: {
                        Text("Record a meeting or a talk and Nikxel writes the notes here. They're also in the Files app, under Nikxel.")
                    }
                } else if shown.isEmpty, !query.isEmpty {
                    ContentUnavailableView.search(text: query)
                }
            }
            .navigationTitle("Library")
            .searchable(text: $query, prompt: "Search notes")
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Menu {
                        Picker("Show", selection: $filter) {
                            Text("All").tag(CaptureMode?.none)
                            Text("Meetings").tag(CaptureMode?.some(.meeting))
                            Text("Notes").tag(CaptureMode?.some(.notes))
                        }
                    } label: {
                        Image(systemName: filter == nil ? "line.3.horizontal.decrease.circle" : "line.3.horizontal.decrease.circle.fill")
                    }
                    .accessibilityLabel("Filter")
                }
            }
            .navigationDestination(for: Note.self) { NoteDetailView(note: $0) }
            .refreshable { library.reload() }
        }
        .onChange(of: app.openNote) { _, n in
            guard let n else { return }
            path = [n]
            app.openNote = nil
        }
        .onAppear {
            if let n = app.openNote { path = [n]; app.openNote = nil }
        }
    }

    private var grouped: [(String, [Note])] {
        let cal = Calendar.current
        var order: [String] = [], map: [String: [Note]] = [:]
        for n in shown {
            let key = cal.isDateInToday(n.date) ? "Today" : cal.isDateInYesterday(n.date) ? "Yesterday"
                : n.date.formatted(.dateTime.weekday(.wide).day().month(.wide))
            if map[key] == nil { order.append(key) }
            map[key, default: []].append(n)
        }
        return order.map { ($0, map[$0]!) }
    }
}

struct NoteRow: View {
    var note: Note
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Image(systemName: note.mode == .meeting ? "person.2" : "text.book.closed")
                    .font(.system(size: 12, weight: .semibold)).foregroundStyle(Theme.muted)
                Text(note.title).font(Theme.font(16, .bold)).foregroundStyle(Theme.ink).lineLimit(1)
                Spacer()
                Text(note.date.formatted(date: .omitted, time: .shortened)).font(Theme.font(13)).foregroundStyle(Theme.muted)
            }
            if !note.headline.isEmpty {
                Text(note.headline).font(Theme.font(14)).foregroundStyle(Theme.ink2).lineLimit(2)
            }
        }
        .padding(.vertical, 4)
    }
}

struct JobRow: View {
    var job: Job
    @State private var app = AppModel.shared
    @State private var library = Library.shared
    @State private var confirmDiscard = false

    var body: some View {
        HStack {
            VStack(alignment: .leading, spacing: 3) {
                Text("\(job.mode.title) · \(job.startedAt.formatted(date: .abbreviated, time: .shortened))")
                    .font(Theme.font(15, .semibold))
                Text(app.status[job.id] ?? job.error ?? "")
                    .font(Theme.font(13)).foregroundStyle(app.status[job.id] == nil ? Theme.red : Theme.muted).lineLimit(3)
                if job.hasTranscript, app.status[job.id] == nil {
                    Text("Transcript saved").font(Theme.font(12)).foregroundStyle(Theme.muted)
                }
            }
            Spacer()
            if app.status[job.id] != nil {
                ProgressView()
            } else {
                Button("Retry") { Task { await app.process(job) } }.buttonStyle(.borderless).font(Theme.font(14, .bold))
            }
        }
        .swipeActions {
            Button("Discard", role: .destructive) { confirmDiscard = true }
        }
        .confirmationDialog("Discard this recording?", isPresented: $confirmDiscard, titleVisibility: .visible) {
            Button("Discard Recording", role: .destructive) { library.discard(job) }
        } message: {
            Text("The audio and any transcript are deleted. This can't be undone.")
        }
    }
}

struct NoteDetailView: View {
    @State var note: Note
    @State private var app = AppModel.shared
    @State private var library = Library.shared
    @State private var showTranscript = false
    @State private var showGoogle = false
    @State private var showProjects = false
    @State private var account = Account.shared
    @State private var renaming = false
    @State private var newName = ""
    @State private var confirmDelete = false
    @State private var error: String?
    @State private var pdf: URL?
    @State private var editing = false
    @State private var tick = 0
    @State private var templates: [(slug: String, name: String)] = []
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(note.date.formatted(date: .complete, time: .shortened))
                        .font(Theme.font(13)).foregroundStyle(Theme.muted)
                    if let s = app.status[note.id] {
                        HStack { ProgressView(); Text(s).font(Theme.font(14)).foregroundStyle(Theme.muted) }
                    }
                }
                if note.hasAudio { AudioBar(url: note.audioURL) }
                HStack(spacing: 10) {
                    Button { editing = true } label: {
                        Label("Edit", systemImage: "wand.and.stars").font(Theme.font(15, .semibold)).frame(maxWidth: .infinity, minHeight: 40)
                    }
                    if NoteEdit.canUndo(note) {
                        Button { undo() } label: {
                            Label("Undo", systemImage: "arrow.uturn.backward").font(Theme.font(15, .semibold)).frame(maxWidth: .infinity, minHeight: 40)
                        }
                    }
                }
                .buttonStyle(.bordered)
                .tint(Theme.accent)
                if note.mode == .meeting, !note.actionItems.isEmpty || note.followUps.contains(where: { $0.when != nil }) {
                    Button { showGoogle = true } label: {
                        Label("Send tasks to Google", systemImage: "checklist")
                            .font(Theme.font(15, .semibold))
                            .frame(maxWidth: .infinity, minHeight: 44)
                    }
                    .buttonStyle(.bordered)
                    .tint(Theme.accent)
                }
                MarkdownView(markdown: note.markdown).id(tick)
            }
            .padding(20)
        }
        .background(Theme.paper)
        .navigationTitle(note.title)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    if account.signedIn {
                        Button { showProjects = true } label: { Label("Share to a Project…", systemImage: "person.2") }
                    }
                    ShareLink(item: note.url) { Label("Share Markdown", systemImage: "doc.plaintext") }
                    Button { pdf = PDFExport.make(note) } label: { Label("Share as PDF", systemImage: "doc.richtext") }
                    Button { UIPasteboard.general.string = note.markdown } label: { Label("Copy All", systemImage: "doc.on.doc") }
                    Divider()
                    Button { newName = NoteName.isUnnamed(note.stem) ? "" : note.title; renaming = true } label: {
                        Label("Rename", systemImage: "pencil")
                    }
                    if note.hasTranscript {
                        Button { showTranscript = true } label: { Label("Transcript", systemImage: "text.quote") }
                        Button { regenerate() } label: { Label("Write It Again", systemImage: "arrow.clockwise") }
                        Menu {
                            ForEach(templates, id: \.slug) { t in Button(t.name) { regenerate(template: t.slug) } }
                        } label: { Label("Write It Again As…", systemImage: "rectangle.stack") }
                    }

                    Divider()
                    Button(role: .destructive) { confirmDelete = true } label: { Label("Delete", systemImage: "trash") }
                } label: {
                    Image(systemName: "ellipsis.circle")
                }
                .accessibilityLabel("More")
            }
        }
        .sheet(isPresented: $showTranscript) { TranscriptSheet(url: note.transcriptURL) }
        .sheet(isPresented: $showGoogle) { GoogleSendSheet(note: note) }
        .sheet(isPresented: $showProjects) { ShareToProjectSheet(note: note) }
        .sheet(isPresented: $editing) { EditNoteSheet(note: note) { reloadNote() } }
        .onAppear { templates = SummaryTemplates.available() }
        .sheet(item: $pdf) { url in ShareSheet(items: [url]) }
        .alert("Rename", isPresented: $renaming) {
            TextField("Q3 Budget Review", text: $newName)
            Button("Cancel", role: .cancel) {}
            Button("Save") {
                do { if let n = try library.rename(note, to: newName) { note = n } } catch { self.error = error.localizedDescription }
            }
        }
        .confirmationDialog("Delete this \(note.mode == .meeting ? "meeting" : "note")?", isPresented: $confirmDelete, titleVisibility: .visible) {
            Button("Delete", role: .destructive) { library.delete(note); dismiss() }
        } message: { Text("The summary, its transcript and its audio are deleted.") }
        .alert("Something went wrong", isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) {
            Button("OK", role: .cancel) {}
        } message: { Text(error ?? "") }
    }

    private func regenerate(template: String? = nil) {
        Task {
            do { if let n = try await app.regenerate(note, template: template) { note = n } } catch { self.error = AppleLLM.describe(error) }
        }
    }

    private func undo() {
        do { try NoteEdit.undo(note); reloadNote() } catch { self.error = error.localizedDescription }
    }

    /// Same file, new contents: a fresh Note so the view redraws.
    private func reloadNote() {
        library.reload()
        if let n = library.note(at: note.url) { note = n; tick += 1 }
    }
}

extension URL: @retroactive Identifiable { public var id: String { absoluteString } }

struct ShareSheet: UIViewControllerRepresentable {
    var items: [Any]
    func makeUIViewController(context: Context) -> UIActivityViewController { UIActivityViewController(activityItems: items, applicationActivities: nil) }
    func updateUIViewController(_ vc: UIActivityViewController, context: Context) {}
}

struct TranscriptSheet: View {
    var url: URL
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        NavigationStack {
            ScrollView {
                Text((try? String(contentsOf: url, encoding: .utf8)) ?? "")
                    .font(Theme.font(15)).foregroundStyle(Theme.ink)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(20)
            }
            .background(Theme.paper)
            .navigationTitle("Transcript")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) { ShareLink(item: url) }
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
        }
    }
}

/// Play the recording back.
struct AudioBar: View {
    var url: URL
    @State private var player: AVAudioPlayer?
    @State private var playing = false
    @State private var position: Double = 0
    private let tick = Timer.publish(every: 0.25, on: .main, in: .common).autoconnect()

    var body: some View {
        HStack(spacing: 12) {
            Button {
                if player == nil {
                    try? AVAudioSession.sharedInstance().setCategory(.playback)
                    player = try? AVAudioPlayer(contentsOf: url)
                }
                guard let p = player else { return }
                if p.isPlaying { p.pause() } else { p.play() }
                playing = p.isPlaying
            } label: {
                Image(systemName: playing ? "pause.fill" : "play.fill").font(.system(size: 16, weight: .bold))
                    .frame(width: 40, height: 40).background(Theme.paper2, in: Circle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(playing ? "Pause" : "Play recording")
            Slider(value: $position, in: 0...max(player?.duration ?? AppModel.audioDuration(url), 1)) { editing in
                if !editing { player?.currentTime = position }
            }
            Text(Transcriber.clock(position)).font(Theme.font(13)).monospacedDigit().foregroundStyle(Theme.muted)
        }
        .card(padding: 10)
        .onReceive(tick) { _ in
            guard let p = player else { return }
            if p.isPlaying { position = p.currentTime }
            playing = p.isPlaying
        }
        .onDisappear { player?.stop() }
    }
}
