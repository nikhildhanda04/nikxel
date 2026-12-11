import Foundation
import Network

/// "Use my Mac": the AI work goes to the user's own Mac, where Nikxel runs it
/// through Claude Code (no API key, no server). The Mac advertises itself on the
/// Wi-Fi as _nikxel._tcp (src/PhoneBridge.swift); the phone pairs once with the
/// 6-digit code the Mac shows, and keeps the token it gets back.
@MainActor
@Observable
final class MacBridge {
    static let shared = MacBridge()

    private(set) var macs: [String] = []        // Bonjour names seen on the Wi-Fi
    private(set) var searching = false
    /// Local Network access is off for Nikxel, so iOS hides every Mac.
    private(set) var blocked = false
    var lastError: String?
    private var browser: NWBrowser?

    private let d = UserDefaults.standard
    var token: String { d.string(forKey: "macToken") ?? "" }
    var macName: String { d.string(forKey: "macName") ?? "" }
    var isPaired: Bool { !token.isEmpty && !macName.isEmpty }

    func forget() { d.removeObject(forKey: "macToken"); d.removeObject(forKey: "macName") }

    /// Looks for Macs running Nikxel. Asks for Local Network the first time.
    func search() {
        browser?.cancel()
        searching = true
        let b = NWBrowser(for: .bonjour(type: "_nikxel._tcp", domain: nil), using: .tcp)
        b.browseResultsChangedHandler = { results, _ in
            let names = results.compactMap { r -> String? in
                if case .service(let name, _, _, _) = r.endpoint { return name }
                return nil
            }
            Task { @MainActor in MacBridge.shared.macs = names.sorted() }
        }
        b.stateUpdateHandler = { s in
            Task { @MainActor in
                switch s {
                case .waiting, .failed: MacBridge.shared.blocked = true
                case .ready: MacBridge.shared.blocked = false
                default: break
                }
            }
        }
        b.start(queue: .main)
        browser = b
    }

    func stopSearching() { browser?.cancel(); browser = nil; searching = false }

    func pair(mac: String, code: String) async -> Bool {
        lastError = nil
        do {
            let r = try await call(mac: mac, path: "/pair", body: ["code": code], timeout: 15)
            guard let t = r["token"] as? String else { throw AppError(r["error"] as? String ?? "Pairing failed.") }
            d.set(t, forKey: "macToken"); d.set(mac, forKey: "macName")
            return true
        } catch {
            lastError = error.localizedDescription
            return false
        }
    }

    /// Is the paired Mac on this Wi-Fi with Nikxel open right now?
    func reachable() async -> Bool {
        guard isPaired else { return false }
        return (try? await call(mac: macName, path: "/ping", body: ["token": token], timeout: 4))?["ok"] as? Bool == true
    }

    static func complete(system: String, prompt: String, kind: String = "phone") async throws -> String {
        let me = MacBridge.shared
        guard me.isPaired else { throw AppError("Pair your Mac first: Settings › Who writes the notes › Use my Mac.") }
        let r = try await me.call(mac: me.macName, path: "/complete",
                                  body: ["token": me.token, "system": system, "prompt": prompt, "kind": kind], timeout: 600)
        if let t = r["text"] as? String { return t.trimmingCharacters(in: .whitespacesAndNewlines) }
        throw AppError(r["error"] as? String ?? "The Mac didn't answer.")
    }

    // MARK: Plumbing: one HTTP request over a Bonjour connection.

    private nonisolated func call(mac: String, path: String, body: [String: Any], timeout: TimeInterval) async throws -> [String: Any] {
        let json = try JSONSerialization.data(withJSONObject: body)
        var req = Data("POST \(path) HTTP/1.1\r\nHost: nikxel\r\nContent-Type: application/json\r\nContent-Length: \(json.count)\r\nConnection: close\r\n\r\n".utf8)
        req.append(json)
        // A Bonjour name, or an address typed from the Mac's pairing window.
        let isAddress = mac.allSatisfy { $0.isNumber || $0 == "." } && mac.contains(".")
        let endpoint: NWEndpoint = isAddress ? .hostPort(host: NWEndpoint.Host(mac), port: 47121)
                                             : .service(name: mac, type: "_nikxel._tcp", domain: "local.", interface: nil)
        let conn = NWConnection(to: endpoint, using: .tcp)
        let data: Data = try await withCheckedThrowingContinuation { cont in
            let once = Once()
            let fail: (String) -> Void = { msg in
                once.run { conn.cancel(); cont.resume(throwing: AppError(msg)) }
            }
            let notFound = "Can't reach \(mac). Check that the Mac is awake, on the same Wi-Fi, and Nikxel is open on it."
            DispatchQueue.global().asyncAfter(deadline: .now() + timeout) {
                fail(timeout > 30 ? "The Mac took too long to answer." : notFound)
            }
            // A Mac that's asleep or has Nikxel closed is never found: the connection sits in
            // "preparing" and never fails, so don't wait the whole answer timeout for it.
            DispatchQueue.global().asyncAfter(deadline: .now() + min(timeout, 12)) {
                if conn.state != .ready { fail(notFound) }
            }
            var buf = Data()
            func read() {
                conn.receive(minimumIncompleteLength: 1, maximumLength: 1 << 20) { d, _, done, err in
                    if let d { buf.append(d) }
                    if done || err != nil {
                        once.run { conn.cancel(); cont.resume(returning: buf) }
                    } else { read() }
                }
            }
            conn.stateUpdateHandler = { s in
                switch s {
                case .ready:
                    conn.send(content: req, completion: .contentProcessed { e in
                        if e != nil { fail(notFound) } else { read() }
                    })
                case .failed, .waiting: fail(notFound)
                default: break
                }
            }
            conn.start(queue: .global())
        }
        guard let split = data.range(of: Data("\r\n\r\n".utf8)),
              let obj = try? JSONSerialization.jsonObject(with: data[split.upperBound...]) as? [String: Any]
        else { throw AppError("The Mac sent back something Nikxel didn't understand. Update Nikxel on the Mac.") }
        return obj
    }
}

/// Resumes a continuation exactly once across racing callbacks.
private final class Once: @unchecked Sendable {
    private var done = false
    private let lock = NSLock()
    func run(_ f: () -> Void) {
        lock.lock(); defer { lock.unlock() }
        guard !done else { return }
        done = true; f()
    }
}
