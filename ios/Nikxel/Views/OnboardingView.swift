import FoundationModels
import SwiftUI

/// The setup wizard, first thing on launch (the Mac's setup window): one step a
/// screen, with the avatar and a progress bar. iOS's own pop-ups are asked for
/// as soon as their step opens; what iOS can't ask for (Apple Intelligence,
/// anything turned off before) is a numbered guide whose lines tick themselves as
/// the user does them in Settings. Required steps can't be skipped; until they're
/// done, Nikxel opens here again, at the first step still missing.
struct OnboardingView: View {
    enum Step: Int, CaseIterable { case hello, permissions, ai, google, floating, ready }

    @State private var settings = Settings.shared
    @State private var setup = Setup.shared
    @State private var google = Google.shared
    @State private var account = Account.shared
    @State private var step: Step = .hello
    @State private var asking = false
    @State private var keyDraft = ""
    @Environment(\.scenePhase) private var phase
    private let tick = Timer.publish(every: 2, on: .main, in: .common).autoconnect()

    var body: some View {
        ZStack {
            Theme.paper.ignoresSafeArea()
            VStack(spacing: 0) {
                progress.padding(.top, 14).padding(.horizontal, 24)
                AnimatedSprite(pose: pose).frame(width: 112, height: 112).padding(.top, 14)
                ScrollView {
                    Group {
                        switch step {
                        case .hello: hello
                        case .permissions: permissions
                        case .ai: ai
                        case .google: googleStep
                        case .floating: floating
                        case .ready: ready
                        }
                    }
                    .frame(maxWidth: 460, alignment: .leading)
                    .padding(.horizontal, 24).padding(.vertical, 12)
                    .id(step)
                    .transition(.asymmetric(insertion: .move(edge: .trailing).combined(with: .opacity), removal: .opacity))
                }
                .scrollBounceBehavior(.basedOnSize)
                buttons.padding(.horizontal, 24).padding(.bottom, 16).padding(.top, 8)
            }
        }
        .task {
            keyDraft = settings.claudeKey
            await setup.refresh()
            // Coming back to finish: start at the first step still missing.
            if settings.welcomed { step = firstMissing ?? .ready }
        }
        .onReceive(tick) { _ in Task { await setup.refresh() } }
        .onChange(of: phase) { _, p in if p == .active { Task { await setup.refresh() } } }
        .onChange(of: step) { _, s in
            settings.welcomed = settings.welcomed || s.rawValue > 0
            if s == .permissions { askAll() }
        }
        #if DEBUG
        .onReceive(NotificationCenter.default.publisher(for: .eyesWelcome)) { n in
            withAnimation { step = Step(rawValue: n.object as? Int ?? 0) ?? .hello }
        }
        #endif
    }

    // MARK: Chrome

    private var pose: AvatarPose {
        switch step {
        case .hello: .petted
        case .permissions: asking ? .thinking : .idle
        case .ai: aiReady ? .done : .thinking
        case .google: .typing
        case .floating: .pounce
        case .ready: .momReady
        }
    }

    private var progress: some View {
        HStack(spacing: 6) {
            ForEach(Step.allCases, id: \.self) { s in
                Capsule().fill(s.rawValue <= step.rawValue ? Theme.ink : Theme.line2).frame(height: 5)
            }
        }
        .accessibilityLabel("Step \(step.rawValue + 1) of \(Step.allCases.count)")
    }

    private var buttons: some View {
        VStack(spacing: 10) {
            Button {
                withAnimation(.spring(duration: 0.4)) { next() }
            } label: {
                Text(primaryTitle).font(Theme.font(17, .bold)).frame(maxWidth: .infinity, minHeight: 54)
            }
            .buttonStyle(.plain)
            .foregroundStyle(Theme.paper)
            .background(canContinue ? Theme.ink : Theme.faint, in: Capsule())
            .disabled(!canContinue)
            HStack {
                if step != .hello {
                    Button("Back") { withAnimation { step = Step(rawValue: step.rawValue - 1)! } }
                        .font(Theme.font(15, .semibold)).foregroundStyle(Theme.ink2)
                }
                Spacer()
                if let skip = skipTitle {
                    Button(skip) {
                        if step == .ai { settings.aiSkipped = true }
                        withAnimation { step = Step(rawValue: step.rawValue + 1)! }
                    }
                        .font(Theme.font(15, .semibold)).foregroundStyle(Theme.muted)
                }
            }
            .frame(minHeight: 22)
        }
    }

    private var primaryTitle: String {
        switch step {
        case .hello: "Let's set up"
        case .permissions: canContinue ? "Next" : "Allow the ones above first"
        case .ai: canContinue ? "Next" : "Waiting for it…"
        case .google: google.isConnected ? "Next" : "Connect Google"
        case .floating: "Next"
        case .ready: "Start using Nikxel"
        }
    }

    private var skipTitle: String? {
        switch step {
        case .ai: aiReady ? nil : "Skip for now"
        case .google: google.isConnected ? nil : "Skip this step"
        case .floating: "Skip"
        default: nil
        }
    }

    private var canContinue: Bool {
        switch step {
        case .permissions: requiredPermissionsDone
        case .ai: aiReady
        default: true
        }
    }

    private func next() {
        switch step {
        case .google where !google.isConnected:
            Task { await google.connect(); await Today.shared.refresh(force: true) }
        case .ready:
            settings.onboarded = true
            Task { await Today.shared.refresh(force: true); AppModel.shared.retryWaiting() }
        default:
            step = Step(rawValue: step.rawValue + 1)!
        }
    }

    private func state(_ id: Setup.Item.ID) -> Setup.State { setup.items.first { $0.id == id }?.state ?? .todo }
    private var requiredPermissionsDone: Bool { [.mic, .speech, .notifications].allSatisfy { state($0) == .done } }
    private var aiReady: Bool { state(.ai) == .done }
    private var firstMissing: Step? {
        if !requiredPermissionsDone { return .permissions }
        if !aiReady && !settings.aiSkipped { return .ai }
        return nil
    }

    private func askAll() {
        guard setup.askable, !asking else { return }
        asking = true
        Task { await setup.requestAll(); asking = false }
    }

    // MARK: Steps

    private var hello: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Hi, I'm Nikxel.").font(Theme.font(30, .bold)).foregroundStyle(Theme.ink)
            Text("I record your meetings and talks, write the notes, and keep an eye on your day.")
                .font(Theme.font(17)).foregroundStyle(Theme.ink2)
            // The same account as the desktop app, so nobody has to sign up twice.
            AccountPanel(showSignOut: false).card(padding: 14)
            if !account.signedIn || settings.userName.trimmingCharacters(in: .whitespaces).isEmpty {
                if !account.signedIn {
                    Text("Or start without an account:").font(Theme.font(14)).foregroundStyle(Theme.muted)
                }
                TextField("What should I call you?", text: $settings.userName)
                    .textContentType(.name).font(Theme.font(17)).padding(14)
                    .background(Theme.card, in: RoundedRectangle(cornerRadius: 14))
                    .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(Theme.line2))
            }
            Text("Setup has five short steps. Only the permissions are needed now; the rest can wait.")
                .font(Theme.font(14)).foregroundStyle(Theme.muted)
        }
    }

    private var permissions: some View {
        VStack(alignment: .leading, spacing: 12) {
            title("Allow these", "iOS asks about each one now. Tap Allow every time.")
            ForEach(setup.items.filter { [.mic, .speech, .notifications, .calendar, .reminders].contains($0.id) }) { item in
                permissionRow(item)
            }
            if setup.items.contains(where: { $0.state == .denied }) {
                Button("Open Settings to turn them on") { setup.openAppSettings() }
                    .buttonStyle(.borderedProminent).tint(Theme.ink).foregroundStyle(Theme.paper)
                Text("In Settings › Nikxel, switch on each one that's red, then come back. They tick here by themselves.")
                    .font(Theme.font(13)).foregroundStyle(Theme.muted)
            } else if setup.askable && !asking {
                Button("Ask again") { askAll() }.font(Theme.font(15, .semibold))
            }
        }
    }

    private func permissionRow(_ item: Setup.Item) -> some View {
        HStack(spacing: 12) {
            Image(systemName: item.icon).font(.system(size: 16, weight: .semibold)).foregroundStyle(.white)
                .frame(width: 32, height: 32)
                .background(item.state == .done ? Theme.green : item.state == .denied ? Theme.red : Theme.faint,
                            in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 6) {
                    Text(item.title).font(Theme.font(16, .bold)).foregroundStyle(Theme.ink)
                    if !item.required { Text("optional").font(Theme.font(11)).foregroundStyle(Theme.muted) }
                }
                Text(item.state == .denied ? "Turned off. Switch it on in Settings." : item.why)
                    .font(Theme.font(13)).foregroundStyle(item.state == .denied ? Theme.red : Theme.muted)
            }
            Spacer()
            if item.state == .done { Image(systemName: "checkmark.circle.fill").font(.system(size: 22)).foregroundStyle(Theme.green) }
            else if asking { ProgressView() }
        }
        .card(padding: 12)
    }

    private var ai: some View {
        VStack(alignment: .leading, spacing: 12) {
            if settings.engine == .mac {
                title("Use your Mac", "Your Mac writes the notes with Claude Code, the same way Nikxel does on the Mac. No key, nothing on a server. The Mac and iPhone need to be on the same Wi-Fi, with Nikxel open on the Mac.")
                MacPairPanel { Task { await setup.refresh() } }
                Button("Use Apple Intelligence instead") { settings.engine = .apple; Task { await setup.refresh() } }
                    .font(Theme.font(14, .semibold)).foregroundStyle(Theme.ink2)
            } else if settings.engine == .claude {
                title("Your Claude key", "Claude writes your notes. Paste your API key from console.anthropic.com.")
                SecureField("sk-ant-…", text: $keyDraft)
                    .textInputAutocapitalization(.never).autocorrectionDisabled()
                    .padding(14).background(Theme.card, in: RoundedRectangle(cornerRadius: 14))
                    .onChange(of: keyDraft) { _, v in settings.claudeKey = v; Task { await setup.refresh() } }
                Button("Use Apple Intelligence instead (free)") { settings.engine = .apple; Task { await setup.refresh() } }
                    .font(Theme.font(15, .semibold))
            } else {
                title("Turn on Apple Intelligence", "It writes your minutes and answers in chat, on this iPhone, for free. iOS doesn't let apps switch it on, so here's exactly where to go. Each line ticks by itself when it's done.")
                ForEach(Array(aiGuide.enumerated()), id: \.offset) { i, g in
                    HStack(alignment: .top, spacing: 10) {
                        ZStack {
                            Circle().fill(g.done ? Theme.green : g.now ? Theme.ink : Theme.line2).frame(width: 24, height: 24)
                            if g.done { Image(systemName: "checkmark").font(.system(size: 12, weight: .bold)).foregroundStyle(.white) }
                            else { Text("\(i + 1)").font(Theme.font(12, .bold)).foregroundStyle(g.now ? Theme.paper : Theme.ink2) }
                        }
                        Text(g.text).font(Theme.font(15, g.now ? .semibold : .regular))
                            .foregroundStyle(g.done ? Theme.muted : Theme.ink).fixedSize(horizontal: false, vertical: true)
                    }
                }
                if AppleLLM.unavailableKind != .ready && AppleLLM.unavailableKind != .unsupported {
                    Button { AppleLLM.openSettings() } label: {
                        Text("Open Settings").font(Theme.font(16, .bold)).frame(maxWidth: .infinity, minHeight: 46)
                    }
                    .buttonStyle(.borderedProminent).tint(Theme.ink).foregroundStyle(Theme.paper)
                }
                Button { settings.engine = .mac; Task { await setup.refresh() } } label: {
                    Label("Use my Mac instead (no key)", systemImage: "laptopcomputer").font(Theme.font(16, .bold)).frame(maxWidth: .infinity, minHeight: 46)
                }
                .buttonStyle(.bordered).tint(Theme.ink)
                Button("Use Claude with my own key instead") { settings.engine = .claude; Task { await setup.refresh() } }
                    .font(Theme.font(14, .semibold)).foregroundStyle(Theme.ink2)
            }
        }
    }

    /// The Apple Intelligence guide, each line ticked from what iOS reports.
    private var aiGuide: [(text: String, done: Bool, now: Bool)] {
        let kind = AppleLLM.unavailableKind
        if kind == .unsupported {
            return [("This iPhone can't run Apple Intelligence (it needs an iPhone 15 Pro or newer). Use Claude with your own key instead.", false, true)]
        }
        let model = SystemLanguageModel.default
        let langOK = model.supportsLocale(Locale.current) || kind == .ready
        let lang = Locale(identifier: "en").localizedString(forIdentifier: Locale.preferredLanguages.first ?? Locale.current.identifier) ?? "your language"
        let on = kind == .ready || kind == .downloading
        let ready = kind == .ready
        var out: [(String, Bool, Bool)] = []
        out.append((langOK ? "iPhone language is supported."
                    : "Change the iPhone's language: it's \(lang), which Apple Intelligence doesn't support yet. Settings › General › Language & Region › iPhone Language › English (US). Your region and formats stay Indian.",
                    langOK, !langOK))
        out.append(("Settings › Apple Intelligence & Siri: set Language to English (US), then turn on Apple Intelligence.", on, langOK && !on))
        if langOK && !on {
            out.append(("Still not ticking after you turned it on? Restart the iPhone once: after a language change it often only switches on for real after a restart.", false, false))
        }
        out.append(("Let it download: Wi-Fi and charging, usually 10 to 15 minutes.", ready, on && !ready))
        return out
    }

    private var googleStep: some View {
        VStack(alignment: .leading, spacing: 12) {
            title("Connect Google", "Optional. Your Google Calendar on Today, action items into Google Tasks, follow-up meetings with a Meet link, and Gmail in chat.")
            if google.isConnected {
                Label(google.email ?? "Connected", systemImage: "checkmark.circle.fill").foregroundStyle(Theme.green).font(Theme.font(16, .bold))
                if !google.hasMail {
                    Text("Gmail wasn't ticked, so chat can't read mail. You can reconnect later in Settings.").font(Theme.font(13)).foregroundStyle(Theme.muted)
                }
            } else {
                Text("On Google's page, leave every box ticked.").font(Theme.font(14)).foregroundStyle(Theme.muted)
                if google.busy { ProgressView() }
            }
            if let e = google.lastError { Text(e).font(Theme.font(13)).foregroundStyle(Theme.red) }
        }
    }

    private var floating: some View {
        VStack(alignment: .leading, spacing: 12) {
            title("I can follow you", "When you leave Nikxel, I float over your other apps in a small window, with the recording timer and a ▶ to start or stop recording. Tap me to come back.")
            Toggle("Float over other apps", isOn: $settings.floatingAvatar)
                .font(Theme.font(16, .semibold)).tint(Theme.green)
                .onChange(of: settings.floatingAvatar) { _, on in on ? FloatingAvatar.shared.enable() : FloatingAvatar.shared.disable() }
            Text("If I don't appear when you go Home: Settings › General › Picture in Picture › Start PiP Automatically.")
                .font(Theme.font(13)).foregroundStyle(Theme.muted)
        }
    }

    private var ready: some View {
        VStack(alignment: .leading, spacing: 12) {
            title("All set\(settings.userName.isEmpty ? "" : ", \(settings.userName.split(separator: " ").first.map(String.init) ?? "")").",
                  "Tap the big button to record a meeting, or double-tap me. Ask me anything in Chat. Your day is in Today.")
            ForEach(setup.items.filter { $0.state != .unsupported }) { item in
                HStack(spacing: 10) {
                    Image(systemName: item.state == .done ? "checkmark.circle.fill" : "circle")
                        .foregroundStyle(item.state == .done ? Theme.green : Theme.faint)
                    Text(item.title).font(Theme.font(15)).foregroundStyle(item.state == .done ? Theme.ink : Theme.muted)
                    if !item.required && item.state != .done { Text("later in Settings").font(Theme.font(12)).foregroundStyle(Theme.faint) }
                }
            }
        }
    }

    private func title(_ t: String, _ sub: String) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(t).font(Theme.font(26, .bold)).foregroundStyle(Theme.ink)
            Text(sub).font(Theme.font(15)).foregroundStyle(Theme.ink2).fixedSize(horizontal: false, vertical: true)
        }
        .padding(.bottom, 4)
    }
}
