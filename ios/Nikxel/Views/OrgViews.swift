import SwiftUI

/// "Today", "Yesterday", or "Mon 8 Dec" for a yyyy-MM-dd date, like the desktop's day().
func dayLabel(_ date: String) -> String {
    let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.dateFormat = "yyyy-MM-dd"
    guard let d = f.date(from: String(date.prefix(10))) else { return date }
    let cal = Calendar.current
    if cal.isDateInToday(d) { return "Today" }
    if cal.isDateInYesterday(d) { return "Yesterday" }
    let out = DateFormatter(); out.locale = Locale(identifier: "en_US_POSIX")
    out.dateFormat = cal.component(.year, from: d) == cal.component(.year, from: Date()) ? "EEE d MMM" : "EEE d MMM yyyy"
    return out.string(from: d)
}

/// The desktop's Organization pages on the iPhone: Overview, Projects (and a project's shared
/// minutes, day by day), Shared by me. Roles, the org chart and org settings stay on the desktop
/// and the dashboard. Android's OrgUI.kt is the same screen.
struct OrgView: View {
    enum Tab: String, CaseIterable { case home = "Overview", projects = "Projects", shared = "Shared by me" }
    #if DEBUG
    /// The eyes command `org <tab>`: the tab to show when the sheet opens.
    static var eyesPending: Tab?
    static func eyesTab(_ o: Any?) -> Tab { ["projects", "project"].contains(o as? String ?? "") ? .projects : o as? String == "shared" ? .shared : .home }
    @State private var eyesProject: Org.Project?
    #endif
    @State private var org = Org.shared
    @State private var account = Account.shared
    @State private var tab = Tab.home
    @State private var ask: (text: String, yes: () -> Void)?

    var body: some View {
        Form {
            if !account.signedIn {
                Section {
                    Text("Connect this iPhone to your team's organization to share meeting minutes into projects and send your day. Nothing is shared until you choose to.")
                        .font(Theme.font(14)).foregroundStyle(Theme.ink2)
                    AccountPanel(showSignOut: false).padding(.vertical, 4)
                }
            } else if let s = org.state {
                Section {
                    Picker("Show", selection: $tab) { ForEach(Tab.allCases, id: \.self) { Text($0.rawValue).tag($0) } }
                        .pickerStyle(.segmented)
                    if let n = org.note { Text(n).font(Theme.font(13)).foregroundStyle(Theme.ink2) }
                }
                switch tab {
                case .home: home(s)
                case .projects:
                    Section {
                        if s.projects.isEmpty { Text("No projects yet. Make one in Nikxel on your computer or on the dashboard.").foregroundStyle(Theme.muted) }
                        ForEach(s.projects) { projectRow($0) }
                    } footer: {
                        Text(s.can("all_projects") ? "Every project in \(s.orgName). Open one to see what's been shared into it." : "The projects you're on. Open one to see what your teammates shared.")
                    }
                case .shared: shared(s)
                }
            } else if let e = org.error {
                Section {
                    Text(e).foregroundStyle(Theme.red)
                    Button("Try again") { Task { await org.load() } }
                }
            } else {
                Section { HStack { ProgressView(); Text("Reading your organization…").foregroundStyle(Theme.muted) } }
            }
        }
        .navigationTitle(org.state?.orgName ?? "Organization")
        .navigationBarTitleDisplayMode(.inline)
        .refreshable { await org.load() }
        #if DEBUG
        .onReceive(NotificationCenter.default.publisher(for: .eyesOrg)) { n in
            tab = Self.eyesTab(n.object)
            if n.object as? String == "project" { eyesProject = org.state?.projects.first }
        }
        .navigationDestination(item: $eyesProject) { ProjectPageView(id: $0.id, name: $0.name) }
        .onAppear { if let t = Self.eyesPending { tab = t; Self.eyesPending = nil } }
        #endif
        .task(id: account.signedIn) { if account.signedIn { org.note = nil; await org.load() } }
        .alert("Are you sure?", isPresented: Binding(get: { ask != nil }, set: { if !$0 { ask = nil } })) {
            Button("Yes", role: .destructive) { ask?.yes() }
            Button("Cancel", role: .cancel) {}
        } message: { Text(ask?.text ?? "") }
    }

    @ViewBuilder private func home(_ s: Org.State) -> some View {
        let a = s.role == "owner" ? "the owner" : ("aeiou".contains(s.roleName.prefix(1).lowercased()) ? "an " : "a ") + s.roleName.lowercased()
        Section {
            Text("You're \(a) here. This side of Nikxel is shared: what you see comes from your team, and what you send here leaves your iPhone.")
                .font(Theme.font(14)).foregroundStyle(Theme.ink2)
            HStack {
                stat(s.people, "people"); stat(s.mine.count, "your projects"); stat(s.sharedMeetings.count + s.sharedDays.count, "things you've shared")
            }
        }
        Section("What can leave your iPhone") {
            ForEach([
                "A meeting's minutes, without the client summary, to one project, when you tap Share to a Project.",
                "Your day's work summary, after you untick anything you'd rather keep.",
                "Never your recordings, transcripts or what you do on this iPhone.",
                "Anything you sent can be unshared from Shared by me.",
            ], id: \.self) { Text("• " + $0).font(Theme.font(14)).foregroundStyle(Theme.ink2) }
        }
        Section("Your projects") {
            if s.mine.isEmpty { Text("You're not on a project yet.").foregroundStyle(Theme.muted) }
            ForEach(s.mine) { projectRow($0) }
        }
    }

    private func stat(_ n: Int, _ label: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text("\(n)").font(Theme.font(22, .bold)).foregroundStyle(Theme.ink)
            Text(label).font(Theme.font(12)).foregroundStyle(Theme.muted)
        }.frame(maxWidth: .infinity, alignment: .leading)
    }

    private func projectRow(_ p: Org.Project) -> some View {
        NavigationLink { ProjectPageView(id: p.id, name: p.name) } label: {
            VStack(alignment: .leading, spacing: 3) {
                Text(p.name).font(Theme.font(16, .bold)).foregroundStyle(Theme.ink)
                let n = p.members.count
                Text("\(n) \(n == 1 ? "person" : "people") · " + (p.lastActivity.map { "last shared " + dayLabel($0) } ?? "nothing shared yet"))
                    .font(Theme.font(12)).foregroundStyle(Theme.muted)
                if n > 0 {
                    Text(p.members.prefix(5).map(\.name).joined(separator: ", ") + (n > 5 ? " +\(n - 5)" : ""))
                        .font(Theme.font(13)).foregroundStyle(Theme.ink2).lineLimit(1)
                }
            }
        }
    }

    @ViewBuilder private func shared(_ s: Org.State) -> some View {
        Section {
            if s.sharedMeetings.isEmpty { Text("No minutes shared.").foregroundStyle(Theme.muted) }
            ForEach(s.sharedMeetings) { m in
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(m.title).font(Theme.font(15, .bold)).foregroundStyle(Theme.ink)
                        Text("to \(m.projectName) · \(dayLabel(m.date))").font(Theme.font(12)).foregroundStyle(Theme.muted)
                    }
                    Spacer()
                    Button("Unshare") { ask = ("Unshare \(m.title)? It's deleted from \(m.projectName) for everyone.", { Task { await org.unshare(project: m.projectId, meeting: m.meetingId) } }) }
                        .buttonStyle(.bordered)
                }
            }
        } header: { Text("Meeting minutes") } footer: {
            Text("Everything this account has sent to \(s.orgName). Unshare anything and it's deleted from the server.")
        }
        Section("Day summaries") {
            if s.sharedDays.isEmpty { Text("No days sent.").foregroundStyle(Theme.muted) }
            ForEach(s.sharedDays, id: \.self) { d in
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(dayLabel(d)).font(Theme.font(15, .bold)).foregroundStyle(Theme.ink)
                        Text("seen by roles that can read teammates' days").font(Theme.font(12)).foregroundStyle(Theme.muted)
                    }
                    Spacer()
                    Button("Delete") { ask = ("Delete your day for \(dayLabel(d)) from the server?", { Task { await org.deleteDay(d) } }) }
                        .buttonStyle(.bordered)
                }
            }
        }
    }
}

/// One project: its people and the minutes shared to it, day by day.
struct ProjectPageView: View {
    let id: String
    let name: String
    @State private var org = Org.shared
    @State private var page: Org.Page?
    @State private var error: String?
    @State private var reading: Org.Meeting?
    @State private var unshare: Org.Meeting?

    var body: some View {
        Form {
            if let p = page {
                Section {
                    if !p.description.isEmpty { Text(p.description).font(Theme.font(14)).foregroundStyle(Theme.ink2) }
                    let me = org.state?.myId
                    Text(p.project.members.map { $0.id == me ? "\($0.name) (you)" : $0.name }.joined(separator: ", ").isEmpty ? "Nobody yet"
                         : p.project.members.map { $0.id == me ? "\($0.name) (you)" : $0.name }.joined(separator: ", "))
                        .font(Theme.font(14)).foregroundStyle(Theme.ink)
                } header: { Text("People") } footer: {
                    let n = p.project.members.count
                    Text("Visible to the \(n) \(n == 1 ? "person" : "people") on it, and roles that see every project")
                }
                if let n = org.note { Section { Text(n).font(Theme.font(13)).foregroundStyle(Theme.ink2) } }
                if p.days.isEmpty {
                    Section("Shared minutes") { Text("Nothing shared yet. After a meeting, send its minutes here from the note's ⋯ menu.").foregroundStyle(Theme.muted) }
                }
                ForEach(p.days) { d in
                    Section(dayLabel(d.date)) {
                        ForEach(d.meetings) { m in
                            let mine = m.userId == org.state?.myId
                            HStack {
                                Button { reading = m } label: {
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(m.title).font(Theme.font(15, .bold)).foregroundStyle(Theme.ink)
                                        Text("\(m.name ?? (mine ? "You" : "Someone")) · tap to read").font(Theme.font(12)).foregroundStyle(Theme.muted)
                                    }
                                }.buttonStyle(.plain)
                                Spacer()
                                if mine || org.state?.can("all_projects") == true {
                                    Button("Unshare") { unshare = m }.buttonStyle(.bordered)
                                }
                            }
                        }
                        ForEach(Array(d.items.enumerated()), id: \.offset) { _, i in
                            Text("• " + i.what + (i.name.map { " (\($0))" } ?? "")).font(Theme.font(14)).foregroundStyle(Theme.ink2)
                        }
                    }
                }
            } else {
                Section { Text(error ?? "Opening the project…").foregroundStyle(error == nil ? Theme.muted : Theme.red) }
            }
        }
        .navigationTitle(name)
        .navigationBarTitleDisplayMode(.inline)
        .task { await reload() }
        .refreshable { await reload() }
        .sheet(item: $reading) { m in
            NavigationStack {
                ScrollView { MarkdownView(markdown: m.body).padding(20) }
                    .navigationTitle(m.title).navigationBarTitleDisplayMode(.inline)
                    .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { reading = nil } } }
            }
        }
        .alert("Unshare \(unshare?.title ?? "")?", isPresented: Binding(get: { unshare != nil }, set: { if !$0 { unshare = nil } })) {
            Button("Unshare", role: .destructive) {
                if let m = unshare { Task { await org.unshare(project: id, meeting: m.id); await reload() } }
            }
            Button("Cancel", role: .cancel) {}
        } message: { Text("It's deleted from the server for everyone on \(name). The note stays on the phone it came from.") }
    }

    private func reload() async {
        do { page = try await org.page(id); error = nil } catch { self.error = error.localizedDescription }
    }
}

/// Send my day, like the desktop day page's Send bar: every item that would go is listed ticked;
/// untick what you'd rather keep, then send. Sending again replaces what was sent for that day.
struct SendDaySheet: View {
    let date: String
    let md: String
    @Environment(\.dismiss) private var dismiss
    @State private var skip: Set<String> = []
    @State private var sending = false
    @State private var error: String?
    @State private var before: DaySend.Sent?

    var body: some View {
        let parsed = DaySend.items(md), headline = parsed.headline, items = parsed.items
        NavigationStack {
            Form {
                Section {
                    Text("Untick anything you don't want to share, then send. It goes to \(Account.shared.orgName.isEmpty ? "your organization" : Account.shared.orgName), where roles that read teammates' days see it. Open tasks never go.")
                        .font(Theme.font(13)).foregroundStyle(Theme.ink2)
                    if let b = before {
                        Text("Sent at \(b.sentAt.formatted(date: .omitted, time: .shortened)). Sending again replaces it.").font(Theme.font(13)).foregroundStyle(Theme.green)
                    }
                    if items.isEmpty && headline.isEmpty { Text("This day has no work or meetings to send yet.").foregroundStyle(Theme.muted) }
                }
                Section(dayLabel(date)) {
                    if !headline.isEmpty { tick("headline", headline, "Headline") }
                    ForEach(items) { i in
                        tick(i.id, i.what, Self.subtitle(i))
                    }
                }
                if let e = error { Section { Text(e).foregroundStyle(Theme.red) } }
            }
            .navigationTitle("Send my day").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() }.disabled(sending) }
                ToolbarItem(placement: .confirmationAction) {
                    Button(sending ? "Sending…" : before != nil ? "Send again" : "Send to dashboard") { send() }
                        .disabled(sending || (items.isEmpty && before == nil))
                }
            }
            .onAppear { before = DaySend.sent(date); skip = before?.skip ?? [] }
        }
    }

    private static func subtitle(_ i: DaySend.Item) -> String {
        var parts: [String] = [i.section.prefix(1).uppercased() + String(i.section.dropFirst())]
        if !i.project.isEmpty { parts.append(i.project) }
        if i.minutes > 0 { parts.append("\(i.minutes)m") }
        return parts.joined(separator: " · ")
    }

    private func tick(_ id: String, _ text: String, _ sub: String) -> some View {
        let on = !skip.contains(id)
        return Button { if on { skip.insert(id) } else { skip.remove(id) } } label: {
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: on ? "checkmark.square.fill" : "square").foregroundStyle(on ? Theme.green : Theme.muted).font(.system(size: 20))
                VStack(alignment: .leading, spacing: 2) {
                    Text(text).font(Theme.font(14)).foregroundStyle(on ? Theme.ink : Theme.muted)
                    if !sub.isEmpty { Text(sub).font(Theme.font(11)).foregroundStyle(Theme.muted) }
                }
            }
        }.buttonStyle(.plain)
    }

    private func send() {
        sending = true; error = nil
        Task {
            let err = await DaySend.send(date: date, md: md, skip: skip)
            sending = false
            if let err { error = err; return }
            let org = Account.shared.orgName
            AppModel.shared.say(Bubble(kind: .ready, icon: "checkmark.circle", title: "Day sent", body: "Your day is on \(org.isEmpty ? "the dashboard" : org)."))
            dismiss()
        }
    }
}

/// Home's way in: the organization's name, opening the Organization pages.
struct OrgCard: View {
    @State private var account = Account.shared
    @State private var open = false
    var body: some View {
        if account.signedIn {
            Button { open = true } label: {
                VStack(alignment: .leading, spacing: 4) {
                    Text(account.orgName.isEmpty ? "Your organization" : account.orgName).font(Theme.font(15, .bold)).foregroundStyle(Theme.ink)
                    Text("Your projects and the minutes your teammates shared to them.").font(Theme.font(13)).foregroundStyle(Theme.ink2)
                }.frame(maxWidth: .infinity, alignment: .leading)
            }
            .buttonStyle(.plain)
            .card()
            #if DEBUG
            .onReceive(NotificationCenter.default.publisher(for: .eyesOrg)) { n in OrgView.eyesPending = OrgView.eyesTab(n.object); open = true }
            #endif
            .sheet(isPresented: $open) {
                NavigationStack {
                    OrgView().toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { open = false } } }
                }
            }
        }
    }
}
