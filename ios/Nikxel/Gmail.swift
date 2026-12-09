import Foundation

/// Gmail over REST with the Google sign-in, for the chat: the inbox, a search,
/// reading one mail, drafts, and archive/read/star (the Mac's Gmail.swift).
/// Mail is only ever sent when the user's own message says "send it".
struct MailMessage: Hashable {
    var id: String
    var threadId: String
    var from: String
    var to: String
    var subject: String
    var date: String
    var snippet: String
    var body: String
    var messageId: String
    var references: String
}

@MainActor
enum Gmail {
    private static let base = "https://gmail.googleapis.com/gmail/v1/users/me"

    private static func call(_ method: String, _ path: String, _ body: [String: Any]? = nil) async throws -> [String: Any] {
        let g = Google.shared
        guard g.hasMail else {
            throw AppError("Nikxel can't see your mail yet. In Settings › Google, disconnect and connect again, and tick the Gmail box.")
        }
        let tok = try await g.token()
        return try await g.send(method, URL(string: base + path)!, tok, body)
    }

    private static func q(_ s: String) -> String { s.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed.subtracting(CharacterSet(charactersIn: "&+=?#"))) ?? s }

    /// Newest first; `query` is Gmail's search syntax ("from:priya invoice", "is:unread").
    static func list(_ query: String, max: Int = 15) async throws -> [MailMessage] {
        let obj = try await call("GET", "/messages?maxResults=\(max)&q=\(q(query))")
        let ids = (obj["messages"] as? [[String: Any]] ?? []).compactMap { $0["id"] as? String }
        return try await withThrowingTaskGroup(of: (Int, MailMessage?).self) { group in
            for (i, id) in ids.enumerated() { group.addTask { (i, try? await message(id)) } }
            var out: [(Int, MailMessage)] = []
            for try await (i, m) in group { if let m { out.append((i, m)) } }
            return out.sorted { $0.0 < $1.0 }.map(\.1)
        }
    }

    static func message(_ id: String, full: Bool = false) async throws -> MailMessage {
        let fmt = full ? "format=full"
            : "format=metadata&" + ["From", "To", "Subject", "Date", "Message-ID", "References"].map { "metadataHeaders=\($0)" }.joined(separator: "&")
        let m = try await call("GET", "/messages/\(q(id))?\(fmt)")
        let payload = m["payload"] as? [String: Any] ?? [:]
        var h: [String: String] = [:]
        for x in payload["headers"] as? [[String: Any]] ?? [] {
            if let n = x["name"] as? String, let v = x["value"] as? String { h[n.lowercased()] = v }
        }
        return MailMessage(id: id, threadId: m["threadId"] as? String ?? "", from: h["from"] ?? "", to: h["to"] ?? "",
                           subject: h["subject"] ?? "(no subject)", date: h["date"] ?? "",
                           snippet: decodeEntities(m["snippet"] as? String ?? ""),
                           body: full ? trimmed(text(payload)) : "", messageId: h["message-id"] ?? "", references: h["references"] ?? "")
    }

    /// A draft; returns its id. `replyTo` threads it under that mail.
    static func createDraft(to: String, cc: String = "", subject: String, body: String, replyTo: MailMessage?) async throws -> String {
        var msg: [String: Any] = ["raw": raw(to: to, cc: cc, subject: subject, body: body,
                                             inReplyTo: replyTo?.messageId, references: replyTo?.references)]
        if let t = replyTo?.threadId, !t.isEmpty { msg["threadId"] = t }
        let obj = try await call("POST", "/drafts", ["message": msg])
        guard let id = obj["id"] as? String else { throw AppError("Gmail didn't make the draft.") }
        return id
    }

    static func sendDraft(_ id: String) async throws {
        _ = try await call("POST", "/drafts/send", ["id": id])
    }

    static func latestDraft() async throws -> (id: String, subject: String, to: String)? {
        let obj = try await call("GET", "/drafts?maxResults=1")
        guard let d = (obj["drafts"] as? [[String: Any]])?.first, let id = d["id"] as? String,
              let mid = (d["message"] as? [String: Any])?["id"] as? String else { return nil }
        let m = try await message(mid)
        return (id, m.subject, m.to)
    }

    enum LabelOp: String { case archive, read, unread, star }

    static func modify(_ ids: [String], _ op: LabelOp) async throws {
        let (add, remove): ([String], [String]) = switch op {
        case .archive: ([], ["INBOX"])
        case .read: ([], ["UNREAD"])
        case .unread: (["UNREAD"], [])
        case .star: (["STARRED"], [])
        }
        _ = try await call("POST", "/messages/batchModify", ["ids": ids, "addLabelIds": add, "removeLabelIds": remove])
    }

    /// "ok, send it", "send", "yes send the draft now": the whole message is a go-ahead.
    /// Matched here, never by the model: mail only goes out when the user says so.
    static func isSendCommand(_ text: String) -> Bool {
        text.trimmingCharacters(in: .whitespacesAndNewlines).range(
            of: #"^((ok(ay)?|yes|yep|sure|great|looks good|haa|ha)[,.!]?\s+)*send(\s+(it|that|this|the\s+(draft|mail|email)))?(\s+now|\s+kari\s+do|\s+karo)?[.!]*$"#,
            options: [.regularExpression, .caseInsensitive]) != nil
    }

    // MARK: Encoding

    static func raw(to: String, cc: String, subject: String, body: String, inReplyTo: String?, references: String?) -> String {
        func header(_ v: String) -> String { v.allSatisfy(\.isASCII) ? v : "=?UTF-8?B?\(Data(v.utf8).base64EncodedString())?=" }
        var lines = ["To: \(to)"]
        if !cc.isEmpty { lines.append("Cc: \(cc)") }
        lines.append("Subject: \(header(subject))")
        if let r = inReplyTo, !r.isEmpty {
            lines.append("In-Reply-To: \(r)")
            lines.append("References: \([references ?? "", r].filter { !$0.isEmpty }.joined(separator: " "))")
        }
        lines += ["MIME-Version: 1.0", "Content-Type: text/plain; charset=UTF-8", "Content-Transfer-Encoding: base64", "",
                  Data(body.utf8).base64EncodedString(options: .lineLength76Characters)]
        return Data(lines.joined(separator: "\r\n").utf8).base64EncodedString()
            .replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
    }

    private static func text(_ part: [String: Any]) -> String {
        let mime = part["mimeType"] as? String ?? ""
        let parts = part["parts"] as? [[String: Any]] ?? []
        if parts.isEmpty {
            guard let data = (part["body"] as? [String: Any])?["data"] as? String else { return "" }
            var b64 = data.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
            while b64.count % 4 != 0 { b64 += "=" }
            let s = Data(base64Encoded: b64).map { String(decoding: $0, as: UTF8.self) } ?? ""
            return mime == "text/html" ? stripHTML(s) : (mime.hasPrefix("text/") ? s : "")
        }
        if let plain = parts.first(where: { $0["mimeType"] as? String == "text/plain" }) { return text(plain) }
        return parts.map(text).first { !$0.isEmpty } ?? ""
    }

    private static func stripHTML(_ s: String) -> String {
        decodeEntities(s.replacingOccurrences(of: #"(?is)<(style|script)[^>]*>.*?</\1>"#, with: "", options: .regularExpression)
            .replacingOccurrences(of: #"(?i)<br\s*/?>|</p>|</div>"#, with: "\n", options: .regularExpression)
            .replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression))
    }

    private static func decodeEntities(_ s: String) -> String {
        s.replacingOccurrences(of: "&nbsp;", with: " ").replacingOccurrences(of: "&amp;", with: "&")
            .replacingOccurrences(of: "&lt;", with: "<").replacingOccurrences(of: "&gt;", with: ">")
            .replacingOccurrences(of: "&quot;", with: "\"").replacingOccurrences(of: "&#39;", with: "'")
    }

    /// Up to the quoted history, blank runs squeezed, at most 3000 characters.
    private static func trimmed(_ s: String) -> String {
        var out: [String] = []
        for l in s.components(separatedBy: .newlines) {
            if l.range(of: #"^On .+wrote:\s*$"#, options: .regularExpression) != nil || l.hasPrefix(">") { break }
            out.append(l.trimmingCharacters(in: .whitespaces))
        }
        return String(out.joined(separator: "\n").replacingOccurrences(of: #"\n{3,}"#, with: "\n\n", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines).prefix(3000))
    }
}
