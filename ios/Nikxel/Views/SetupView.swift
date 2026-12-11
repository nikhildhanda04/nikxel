import AVFoundation
import EventKit
import FoundationModels
import Speech
import SwiftUI
import UserNotifications

/// Everything Nikxel needs on this iPhone, as one checklist: what each thing is
/// for, whether it's on, and the exact way to turn it on. Re-checks itself every
/// few seconds and whenever you come back from Settings, so a tick appears the
/// moment you've done it.
@MainActor @Observable
final class Setup {
    static let shared = Setup()

    enum State: Equatable { case done, todo, denied, waiting, unsupported }

    struct Item: Identifiable, Equatable {
        enum ID: String { case mic, speech, ai, notifications, calendar, reminders, google, floating }
        var id: ID
        var title: String
        var why: String
        var icon: String
        var state: State
        var required: Bool
        /// The numbered steps for the parts only the user can do in Settings.
        var steps: [String] = []
    }

    private(set) var items: [Item] = []
    var missingRequired: Int { items.filter { $0.required && $0.state != .done && $0.state != .unsupported }.count }
    var doneCount: Int { items.filter { $0.state == .done }.count }

    private init() { refreshSync() }

    func refresh() async {
        refreshSync()
        let n = await UNUserNotificationCenter.current().notificationSettings().authorizationStatus
        if let i = items.firstIndex(where: { $0.id == .notifications }) {
            items[i].state = n == .authorized || n == .provisional ? .done : n == .denied ? .denied : .todo
        }
    }

    private func refreshSync() {
        let notif = items.first { $0.id == .notifications }?.state ?? .todo
        var out: [Item] = []

        let mic = AVAudioApplication.shared.recordPermission
        out.append(Item(id: .mic, title: "Microphone", why: "To record your meetings and talks.", icon: "mic.fill",
                        state: mic == .granted ? .done : mic == .denied ? .denied : .todo, required: true))

        let sp = SFSpeechRecognizer.authorizationStatus()
        out.append(Item(id: .speech, title: "Speech to text", why: "To turn what was said into text, on this iPhone.", icon: "waveform",
                        state: sp == .authorized ? .done : (sp == .denied || sp == .restricted) ? .denied : .todo, required: true))

        out.append(aiItem())

        out.append(Item(id: .notifications, title: "Notifications", why: "When your notes are ready, and a nudge before each meeting.",
                        icon: "bell.badge.fill", state: notif, required: true))

        let cal = EKEventStore.authorizationStatus(for: .event)
        out.append(Item(id: .calendar, title: "Calendar", why: "To show your day and answer \"what's next?\" in chat.", icon: "calendar",
                        state: cal == .fullAccess ? .done : (cal == .denied || cal == .restricted || cal == .writeOnly) ? .denied : .todo, required: false))

        let rem = EKEventStore.authorizationStatus(for: .reminder)
        out.append(Item(id: .reminders, title: "Reminders", why: "To show what's due, and add the ones you ask for in chat.", icon: "checklist",
                        state: rem == .fullAccess ? .done : (rem == .denied || rem == .restricted) ? .denied : .todo, required: false))

        let g = Google.shared
        out.append(Item(id: .google, title: "Google account", why: "Google Calendar, Tasks, and Gmail in chat.", icon: "person.crop.circle.badge.checkmark",
                        state: g.isConnected ? .done : .todo, required: false))

        out.append(Item(id: .floating, title: "Floating avatar", why: "Nikxel follows you over other apps, with a ▶ to record.", icon: "pip",
                        state: !FloatingAvatar.shared.isSupported ? .unsupported : Settings.shared.floatingAvatar ? .done : .todo, required: false,
                        steps: ["Open Nikxel, then swipe up to go Home: the avatar floats along.",
                                "If it doesn't: iPhone Settings › General › Picture in Picture › turn on Start PiP Automatically."]))
        if out != items { items = out }
    }

    private func aiItem() -> Item {
        var item = Item(id: .ai, title: "Apple Intelligence", why: "Writes your minutes and answers in chat, on this iPhone, for free.",
                        icon: "sparkles", state: .todo, required: true)
        let s = Settings.shared
        if s.engine == .mac {
            item.title = "Your Mac"
            item.why = "Your Mac writes the notes with Claude Code: it needs to be paired once."
            item.state = MacBridge.shared.isPaired ? .done : .todo
            item.steps = ["On the Mac: Nikxel's menu bar icon › Pair iPhone…", "Here: Settings › Who writes the notes › Pair my Mac, and type the code."]
            return item
        }
        if s.engine == .claude {
            item.title = "Claude key"
            item.why = "You chose Claude to write the notes: it needs your API key."
            item.state = s.claudeKey.isEmpty ? .todo : .done
            item.steps = ["Get a key at console.anthropic.com › API Keys.", "Paste it in Nikxel › Settings › Who writes the notes."]
            return item
        }
        let model = SystemLanguageModel.default
        // The full name with the region: Apple supports English (US/UK/Australia) but not English (India).
        let lang = Locale(identifier: "en").localizedString(forIdentifier: Locale.preferredLanguages.first ?? Locale.current.identifier) ?? "this language"
        let base = Locale.current.language.languageCode?.identifier ?? ""
        let sameLanguage = model.supportedLanguages.filter { $0.languageCode?.identifier == base }
            .compactMap { l -> String? in
                guard let c = l.languageCode?.identifier else { return nil }
                return Locale(identifier: "en").localizedString(forIdentifier: c + (l.region.map { "_" + $0.identifier } ?? ""))
            }
            .sorted { ($0.contains("United States") ? 0 : 1, $0) < ($1.contains("United States") ? 0 : 1, $1) }
        let suggest = sameLanguage.isEmpty ? "English (United States)" : sameLanguage.joined(separator: " or ")
        switch AppleLLM.unavailableKind {
        case .ready:
            item.state = .done

        case .off:
            item.state = .todo
            item.steps = [
                "Open the iPhone's Settings app.",
                "Tap Apple Intelligence & Siri.",
                "Turn on Apple Intelligence (tap Turn On if it asks).",
                "Keep the iPhone on Wi-Fi and charging while it downloads, 10 to 15 minutes.",
            ]
            if !model.supportsLocale(Locale.current) {
                item.steps = [
                    "This is why it won't turn on: your iPhone's language is \(lang), and Apple Intelligence doesn't support it yet. It needs \(suggest).",
                    "Open the iPhone's Settings app › General › Language & Region.",
                    "Tap iPhone Language, pick \(suggest.components(separatedBy: " or ").first ?? suggest), and confirm. The iPhone restarts its screen.",
                    "Then Settings › Apple Intelligence & Siri › Language: pick the same one.",
                    "Turn on Apple Intelligence on that same page.",
                    "Keep the iPhone on Wi-Fi and charging while it downloads, 10 to 15 minutes.",
                    "Your date and number formats, and the Indian region, stay as they are.",
                ]
            }
            item.steps.append("Not there? The iPhone language and the Siri language must match: Settings › Apple Intelligence & Siri › Language.")
        case .downloading:
            item.state = .waiting
            item.steps = ["It's on and downloading. Keep the iPhone on Wi-Fi and charging; this ticks by itself when it's ready."]
        case .unsupported:
            item.state = .unsupported
            item.steps = ["This iPhone can't run Apple Intelligence (it needs an iPhone 15 Pro or newer).",
                          "Use Claude instead: Settings › Who writes the notes › Claude, and paste your key."]
        case .other:
            item.state = .waiting
            item.steps = ["Apple Intelligence isn't available right now. Restart the iPhone if this stays."]
        }
        return item
    }

    /// The button's job for each item.
    func act(_ id: Item.ID) async {
        let state = items.first { $0.id == id }?.state
        if state == .denied { openAppSettings(); return }
        switch id {
        case .mic: _ = await AVAudioApplication.requestRecordPermission()
        case .speech:
            _ = await withCheckedContinuation { c in SFSpeechRecognizer.requestAuthorization { c.resume(returning: $0) } }
        case .ai:
            if Settings.shared.engine.isBig { AppModel.shared.tab = .settings } else { AppleLLM.openSettings() }
        case .notifications:
            _ = try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound, .badge])
        case .calendar: await Today.shared.requestCalendar()
        case .reminders: await Today.shared.requestReminders()
        case .google: await Google.shared.connect(); await Today.shared.refresh(force: true)
        case .floating:
            Settings.shared.floatingAvatar = true
            FloatingAvatar.shared.start()
        }
        await refresh()
    }

    /// Every system prompt that can be shown, one after another (the welcome's "Allow everything").
    func requestAll() async {
        _ = await AVAudioApplication.requestRecordPermission()
        if SFSpeechRecognizer.authorizationStatus() == .notDetermined {
            _ = await withCheckedContinuation { c in SFSpeechRecognizer.requestAuthorization { c.resume(returning: $0) } }
        }
        _ = try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound, .badge])
        if EKEventStore.authorizationStatus(for: .event) == .notDetermined { await Today.shared.requestCalendar() }
        if EKEventStore.authorizationStatus(for: .reminder) == .notDetermined { await Today.shared.requestReminders() }
        await refresh()
    }

    /// What's left that a system prompt can still ask for.
    var askable: Bool {
        items.contains { [.mic, .speech, .notifications, .calendar, .reminders].contains($0.id) && $0.state == .todo }
    }

    func openAppSettings() {
        if let u = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(u) }
    }
}

/// The checklist, used full screen from Settings and Home, and inside the welcome.
struct SetupChecklist: View {
    @State private var setup = Setup.shared
    @State private var busy: Setup.Item.ID?
    @State private var expanded: Setup.Item.ID?
    @Environment(\.scenePhase) private var phase
    private let tick = Timer.publish(every: 3, on: .main, in: .common).autoconnect()

    var body: some View {
        VStack(spacing: 10) {
            ForEach(setup.items) { item in row(item) }
        }
        .task { await setup.refresh() }
        .onReceive(tick) { _ in Task { await setup.refresh() } }
        .onChange(of: phase) { _, p in if p == .active { Task { await setup.refresh(); AppModel.shared.retryWaiting() } } }
        .onChange(of: setup.items.first { $0.id == .ai }?.state) { _, s in if s == .done { AppModel.shared.retryWaiting() } }
    }

    private func row(_ item: Setup.Item) -> some View {
        let open = expanded == item.id || (item.state != .done && !item.steps.isEmpty && item.id == .ai)
        return VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 12) {
                Image(systemName: item.icon)
                    .font(.system(size: 17, weight: .semibold)).foregroundStyle(.white)
                    .frame(width: 34, height: 34)
                    .background(color(item), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(item.title).font(Theme.font(16, .bold)).foregroundStyle(Theme.ink)
                        if !item.required { Text("optional").font(Theme.font(11)).foregroundStyle(Theme.muted) }
                    }
                    Text(item.why).font(Theme.font(13)).foregroundStyle(Theme.muted).fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 8)
                trailing(item)
            }
            if open && !item.steps.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(Array(item.steps.enumerated()), id: \.offset) { i, s in
                        HStack(alignment: .top, spacing: 8) {
                            Text("\(i + 1)").font(Theme.font(12, .bold)).foregroundStyle(Theme.paper)
                                .frame(width: 20, height: 20).background(Theme.ink2, in: Circle())
                            Text(s).font(Theme.font(14)).foregroundStyle(Theme.ink2).fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
                .padding(.leading, 46)
            }
            if item.state == .denied {
                Text("It was turned off. Tap Open Settings, then turn \(item.title) on for Nikxel.")
                    .font(Theme.font(13)).foregroundStyle(Theme.red).padding(.leading, 46)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .card(padding: 14)
        .contentShape(Rectangle())
        .onTapGesture { withAnimation { expanded = expanded == item.id ? nil : item.id } }
    }

    @ViewBuilder private func trailing(_ item: Setup.Item) -> some View {
        switch item.state {
        case .done:
            Image(systemName: "checkmark.circle.fill").font(.system(size: 24)).foregroundStyle(Theme.green).accessibilityLabel("On")
        case .waiting:
            ProgressView()
        case .unsupported:
            Text("Not on this iPhone").font(Theme.font(12)).foregroundStyle(Theme.muted)
        case .todo, .denied:
            Button {
                busy = item.id
                Task { await Setup.shared.act(item.id); busy = nil }
            } label: {
                if busy == item.id { ProgressView().frame(width: 60) }
                else { Text(item.state == .denied || item.id == .ai ? "Open Settings" : "Turn On").font(Theme.font(14, .bold)).foregroundStyle(Theme.paper) }
            }
            .buttonStyle(.borderedProminent).tint(Theme.ink).foregroundStyle(Theme.paper)
        }
    }

    private func color(_ item: Setup.Item) -> Color {
        switch item.state {
        case .done: Theme.green
        case .denied: Theme.red
        case .unsupported: Theme.faint
        default: Theme.accent
        }
    }
}

struct SetupView: View {
    @State private var setup = Setup.shared
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    Text(setup.missingRequired == 0
                         ? "All set. Everything Nikxel needs is on."
                         : "\(setup.missingRequired) thing\(setup.missingRequired == 1 ? "" : "s") left before Nikxel can do everything.")
                        .font(Theme.font(16, .semibold)).foregroundStyle(setup.missingRequired == 0 ? Theme.green : Theme.ink2)
                    SetupChecklist()
                    Text("Your recordings, notes and settings stay on this iPhone.")
                        .font(Theme.font(12)).foregroundStyle(Theme.muted)
                }
                .padding(20)
            }
            .background(Theme.paper)
            .navigationTitle("Set up Nikxel")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
    }
}

/// On Home while something required is off.
struct SetupBanner: View {
    @State private var setup = Setup.shared
    @State private var showing = false

    var body: some View {
        if setup.missingRequired > 0 {
            Button { showing = true } label: {
                HStack(spacing: 12) {
                    Image(systemName: "checklist.unchecked").font(.system(size: 20, weight: .semibold)).foregroundStyle(Theme.accent)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Finish setting up").font(Theme.font(16, .bold)).foregroundStyle(Theme.ink)
                        Text("\(setup.missingRequired) thing\(setup.missingRequired == 1 ? "" : "s") left, \(names)")
                            .font(Theme.font(13)).foregroundStyle(Theme.muted).lineLimit(2)
                    }
                    Spacer()
                    Image(systemName: "chevron.right").foregroundStyle(Theme.faint)
                }
                .card(padding: 14)
            }
            .buttonStyle(.plain)
            .sheet(isPresented: $showing) { SetupView() }
            .task { await setup.refresh() }
        } else {
            Color.clear.frame(height: 0).task { await setup.refresh() }
        }
    }

    private var names: String {
        setup.items.filter { $0.required && $0.state != .done && $0.state != .unsupported }.map { $0.title.lowercased() }.joined(separator: ", ")
    }
}

struct SetupChecklistPage: View {
    var body: some View {
        ScrollView { SetupChecklist().padding(20) }
            .background(Theme.paper)
            .navigationTitle("Setup")
    }
}

/// Home's "What's connected", like the Mac's: each thing Nikxel works with, on or off,
/// and one tap to turn it on (or to where it's changed).
struct ConnectedCard: View {
    @State private var setup = Setup.shared
    @State private var account = Account.shared
    @State private var settings = Settings.shared
    @State private var busy: Setup.Item.ID?

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("What's connected").font(Theme.font(15, .bold)).foregroundStyle(Theme.ink)
            VStack(spacing: 0) {
                row("Notes written by", writer.name, writer.on, icon: "sparkles") { AppModel.shared.tab = .settings }
                Divider()
                row("Team", account.signedIn ? (account.orgName.isEmpty ? "Signed in" : account.orgName) : "Not signed in",
                    account.signedIn, icon: "person.2.fill") { AppModel.shared.tab = .settings }
                ForEach([Setup.Item.ID.google, .calendar, .reminders], id: \.self) { id in
                    if let item = setup.items.first(where: { $0.id == id }) {
                        Divider()
                        row(item.title, item.state == .done ? "Connected" : item.state == .denied ? "Turned off in iPhone Settings" : "Not connected",
                            item.state == .done, icon: item.icon) {
                            if item.state == .denied { setup.openAppSettings() }
                            else if item.state != .done { busy = id; Task { await setup.act(id); busy = nil } }
                        }
                    }
                }
            }
            .card(padding: 4)
        }
        .task { await setup.refresh() }
    }

    /// Who writes the notes, and whether it can right now.
    private var writer: (name: String, on: Bool) {
        switch settings.engine {
        case .apple:
            let ok = setup.items.first { $0.id == .ai }?.state == .done
            return ("Apple Intelligence", ok)
        case .claude: return ("Claude", !settings.claudeKey.isEmpty)
        case .mac:
            let mb = MacBridge.shared
            return (mb.isPaired ? mb.macName : "My Mac (not paired)", mb.isPaired)
        }
    }

    private func row(_ title: String, _ sub: String, _ on: Bool, icon: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 12) {
                Image(systemName: icon).font(.system(size: 16, weight: .semibold)).foregroundStyle(Theme.accent).frame(width: 26)
                VStack(alignment: .leading, spacing: 1) {
                    Text(title).font(Theme.font(15, .semibold)).foregroundStyle(Theme.ink)
                    Text(sub).font(Theme.font(12)).foregroundStyle(Theme.muted).lineLimit(1)
                }
                Spacer()
                Text(on ? "On" : "Off").font(Theme.font(12, .bold))
                    .padding(.horizontal, 8).padding(.vertical, 3)
                    .foregroundStyle(on ? Theme.green : Theme.red)
                    .background((on ? Theme.green : Theme.red).opacity(0.14), in: Capsule())
            }
            .padding(.horizontal, 12).padding(.vertical, 10)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}
