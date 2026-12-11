#if DEBUG
import SwiftUI
import UIKit

/// Debug builds, `-eyes YES`: lets a developer see and steer the app on a real
/// iPhone from the Mac. Every 2 s the app's own window is saved to
/// Documents/nikxel/eyes.png, and Documents/nikxel/eyes-cmd.txt is read for one
/// command: `tab home|library|chat|today|settings`, `setup`, `selftest`, `note`,
/// `dismiss`, `chat <message>`, `float`, `server <url>`, `pairorg <code>`, `org [home|projects|project|shared]` (project opens the first one; send it with the sheet already open), `dayreview`, `gsignin [org name]`, `api METHOD path [json]`, `share`, `signout`.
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
        case "signout": Account.shared.signOut()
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
}

extension Notification.Name {
    static let eyesSetup = Notification.Name("nikxel.eyesSetup")
    static let eyesWelcome = Notification.Name("nikxel.eyesWelcome")
    static let eyesOrg = Notification.Name("nikxel.eyesOrg")
}
#endif
