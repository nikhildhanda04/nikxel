import SwiftUI

// MARK: - Summary templates

struct TemplatesView: View {
    @State private var settings = Settings.shared
    @State private var list: [(slug: String, name: String)] = []
    @State private var newName = ""
    @State private var adding = false

    var body: some View {
        List {
            Section {
                ForEach(list, id: \.slug) { t in
                    HStack {
                        Button {
                            settings.summaryTemplate = t.slug
                        } label: {
                            HStack {
                                Image(systemName: settings.summaryTemplate == t.slug ? "checkmark.circle.fill" : "circle")
                                    .foregroundStyle(settings.summaryTemplate == t.slug ? Theme.accent : Theme.faint)
                                Text(t.name).foregroundStyle(Theme.ink)
                            }
                        }
                        .buttonStyle(.plain)
                        Spacer()
                        NavigationLink("") { TemplateEditor(slug: t.slug) }.frame(width: 24)
                    }
                    .swipeActions {
                        if !SummaryTemplates.isShipped(t.slug) {
                            Button("Delete", role: .destructive) { SummaryTemplates.delete(t.slug); reload() }
                        }
                    }
                }
            } footer: {
                Text("A template reshapes your minutes for your role: a developer keeps the technical detail and Agent Prompts, HR drops them and records commitments word for word. Tap › to read or change one. With Apple Intelligence, a template steers the wording; new sections need Claude.")
            }
            Section {
                Button { newName = ""; adding = true } label: { Label("New template", systemImage: "plus") }
            }
        }
        .navigationTitle("Summary template")
        .onAppear(perform: reload)
        .alert("New template", isPresented: $adding) {
            TextField("Sales calls", text: $newName)
            Button("Cancel", role: .cancel) {}
            Button("Create") {
                if let slug = SummaryTemplates.create(named: newName, copying: settings.summaryTemplate) {
                    settings.summaryTemplate = slug
                }
                reload()
            }
        } message: { Text("It starts as a copy of the one you use now.") }
    }

    private func reload() { list = SummaryTemplates.available() }
}

struct TemplateEditor: View {
    var slug: String
    @State private var text = ""
    @State private var loaded = false

    var body: some View {
        Form {
            Section {
                TextEditor(text: $text).font(.system(size: 14, design: .monospaced)).frame(minHeight: 360)
            } footer: {
                Text("Plain instructions, one per line. Lines starting with # are notes to yourself and are ignored.")
            }
            if SummaryTemplates.isShipped(slug) {
                Section { Button("Reset to Nikxel's version", role: .destructive) { SummaryTemplates.reset(slug); text = SummaryTemplates.raw(slug) } }
            }
        }
        .navigationTitle(SummaryTemplates.displayName(for: slug))
        .navigationBarTitleDisplayMode(.inline)
        .onAppear { if !loaded { text = SummaryTemplates.raw(slug); loaded = true } }
        .onDisappear { SummaryTemplates.save(slug, body: text) }
    }
}

// MARK: - Word fixes

struct CorrectionsView: View {
    @State private var fixes = Corrections.load()
    @State private var wrong = ""
    @State private var right = ""

    var body: some View {
        Form {
            Section {
                TextField("Heard as (e.g. Pryia)", text: $wrong).autocorrectionDisabled()
                TextField("Should be (e.g. Priya)", text: $right).autocorrectionDisabled()
                Button("Add") {
                    Corrections.add(wrong, right); fixes = Corrections.load(); wrong = ""; right = ""
                }
                .disabled(wrong.trimmingCharacters(in: .whitespaces).isEmpty || right.trimmingCharacters(in: .whitespaces).isEmpty)
            } footer: {
                Text("Names and words the transcription keeps getting wrong. Nikxel fixes them before writing every summary.")
            }
            if !fixes.isEmpty {
                Section("Fixes") {
                    ForEach(fixes) { f in
                        HStack { Text(f.wrong).foregroundStyle(Theme.muted); Image(systemName: "arrow.right").foregroundStyle(Theme.faint); Text(f.right) }
                    }
                    .onDelete { idx in fixes.remove(atOffsets: idx); Corrections.save(fixes) }
                }
            }
        }
        .navigationTitle("Word fixes")
    }
}

// MARK: - Editing a note

struct EditNoteSheet: View {
    var note: Note
    var onDone: () -> Void
    @State private var instruction = ""
    @State private var working = false
    @State private var result: String?
    @State private var error: String?
    @FocusState private var focused: Bool
    @Environment(\.dismiss) private var dismiss

    private let examples = ["Speaker 2 is Rahul", "Make the summary shorter", "Merge the first two action items", "Due date for the deck is Friday"]

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("What should change?", text: $instruction, axis: .vertical)
                        .lineLimit(2...5).focused($focused)
                } footer: { Text("Say it the way you'd tell a person. Tap the mic on the keyboard to speak it.") }
                Section {
                    ForEach(examples, id: \.self) { e in Button(e) { instruction = e } .font(Theme.font(14)) }
                } header: { Text("For example") }
                if let r = result { Section { Label(r, systemImage: "checkmark.circle").foregroundStyle(Theme.green) } }
                if let e = error { Section { Text(e).foregroundStyle(Theme.red) } }
            }
            .navigationTitle("Edit with Nikxel")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Close") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    if working { ProgressView() } else {
                        Button("Apply") { apply() }.disabled(instruction.trimmingCharacters(in: .whitespaces).isEmpty)
                    }
                }
            }
            .onAppear { focused = true }
        }
        .presentationDetents([.medium, .large])
    }

    private func apply() {
        working = true; error = nil; result = nil
        Task {
            do {
                result = try await NoteEdit.apply(instruction, to: note)
                instruction = ""
                onDone()
            } catch { self.error = AppleLLM.describe(error) }
            working = false
        }
    }
}

// MARK: - Tasks

struct TasksSection: View {
    @State private var library = Library.shared
    @AppStorage("tasksMineOnly") private var mineOnly = false
    @State private var showAll = false

    var body: some View {
        let _ = library.notes.count
        let open = Tasks.all().filter { !$0.item.done && (!mineOnly || $0.isMine) }
        Section {
            Picker("Show", selection: $mineOnly) {
                Text("Everyone's").tag(false)
                Text("Mine").tag(true)
            }
            .pickerStyle(.segmented)
            if open.isEmpty {
                Text(mineOnly ? "Nothing open with your name on it." : "No open tasks from your meetings.").foregroundStyle(Theme.muted)
            }
            ForEach(showAll ? open : Array(open.prefix(6))) { TaskRow(entry: $0) }
            if open.count > 6 {
                Button(showAll ? "Show fewer" : "Show all \(open.count)") { withAnimation { showAll.toggle() } }.font(Theme.font(14))
            }
        } header: { Text("Tasks from meetings") }
    }
}

struct TaskRow: View {
    var entry: TaskEntry
    @State private var app = AppModel.shared
    @State private var sent = false

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Button { withAnimation { Tasks.setDone(entry, !entry.item.done) } } label: {
                Image(systemName: entry.item.done ? "checkmark.circle.fill" : "circle")
                    .font(.system(size: 20)).foregroundStyle(entry.item.done ? Theme.green : Theme.faint)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(entry.item.done ? "Mark open" : "Mark done")
            VStack(alignment: .leading, spacing: 3) {
                Text(entry.item.task).font(Theme.font(15)).foregroundStyle(Theme.ink).strikethrough(entry.item.done)
                HStack(spacing: 6) {
                    Text(entry.item.owner)
                    if let d = entry.item.dueDate {
                        Text("·")
                        Text(d.formatted(.dateTime.day().month(.abbreviated)))
                            .foregroundStyle(d < Calendar.current.startOfDay(for: Date()) && !entry.item.done ? Theme.red : Theme.muted)
                    }
                    Text("·")
                    Text(entry.note.title).lineLimit(1)
                }
                .font(Theme.font(12)).foregroundStyle(Theme.muted)
            }
        }
        .contentShape(Rectangle())
        .onTapGesture { app.tab = .library; app.openNote = entry.note }
        .swipeActions(edge: .leading) {
            if Google.shared.isConnected {
                Button {
                    Task { try? await Google.shared.addTask(entry.item, source: entry.note.title) }
                } label: { Label("Google Tasks", systemImage: "checklist") }.tint(Theme.accent)
            }
        }
    }
}

// MARK: - Day in review

struct DayReviewSection: View {
    @State private var working = false
    @State private var error: String?
    @State private var showing: URL?
    @State private var tick = 0
    @State private var sending: SendDayItem?

    var body: some View {
        let _ = tick
        let today = DayReview.existing(for: Date())
        Section {
            if let md = today {
                Button { showing = DayReview.url(for: Date()) } label: {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Today in review").font(Theme.font(15, .bold)).foregroundStyle(Theme.ink)
                        Text(Note.headline(of: md)).font(Theme.font(14)).foregroundStyle(Theme.ink2).lineLimit(3)
                    }
                }
                .buttonStyle(.plain)
            }
            Button { write() } label: {
                HStack {
                    Label(today == nil ? "Sum up my day" : "Write it again", systemImage: "moon.stars")
                    if working { Spacer(); ProgressView() }
                }
            }
            .disabled(working)
            if let md = today, Account.shared.signedIn {
                let day = DayReview.dayFormatter.string(from: Date())
                Button { sending = SendDayItem(date: day, md: md) } label: {
                    Label(DaySend.sent(day) != nil ? "Send again" : "Send my day", systemImage: "paperplane")
                }
            }
            if let e = error { Text(e).font(Theme.font(13)).foregroundStyle(Theme.red) }
            let past = DayReview.all().filter { !Calendar.current.isDateInToday($0.day) }
            if !past.isEmpty {
                NavigationLink("Past days (\(past.count))") { PastDaysView() }
            }
        } header: { Text("Day in review") }
        .sheet(item: $showing) { MarkdownFileSheet(url: $0, title: "Day in review") }
        .sheet(item: $sending, onDismiss: { tick += 1 }) { SendDaySheet(date: $0.date, md: $0.md) }
        .onReceive(NotificationCenter.default.publisher(for: .writeDayReview)) { _ in write() }
    }

    private func write() {
        working = true; error = nil
        Task {
            do { showing = try await DayReview.write(); tick += 1 } catch { self.error = AppleLLM.describe(error) }
            working = false
        }
    }
}

extension Notification.Name { static let writeDayReview = Notification.Name("nikxel.writeDayReview") }

/// A day and its review, for the Send my day sheet.
struct SendDayItem: Identifiable { let date: String; let md: String; var id: String { date } }

struct PastDaysView: View {
    @State private var showing: URL?
    @State private var sending: SendDayItem?
    var body: some View {
        List(DayReview.all(), id: \.url) { d in
            Button { showing = d.url } label: {
                VStack(alignment: .leading, spacing: 3) {
                    Text(d.day.formatted(.dateTime.weekday(.wide).day().month(.wide))).font(Theme.font(15, .semibold)).foregroundStyle(Theme.ink)
                    Text(Note.headline(of: (try? String(contentsOf: d.url, encoding: .utf8)) ?? "")).font(Theme.font(13)).foregroundStyle(Theme.muted).lineLimit(2)
                }
            }
            .swipeActions {
                if Account.shared.signedIn {
                    Button("Send") { send(d.day, d.url) }.tint(Theme.green)
                }
            }
            .contextMenu {
                if Account.shared.signedIn { Button("Send this day", systemImage: "paperplane") { send(d.day, d.url) } }
            }
        }
        .navigationTitle("Past days")
        .sheet(item: $showing) { MarkdownFileSheet(url: $0, title: "Day in review") }
        .sheet(item: $sending) { SendDaySheet(date: $0.date, md: $0.md) }
    }

    private func send(_ day: Date, _ url: URL) {
        sending = SendDayItem(date: DayReview.dayFormatter.string(from: day), md: (try? String(contentsOf: url, encoding: .utf8)) ?? "")
    }
}

struct MarkdownFileSheet: View {
    var url: URL
    var title: String
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        NavigationStack {
            ScrollView {
                MarkdownView(markdown: (try? String(contentsOf: url, encoding: .utf8)) ?? "").padding(20)
            }
            .background(Theme.paper)
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) { ShareLink(item: url) }
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
        }
    }
}

// MARK: - What's new

struct WhatsNewView: View {
    var releases: [WhatsNew.Release]
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                ForEach(releases) { r in
                    Section(r.id) {
                        ForEach(r.items, id: \.self) { it in
                            VStack(alignment: .leading, spacing: 6) {
                                Text(it.title).font(Theme.font(16, .bold)).foregroundStyle(Theme.ink)
                                Text(it.body).font(Theme.font(14)).foregroundStyle(Theme.ink2)
                            }
                            .padding(.vertical, 4)
                        }
                    }
                }
            }
            .navigationTitle("What's new")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { WhatsNew.markSeen(); dismiss() } } }
        }
    }
}

// MARK: - Automations

struct AutomationsView: View {
    @State private var autos = Automations.shared
    @State private var editing: Automation?

    var body: some View {
        List {
            Section {
                ForEach(autos.list) { a in
                    Button { editing = a } label: {
                        HStack {
                            VStack(alignment: .leading, spacing: 3) {
                                Text(a.name).font(Theme.font(15, .semibold)).foregroundStyle(a.enabled ? Theme.ink : Theme.muted)
                                Text(a.when).font(Theme.font(13)).foregroundStyle(Theme.muted)
                            }
                            Spacer()
                            if autos.running == a.id { ProgressView() }
                        }
                    }
                    .swipeActions {
                        Button("Delete", role: .destructive) { autos.delete(a) }
                        Button("Run now") { autos.run(id: a.id) }.tint(Theme.accent)
                    }
                }
                Button { editing = Automation(name: "", trigger: .meeting, instruction: "") } label: { Label("New automation", systemImage: "plus") }
            } footer: {
                Text("Nikxel does these by itself with the chat's tools: tasks, reminders, calendar, mail drafts. It never sends mail. A daily one comes as a notification and runs when you tap it.")
            }
            if autos.list.isEmpty {
                Section("Ideas") {
                    ForEach(Automation.ideas) { a in
                        Button { var c = a; c.id = UUID().uuidString; autos.save(c) } label: {
                            VStack(alignment: .leading, spacing: 3) {
                                Label(a.name, systemImage: "plus.circle").font(Theme.font(15, .semibold))
                                Text("\(a.when): \(a.instruction)").font(Theme.font(13)).foregroundStyle(Theme.muted)
                            }
                        }
                    }
                }
            }
            if !autos.runs.isEmpty {
                Section("Recent runs") {
                    ForEach(autos.runs.prefix(15)) { r in
                        VStack(alignment: .leading, spacing: 3) {
                            HStack {
                                Text(r.automation).font(Theme.font(14, .semibold))
                                Spacer()
                                Text(r.date.formatted(date: .abbreviated, time: .shortened)).font(Theme.font(12)).foregroundStyle(Theme.muted)
                            }
                            Text(r.result).font(Theme.font(13)).foregroundStyle(r.failed ? Theme.red : Theme.ink2).textSelection(.enabled)
                        }
                    }
                }
            }
        }
        .navigationTitle("Automations")
        .sheet(item: $editing) { AutomationEditor(automation: $0) }
    }
}

struct AutomationEditor: View {
    @State var automation: Automation
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Form {
                TextField("Name", text: $automation.name)
                Picker("When", selection: $automation.trigger) {
                    ForEach(Automation.Trigger.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                if automation.trigger == .daily {
                    DatePicker("At", selection: Binding(get: {
                        Calendar.current.date(bySettingHour: automation.at / 60, minute: automation.at % 60, second: 0, of: Date()) ?? Date()
                    }, set: { d in
                        let c = Calendar.current.dateComponents([.hour, .minute], from: d)
                        automation.at = (c.hour ?? 9) * 60 + (c.minute ?? 0)
                    }), displayedComponents: .hourAndMinute)
                }
                Section("What Nikxel should do") {
                    TextField("e.g. Add my action items to Google Tasks", text: $automation.instruction, axis: .vertical).lineLimit(3...8)
                }
                Toggle("On", isOn: $automation.enabled)
            }
            .navigationTitle(automation.name.isEmpty ? "New automation" : automation.name)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        if automation.name.trimmingCharacters(in: .whitespaces).isEmpty {
                            automation.name = String(automation.instruction.prefix(30))
                        }
                        Automations.shared.save(automation); dismiss()
                    }
                    .disabled(automation.instruction.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }
        }
    }
}

// MARK: - Turning on Apple Intelligence

/// Shown wherever the AI is needed and isn't ready: what's wrong, the exact steps
/// to fix it, and a way to Settings. It checks again every few seconds and hides
/// itself (and finishes waiting recordings) as soon as the model is ready.
struct AISetupCard: View {
    @State private var settings = Settings.shared
    @State private var reason = LLM.notReadyReason
    @State private var app = AppModel.shared
    private let tick = Timer.publish(every: 4, on: .main, in: .common).autoconnect()

    var body: some View {
        if let reason {
            VStack(alignment: .leading, spacing: 10) {
                Label(title, systemImage: "sparkles").font(Theme.font(16, .bold)).foregroundStyle(Theme.ink)
                Text(reason).font(Theme.font(14)).foregroundStyle(Theme.ink2)
                if settings.engine == .apple && AppleLLM.unavailableKind == .off {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("1. Open the iPhone's Settings app")
                        Text("2. Tap Apple Intelligence & Siri")
                        Text("3. Turn on Apple Intelligence")
                        Text("4. Keep the phone on Wi-Fi; it downloads for a few minutes")
                    }
                    .font(Theme.font(14)).foregroundStyle(Theme.ink2)
                } else if settings.engine == .apple && AppleLLM.unavailableKind == .downloading {
                    HStack(spacing: 8) { ProgressView().controlSize(.small); Text("Waiting for it. Keep the phone on Wi-Fi and charging.") }
                        .font(Theme.font(14)).foregroundStyle(Theme.muted)
                }
                HStack(spacing: 10) {
                    if settings.engine == .apple && AppleLLM.unavailableKind != .unsupported {
                        Button("Open Settings") { AppleLLM.openSettings() }.buttonStyle(.borderedProminent)
                    }
                    Button(settings.engine == .apple ? "Use Claude instead" : "Add the key") { app.tab = .settings }
                        .buttonStyle(.bordered)
                }
                .font(Theme.font(14, .semibold))
                .tint(Theme.accent)
                Text("Recordings still save while you set this up, and finish by themselves once it's ready.")
                    .font(Theme.font(12)).foregroundStyle(Theme.muted)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .card(padding: 16)
            .onReceive(tick) { _ in refresh() }
        } else {
            Color.clear.frame(height: 0).onReceive(tick) { _ in refresh() }
        }
    }

    private var title: String {
        switch settings.engine {
        case .claude: "Add your Claude key"
        case .mac: "Pair your Mac"
        case .apple: "Turn on Apple Intelligence"
        }
    }

    private func refresh() {
        let now = LLM.notReadyReason
        if reason != nil, now == nil { AppModel.shared.retryWaiting() }
        if now != reason { withAnimation { reason = now } }
    }
}

/// Pair with the Mac: find it on the Wi-Fi, type the code it shows.
struct MacPairPanel: View {
    var onChange: () -> Void
    @State private var bridge = MacBridge.shared
    @State private var code = ""
    @State private var picked: String?
    @State private var busy = false
    @State private var online: Bool?
    @State private var address = ""
    @State private var waited = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if bridge.isPaired {
                Label("Paired with \(bridge.macName)", systemImage: "checkmark.circle.fill")
                    .foregroundStyle(Theme.green).font(Theme.font(15, .bold))
                if let online {
                    Text(online ? "Reachable now." : "Not reachable right now: the Mac must be awake, on this Wi-Fi, with Nikxel open. Recordings wait and finish once it is.")
                        .font(Theme.font(13)).foregroundStyle(online ? Theme.muted : Theme.red)
                }
                Button("Forget this Mac", role: .destructive) { bridge.forget(); online = nil; onChange() }.font(Theme.font(14))
            } else {
                Text("1. On the Mac, click Nikxel's menu bar icon › Pair iPhone…\n2. Pick the Mac below and type the 6-digit code.")
                    .font(Theme.font(14)).foregroundStyle(Theme.ink2).fixedSize(horizontal: false, vertical: true)
                if bridge.blocked {
                    Text("Nikxel isn't allowed to look on your Wi-Fi. Open Settings › Nikxel and turn on Local Network, then come back.")
                        .font(Theme.font(14, .semibold)).foregroundStyle(Theme.red).fixedSize(horizontal: false, vertical: true)
                    Button("Open Settings") { Setup.shared.openAppSettings() }
                        .buttonStyle(.borderedProminent).tint(Theme.ink).foregroundStyle(Theme.paper)
                }
                if bridge.macs.isEmpty {
                    HStack(spacing: 8) { ProgressView(); Text("Looking for your Mac on this Wi-Fi…").font(Theme.font(14)).foregroundStyle(Theme.muted) }
                    Text("If iOS asks to find devices on your local network, tap Allow. Check the iPhone is on the same Wi-Fi as the Mac, not mobile data.")
                        .font(Theme.font(12)).foregroundStyle(Theme.faint).fixedSize(horizontal: false, vertical: true)
                    if waited {
                        Text("Not showing up? Type the address the Mac shows under the code:").font(Theme.font(14)).foregroundStyle(Theme.ink2)
                        TextField("e.g. 192.168.1.24", text: $address).keyboardType(.decimalPad).font(Theme.font(17, .semibold))
                            .padding(12).background(Theme.card, in: RoundedRectangle(cornerRadius: 12))
                        TextField("6-digit code", text: $code).keyboardType(.numberPad).font(Theme.font(20, .bold))
                            .padding(12).background(Theme.card, in: RoundedRectangle(cornerRadius: 12))
                        Button {
                            busy = true
                            Task {
                                if await bridge.pair(mac: address.trimmingCharacters(in: .whitespaces), code: code) { online = true; onChange() }
                                busy = false
                            }
                        } label: {
                            Text(busy ? "Pairing…" : "Pair").font(Theme.font(16, .bold)).frame(maxWidth: .infinity, minHeight: 44)
                        }
                        .buttonStyle(.borderedProminent).tint(Theme.ink).foregroundStyle(Theme.paper)
                        .disabled(code.filter(\.isNumber).count != 6 || !address.contains(".") || busy)
                    }
                } else {
                    ForEach(bridge.macs, id: \.self) { m in
                        Button { picked = m } label: {
                            Label(m, systemImage: (picked ?? bridge.macs.first) == m ? "largecircle.fill.circle" : "circle")
                                .font(Theme.font(15, .semibold)).foregroundStyle(Theme.ink)
                        }.buttonStyle(.plain)
                    }
                    TextField("6-digit code", text: $code).keyboardType(.numberPad).font(Theme.font(20, .bold))
                        .padding(12).background(Theme.card, in: RoundedRectangle(cornerRadius: 12))
                    Button {
                        busy = true
                        Task {
                            if await bridge.pair(mac: picked ?? bridge.macs[0], code: code) { online = true; onChange() }
                            busy = false
                        }
                    } label: {
                        Text(busy ? "Pairing…" : "Pair").font(Theme.font(16, .bold)).frame(maxWidth: .infinity, minHeight: 44)
                    }
                    .buttonStyle(.borderedProminent).tint(Theme.ink).foregroundStyle(Theme.paper)
                    .disabled(code.filter(\.isNumber).count != 6 || busy)
                }
                if let e = bridge.lastError { Text(e).font(Theme.font(13)).foregroundStyle(Theme.red) }
            }
        }
        .task {
            if bridge.isPaired { online = await bridge.reachable() } else {
                bridge.search()
                try? await Task.sleep(for: .seconds(6))
                withAnimation { waited = true }
            }
        }
        .onDisappear { bridge.stopSearching() }
    }
}
