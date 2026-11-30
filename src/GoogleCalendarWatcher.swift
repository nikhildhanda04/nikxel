import Foundation
import Cocoa

/// Polls the primary Google Calendar and nudges the avatar shortly before an
/// event starts.
///
/// All the OAuth plumbing this used to own -- creds, tokens, the loopback
/// listener, refresh -- now lives in GoogleAuth, shared with GoogleSync so both
/// features run off one grant and one token file.
/// An event and the Google account it came from.
struct AccountEvent { let account: String; let event: [String: Any] }

class GoogleCalendarWatcher {
    let stateMachine: StateMachine
    private var timer: Timer?
    private var firedEventIds: Set<String> = []
    private var leadMinutes: Int = 2
    /// Each fetch looks a poll ahead and sets a timer per event, so the alert
    /// still lands on time; this used to be a fetch every 30 seconds.
    private let pollInterval: TimeInterval = 300
    private static let iso: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter(); f.formatOptions = [.withInternetDateTime]; return f
    }()
    private static let isoFractional: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter(); f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]; return f
    }()
    private static let dayOnly: DateFormatter = {
        let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd"; f.timeZone = TimeZone.current; return f
    }()

    var onReminder: ((String) -> Void)?

    init(stateMachine: StateMachine) {
        self.stateMachine = stateMachine
    }

    /// Polls while ANY connected account is authorized, not just the active one: a call on
    /// one profile's calendar must still be seen while another profile is active.
    func start() {
        GoogleAuth.onAnyAuthorized = { [weak self] in self?.scheduleTimer() }
        if GoogleAuth.all.contains(where: \.isAuthorized) { scheduleTimer() }
    }

    func stop() {
        timer?.invalidate(); timer = nil
        GoogleAuth.onAnyAuthorized = nil
        GoogleAuth.all.forEach { $0.stop() }
    }

    func reauthenticate() {
        if let g = GoogleAuth.active { g.reauthenticate() } else { GoogleAuth.add { _ in } }
    }

    func setLeadMinutes(_ m: Int) { leadMinutes = max(0, m) }

    // MARK: - Polling

    private func scheduleTimer() {
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: pollInterval, repeats: true) { [weak self] _ in self?.checkUpcoming() }
        timer?.fire()
    }

    /// Every authorized account's upcoming events, fetched in parallel, merged, then the reminder logic.
    private func checkUpcoming() {
        let accounts = GoogleAuth.all.filter(\.isAuthorized)
        guard !accounts.isEmpty else { timer?.invalidate(); timer = nil; return }  // nobody left to poll
        let group = DispatchGroup()
        let lock = NSLock()
        var perAccount: [String: [[String: Any]]] = [:]
        for g in accounts {
            group.enter()
            g.withAccessToken { token in
                guard let token = token else { group.leave(); return }
                self.fetchEvents(account: g, accessToken: token) { items in
                    lock.lock(); perAccount[g.email] = items; lock.unlock()
                    group.leave()
                }
            }
        }
        group.notify(queue: .main) { [weak self] in self?.remind(Self.merge(perAccount)) }
    }

    private func fetchEvents(account: GoogleAuth, accessToken: String, done: @escaping ([[String: Any]]) -> Void) {
        let now = Date()
        let windowEnd = now.addingTimeInterval(TimeInterval(leadMinutes * 60) + pollInterval + 60)
        let iso = Self.iso
        var components = URLComponents(string: "https://www.googleapis.com/calendar/v3/calendars/primary/events")!
        components.queryItems = [
            URLQueryItem(name: "timeMin", value: iso.string(from: now)),
            URLQueryItem(name: "timeMax", value: iso.string(from: windowEnd)),
            URLQueryItem(name: "singleEvents", value: "true"),
            URLQueryItem(name: "orderBy", value: "startTime"),
            URLQueryItem(name: "maxResults", value: "10")
        ]
        var req = URLRequest(url: components.url!)
        req.setValue("Bearer \(accessToken)", forHTTPHeaderField: "Authorization")
        URLSession.shared.dataTask(with: req) { data, resp, _ in
            guard let data = data,
                  let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { done([]); return }
            // 401 -> force a refresh on the next tick
            if let http = resp as? HTTPURLResponse, http.statusCode == 401 {
                account.invalidateAccessToken()
                done([]); return
            }
            done(obj["items"] as? [[String: Any]] ?? [])
        }.resume()
    }

    /// One event per iCalUID across accounts: the first account (sorted) keeps it.
    /// Events without an iCalUID can't be matched, so they are all kept.
    static func merge(_ perAccount: [String: [[String: Any]]]) -> [AccountEvent] {
        var seen = Set<String>(), out: [AccountEvent] = []
        for account in perAccount.keys.sorted() {
            for e in perAccount[account] ?? [] {
                if let k = eventKey(e) { guard seen.insert(k).inserted else { continue } }
                out.append(AccountEvent(account: account, event: e))
            }
        }
        return out
    }

    /// iCalUID + start: with singleEvents every instance of a recurring event shares the
    /// master's iCalUID, so the start tells today's standup from tomorrow's. nil without an iCalUID.
    static func eventKey(_ e: [String: Any]) -> String? {
        guard let uid = e["iCalUID"] as? String else { return nil }
        let s = e["start"] as? [String: Any]
        return uid + "|" + ((s?["dateTime"] as? String) ?? (s?["date"] as? String) ?? "")
    }

    private func remind(_ events: [AccountEvent]) {
        for item in events.map(\.event) {
            guard let eventId = Self.eventKey(item) ?? (item["id"] as? String) else { continue }
            if firedEventIds.contains(eventId) { continue }
            let title = (item["summary"] as? String) ?? "Meeting"
            guard let start = item["start"] as? [String: Any] else { continue }
            let startStr = (start["dateTime"] as? String) ?? (start["date"] as? String) ?? ""
            guard let startDate = Self.parseGCalDate(startStr) else { continue }
            let secondsUntil = startDate.timeIntervalSinceNow
            guard secondsUntil > 0 else { continue }
            firedEventIds.insert(eventId)
            // Wall-clock, so a Mac that sleeps through it doesn't alert late.
            let fireIn = max(0, secondsUntil - Double(leadMinutes * 60))
            DispatchQueue.main.asyncAfter(wallDeadline: .now() + fireIn) { [weak self] in
                let left = startDate.timeIntervalSinceNow
                guard let self = self, left > -60 else { return }
                let minutesUntil = max(1, Int(left / 60))
                let when = minutesUntil <= 1 ? "starting now" : "in \(minutesUntil) min"
                self.stateMachine.triggerAlert()
                self.onReminder?("📅 \(title) — \(when)")
            }
        }
        if firedEventIds.count > 200 { firedEventIds.removeAll() }
    }

    static func parseGCalDate(_ s: String) -> Date? {
        if let d = iso.date(from: s) { return d }
        if let d = isoFractional.date(from: s) { return d }
        // All-day events: "YYYY-MM-DD"
        return dayOnly.date(from: s)
    }
}
