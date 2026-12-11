import SwiftUI

/// Sign in to the Nikxel account, the same one as the desktop app: Google, or a pairing code
/// from the dashboard. When the Google account isn't in an organization yet, it offers to start
/// one or join with an invite link. Used by the setup wizard (in a card) and Settings (in a Form).
struct AccountPanel: View {
    var showSignOut: Bool
    @State private var account = Account.shared
    @State private var busy: String?
    @State private var error: String?
    @State private var work: Task<Void, Never>?
    /// Google's ID token, kept while the user picks start/join after "not in an organization".
    @State private var pendingID: String?
    @State private var usingCode = false
    @State private var code = ""
    @State private var orgName = ""
    @State private var invite = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if account.signedIn { signedIn } else { signedOut }
        }
    }

    private var signedIn: some View {
        VStack(alignment: .leading, spacing: 4) {
            Label("Signed in" + (account.orgName.isEmpty ? "" : " to \(account.orgName)"), systemImage: "checkmark.circle.fill")
                .font(Theme.font(16, .bold)).foregroundStyle(Theme.green)
            Text(account.email.isEmpty ? "With a pairing code" : account.email)
                .font(Theme.font(14)).foregroundStyle(Theme.ink2)
            Text("Same account as Nikxel on your computer. Share a meeting to a project from its ⋯ menu.")
                .font(Theme.font(13)).foregroundStyle(Theme.muted).fixedSize(horizontal: false, vertical: true)
            if showSignOut {
                Button("Sign out", role: .destructive) { pendingID = nil; Task { await account.logOut() } }
                    .buttonStyle(.bordered).padding(.top, 6)
            }
        }
    }

    @ViewBuilder private var signedOut: some View {
        Text("Use Nikxel with the same account as on your computer. No new account.")
            .font(Theme.font(15)).foregroundStyle(Theme.ink2).fixedSize(horizontal: false, vertical: true)
        if let label = busy {
            HStack(spacing: 10) {
                ProgressView()
                Text(label).font(Theme.font(14, .semibold)).foregroundStyle(Theme.ink2)
                Spacer()
                Button("Cancel") { work?.cancel(); work = nil; busy = nil }.buttonStyle(.bordered)
            }
        } else if let id = pendingID {
            // A Google account that isn't in any organization: most often not the one used on the
            // computer. Say so plainly; starting a new organization is the last, smallest choice.
            let who = Account.profile(fromIDToken: id).email ?? "This Google account"
            Text("\(who) isn't in your team yet").font(Theme.font(15, .bold)).foregroundStyle(Theme.ink)
            Text("Pick the Google account you use in Nikxel on your computer, or a code from Nikxel on your computer.")
                .font(Theme.font(14)).foregroundStyle(Theme.ink2).fixedSize(horizontal: false, vertical: true)
            Button { pendingID = nil; usingCode = true; error = nil } label: {
                Text("Use a code from my computer").font(Theme.font(16, .bold)).frame(maxWidth: .infinity, minHeight: 44)
            }
            .buttonStyle(.borderedProminent).tint(Theme.ink).foregroundStyle(Theme.paper)
            Button { pendingID = nil; Google.shared.disconnect(); signInWithGoogle() } label: {
                Text("Try another Google account").font(Theme.font(15, .semibold)).frame(maxWidth: .infinity, minHeight: 40)
            }
            .buttonStyle(.bordered).tint(Theme.ink)
            DisclosureGroup("New to Nikxel, or invited by someone?") {
                VStack(alignment: .leading, spacing: 8) {
                    field("Paste the invite link from your admin", $invite)
                    Button("Join") { finish(id, ["invite": Account.inviteCode(invite)]) }
                        .buttonStyle(.bordered).tint(Theme.ink)
                        .disabled(invite.trimmingCharacters(in: .whitespaces).isEmpty)
                    field("Or start an organization: its name", $orgName)
                    Button("Start it") { finish(id, ["org_name": orgName.trimmingCharacters(in: .whitespaces)]) }
                        .buttonStyle(.bordered).tint(Theme.ink)
                        .disabled(orgName.trimmingCharacters(in: .whitespaces).isEmpty)
                }.padding(.top, 6)
            }
            .font(Theme.font(14, .semibold)).tint(Theme.muted)
        } else if usingCode {
            Text("On your computer: Nikxel › Organization › Connect your phone › Show a code.")
                .font(Theme.font(13)).foregroundStyle(Theme.muted).fixedSize(horizontal: false, vertical: true)
            field("6-digit code from Nikxel on your computer", $code)
                .keyboardType(.numberPad)
            HStack(spacing: 10) {
                Button("Connect") { run("Connecting…") { await account.pair(code: code) } }
                    .buttonStyle(.borderedProminent).tint(Theme.ink).foregroundStyle(Theme.paper)
                    .disabled(code.trimmingCharacters(in: .whitespaces).isEmpty)
                Button("Back") { usingCode = false; error = nil }.buttonStyle(.bordered)
            }
        } else {
            Button { signInWithGoogle() } label: {
                Text("Sign in with Google").font(Theme.font(16, .bold)).frame(maxWidth: .infinity, minHeight: 44)
            }
            .buttonStyle(.borderedProminent).tint(Theme.ink).foregroundStyle(Theme.paper)
            Text("Pick the same Google account you use in Nikxel on your computer.")
                .font(Theme.font(13)).foregroundStyle(Theme.muted).fixedSize(horizontal: false, vertical: true)
            Button { usingCode = true; error = nil } label: {
                Text("Use a code from my computer").font(Theme.font(15, .semibold)).frame(maxWidth: .infinity, minHeight: 40)
            }
            .buttonStyle(.bordered).tint(Theme.ink)
        }
        if let e = error, e != Account.notInOrg {
            Text(e).font(Theme.font(13)).foregroundStyle(Theme.red).fixedSize(horizontal: false, vertical: true)
        }
    }

    private func field(_ prompt: String, _ text: Binding<String>) -> some View {
        TextField(prompt, text: text)
            .textInputAutocapitalization(.never).autocorrectionDisabled()
            .font(Theme.font(16)).padding(12)
            .background(Theme.paper2, in: RoundedRectangle(cornerRadius: 12))
            .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Theme.line2))
    }

    /// Runs one step, showing `label` meanwhile; what it returns is the error to show (nil: none).
    private func run(_ label: String, _ job: @escaping @MainActor () async -> String?) {
        busy = label; error = nil
        work = Task { @MainActor in
            let e = await job()
            guard !Task.isCancelled else { return }
            error = e; busy = nil; work = nil
        }
    }

    private func signInWithGoogle() {
        run("Waiting for Google…") {
            let id: String
            do { id = try await account.googleIDToken() } catch { return error.localizedDescription }
            if Task.isCancelled { return nil }
            busy = "Signing in…"
            let e = await account.signIn(idToken: id)
            if e == Account.notInOrg { pendingID = id }
            return e
        }
    }

    private func finish(_ id: String, _ extra: [String: String]) {
        run("Signing in…") {
            let e = await account.signIn(idToken: id, extra: extra)
            pendingID = e == nil ? nil : id
            return e
        }
    }
}

/// Picks one of the user's projects and sends this meeting's minutes there (the Mac's Share to Project).
/// The Client Summary, the transcript and the audio stay on the iPhone.
struct ShareToProjectSheet: View {
    var note: Note
    @State private var account = Account.shared
    @State private var projects: [Account.Project]?
    @State private var sending: String?
    @State private var error: String?
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Text("The minutes go to everyone on the project\(account.orgName.isEmpty ? "" : " in \(account.orgName)"). The transcript and audio stay on this iPhone.")
                        .font(Theme.font(14)).foregroundStyle(Theme.ink2)
                    if let e = error { Text(e).font(Theme.font(14)).foregroundStyle(Theme.red) }
                }
                Section("Projects") {
                    if let list = projects {
                        if list.isEmpty {
                            Text("You're not on any project yet. Ask your admin to add you, or make one in Nikxel on your computer.")
                                .font(Theme.font(14)).foregroundStyle(Theme.muted)
                        }
                        ForEach(list) { p in
                            Button { send(p) } label: {
                                HStack {
                                    Text(p.name).font(Theme.font(16)).foregroundStyle(Theme.ink)
                                    Spacer()
                                    if sending == p.id { ProgressView() }
                                }
                            }
                            .disabled(sending != nil)
                        }
                    } else if error == nil {
                        HStack { ProgressView(); Text("Getting your projects…").font(Theme.font(14)).foregroundStyle(Theme.muted) }
                    }
                }
            }
            .navigationTitle("Share to a Project")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Close") { dismiss() } } }
            .task {
                do { projects = try await account.projects() } catch { self.error = error.localizedDescription }
            }
        }
        .presentationDetents([.medium, .large])
    }

    private func send(_ p: Account.Project) {
        sending = p.id; error = nil
        Task {
            let e = await account.share(note, to: p)
            sending = nil
            if let e { error = e; return }
            UINotificationFeedbackGenerator().notificationOccurred(.success)
            AppModel.shared.say(Bubble(kind: .ready, icon: "checkmark.circle", title: "Shared to \(p.name)",
                                       body: "Everyone on the project can read the minutes now."))
            dismiss()
        }
    }
}
