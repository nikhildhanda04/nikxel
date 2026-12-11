import AppKit
import Foundation
import Network

/// Lets the user's own iPhone use this Mac's AI (Claude Code, through
/// MOMGenerator.runPrompt) to write minutes and answer chat, with no API key and
/// no server: the phone finds this Mac on the Wi-Fi (Bonjour, _nikxel._tcp),
/// pairs once with a 6-digit code shown here, and then sends a prompt and gets
/// the text back. Only paired phones are answered; nothing is stored here but
/// their tokens (~/.nikxel/phone_tokens, 0600).
enum PhoneBridge {
    static let port: UInt16 = 47121
    private static let queue = DispatchQueue(label: "nikxel.phone")
    private static let work = DispatchQueue(label: "nikxel.phone.work", attributes: .concurrent)
    private static var listener: NWListener?
    private static var agent: MOMGenerator?
    private static var code: (value: String, until: Date)?
    private static let tokensURL = URL(fileURLWithPath: NSHomeDirectory() + "/.nikxel/phone_tokens")

    static func start(agent: MOMGenerator) {
        self.agent = agent
        guard listener == nil, let l = try? NWListener(using: .tcp, on: NWEndpoint.Port(rawValue: port)!) else {
            cblog("PhoneBridge: port \(port) is busy, the iPhone can't use this Mac"); return
        }
        l.service = NWListener.Service(name: Host.current().localizedName ?? "Mac", type: "_nikxel._tcp")
        l.newConnectionHandler = { conn in
            conn.start(queue: queue)
            receive(conn, buffer: Data())
        }
        l.start(queue: queue)
        listener = l
    }

    // MARK: Pairing

    /// A fresh code, good for 10 minutes: the Nikxel window's Connect your phone shows it.
    static func newCode() -> String {
        let c = String(format: "%06d", Int.random(in: 0...999_999))
        queue.sync { code = (c, Date().addingTimeInterval(600)) }
        return c
    }

    /// Shows a fresh code, good for 10 minutes.
    static func showPairingCode() {
        let c = newCode()
        let a = NSAlert()
        a.messageText = "Pair your iPhone"
        let ips = addresses()
        a.informativeText = "In Nikxel on your iPhone, choose Use my Mac and type this code:\n\n\(c.prefix(3)) \(c.suffix(3))\n\n"
            + (ips.isEmpty ? "" : "If the iPhone doesn't find this Mac, type this address there: \(ips.joined(separator: " or "))\n\n")
            + "The iPhone and this Mac need to be on the same Wi-Fi. The code works for 10 minutes."
        a.addButton(withTitle: "Done")
        NSApp.activate(ignoringOtherApps: true)
        a.runModal()
    }

    /// This Mac's IPv4 addresses on the local network, for typing on the phone.
    static func addresses() -> [String] {
        var out: [String] = []
        var ifa: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifa) == 0, let first = ifa else { return [] }
        defer { freeifaddrs(ifa) }
        for p in sequence(first: first, next: { $0.pointee.ifa_next }) {
            let i = p.pointee
            guard let sa = i.ifa_addr, sa.pointee.sa_family == UInt8(AF_INET), String(cString: i.ifa_name).hasPrefix("en") else { continue }
            var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            if getnameinfo(sa, socklen_t(sa.pointee.sa_len), &host, socklen_t(host.count), nil, 0, NI_NUMERICHOST) == 0 {
                out.append(String(cString: host))
            }
        }
        return out
    }

    private static func tokens() -> [String] {
        ((try? String(contentsOf: tokensURL, encoding: .utf8)) ?? "").split(separator: "\n").map(String.init)
    }

    private static func addToken(_ t: String) {
        let all = (tokens() + [t]).suffix(10).joined(separator: "\n")
        try? all.write(to: tokensURL, atomically: true, encoding: .utf8)
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: tokensURL.path)
    }

    // MARK: HTTP

    /// Reads the whole request (headers, then Content-Length bytes of body).
    private static func receive(_ conn: NWConnection, buffer: Data) {
        conn.receive(minimumIncompleteLength: 1, maximumLength: 1 << 20) { data, _, done, error in
            var buf = buffer
            if let data { buf.append(data) }
            if let range = buf.range(of: Data("\r\n\r\n".utf8)) {
                let head = String(decoding: buf[..<range.lowerBound], as: UTF8.self)
                let length = head.split(separator: "\r\n").first { $0.lowercased().hasPrefix("content-length:") }
                    .flatMap { Int($0.split(separator: ":")[1].trimmingCharacters(in: .whitespaces)) } ?? 0
                let body = buf[range.upperBound...]
                if body.count >= length {
                    let path = head.split(separator: " ").dropFirst().first.map(String.init) ?? ""
                    handle(path, Data(body.prefix(length))) { reply(conn, $0) }
                    return
                }
            }
            if done || error != nil || buf.count > 8 << 20 { conn.cancel(); return }
            receive(conn, buffer: buf)
        }
    }

    private static func reply(_ conn: NWConnection, _ obj: [String: Any]) {
        let json = (try? JSONSerialization.data(withJSONObject: obj)) ?? Data("{}".utf8)
        let head = "HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nContent-Length: \(json.count)\r\nConnection: close\r\n\r\n"
        conn.send(content: Data(head.utf8) + json, completion: .contentProcessed { _ in conn.cancel() })
    }

    private static func handle(_ path: String, _ body: Data, done: @escaping ([String: Any]) -> Void) {
        let obj = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any] ?? [:]
        switch path {
        case "/pair":
            let typed = (obj["code"] as? String ?? "").filter(\.isNumber)
            guard let c = code, c.until > Date(), typed == c.value else {
                return done(["error": "That code didn't work. On the Mac, choose Pair iPhone… for a new one."])
            }
            code = nil
            let t = UUID().uuidString + UUID().uuidString
            addToken(t)
            // One code does both: the phone also gets a one-time code for this Mac's Nikxel account,
            // so it signs in to the same account and organization (nothing when this Mac isn't in one).
            var out: [String: Any] = ["token": t, "name": Host.current().localizedName ?? "Mac"]
            let acct = CloudSync.orgRequest(method: "GET", path: "/api/pairing-code", body: nil)
            if let ac = (acct.data as? [String: Any])?["code"] as? String { out["accountCode"] = ac }
            done(out)
        case "/ping":
            guard tokens().contains(obj["token"] as? String ?? "") else { return done(["error": "unpaired"]) }
            done(["ok": true, "name": Host.current().localizedName ?? "Mac"])
        case "/complete":
            guard tokens().contains(obj["token"] as? String ?? "") else {
                return done(["error": "This iPhone isn't paired with the Mac any more. Pair it again."])
            }
            guard let agent else { return done(["error": "Nikxel on the Mac isn't ready yet."]) }
            let system = obj["system"] as? String ?? ""
            let prompt = obj["prompt"] as? String ?? ""
            let kind = obj["kind"] as? String ?? "phone"
            work.async {
                do {
                    let text = try agent.runPrompt(system.isEmpty ? prompt : system + "\n\n" + prompt, kind: "phone-" + kind)
                    done(["text": text])
                } catch {
                    done(["error": "The Mac's AI couldn't answer: \(error.localizedDescription)"])
                }
            }
        default:
            done(["error": "unknown"])
        }
    }
}
