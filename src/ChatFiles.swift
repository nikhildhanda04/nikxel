import AppKit
import WebKit

/// Documents the chat writes when asked ("make a SOW from this meeting", "draft a proposal"). The reply carries
/// the document between file markers; Nikxel saves it under Documents/nikxel/files and the chat shows it as a
/// card that opens it as a PDF or Word file. Nikxel writes the file, not the agent, so the chat's no-writes
/// sandbox (MOMGenerator.chatSandbox) still holds.
enum ChatFiles {
    static var dir = URL(fileURLWithPath: NSHomeDirectory() + "/Documents/nikxel/files")

    /// Asking for something to keep and send: worth Sonnet, more time, and a file.
    static func wantsDocument(_ text: String) -> Bool {
        let t = text.lowercased()
        let verb = #"\b(make|write|draft|create|prepare|generate|build|turn|convert|export|give me|put together|redo|rewrite)\b"#
        let noun = #"\b(sow|statement of work|scope of work|proposal|document|doc|docx|pdf|word file|word doc|letter|contract|agreement|report|brief|quotation|quote|invoice|spec|specification|sop|policy|memo|one-pager)\b"#
        return t.range(of: verb, options: .regularExpression) != nil && t.range(of: noun, options: .regularExpression) != nil
    }

    /// A document request, or a follow-up on the document the last answer made ("make it look like this file").
    static func isDocumentTurn(_ text: String, lastAnswer: String?) -> Bool {
        wantsDocument(text) || lastAnswer?.contains("\n(Saved as ") == true   // ChatLog.docsNote's line
    }

    /// Added to a document request. The markers are what `extract` takes the file from.
    static let instructions = """
        (This is a document request. Write the document in full, the way a careful professional would: complete, \
        specific, well structured, using every relevant detail from the notes, attachments and conversation. Use \
        [brackets] only for facts they don't give. Put the whole document between a line "<<<FILE: <short file name>>>>" \
        and a line "<<<END>>>": in Markdown starting with a "# " title; or, when they want a particular look (brand \
        colours, a logo block, cards, "like this file"), as one complete HTML page with all its CSS inline, its file \
        name ending ".html", sized for US Letter print (that one comes as a PDF only: when they want Word, use Markdown). Open any file they point to and match its colours, fonts and \
        layout. Outside the markers, say in one or two lines what you made and what to fill in. To revise a document \
        from earlier, read its saved file and write the whole new version the same way, with the same file name. \
        Nikxel saves the file and makes the PDF and Word copies itself: never say the chat is read-only, never offer \
        to install tools, and never say you can't make, restyle or rebuild a file.)
        """

    private static let block = try! NSRegularExpression(pattern: #"<<<FILE:\s*(.+?)>>>[ \t]*\n([\s\S]*?)\n[ \t]*<<<END>>>"#)

    /// The reply with each document taken out and saved to `dir`; a revision under the same name replaces it.
    static func extract(_ reply: String) -> (text: String, files: [URL]) {
        let ns = reply as NSString
        var text = reply, files: [URL] = []
        for m in block.matches(in: reply, range: NSRange(location: 0, length: ns.length)).reversed() {
            let body = ns.substring(with: m.range(at: 2)).trimmingCharacters(in: .whitespacesAndNewlines) + "\n"
            let name = ns.substring(with: m.range(at: 1))
            let html = name.range(of: #"\.html?\s*$"#, options: [.regularExpression, .caseInsensitive]) != nil
            let url = dir.appendingPathComponent(fileName(name) + (html ? ".html" : ".md"))
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            guard (try? body.write(to: url, atomically: true, encoding: .utf8)) != nil else { continue }
            files.insert(url, at: 0)
            text = (text as NSString).replacingCharacters(in: m.range, with: "")
        }
        text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return (text.isEmpty && !files.isEmpty ? "Here it is." : text, files)
    }

    /// "SOW – Produce POS.pdf" -> "SOW – Produce POS": no path characters, no extension, never empty.
    static func fileName(_ raw: String) -> String {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if let r = s.range(of: #"\.(md|markdown|html?|pdf|docx?|txt)$"#, options: [.regularExpression, .caseInsensitive]) { s.removeSubrange(r) }
        s = s.components(separatedBy: CharacterSet(charactersIn: "/\\:*?\"<>|\n\r\t")).joined(separator: " ")
        s = String(s.drop { $0 == "." || $0 == " " }.prefix(80)).trimmingCharacters(in: .whitespaces)
        return s.isEmpty ? "Document" : s
    }

    /// Makes the PDF or Word copy beside the saved document and opens it; "show" reveals the file instead.
    /// Only files in `dir`. `done` (on main) gets nil when done, else what to tell them.
    static func open(_ path: String, as kind: String, done: @escaping (String?) -> Void) {
        let url = URL(fileURLWithPath: path).standardizedFileURL.resolvingSymlinksInPath()
        let isHTML = url.pathExtension == "html"
        guard url.deletingLastPathComponent().path == dir.resolvingSymlinksInPath().path, isHTML || url.pathExtension == "md",
              let text = try? String(contentsOf: url, encoding: .utf8) else { return done("That file isn't there any more.") }
        if kind == "show" { NSWorkspace.shared.activateFileViewerSelecting([url]); return done(nil) }
        let html = isHTML ? text : NoteExporter.html(from: text)
        if kind == "word" {
            // Word flattens a styled page's tables and layout, so those are PDF only.
            if isHTML { return done("This one has its own look, so it comes as a PDF. Ask for a plain version if you need Word.") }
            let out = url.deletingPathExtension().appendingPathExtension("docx")
            guard (try? NoteExporter.word(html: html, to: out)) != nil else { return done("Couldn't make the Word file.") }
            NSWorkspace.shared.open(out); return done(nil)
        }
        // WebKit prints it, so tables, colours and cards come out as they look.
        let out = url.deletingPathExtension().appendingPathExtension("pdf")
        PrintedPDF.render(html, to: out, margin: isHTML ? 0 : 54) { ok in
            if ok { NSWorkspace.shared.open(out) }
            done(ok ? nil : "Couldn't make the PDF.")
        }
    }
}

/// HTML -> a paginated US Letter PDF through WebKit's print path, so CSS (backgrounds, tables, cards) survives.
/// The page is laid out in an off-screen window; WebKit prints blank pages from a view that isn't in one.
final class PrintedPDF: NSObject, WKNavigationDelegate {
    private static var live: [PrintedPDF] = []
    private let window = NSWindow(contentRect: NSRect(x: -10000, y: -10000, width: 816, height: 1056), styleMask: .borderless, backing: .buffered, defer: false)
    private let web = WKWebView(frame: NSRect(x: 0, y: 0, width: 816, height: 1056))
    private let out: URL
    private let margin: CGFloat
    private let done: (Bool) -> Void

    private init(out: URL, margin: CGFloat, done: @escaping (Bool) -> Void) { self.out = out; self.margin = margin; self.done = done }

    /// `margin` in points: 0 for a page that sets its own. `done` runs on main. Backgrounds print as the page draws them.
    static func render(_ html: String, to out: URL, margin: CGFloat, done: @escaping (Bool) -> Void) {
        DispatchQueue.main.async {
            let r = PrintedPDF(out: out, margin: margin, done: done)
            live.append(r)
            r.window.isReleasedWhenClosed = false
            r.window.contentView = r.web
            r.web.navigationDelegate = r
            let exact = "<style>*{-webkit-print-color-adjust:exact;print-color-adjust:exact}</style>"
            r.web.loadHTMLString(html.replacingOccurrences(of: "</head>", with: exact + "</head>"), baseURL: out.deletingLastPathComponent())
        }
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        let info = NSPrintInfo()
        info.paperSize = NSSize(width: 612, height: 792)
        info.topMargin = margin; info.bottomMargin = margin; info.leftMargin = margin; info.rightMargin = margin
        info.horizontalPagination = .fit; info.verticalPagination = .automatic
        info.jobDisposition = .save
        info.dictionary()[NSPrintInfo.AttributeKey.jobSavingURL] = out
        try? FileManager.default.removeItem(at: out)
        let op = web.printOperation(with: info)
        op.showsPrintPanel = false; op.showsProgressPanel = false
        op.view?.frame = web.bounds
        op.runModal(for: window, delegate: self, didRun: #selector(printed(_:success:contextInfo:)), contextInfo: nil)
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) { finish(false) }

    // AppKit calls this from its print thread; the window and `done` belong on main.
    @objc private func printed(_ op: NSPrintOperation, success: Bool, contextInfo: UnsafeMutableRawPointer?) {
        let ok = success && FileManager.default.fileExists(atPath: out.path)
        DispatchQueue.main.async { self.finish(ok) }
    }

    private func finish(_ ok: Bool) {
        done(ok)
        window.close()
        Self.live.removeAll { $0 === self }
    }
}
