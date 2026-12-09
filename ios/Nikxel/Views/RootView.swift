import SwiftUI

struct RootView: View {
    @State private var app = AppModel.shared
    @State private var settings = Settings.shared
    @State private var whatsNew: [WhatsNew.Release] = []
    @State private var setupNeeded = false

    var body: some View {
        TabView(selection: $app.tab) {
            Tab("Nikxel", systemImage: "face.smiling", value: AppTab.home) { HomeView() }
            Tab("Library", systemImage: "doc.text", value: AppTab.library) { LibraryView() }
            Tab("Chat", systemImage: "bubble.left.and.text.bubble.right", value: AppTab.chat) { ChatView() }
            Tab("Today", systemImage: "calendar", value: AppTab.today) { TodayView() }
            Tab("Settings", systemImage: "gearshape", value: AppTab.settings) { SettingsView() }
        }
        .tint(Theme.accent)
        .fullScreenCover(isPresented: Binding(get: { !settings.onboarded }, set: { settings.onboarded = !$0 })) {
            OnboardingView()
        }
        .sheet(isPresented: Binding(get: { !whatsNew.isEmpty && settings.onboarded }, set: { if !$0 { whatsNew = []; WhatsNew.markSeen() } })) {
            WhatsNewView(releases: whatsNew)
        }
        .sheet(isPresented: $setupNeeded) { SetupView() }
        #if DEBUG
        .onReceive(NotificationCenter.default.publisher(for: .eyesSetup)) { _ in setupNeeded = true }
        #endif
        .task {
            // Something required is still off: walk them through it once each launch.
            await Setup.shared.refresh()
            // Something required is off (a permission taken back, the AI switched off): the wizard
            // comes first again, at that step, like the Mac's setup window.
            let blocking = Setup.shared.items.filter { $0.required && $0.state != .done && $0.state != .unsupported && !($0.id == .ai && settings.aiSkipped) }
            if settings.onboarded && !blocking.isEmpty && !UserDefaults.standard.bool(forKey: "selfTest") {
                settings.welcomed = true
                settings.onboarded = false
            }
            whatsNew = WhatsNew.unseen()
            SummaryTemplates.seedIfMissing()
            DayReview.schedule()
            FloatingAvatar.shared.enable()
            #if DEBUG
            // `-openTab library` on launch, for screenshots without the URL prompt.
            if let t = UserDefaults.standard.string(forKey: "openTab") { NikxelApp.handle(URL(string: "nikxel://\(t)")!) }
            if UserDefaults.standard.bool(forKey: "selfTest") { Task { await SelfTest.run() } }
            if UserDefaults.standard.bool(forKey: "eyes") { DebugEyes.start() }
            if UserDefaults.standard.bool(forKey: "retryJobs") { for j in Library.shared.jobs { Task { await app.process(j) } } }
            if UserDefaults.standard.bool(forKey: "openLatest"), let n = Library.shared.notes.first { app.tab = .library; app.openNote = n }
            #endif
            await Today.shared.refresh(force: true)
        }
    }
}
