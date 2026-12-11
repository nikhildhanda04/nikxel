import SwiftUI

/// Shows a meeting's action items and agreed follow-ups before anything is sent,
/// as the Mac does ("always shows the list first"). Items already sent are marked,
/// so sending twice doesn't duplicate them.
struct GoogleSendSheet: View {
    var note: Note
    @State private var google = Google.shared
    @State private var pickedTasks: Set<String> = []
    @State private var pickedEvents: Set<String> = []
    @State private var sending = false
    @State private var result: String?
    @Environment(\.dismiss) private var dismiss

    private var tasks: [ActionItem] { note.actionItems.filter { !$0.done } }
    private var events: [FollowUp] { note.followUps.filter { $0.when != nil } }

    var body: some View {
        NavigationStack {
            List {
                if !google.isConnected {
                    Section {
                        Text("Connect your Google account to send tasks to Google Tasks and follow-ups to Google Calendar.")
                            .font(Theme.font(15))
                        Button { Task { await google.connect() } } label: {
                            if google.busy { ProgressView() } else { Text("Connect Google Account") }
                        }
                        if let e = google.lastError { Text(e).font(Theme.font(13)).foregroundStyle(Theme.red) }
                    }
                }
                if !tasks.isEmpty {
                    Section("Google Tasks") {
                        ForEach(tasks) { t in
                            row(on: pickedTasks.contains(t.id), sent: Synced.has(note, t.id),
                                title: t.task, detail: "Owner: \(t.owner)\(t.due.map { " · Due \($0)" } ?? "")") {
                                toggle(&pickedTasks, t.id)
                            }
                        }
                    }
                }
                if !events.isEmpty {
                    Section("Google Calendar, with a Meet link") {
                        ForEach(events) { f in
                            row(on: pickedEvents.contains(f.id), sent: Synced.has(note, f.id), title: f.title,
                                detail: "\(f.when!.formatted(date: .abbreviated, time: .shortened)) · \(f.minutes) min\(f.with.isEmpty ? "" : " · \(f.with)")") {
                                toggle(&pickedEvents, f.id)
                            }
                        }
                    }
                }
                if tasks.isEmpty && events.isEmpty {
                    Text("This meeting has no open action items or scheduled follow-ups.").foregroundStyle(Theme.muted)
                }
                if let r = result {
                    Section { Text(r).font(Theme.font(14)) }
                }
            }
            .navigationTitle("Send to Google")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Close") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    if sending { ProgressView() } else {
                        Button("Send \(pickedTasks.count + pickedEvents.count)") { send() }
                            .disabled(!google.isConnected || pickedTasks.isEmpty && pickedEvents.isEmpty)
                    }
                }
            }
            .onAppear {
                pickedTasks = Set(tasks.map(\.id).filter { !Synced.has(note, $0) })
                pickedEvents = Set(events.map(\.id).filter { !Synced.has(note, $0) })
            }
        }
        .presentationDetents([.medium, .large])
    }

    private func row(on: Bool, sent: Bool, title: String, detail: String, tap: @escaping () -> Void) -> some View {
        Button(action: tap) {
            HStack(alignment: .top, spacing: 12) {
                Image(systemName: on ? "checkmark.circle.fill" : "circle")
                    .foregroundStyle(on ? Theme.accent : Theme.faint).font(.system(size: 20))
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(Theme.font(15, .semibold)).foregroundStyle(Theme.ink)
                    Text(detail + (sent ? " · already sent" : "")).font(Theme.font(13)).foregroundStyle(Theme.muted)
                }
            }
        }
        .buttonStyle(.plain)
    }

    private func toggle(_ set: inout Set<String>, _ id: String) {
        if set.contains(id) { set.remove(id) } else { set.insert(id) }
    }

    private func send() {
        sending = true
        Task {
            var ok = 0, failures: [String] = []
            for t in tasks where pickedTasks.contains(t.id) {
                do { try await google.addTask(t, source: note.title); Synced.mark(note, t.id); ok += 1 }
                catch { failures.append(error.localizedDescription) }
            }
            for f in events where pickedEvents.contains(f.id) {
                do { try await google.addEvent(f, source: note.title); Synced.mark(note, f.id); ok += 1 }
                catch { failures.append(error.localizedDescription) }
            }
            sending = false
            if failures.isEmpty {
                UINotificationFeedbackGenerator().notificationOccurred(.success)
                AppModel.shared.say(Bubble(kind: .ready, icon: "checkmark.circle", title: "Sent to Google", body: "\(ok) item\(ok == 1 ? "" : "s") added."))
                dismiss()
            } else {
                result = "\(ok) sent. \(Set(failures).joined(separator: " "))"
            }
        }
    }
}

/// Already-pushed-to-Google markers (the Mac's ~/.nikxel/synced).
enum Synced {
    private static func key(_ n: Note) -> String { "synced:" + NoteName.stamp(n.stem) }
    static func has(_ n: Note, _ id: String) -> Bool { (UserDefaults.standard.stringArray(forKey: key(n)) ?? []).contains(id) }
    static func mark(_ n: Note, _ id: String) {
        var a = UserDefaults.standard.stringArray(forKey: key(n)) ?? []
        if !a.contains(id) { a.append(id) }
        UserDefaults.standard.set(a, forKey: key(n))
    }
}
