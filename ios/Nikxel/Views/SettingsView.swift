import PhotosUI
import SwiftUI
import WidgetKit

struct SettingsView: View {
    @State private var settings = Settings.shared
    @State private var google = Google.shared
    @State private var today = Today.shared
    @State private var locales: [Locale] = []
    @State private var avatarItem: PhotosPickerItem?
    @State private var avatarError: String?
    @State private var keyDraft = ""
    @State private var whatsNew = false

    private let languages = ["auto", "English", "Hindi", "Gujarati", "Marathi", "Spanish", "French", "German"]

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    NavigationLink { SetupChecklistPage() } label: {
                        Label(Setup.shared.missingRequired == 0 ? "Setup: all on" : "Setup: \(Setup.shared.missingRequired) left",
                              systemImage: Setup.shared.missingRequired == 0 ? "checkmark.seal" : "checklist.unchecked")
                    }
                }
                Section {
                    AccountPanel(showSignOut: true).padding(.vertical, 4)
                    if Account.shared.signedIn {
                        NavigationLink { OrgView() } label: {
                            Label("Open \(Account.shared.orgName.isEmpty ? "your organization" : Account.shared.orgName)", systemImage: "person.3")
                        }
                    }
                } header: { Text("Nikxel account") } footer: {
                    Text("Only what you pick goes to your organization: the minutes you share to a project, and your day when you send it. Never the transcript or the audio.")
                }

                Section {
                    TextField("Your name", text: $settings.userName).textContentType(.name)
                    NavigationLink("About me") { TextPage(title: "About me", text: $settings.userContext,
                        hint: "Your role, your team, the projects you're on. Nikxel keeps it in mind when it writes your notes and answers in chat.") }
                } header: { Text("You") } footer: {
                    Text("Your name is how Nikxel tells your voice apart in meeting minutes.")
                }

                Section {
                    Picker("Engine", selection: $settings.engine) {
                        ForEach(Engine.allCases) { Text($0.title).tag($0) }
                    }
                    if settings.engine == .mac {
                        MacPairPanel {}
                    } else if settings.engine == .apple {
                        if let why = AppleLLM.unavailableReason {
                            Label(why, systemImage: "exclamationmark.triangle").foregroundStyle(Theme.red).font(Theme.font(14))
                        } else {
                            Label("Ready, and nothing leaves this iPhone.", systemImage: "lock.shield").font(Theme.font(14)).foregroundStyle(Theme.green)
                        }
                    } else {
                        SecureField("Claude API key (sk-ant-…)", text: $keyDraft)
                            .textInputAutocapitalization(.never).autocorrectionDisabled()
                            .onSubmit { settings.claudeKey = keyDraft }
                            .onChange(of: keyDraft) { _, v in settings.claudeKey = v }
                        Picker("Model", selection: $settings.claudeModel) {
                            ForEach(Settings.claudeModels, id: \.id) { Text($0.name).tag($0.id) }
                        }
                        Link("Get an API key at console.anthropic.com", destination: URL(string: "https://console.anthropic.com/settings/keys")!)
                            .font(Theme.font(14))
                    }
                    Picker("Write notes in", selection: $settings.language) {
                        ForEach(languages, id: \.self) { Text($0 == "auto" ? "Same as spoken" : $0).tag($0) }
                    }
                    NavigationLink { TemplatesView() } label: {
                        LabeledContent("Summary template", value: SummaryTemplates.displayName(for: settings.summaryTemplate))
                    }
                    NavigationLink("Word fixes") { CorrectionsView() }
                    NavigationLink("Automations") { AutomationsView() }
                    NavigationLink("House style") { TextPage(title: "House style", text: $settings.summaryStyle,
                        hint: "How you like your summaries: shorter, no Agent Prompts, bullet-only, a section of your own… This overrides the default layout wherever they disagree.") }
                } header: { Text("Who writes the notes") } footer: {
                    switch settings.engine {
                    case .apple: Text("Apple Intelligence is free and private, and a smaller model: long meetings are read in parts. Agent Prompts need Claude.")
                    case .mac: Text("The transcript goes to your Mac, which writes the summary with Claude Code, as Nikxel does on the Mac. The audio never leaves this iPhone.")
                    case .claude: Text("The transcript is sent to Anthropic to write the summary. The audio never leaves this iPhone.")
                    }
                }

                Section {
                    Picker("Spoken language", selection: $settings.speechLocale) {
                        Text("Same as this iPhone").tag("")
                        ForEach(locales, id: \.identifier) { Text(Transcriber.name($0)).tag($0.identifier) }
                    }
                    Toggle("Keep the audio with each note", isOn: $settings.keepAudio)
                } header: { Text("Recording") } footer: {
                    Text("Speech is turned into text on this iPhone. For Hinglish, English (India) usually reads best.")
                }

                Section("Google") {
                    if google.isConnected {
                        LabeledContent("Connected", value: google.email ?? "Google account")
                        Button("Disconnect", role: .destructive) { google.disconnect(); Task { await today.refresh(force: true) } }
                    } else {
                        Button { Task { await google.connect(); await today.refresh(force: true) } } label: {
                            HStack { Text("Connect Google Account"); if google.busy { Spacer(); ProgressView() } }
                        }
                    }
                    if google.isConnected {
                        Label(google.hasMail ? "Chat can read and draft your mail" : "Mail is off: reconnect and tick Gmail to let the chat read and draft mail",
                              systemImage: google.hasMail ? "envelope.badge" : "envelope")
                            .font(Theme.font(13)).foregroundStyle(Theme.muted)
                    }
                    if let e = google.lastError { Text(e).font(Theme.font(13)).foregroundStyle(Theme.red) }
                }

                Section {
                    Toggle("This iPhone's calendars", isOn: $settings.useAppleCalendar)
                        .onChange(of: settings.useAppleCalendar) { _, on in Task { if on && !today.calendarAccess { await today.requestCalendar() } else { await today.refresh(force: true) } } }
                    Toggle("Apple Reminders", isOn: $settings.useReminders)
                        .onChange(of: settings.useReminders) { _, on in Task { if on && !today.remindersAccess { await today.requestReminders() } else { await today.refresh(force: true) } } }
                    Stepper(settings.reminderLead == 0 ? "Meeting nudges off" : "Nudge \(settings.reminderLead) min before",
                            value: $settings.reminderLead, in: 0...15)
                        .onChange(of: settings.reminderLead) { _, _ in Task { await today.scheduleNotifications() } }
                    Toggle("Evening nudge to sum up my day", isOn: Binding(get: { settings.dayReviewAt >= 0 },
                                                                         set: { settings.dayReviewAt = $0 ? 21 * 60 + 30 : -1; DayReview.schedule() }))
                    if settings.dayReviewAt >= 0 {
                        DatePicker("At", selection: Binding(get: {
                            Calendar.current.date(bySettingHour: settings.dayReviewAt / 60, minute: settings.dayReviewAt % 60, second: 0, of: Date()) ?? Date()
                        }, set: { d in
                            let c = Calendar.current.dateComponents([.hour, .minute], from: d)
                            settings.dayReviewAt = (c.hour ?? 21) * 60 + (c.minute ?? 30); DayReview.schedule()
                        }), displayedComponents: .hourAndMinute)
                    }
                } header: { Text("Calendar & reminders") }

                Section {
                    HStack(spacing: 16) {
                        AnimatedSprite(pose: .idle).frame(width: 64, height: 64)
                        VStack(alignment: .leading, spacing: 6) {
                            PhotosPicker("Use my own sprite sheet", selection: $avatarItem, matching: .images)
                            if SpriteSheet.customURL.map({ FileManager.default.fileExists(atPath: $0.path) }) == true {
                                Button("Back to the default", role: .destructive) { resetAvatar() }
                            }
                        }
                    }
                    if let e = avatarError { Text(e).font(Theme.font(13)).foregroundStyle(Theme.red) }
                    Toggle("Float over other apps", isOn: $settings.floatingAvatar)
                        .onChange(of: settings.floatingAvatar) { _, on in on ? FloatingAvatar.shared.enable() : FloatingAvatar.shared.disable() }
                } header: { Text("Avatar") } footer: {
                    Text("Floating: when you leave Nikxel, the avatar follows you in a small window over other apps, with the timer and a ▶ button to record. ")
                    + Text("A 256×640 sheet: 4 frames across, 10 poses down, transparent background (the same layout as the Mac's sprites.png).")
                }

                Section {
                    Label("Siri: \"Record a meeting with Nikxel\"", systemImage: "mic")
                    Label("Action button: Settings › Action Button › Shortcut › Nikxel", systemImage: "button.vertical.right.press")
                    Label("Control Center and Lock Screen: add the Nikxel Record control", systemImage: "switch.2")
                    Label("Your notes are in Files › On My iPhone › Nikxel", systemImage: "folder")
                } header: { Text("Shortcuts") }

                Section {
                    Button("What's new") { whatsNew = true }
                    Button("Show the welcome again") { settings.onboarded = false }
                    LabeledContent("Version", value: Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "")
                }
            }
            .scrollContentBackground(.hidden)
            .background(Theme.paper)
            .navigationTitle("Settings")
            .task {
                keyDraft = settings.claudeKey
                if locales.isEmpty { locales = await Transcriber.supportedLocales() }
            }
            .onChange(of: avatarItem) { _, item in if let item { importAvatar(item) } }
            .sheet(isPresented: $whatsNew) { WhatsNewView(releases: WhatsNew.releases) }
        }
    }

    private func importAvatar(_ item: PhotosPickerItem) {
        Task {
            avatarError = nil
            guard let data = try? await item.loadTransferable(type: Data.self), let img = UIImage(data: data)?.cgImage else {
                avatarError = "That image couldn't be read."; return
            }
            guard abs(Double(img.width) / Double(img.height) - 0.4) < 0.02 else {
                avatarError = "That's \(img.width)×\(img.height). A sprite sheet is 4 frames wide and 10 tall (256×640)."; return
            }
            // Scale to exactly 256x640 with nearest-neighbour, so frames stay crisp.
            let ctx = CGContext(data: nil, width: 256, height: 640, bitsPerComponent: 8, bytesPerRow: 0,
                                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
            ctx.interpolationQuality = .none
            ctx.draw(img, in: CGRect(x: 0, y: 0, width: 256, height: 640))
            guard let out = ctx.makeImage(), let png = UIImage(cgImage: out).pngData(), let url = SpriteSheet.customURL else {
                avatarError = "Custom avatars need the app group (a signed build)."; return
            }
            try? png.write(to: url, options: .atomic)
            SpriteSheet.shared.reload()
            WidgetCenter.shared.reloadAllTimelines()
            AppModel.shared.flash(.done, for: 2)
        }
    }

    private func resetAvatar() {
        if let url = SpriteSheet.customURL { try? FileManager.default.removeItem(at: url) }
        SpriteSheet.shared.reload()
        WidgetCenter.shared.reloadAllTimelines()
    }
}

struct TextPage: View {
    var title: String
    @Binding var text: String
    var hint: String

    var body: some View {
        Form {
            Section {
                TextEditor(text: $text).frame(minHeight: 220).font(Theme.font(16))
            } footer: { Text(hint) }
        }
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
    }
}
