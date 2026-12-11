import EventKit
import SwiftUI

struct TodayView: View {
    @State private var today = Today.shared
    @State private var google = Google.shared
    @State private var settings = Settings.shared
    @State private var app = AppModel.shared

    var body: some View {
        NavigationStack {
            List {
                if !google.isConnected && !today.calendarAccess {
                    Section {
                        VStack(alignment: .leading, spacing: 10) {
                            Text("See your day here, and get a nudge a couple of minutes before each meeting.")
                                .font(Theme.font(15))
                            Button("Use this iPhone's calendars") { Task { await today.requestCalendar() } }
                            Button("Connect Google Calendar") { Task { await google.connect(); await today.refresh(force: true) } }
                        }
                        .padding(.vertical, 4)
                    }
                }
                if let e = today.googleError {
                    Section { Label(e, systemImage: "exclamationmark.triangle").foregroundStyle(Theme.red).font(Theme.font(14)) }
                }

                ForEach(days, id: \.0) { title, items in
                    Section(title) {
                        ForEach(items) { EventRow(item: $0) }
                    }
                }
                if days.isEmpty && (google.isConnected || today.calendarAccess) {
                    Section { Text("Nothing on the calendar today or tomorrow.").foregroundStyle(Theme.muted) }
                }

                TasksSection()
                DayReviewSection()

                Section("Reminders") {
                    if !today.remindersAccess {
                        Button("Show Apple Reminders here") { Task { await today.requestReminders() } }
                    } else if today.reminders.isEmpty {
                        Text("Nothing due. Nice.").foregroundStyle(Theme.muted)
                    } else {
                        ForEach(today.reminders, id: \.calendarItemIdentifier) { r in
                            Button { withAnimation { today.complete(r) } } label: {
                                HStack(spacing: 12) {
                                    Image(systemName: "circle").foregroundStyle(Theme.faint).font(.system(size: 20))
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(r.title ?? "").font(Theme.font(15)).foregroundStyle(Theme.ink)
                                        if let d = r.dueDateComponents?.date {
                                            Text(d.formatted(date: .abbreviated, time: r.dueDateComponents?.hour != nil ? .shortened : .omitted))
                                                .font(Theme.font(13)).foregroundStyle(d < Date() ? Theme.red : Theme.muted)
                                        }
                                    }
                                }
                            }
                            .buttonStyle(.plain)
                            .accessibilityHint("Marks it complete")
                        }
                    }
                }
            }
            .listStyle(.insetGrouped)
            .scrollContentBackground(.hidden)
            .background(Theme.paper)
            .navigationTitle("Today")
            .refreshable { await today.refresh(force: true) }
            .task { await today.refresh() }
        }
    }

    private var days: [(String, [Today.Item])] {
        let cal = Calendar.current
        let todayItems = today.events.filter { cal.isDateInToday($0.start) || ($0.start < Date() && $0.end > Date()) }
        let tomorrow = today.events.filter { cal.isDateInTomorrow($0.start) }
        return [("Today", todayItems), ("Tomorrow", tomorrow)].filter { !$0.1.isEmpty }
    }
}

struct EventRow: View {
    var item: Today.Item
    @State private var app = AppModel.shared

    var body: some View {
        let now = Date()
        let past = item.end < now
        let live = item.start <= now && item.end > now
        HStack(spacing: 12) {
            RoundedRectangle(cornerRadius: 2)
                .fill(item.calendarColor.map { Color(cgColor: $0) } ?? Theme.accent)
                .frame(width: 4)
            VStack(alignment: .leading, spacing: 2) {
                Text(item.title).font(Theme.font(15, .semibold)).foregroundStyle(past ? Theme.muted : Theme.ink)
                Text(item.allDay ? "All day" : "\(item.start.formatted(date: .omitted, time: .shortened)) – \(item.end.formatted(date: .omitted, time: .shortened))")
                    .font(Theme.font(13)).foregroundStyle(live ? Theme.accent : Theme.muted)
            }
            Spacer()
            if !past, let link = item.link {
                Link("Join", destination: link).font(Theme.font(14, .bold))
            }
        }
        .padding(.vertical, 2)
        .swipeActions(edge: .leading) {
            if !past && !item.allDay && !app.isRecording {
                Button { Task { await app.startRecording(mode: .meeting) } } label: { Label("Record", systemImage: "record.circle") }
                    .tint(Theme.red)
            }
        }
    }
}
