#if DEBUG
import SwiftUI
import UIKit
import AVFoundation

/// Debug builds, `-eyes YES`: lets a developer see and steer the app on a real
/// iPhone from the Mac. Every 2 s the app's own window is saved to
/// Documents/nikxel/eyes.png, and Documents/nikxel/eyes-cmd.txt is read for one
/// command: `tab home|library|chat|today|settings`, `setup`, `selftest`, `note`,
/// `dismiss`, `chat <message>`, `float`, `server <url>`, `pairorg <code>`, `org [home|projects|project|shared]` (project opens the first one; send it with the sheet already open), `dayreview`, `gsignin [org name]`, `api METHOD path [json]`, `share`, `notesample`, `rename <name>`, `pdf`, `gtask`, `senddayskip`, `sendpast <yyyy-MM-dd>`, `unshare <project> <meeting>`, `deleteday [date]`, `signout`.
@MainActor
enum DebugEyes {
    private static var lastCmd = ""
    static var showSetup = false

    static func start() {
        Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { _ in
            MainActor.assumeIsolated { snap(); command() }
        }
    }

    private static func snap() {
        guard let scene = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).first else { return }
        let bounds = scene.screen.bounds
        let img = UIGraphicsImageRenderer(bounds: bounds, format: { let f = UIGraphicsImageRendererFormat(); f.scale = 1; return f }()).image { _ in
            for w in scene.windows where !w.isHidden { w.drawHierarchy(in: w.frame, afterScreenUpdates: false) }
        }
        try? img.pngData()?.write(to: Paths.root.appendingPathComponent("eyes.png"), options: .atomic)
    }

    private static func command() {
        let url = Paths.root.appendingPathComponent("eyes-cmd.txt")
        guard let raw = try? String(contentsOf: url, encoding: .utf8) else { return }
        let cmd = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cmd.isEmpty, cmd != lastCmd else { return }
        lastCmd = cmd
        try? FileManager.default.removeItem(at: url)
        let app = AppModel.shared
        let parts = cmd.split(separator: " ", maxSplits: 1).map(String.init)
        switch parts[0] {
        case "tab": if parts.count > 1 { NikxelApp.handle(URL(string: "nikxel://\(parts[1])")!) }
        case "setup": showSetup = true; NotificationCenter.default.post(name: .eyesSetup, object: nil)
        case "dismiss":
            UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.flatMap(\.windows)
                .first { $0.isKeyWindow }?.rootViewController?.dismiss(animated: true)
        case "selftest": Task { await SelfTest.run() }
        case "note": if let n = Library.shared.notes.first { app.tab = .library; app.openNote = n }
        case "chat": app.tab = .chat; if parts.count > 1 { ChatModel.shared.send(parts[1]) }
        case "float": FloatingAvatar.shared.start()
        case "record": Task { await app.startRecording(mode: parts.count > 1 && parts[1] == "notes" ? .notes : .meeting) }
        case "stop": Task { await app.stopRecording() }
        case "usemac": Settings.shared.engine = .mac; MacBridge.shared.search()
        case "pairmac":   // pairmac <code>: pairs with the first Mac found
            Task {
                let mb = MacBridge.shared
                if mb.macs.isEmpty { mb.search(); try? await Task.sleep(for: .seconds(5)) }
                if let m = mb.macs.first { _ = await mb.pair(mac: m, code: parts.count > 1 ? parts[1] : "") }
            }
        case "skipai": Settings.shared.aiSkipped = true; Settings.shared.onboarded = true
        case "library": app.tab = .library
        case "welcome": NotificationCenter.default.post(name: .eyesWelcome, object: Int(parts.count > 1 ? parts[1] : "0") ?? 0)
        case "onboarded": Settings.shared.onboarded = true
        case "server":    // server <url>: a stand-in for nikxel-api; "server" alone goes back to the real one
            UserDefaults.standard.set(parts.count > 1 ? parts[1] : "", forKey: "accountServer")
        case "pairorg": Task { _ = await Account.shared.pair(code: parts.count > 1 ? parts[1] : "") }
        case "org":       // org [home|projects|shared]: opens the Organization pages on that tab
            app.tab = .home
            NotificationCenter.default.post(name: .eyesOrg, object: parts.count > 1 ? parts[1] : "home")
        case "gsignin":   // gsignin [org name]: Nikxel account sign-in with the connected Google account, starting
                          // an organization by that name when given; the outcome goes to eyes-log.txt
            Task {
                var out: String
                do {
                    let t = try await Account.shared.googleIDToken()
                    let extra = parts.count > 1 ? ["org_name": parts[1]] : [:]
                    out = await Account.shared.signIn(idToken: t, extra: extra) ?? "Signed in: \(Account.shared.orgName)"
                } catch { out = "Google: \(error.localizedDescription)" }
                try? out.write(to: Paths.root.appendingPathComponent("eyes-log.txt"), atomically: true, encoding: .utf8)
                app.say(Bubble(kind: .ready, icon: "person", title: String(out.prefix(80))))
            }
        case "api":       // api METHOD /api/path [json]: calls the Nikxel server as this iPhone; status and reply go to eyes-log.txt
            Task {
                let a = parts.count > 1 ? parts[1].split(separator: " ", maxSplits: 2).map(String.init) : []
                guard a.count >= 2 else { return }
                let body = a.count > 2 ? (try? JSONSerialization.jsonObject(with: Data(a[2].utf8))) as? [String: Any] : nil
                let r = await Account.shared.call(a[0], a[1], body)
                let json = r?.json.flatMap { try? JSONSerialization.data(withJSONObject: $0) }.flatMap { String(data: $0, encoding: .utf8) } ?? ""
                try? "\(r?.status ?? 0) \(json)".write(to: Paths.root.appendingPathComponent("eyes-log.txt"), atomically: true, encoding: .utf8)
            }
        case "share":     // share: the newest note to the first project, as Share to a Project… does; outcome to eyes-log.txt
            Task {
                var out = "no note or project"
                if let n = Library.shared.notes.first, let p = try? await Account.shared.projects().first {
                    out = await Account.shared.share(n, to: p) ?? "Shared \(n.title) to \(p.name)"
                }
                try? out.write(to: Paths.root.appendingPathComponent("eyes-log.txt"), atomically: true, encoding: .utf8)
            }
        case "scroll": app.tab = .home; NotificationCenter.default.post(name: .eyesScroll, object: nil)   // Home, scrolled to the bottom
        case "route":     // route: the audio input and output in use right now
            let session = AVAudioSession.sharedInstance()
            let ins: [String] = session.currentRoute.inputs.map { "\($0.portType.rawValue) \($0.portName)" }
            let outs: [String] = session.currentRoute.outputs.map { "\($0.portType.rawValue) \($0.portName)" }
            let avail: [String] = (session.availableInputs ?? []).map { $0.portName }
            log("in: \(ins.joined(separator: ", ")) | out: \(outs.joined(separator: ", ")) | available: \(avail.joined(separator: ", "))")
        case "notesample", "wipetest", "rename", "pdf", "gtask", "senddayskip", "sendpast", "unshare", "deleteday":
            Task { log(await feature(parts[0], parts.count > 1 ? parts[1] : "")) }
        case "signout":   // as Settings › Sign out: the server drops this iPhone's token, then the iPhone forgets it
            Task {
                let before = await Account.shared.call("GET", "/api/device/projects")?.status ?? 0
                let token = Keychain.get("nikxelDeviceToken")
                await Account.shared.logOut()
                // The old token, tried once more: the server should refuse it now.
                var req = URLRequest(url: URL(string: Account.server + "/api/device/projects")!)
                req.setValue("Bearer \(token ?? "")", forHTTPHeaderField: "Authorization")
                let after = ((try? await URLSession.shared.data(for: req))?.1 as? HTTPURLResponse)?.statusCode ?? 0
                log("signed out; before \(before), old token now \(after), signedIn=\(Account.shared.signedIn)")
            }
        case "dayreview": // dayreview: writes today's Day in review, as Today's button does
            Task {
                do { _ = try await DayReview.write(); app.say(Bubble(kind: .ready, icon: "sun.max", title: "Day review written")) }
                catch { app.say(Bubble(kind: .failure, icon: "xmark", title: error.localizedDescription)) }
            }
        case "sendday":   // sends today's review with nothing unticked, and says how it went
            Task {
                guard let md = DayReview.existing(for: Date()) else { return app.say(Bubble(kind: .failure, icon: "xmark", title: "No day review yet")) }
                let e = await DaySend.send(date: DayReview.dayFormatter.string(from: Date()), md: md, skip: [])
                app.say(Bubble(kind: e == nil ? .ready : .failure, icon: "paperplane", title: e ?? "Day sent"))
            }
        default: break
        }
    }

    private static func log(_ s: String) {
        try? s.write(to: Paths.root.appendingPathComponent("eyes-log.txt"), atomically: true, encoding: .utf8)
        AppModel.shared.say(Bubble(kind: .ready, icon: "ant", title: String(s.prefix(80))))
    }

    /// One feature run the way its button runs it; the outcome as text for eyes-log.txt.
    private static func feature(_ name: String, _ arg: String) async -> String {
        let lib = Library.shared
        let meeting = lib.notes.first { $0.mode == .meeting }
        let today = DayReview.dayFormatter.string(from: Date())
        switch name {
        case "notesample":   // Documents/selftest.m4a through Notes mode, kept in the Library
            let sample = Paths.documents.appendingPathComponent("selftest.m4a")
            let stamp = Paths.stampFormatter.string(from: Date())
            let job = Job(stamp: stamp, mode: .notes, startedAt: Date(), duration: AppModel.audioDuration(sample), stage: .transcribing)
            try? FileManager.default.copyItem(at: sample, to: job.audioURL)
            lib.upsert(job)
            await AppModel.shared.process(job)
            lib.reload()
            if let j = lib.jobs.first(where: { $0.id == stamp }) { return "FAIL: \(j.error ?? "still a job")" }
            guard let n = lib.notes.first(where: { NoteName.stamp($0.stem) == stamp }) else { return "FAIL: no note" }
            return "mode=\(n.mode) title=\(n.title)\n\(n.markdown.prefix(700))"
        case "rename":
            guard let n = meeting else { return "FAIL: no meeting" }
            do { let r = try lib.rename(n, to: arg); lib.reload(); return "renamed to \(r?.title ?? "nil"), file \(r?.url.lastPathComponent ?? "")" }
            catch { return "FAIL: \(error.localizedDescription)" }
        case "pdf":
            guard let n = meeting, let u = PDFExport.make(n), let d = try? Data(contentsOf: u) else { return "FAIL: no pdf" }
            return "pdf \(u.lastPathComponent) \(d.count) bytes, starts \(String(decoding: d.prefix(5), as: UTF8.self)), markdown file \(n.url.lastPathComponent)"
        case "gtask":        // the first open action item, as the Google sheet sends it
            guard let n = meeting, let t = n.actionItems.first(where: { !$0.done }) else { return "FAIL: no open item" }
            do {
                try await Google.shared.addTask(t, source: n.title); Synced.mark(n, t.id)
                return "sent \(t.task); marked=\(Synced.has(n, t.id))"
            } catch { return "FAIL: \(error.localizedDescription)" }
        case "senddayskip":  // today's day with its first item unticked
            guard let md = DayReview.existing(for: Date()) else { return "FAIL: no review" }
            let (_, items) = DaySend.items(md)
            guard let first = items.first else { return "FAIL: no items" }
            let e = await DaySend.send(date: today, md: md, skip: [first.id])
            let sent = DaySend.sent(today)
            return (e ?? "Day sent") + "; skipped \(first.what); record skip=\(sent?.skip.sorted() ?? []) at \(sent?.sentAt.description ?? "-")"
        case "sendpast":     // an earlier day's review, as Past days' Send does
            guard let d = DayReview.dayFormatter.date(from: arg), let md = DayReview.existing(for: d) else { return "FAIL: no review for \(arg)" }
            return await DaySend.send(date: arg, md: md, skip: []) ?? "Sent \(arg)"
        case "unshare":      // unshare <project id> <meeting id>
            let a = arg.split(separator: " ").map(String.init)
            guard a.count == 2 else { return "FAIL: unshare <project> <meeting>" }
            return await Org.shared.unshare(project: a[0], meeting: a[1]) ? "Unshared" : "FAIL: \(Org.shared.note ?? "")"
        case "deleteday":
            return await Org.shared.deleteDay(arg.isEmpty ? today : arg) ? "Deleted \(arg.isEmpty ? today : arg); sent record \(DaySend.sent(arg.isEmpty ? today : arg) == nil ? "gone" : "kept")" : "FAIL: \(Org.shared.note ?? "")"
        case "wipetest":     // removes what testing made: notes, unfinished recordings, day reviews, the chat,
                             // the "Call Riya" reminder and the test task in Google Tasks
            var out: [String] = []
            let notes = lib.notes; notes.forEach { lib.delete($0) }; out.append("\(notes.count) notes")
            let jobs = lib.jobs; jobs.forEach { lib.discard($0) }; out.append("\(jobs.count) unfinished")
            let days = (try? FileManager.default.contentsOfDirectory(at: DayReview.dir, includingPropertiesForKeys: nil)) ?? []
            days.forEach { try? FileManager.default.removeItem(at: $0) }; out.append("\(days.count) day files")
            ChatModel.shared.clear(); out.append("chat cleared")
            let store = Today.shared.store
            let rems = Today.shared.reminders.filter { $0.title == "Call Riya" }
            for r in rems { try? store.remove(r, commit: false) }
            try? store.commit(); out.append("\(rems.count) reminders")
            do {
                let g = Google.shared, tok = try await g.token()
                let list = try await g.send("GET", URL(string: "https://tasks.googleapis.com/tasks/v1/lists/@default/tasks?maxResults=100")!, tok, nil)
                let test = ["Send the updated pricing deck to the client"]
                var n = 0
                for t in (list["items"] as? [[String: Any]]) ?? [] where test.contains(t["title"] as? String ?? "")
                    && (t["notes"] as? String ?? "").contains("(Nikxel)") {
                    if let id = t["id"] as? String {
                        _ = try? await g.send("DELETE", URL(string: "https://tasks.googleapis.com/tasks/v1/lists/@default/tasks/\(id)")!, tok, nil)
                        n += 1
                    }
                }
                out.append("\(n) Google tasks")
            } catch { out.append("Google: \(error.localizedDescription)") }
            await Today.shared.refresh(force: true)
            return "wiped: " + out.joined(separator: ", ")
        default: return "?"
        }
    }
}

extension Notification.Name {
    static let eyesSetup = Notification.Name("nikxel.eyesSetup")
    static let eyesWelcome = Notification.Name("nikxel.eyesWelcome")
    static let eyesOrg = Notification.Name("nikxel.eyesOrg")
    static let eyesScroll = Notification.Name("nikxel.eyesScroll")
}
#endif
