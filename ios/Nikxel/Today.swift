import EventKit
import Foundation
import Observation
import UserNotifications

/// Today's events (Google Calendar and the phone's own calendars) and open
/// reminders, and the "starts in 2 minutes" notifications the Mac shows as a bubble.
@MainActor @Observable
final class Today {
    static let shared = Today()

    struct Item: Identifiable, Hashable {
        enum Source: String { case google, apple }
        var id: String
        var title: String
        var start: Date
        var end: Date
        var allDay: Bool
        var link: URL?
        var source: Source
        var calendarColor: CGColor?

        static func == (a: Item, b: Item) -> Bool { a.id == b.id && a.start == b.start && a.title == b.title }
        func hash(into h: inout Hasher) { h.combine(id); h.combine(start) }
    }

    private(set) var events: [Item] = []
    private(set) var reminders: [EKReminder] = []
    private(set) var calendarAccess = false
    private(set) var remindersAccess = false
    private(set) var googleError: String?
    private(set) var loading = false

    let store = EKEventStore()
    private var lastRefresh = Date.distantPast

    private init() {
        calendarAccess = EKEventStore.authorizationStatus(for: .event) == .fullAccess
        remindersAccess = EKEventStore.authorizationStatus(for: .reminder) == .fullAccess
        NotificationCenter.default.addObserver(forName: .EKEventStoreChanged, object: store, queue: .main) { [weak self] _ in
            Task { @MainActor in await self?.refresh(force: true) }
        }
    }

    func requestCalendar() async {
        calendarAccess = (try? await store.requestFullAccessToEvents()) ?? false
        await refresh(force: true)
    }

    func requestReminders() async {
        remindersAccess = (try? await store.requestFullAccessToReminders()) ?? false
        await refresh(force: true)
    }

    /// The next event that hasn't ended, skipping all-day ones.
    var next: Item? { events.first { !$0.allDay && $0.end > Date() } }

    func refresh(force: Bool = false) async {
        guard force || Date().timeIntervalSince(lastRefresh) > 60 else { return }
        lastRefresh = Date()
        loading = true
        defer { loading = false }
        let s = Settings.shared
        var items: [Item] = []

        if Google.shared.isConnected {
            do {
                items += try await Google.shared.events().map {
                    Item(id: "g:" + $0.id, title: $0.title, start: $0.start, end: $0.end, allDay: $0.allDay, link: $0.link, source: .google)
                }
                googleError = nil
            } catch { googleError = error.localizedDescription }
        }

        if s.useAppleCalendar, calendarAccess {
            let from = Calendar.current.startOfDay(for: Date())
            let to = Calendar.current.date(byAdding: .day, value: 2, to: from)!
            let pred = store.predicateForEvents(withStart: from, end: to, calendars: nil)
            let googleTitles = Set(items.map { "\($0.title)|\(Int($0.start.timeIntervalSince1970))" })
            for e in store.events(matching: pred) {
                // The same Google calendar is often also added to the phone: keep one.
                let key = "\(e.title ?? "")|\(Int(e.startDate.timeIntervalSince1970))"
                guard !googleTitles.contains(key) else { continue }
                if let me = e.attendees?.first(where: { $0.isCurrentUser }), me.participantStatus == .declined { continue }
                items.append(Item(id: "a:" + (e.eventIdentifier ?? UUID().uuidString), title: e.title ?? "(No title)",
                                  start: e.startDate, end: e.endDate, allDay: e.isAllDay,
                                  link: Self.videoLink(in: [e.url?.absoluteString, e.location, e.notes]),
                                  source: .apple, calendarColor: e.calendar.cgColor))
            }
        }
        events = items.sorted { ($0.allDay ? 0 : 1, $0.start) < ($1.allDay ? 0 : 1, $1.start) }

        if s.useReminders, remindersAccess { reminders = await fetchReminders() } else { reminders = [] }

        await scheduleNotifications()
        publish()
    }

    private func fetchReminders() async -> [EKReminder] {
        let end = Calendar.current.date(byAdding: .day, value: 1, to: Calendar.current.startOfDay(for: Date()))
        let pred = store.predicateForIncompleteReminders(withDueDateStarting: nil, ending: end, calendars: nil)
        let found: [EKReminder] = await withCheckedContinuation { cont in
            store.fetchReminders(matching: pred) { cont.resume(returning: $0 ?? []) }
        }
        return found.sorted { ($0.dueDateComponents?.date ?? .distantFuture) < ($1.dueDateComponents?.date ?? .distantFuture) }
    }

    func complete(_ r: EKReminder) {
        r.isCompleted = true
        try? store.save(r, commit: true)
        reminders.removeAll { $0.calendarItemIdentifier == r.calendarItemIdentifier }
    }

    /// The first Meet / Zoom / Teams / Jitsi link in any of these fields.
    static func videoLink(in fields: [String?]) -> URL? {
        let pattern = #"https://(meet\.google\.com|[\w.-]*zoom\.us|teams\.microsoft\.com|teams\.live\.com|meet\.jit\.si)/[^\s<>"]+"#
        for f in fields.compactMap({ $0 }) {
            if let r = f.range(of: pattern, options: .regularExpression) { return URL(string: String(f[r])) }
        }
        return nil
    }

    // MARK: Notifications

    /// One notification `reminderLead` minutes before each timed event today and tomorrow.
    func scheduleNotifications() async {
        let center = UNUserNotificationCenter.current()
        let pending = await center.pendingNotificationRequests().map(\.identifier).filter { $0.hasPrefix("event:") }
        center.removePendingNotificationRequests(withIdentifiers: pending)
        let lead = Settings.shared.reminderLead
        guard lead > 0 else { return }
        let now = Date()
        for e in events where !e.allDay {
            let fire = e.start.addingTimeInterval(TimeInterval(-lead * 60))
            guard fire > now else { continue }
            let content = UNMutableNotificationContent()
            content.title = e.title
            content.body = "Starts in \(lead) minute\(lead == 1 ? "" : "s")\(e.link != nil ? " · tap to record it" : "")"
            content.sound = .default
            content.interruptionLevel = .timeSensitive
            content.userInfo = ["event": e.id, "link": e.link?.absoluteString ?? ""]
            content.categoryIdentifier = "EVENT"
            let comps = Calendar.current.dateComponents([.year, .month, .day, .hour, .minute, .second], from: fire)
            let req = UNNotificationRequest(identifier: "event:\(e.id)", content: content,
                                            trigger: UNCalendarNotificationTrigger(dateMatching: comps, repeats: false))
            try? await center.add(req)
        }
    }

    private func publish() {
        var snap = WidgetSnapshot.load()
        snap.events = events.filter { !$0.allDay && $0.end > Date() }.prefix(4).map {
            WidgetSnapshot.Event(title: $0.title, start: $0.start, end: $0.end, hasVideoLink: $0.link != nil)
        }
        snap.save()
    }
}
