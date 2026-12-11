import AVFoundation
import CoreMedia
import Speech

/// Turns a recording into text on the device with iOS 26's SpeechAnalyzer: no
/// whisper, no upload. SpeechTranscriber (the long-form model) when the language
/// has it, DictationTranscriber for the languages only dictation covers.
///
/// Meeting mode keeps timestamps ("[12:04] ..."), so the summary can follow the
/// turns of the conversation, as the Mac's SRT transcripts do.
enum Transcriber {
    /// Every locale either module can transcribe, for the Settings picker.
    static func supportedLocales() async -> [Locale] {
        let a = await SpeechTranscriber.supportedLocales
        let b = await DictationTranscriber.supportedLocales
        var seen = Set<String>(), out: [Locale] = []
        for l in a + b where seen.insert(l.identifier(.bcp47)).inserted { out.append(l) }
        return out.sorted { name($0) < name($1) }
    }

    static func name(_ l: Locale) -> String {
        Locale.current.localizedString(forIdentifier: l.identifier) ?? l.identifier
    }

    static func transcribe(_ url: URL, localeId: String, timestamps: Bool,
                           progress: @escaping @Sendable (Double) -> Void) async throws -> String {
        let wanted = localeId.isEmpty ? Locale.current : Locale(identifier: localeId)
        let file = try AVAudioFile(forReading: url)
        let total = Double(file.length) / file.processingFormat.sampleRate

        var firstError: Error?
        if let locale = await SpeechTranscriber.supportedLocale(equivalentTo: wanted) {
          do {
            let module = SpeechTranscriber(locale: locale, transcriptionOptions: [], reportingOptions: [],
                                           attributeOptions: [.audioTimeRange])
            try await install(module, locale: locale)
            let analyzer = SpeechAnalyzer(modules: [module])
            let collector = Task { () throws -> [(CMTimeRange, String)] in
                var out: [(CMTimeRange, String)] = []
                for try await r in module.results {
                    out.append((r.range, String(r.text.characters)))
                    progress(min(0.99, r.range.end.seconds / max(total, 1)))
                }
                return out
            }
            try await run(analyzer, file: file)
            return format(try await collector.value, timestamps: timestamps)
          } catch {
            // The long-form model isn't on every device (or the Simulator): fall back to dictation's.
            firstError = error
          }
        }

        if let locale = await DictationTranscriber.supportedLocale(equivalentTo: wanted) {
            let module = DictationTranscriber(locale: locale, contentHints: [.farField], transcriptionOptions: [.punctuation],
                                              reportingOptions: [], attributeOptions: [.audioTimeRange])
            try await install(module, locale: locale)
            let analyzer = SpeechAnalyzer(modules: [module])
            let collector = Task { () throws -> [(CMTimeRange, String)] in
                var out: [(CMTimeRange, String)] = []
                for try await r in module.results {
                    out.append((r.range, String(r.text.characters)))
                    progress(min(0.99, r.range.end.seconds / max(total, 1)))
                }
                return out
            }
            try await run(analyzer, file: file)
            return format(try await collector.value, timestamps: timestamps)
        }

        if let firstError { throw firstError }
        throw AppError("This iPhone can't transcribe \(name(wanted)) yet. Pick another spoken language in Settings.")
    }

    /// Downloads the speech model the first time a language is used.
    /// Reserves the language for this app (there's a small per-app limit, so the
    /// oldest other one is released when it's full), then downloads its model.
    private static func install(_ module: any SpeechModule, locale: Locale) async throws {
        let reserved = await AssetInventory.reservedLocales
        if !reserved.contains(where: { $0.identifier(.bcp47) == locale.identifier(.bcp47) }) {
            if reserved.count >= AssetInventory.maximumReservedLocales, let old = reserved.first {
                _ = await AssetInventory.release(reservedLocale: old)
            }
            _ = try await AssetInventory.reserve(locale: locale)
        }
        if let req = try await AssetInventory.assetInstallationRequest(supporting: [module]) {
            try await req.downloadAndInstall()
        }
    }

    private static func run(_ analyzer: SpeechAnalyzer, file: AVAudioFile) async throws {
        if let end = try await analyzer.analyzeSequence(from: file) {
            try await analyzer.finalizeAndFinish(through: end)
        } else {
            await analyzer.cancelAndFinishNow()
        }
    }

    /// Notes: plain paragraphs. Meeting: one "[mm:ss] text" line per phrase, merging
    /// phrases closer than a breath so the lines read like turns.
    private static func format(_ parts: [(CMTimeRange, String)], timestamps: Bool) -> String {
        let clean = parts.map { ($0.0, $0.1.trimmingCharacters(in: .whitespacesAndNewlines)) }.filter { !$0.1.isEmpty }
        guard timestamps else { return clean.map(\.1).joined(separator: " ") }
        var lines: [String] = []
        var cur: (start: Double, end: Double, text: String)?
        for (range, text) in clean {
            let s = range.start.seconds, e = range.end.seconds
            if var c = cur, s - c.end < 0.8, c.text.count < 400 {
                c.text += " " + text; c.end = e; cur = c
            } else {
                if let c = cur { lines.append("[\(clock(c.start))] \(c.text)") }
                cur = (s, e, text)
            }
        }
        if let c = cur { lines.append("[\(clock(c.start))] \(c.text)") }
        return lines.joined(separator: "\n")
    }

    static func clock(_ t: Double) -> String {
        guard t.isFinite else { return "00:00" }
        let s = Int(t)
        return s >= 3600 ? String(format: "%d:%02d:%02d", s / 3600, s / 60 % 60, s % 60) : String(format: "%02d:%02d", s / 60, s % 60)
    }
}
