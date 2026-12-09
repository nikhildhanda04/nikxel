import AppIntents
import BackgroundTasks
import SwiftUI
import UserNotifications

@main
struct NikxelApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @Environment(\.scenePhase) private var phase

    var body: some Scene {
        WindowGroup {
            RootView()
                .onOpenURL { url in Self.handle(url) }
        }
        .onChange(of: phase) { _, p in
            guard p == .active else { return }
            Library.shared.reload()
            AppModel.shared.retryWaiting()
            Task { await Today.shared.refresh() }
        }
    }

    /// nikxel://record?mode=notes, nikxel://stop, nikxel://chat
    @MainActor static func handle(_ url: URL) {
        let app = AppModel.shared
        switch url.host() {
        case "record":
            let mode = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?
                .first { $0.name == "mode" }.flatMap { CaptureMode(rawValue: $0.value ?? "") }
            Task { await app.startRecording(mode: mode) }
        case "stop": Task { await app.stopRecording() }
        case "chat": app.tab = .chat
        case "today": app.tab = .today
        case "library": app.tab = .library
        case "settings": app.tab = .settings
        case "home": app.tab = .home
        default: break
        }
    }
}

final class AppDelegate: NSObject, UIApplicationDelegate, UNUserNotificationCenterDelegate {
    static let refreshId = "com.nikxel.Nikxel.refresh"

    func application(_ application: UIApplication, didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        let center = UNUserNotificationCenter.current()
        center.delegate = self
        let record = UNNotificationAction(identifier: "RECORD", title: "Record this meeting", options: [.foreground])
        center.setNotificationCategories([UNNotificationCategory(identifier: "EVENT", actions: [record], intentIdentifiers: [])])

        // Refreshes the calendar, so the meeting notifications and widget stay current.
        BGTaskScheduler.shared.register(forTaskWithIdentifier: Self.refreshId, using: .main) { task in
            Self.scheduleRefresh()
            let work = Task { @MainActor in
                await Today.shared.refresh(force: true)
                task.setTaskCompleted(success: true)
            }
            task.expirationHandler = { work.cancel() }
        }
        Self.scheduleRefresh()
        NikxelShortcuts.updateAppShortcutParameters()
        return true
    }

    static func scheduleRefresh() {
        let req = BGAppRefreshTaskRequest(identifier: refreshId)
        req.earliestBeginDate = Date().addingTimeInterval(30 * 60)
        try? BGTaskScheduler.shared.submit(req)
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification) async -> UNNotificationPresentationOptions {
        [.banner, .sound, .list]
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse) async {
        let info = response.notification.request.content.userInfo
        await MainActor.run {
            let app = AppModel.shared
            if response.actionIdentifier == "RECORD" {
                Task { await app.startRecording(mode: .meeting) }
            } else if let path = info["note"] as? String {
                Library.shared.reload()
                if let n = Library.shared.note(at: URL(fileURLWithPath: path)) { app.tab = .library; app.openNote = n }
            } else if let id = info["automation"] as? String {
                app.tab = .home
                Automations.shared.run(id: id)
            } else if info["dayReview"] != nil {
                app.tab = .today
                Task {
                    try? await Task.sleep(for: .milliseconds(600))
                    NotificationCenter.default.post(name: .writeDayReview, object: nil)
                }
            } else if info["event"] != nil {
                app.tab = .today
            }
        }
    }
}

/// "Hey Siri, record a meeting with Nikxel", the Action button, Spotlight.
struct NikxelShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(intent: StartRecordingIntent(), phrases: [
            "Record a meeting with \(.applicationName)",
            "Start recording in \(.applicationName)",
            "Record \(\.$mode) with \(.applicationName)",
        ], shortTitle: "Start Recording", systemImageName: "record.circle")
        AppShortcut(intent: StopRecordingIntent(), phrases: [
            "Stop recording in \(.applicationName)",
            "Stop \(.applicationName)",
        ], shortTitle: "Stop Recording", systemImageName: "stop.circle")
    }
}
