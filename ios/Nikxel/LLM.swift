import Foundation
import FoundationModels
import UIKit

/// One turn of a chat, for either engine.
struct ChatTurn: Codable, Hashable {
    enum Role: String, Codable { case user, assistant }
    var role: Role
    var text: String
    /// When it was said; nil for turns saved before this was kept. The Mac's one-shot chat
    /// sees it, so an old answer isn't read as today's.
    var at: Date? = Date()
}

/// Apple Intelligence, on the device. Free and private, but a small model with a
/// ~4k-token window, so summaries go through Summarizer's map-reduce path.
enum AppleLLM {
    static var isAvailable: Bool {
        if case .available = SystemLanguageModel.default.availability { return true }
        return false
    }

    /// Why it can't be used, in the user's words; nil when it can.
    static var unavailableReason: String? {
        switch SystemLanguageModel.default.availability {
        case .available: return nil
        case .unavailable(.deviceNotEligible): return "This iPhone can't run Apple Intelligence (it needs an iPhone 15 Pro or newer). Use Claude with your own key instead."
        case .unavailable(.appleIntelligenceNotEnabled):
            return SystemLanguageModel.default.supportsLocale(Locale.current)
                ? "Nikxel writes your notes with Apple Intelligence, and it's off on this iPhone."
                : "Nikxel writes your notes with Apple Intelligence, and it can't turn on in this iPhone's language. Open Setup to see how to fix it."
        case .unavailable(.modelNotReady): return "Apple Intelligence is on and still downloading its model."
        case .unavailable: return "Apple Intelligence isn't available right now."
        }
    }

    enum Kind { case ready, off, downloading, unsupported, other }

    static var unavailableKind: Kind {
        switch SystemLanguageModel.default.availability {
        case .available: .ready
        case .unavailable(.appleIntelligenceNotEnabled): .off
        case .unavailable(.modelNotReady): .downloading
        case .unavailable(.deviceNotEligible): .unsupported
        case .unavailable: .other
        }
    }

    /// The Apple Intelligence & Siri page when iOS opens it, else Nikxel's own page in Settings.
    @MainActor static func openSettings() {
        // Not a public URL, but this app isn't on the App Store; falls back to Settings itself.
        UIApplication.shared.open(URL(string: "App-prefs:SIRI")!) { ok in
            guard !ok else { return }
            UIApplication.shared.open(URL(string: "App-prefs:")!) { ok in
                if !ok { UIApplication.shared.open(URL(string: UIApplication.openSettingsURLString)!) }
            }
        }
    }

    static func complete(instructions: String, prompt: String) async throws -> String {
        try check()
        let session = LanguageModelSession(instructions: instructions)
        return try await session.respond(to: prompt).content
    }

    /// A readable message for the on-device model's errors, which otherwise surface
    /// as "GenerationError error -1".
    static func describe(_ error: Error) -> String {
        guard let e = error as? LanguageModelSession.GenerationError else {
            // Bridged as a bare NSError when the model's own assets (its safety model) are missing.
            if (error as NSError).domain.contains("GenerationError") {
                return "Apple Intelligence's model isn't ready on this device yet. Try again later, or switch to Claude in Settings. Your transcript is saved."
            }
            return error.localizedDescription
        }
        switch e {
        case .exceededContextWindowSize: return "This was too long for Apple Intelligence in one go. Try again, or switch to Claude in Settings."
        case .assetsUnavailable: return "Apple Intelligence's model isn't ready on this device yet. Try again in a while, or switch to Claude in Settings."
        case .guardrailViolation, .refusal: return "Apple Intelligence declined to summarize this one. Switch to Claude in Settings and try again."
        case .unsupportedLanguageOrLocale: return "Apple Intelligence doesn't support this language yet. Switch to Claude in Settings."
        case .rateLimited, .concurrentRequests: return "Apple Intelligence is busy. Try again in a moment."
        case .decodingFailure, .unsupportedGuide: return "Apple Intelligence returned something unreadable. Try again."
        @unknown default: return "Apple Intelligence couldn't finish (\(e))."
        }
    }

    static func check() throws {
        if let r = unavailableReason { throw AppError(r) }
    }
}

/// Claude through the Messages API with the user's own key. Swift has no official
/// Anthropic SDK, so this is plain HTTP + server-sent events.
enum Claude {
    static let endpoint = URL(string: "https://api.anthropic.com/v1/messages")!

    /// Streams the reply, yielding the whole text so far each time it grows.
    static func stream(key: String, model: String, system: String, turns: [ChatTurn],
                       effort: String = "medium", maxTokens: Int = 64_000) -> AsyncThrowingStream<String, Error> {
        AsyncThrowingStream { cont in
            let task = Task {
                do {
                    guard !key.isEmpty else { throw AppError("Add your Claude API key in Settings first.") }
                    var req = URLRequest(url: endpoint, timeoutInterval: 600)
                    req.httpMethod = "POST"
                    req.setValue("application/json", forHTTPHeaderField: "content-type")
                    req.setValue(key, forHTTPHeaderField: "x-api-key")
                    req.setValue("2026-10-21", forHTTPHeaderField: "anthropic-version")
                    var body: [String: Any] = [
                        "model": model,
                        "max_tokens": maxTokens,
                        "stream": true,
                        "system": system,
                        "messages": turns.map { ["role": $0.role.rawValue, "content": $0.text] },
                        "output_config": ["effort": effort],
                    ]
                    // If a safety classifier declines, the API re-runs the request on a
                    // fallback model inside the same call. Haiku has no server-side fallback.
                    if !model.contains("haiku") {
                        req.setValue("server-side-fallback-2026-07-01", forHTTPHeaderField: "anthropic-beta")
                        body["fallbacks"] = "default"
                    }
                    req.httpBody = try JSONSerialization.data(withJSONObject: body)

                    let (bytes, response) = try await URLSession.shared.bytes(for: req)
                    let status = (response as? HTTPURLResponse)?.statusCode ?? 0
                    guard status == 200 else {
                        var raw = ""
                        for try await line in bytes.lines { raw += line }
                        throw AppError(errorMessage(status: status, body: raw))
                    }
                    var text = ""
                    for try await line in bytes.lines {
                        guard line.hasPrefix("data:") else { continue }
                        let json = line.dropFirst(5).trimmingCharacters(in: .whitespaces)
                        guard let obj = try? JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any] else { continue }
                        switch obj["type"] as? String {
                        case "content_block_delta":
                            if let d = obj["delta"] as? [String: Any], d["type"] as? String == "text_delta",
                               let t = d["text"] as? String {
                                text += t
                                cont.yield(text)
                            }
                        case "message_delta":
                            if let d = obj["delta"] as? [String: Any], d["stop_reason"] as? String == "refusal" {
                                throw AppError("Claude declined to answer this one.")
                            }
                        case "error":
                            let e = obj["error"] as? [String: Any]
                            throw AppError("Claude: \(e?["message"] as? String ?? "the stream failed").")
                        default: break
                        }
                    }
                    cont.finish()
                } catch {
                    cont.finish(throwing: error)
                }
            }
            cont.onTermination = { _ in task.cancel() }
        }
    }

    static func complete(key: String, model: String, system: String, prompt: String, effort: String = "medium") async throws -> String {
        var last = ""
        for try await t in stream(key: key, model: model, system: system, turns: [ChatTurn(role: .user, text: prompt)], effort: effort) {
            last = t
        }
        return last
    }

    static func errorMessage(status: Int, body: String) -> String {
        let msg = ((try? JSONSerialization.jsonObject(with: Data(body.utf8))) as? [String: Any])
            .flatMap { $0["error"] as? [String: Any] }?["message"] as? String
        switch status {
        case 401: return "Claude didn't accept the API key. Check it in Settings."
        case 403: return "This API key isn't allowed to use that model."
        case 429: return "Claude is rate-limiting this key. Try again in a minute."
        case 529, 500...599: return "Claude is overloaded right now. Try again shortly."
        default: return "Claude error \(status)\(msg.map { ": \($0)" } ?? "")."
        }
    }
}

/// Picks the engine from Settings, so callers don't care which one runs.
@MainActor
enum LLM {
    static var ready: Bool {
        let s = Settings.shared
        switch s.engine {
        case .apple: return AppleLLM.isAvailable
        case .claude: return !s.claudeKey.isEmpty
        case .mac: return MacBridge.shared.isPaired
        }
    }

    static var notReadyReason: String? {
        let s = Settings.shared
        if s.engine == .apple { return AppleLLM.unavailableReason }
        if s.engine == .mac { return MacBridge.shared.isPaired ? nil : "Pair your Mac in Settings › Who writes the notes." }
        return s.claudeKey.isEmpty ? "Add your Claude API key in Settings." : nil
    }

    static func complete(system: String, prompt: String) async throws -> String {
        let s = Settings.shared
        switch s.engine {
        case .apple: return try await AppleLLM.complete(instructions: system, prompt: prompt)
        case .claude: return try await Claude.complete(key: s.claudeKey, model: s.claudeModel, system: system, prompt: prompt)
        case .mac: return try await MacBridge.complete(system: system, prompt: prompt)
        }
    }
}
