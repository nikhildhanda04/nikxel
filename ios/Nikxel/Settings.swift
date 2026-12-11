import Foundation
import Observation
import Security

/// Which model writes the notes and answers in chat.
enum Engine: String, CaseIterable, Identifiable, Codable {
    /// Apple Intelligence, on this iPhone: free and private, smaller.
    case apple
    /// Claude, with the user's own API key.
    case claude
    /// The user's own Mac, which runs Claude Code (no key): see MacBridge.
    case mac
    var id: String { rawValue }
    var title: String {
        switch self {
        case .apple: "Apple Intelligence (on device)"
        case .claude: "Claude (your API key)"
        case .mac: "My Mac (Claude Code, no key)"
        }
    }
    /// A big model: gets the full notes and transcripts, not the on-device cut-down.
    var isBig: Bool { self != .apple }
}

/// The user's settings. UserDefaults for plain values, Keychain for the secrets.
/// Mirrors the Mac's ~/.nikxel/settings.json fields that make sense on a phone.
@MainActor @Observable
final class Settings {
    static let shared = Settings()
    private let d = UserDefaults.standard

    var userName: String { didSet { d.set(userName, forKey: "userName"); publishName() } }
    /// "auto" matches the speaker's language; anything else forces it ("English", "Hindi"...).
    var language: String { didSet { d.set(language, forKey: "language") } }
    /// The spoken language for transcription, a locale id ("en-IN"). Empty: the phone's own.
    var speechLocale: String { didSet { d.set(speechLocale, forKey: "speechLocale") } }
    var engine: Engine { didSet { d.set(engine.rawValue, forKey: "engine") } }
    var claudeModel: String { didSet { d.set(claudeModel, forKey: "claudeModel") } }
    var captureMode: CaptureMode { didSet { d.set(captureMode.rawValue, forKey: "captureMode") } }
    /// The Mac's "house style": overrides the section-by-section instructions.
    var summaryStyle: String { didSet { d.set(summaryStyle, forKey: "summaryStyle") } }
    /// The summary template's slug (Templates.swift): "default", "developer", "hr"…
    var summaryTemplate: String { didSet { d.set(summaryTemplate, forKey: "summaryTemplate") } }
    /// The end-of-day nudge, minutes after midnight; -1 turns it off.
    var dayReviewAt: Int { didSet { d.set(dayReviewAt, forKey: "dayReviewAt") } }
    /// About me: context the user gave Nikxel about themselves.
    var userContext: String { didSet { d.set(userContext, forKey: "userContext") } }
    /// Minutes before an event that the reminder notification fires. 0 turns them off.
    var reminderLead: Int { didSet { d.set(reminderLead, forKey: "reminderLead") } }
    var keepAudio: Bool { didSet { d.set(keepAudio, forKey: "keepAudio") } }
    /// The avatar floats over other apps (Picture in Picture) when you leave Nikxel.
    var floatingAvatar: Bool { didSet { d.set(floatingAvatar, forKey: "floatingAvatar") } }
    var onboarded: Bool { didSet { d.set(onboarded, forKey: "onboarded") } }
    /// Got past the wizard's first page once: coming back, it opens at what's missing.
    var welcomed: Bool { didSet { d.set(welcomed, forKey: "welcomed") } }
    /// "Skip for now" on the AI step: the wizard doesn't block on it; Home keeps reminding.
    var aiSkipped: Bool { didSet { d.set(aiSkipped, forKey: "aiSkipped") } }
    var useAppleCalendar: Bool { didSet { d.set(useAppleCalendar, forKey: "useAppleCalendar") } }
    var useReminders: Bool { didSet { d.set(useReminders, forKey: "useReminders") } }

    var claudeKey: String {
        didSet { Keychain.set(claudeKey.trimmingCharacters(in: .whitespacesAndNewlines), for: "claudeKey") }
    }

    static let claudeModels: [(id: String, name: String)] = [
        ("claude-opus-5-5", "Claude Opus 5.5 (best)"),
        ("claude-sonnet-5-5", "Claude Sonnet 5.5"),
        ("claude-haiku-5-5", "Claude Haiku 5.5 (cheapest)"),
    ]

    private init() {
        userName = d.string(forKey: "userName") ?? ""
        language = d.string(forKey: "language") ?? "auto"
        speechLocale = d.string(forKey: "speechLocale") ?? ""
        engine = Engine(rawValue: d.string(forKey: "engine") ?? "") ?? .apple
        claudeModel = d.string(forKey: "claudeModel") ?? "claude-opus-5-5"
        captureMode = CaptureMode(rawValue: d.string(forKey: "captureMode") ?? "") ?? .meeting
        summaryStyle = d.string(forKey: "summaryStyle") ?? ""
        summaryTemplate = d.string(forKey: "summaryTemplate") ?? "default"
        dayReviewAt = d.object(forKey: "dayReviewAt") as? Int ?? 21 * 60 + 30
        userContext = d.string(forKey: "userContext") ?? ""
        reminderLead = d.object(forKey: "reminderLead") as? Int ?? 2
        keepAudio = d.object(forKey: "keepAudio") as? Bool ?? true
        floatingAvatar = d.object(forKey: "floatingAvatar") as? Bool ?? true
        onboarded = d.bool(forKey: "onboarded")
        welcomed = d.bool(forKey: "welcomed")
        aiSkipped = d.bool(forKey: "aiSkipped")
        useAppleCalendar = d.object(forKey: "useAppleCalendar") as? Bool ?? true
        useReminders = d.object(forKey: "useReminders") as? Bool ?? true
        claudeKey = Keychain.get("claudeKey") ?? ""
    }

    /// The name used in prompts; "Me" when none was given (the Mac's rule: never invent one).
    var promptName: String {
        let n = userName.trimmingCharacters(in: .whitespaces)
        return n.isEmpty ? "Me" : n
    }

    /// NikxelSettings.languageInstruction, word for word.
    var languageInstruction: String {
        if language.lowercased() == "auto" {
            return "The source content may be in English, Hindi, Hinglish (mixed), or any other language. Write your output in that SAME language — don't translate to English unless the source itself is already in English. For Hindi, always write it in Latin letters as Hinglish (e.g. \"kal meeting mein discuss karenge\") — never in Devanagari script. The transcript romanizes Hindi phonetically, so English and technical words may arrive misspelled (\"pheetchhar\", \"diployo\", \"shedyol\"); restore their normal English spelling (feature, deploy, schedule)."
        }
        return "Always write your output in \(language), regardless of what language the source content is in. Translate as needed. If that language is Hindi, write it in Latin letters as Hinglish — never in Devanagari script."
    }

    /// The house style and About me, as the Mac injects them into {{custom_instructions}}.
    var customInstructions: String { customInstructions(template: nil) }

    /// `template` overrides the selected one (Write It Again As…).
    func customInstructions(template: String?) -> String {
        var parts: [String] = []
        let tpl = SummaryTemplates.instructions(in: template ?? summaryTemplate)
        let style = [tpl, summaryStyle.trimmingCharacters(in: .whitespacesAndNewlines)]
            .filter { !$0.isEmpty }.joined(separator: "\n\n")
        if !style.isEmpty {
            parts.append("HOUSE STYLE -- the person this summary is for has asked for the following. These override the section-by-section instructions below wherever the two disagree, including dropping a section entirely, renaming one, reordering them, or changing how long they are:\n\(style)")
        }
        let me = userContext.trimmingCharacters(in: .whitespacesAndNewlines)
        if !me.isEmpty {
            parts.append("About the user (context they gave Nikxel about themselves — keep it in mind and keep everything in line with it):\n\(me)")
        }
        return parts.joined(separator: "\n\n")
    }

    private func publishName() {
        var snap = WidgetSnapshot.load(); snap.userName = userName; snap.save()
    }
}

/// Generic-password items, this device only.
enum Keychain {
    private static let service = "com.nikxel.Nikxel"

    static func get(_ account: String) -> String? {
        let q: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
                                kSecAttrAccount as String: account, kSecReturnData as String: true]
        var out: AnyObject?
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let data = out as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    static func set(_ value: String?, for account: String) {
        let q: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
                                kSecAttrAccount as String: account]
        SecItemDelete(q as CFDictionary)
        guard let value, !value.isEmpty else { return }
        var add = q
        add[kSecValueData as String] = Data(value.utf8)
        add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        SecItemAdd(add as CFDictionary, nil)
    }
}
