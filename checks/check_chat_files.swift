// Documents the chat makes (ChatFiles): which asks are document requests, the file taken out of the reply and
// saved, a revision replacing it, safe file names, and that PDF/Word only open files in the documents folder.
//   ChatFiles uses NoteExporter, which pulls in the app, so compile against src/ with NikxelApp's @main removed:
//   sed 's/^@main$//' src/NikxelApp.swift > /tmp/NikxelApp_cf.swift && swiftc -parse-as-library -target arm64-apple-macos15.0 \
//     -o /tmp/ccf $(ls src/*.swift | grep -v NikxelApp.swift) /tmp/NikxelApp_cf.swift checks/check_chat_files.swift && /tmp/ccf
import AppKit

@main struct CheckChatFiles {
    static func main() {
        _ = NSApplication.shared   // the PDF is laid out in an off-screen window, as in the app
        setvbuf(stdout, nil, _IOLBF, 0)
        var fails = 0
        func check(_ ok: Bool, _ what: String) { if !ok { fails += 1; print("FAIL: \(what)") } else { print("ok: \(what)") } }

        check(ChatFiles.wantsDocument("make a SOW from this meeting summary"), "SOW ask is a document")
        check(ChatFiles.wantsDocument("Draft a proposal for Ali"), "proposal ask is a document")
        check(ChatFiles.wantsDocument("turn it into a PDF"), "PDF ask is a document")
        check(!ChatFiles.wantsDocument("what happened in the last POS call"), "a question isn't")
        check(!ChatFiles.wantsDocument("make a task to call Ali"), "an ERP task isn't")

        ChatFiles.dir = URL(fileURLWithPath: NSTemporaryDirectory() + "chatfiles-\(UUID().uuidString)")
        let reply = "Here's the SOW. Fill in the dates.\n\n<<<FILE: SOW – Produce POS.pdf>>>\n# Statement of Work\n\nScope: the POS.\n<<<END>>>\n"
        let (text, files) = ChatFiles.extract(reply)
        check(text == "Here's the SOW. Fill in the dates.", "markers leave the reply: \(text)")
        check(files.map(\.lastPathComponent) == ["SOW – Produce POS.md"], "saved as Markdown under its name: \(files)")
        check((try? String(contentsOf: files[0], encoding: .utf8)) == "# Statement of Work\n\nScope: the POS.\n", "the document is saved whole")

        let (_, again) = ChatFiles.extract("<<<FILE: SOW – Produce POS>>>\n# Statement of Work v2\n\nWho does what.\n\n| Role | Name |\n|---|---|\n| Lead | Ali |\n| Dev | Prince |\n<<<END>>>")
        check(again == files && (try? String(contentsOf: files[0], encoding: .utf8))?.contains("v2") == true, "a revision under the same name replaces it")
        check(ChatFiles.extract("<<<FILE: x>>>\n# X\n<<<END>>>").text == "Here it is.", "a reply that's only a document still says something")
        check(ChatFiles.extract("Just words.").files.isEmpty, "no markers, no file")

        check(ChatFiles.fileName("../../etc/passwd") == "etc passwd", "no path in a name: \(ChatFiles.fileName("../../etc/passwd"))")
        check(ChatFiles.fileName("  ") == "Document", "empty name -> Document")
        check(ChatFiles.isDocumentTurn("make it look like this file", lastAnswer: "Here's the SOW.\n(Saved as /x/SOW.md.)"), "a follow-up on a document stays one")
        check(!ChatFiles.isDocumentTurn("what's on today", lastAnswer: "Two meetings."), "a plain follow-up doesn't")

        // Tables reach the page as tables, not "| a | b |" text.
        let t = NoteExporter.html(from: "# T\n\n| Role | Name |\n|---|---|\n| Lead | Ali |\n\nAfter.")
        check(t.contains("<th>Role</th>") && t.contains("<td>Ali</td>") && !t.contains("|---|") && t.contains("<p>After.</p>"), "Markdown table -> HTML table")

        // A styled page saves as .html; PDF keeps its look (WebKit), Word is made from it.
        let (_, styled) = ChatFiles.extract("<<<FILE: Brief.html>>>\n<html><head><style>body{background:#0b1d3a;color:#d4a843}</style></head><body><h1>Brief</h1><table><tr><td>a</td></tr></table></body></html>\n<<<END>>>")
        check(styled.map(\.lastPathComponent) == ["Brief.html"], "an HTML document keeps .html: \(styled)")

        var answers: [String: String?] = [:]
        func run(_ path: String, _ kind: String) {
            var got: String?? = .none
            ChatFiles.open(path, as: kind) { got = .some($0) }
            let end = Date().addingTimeInterval(30)
            while got == nil && Date() < end { RunLoop.main.run(until: Date().addingTimeInterval(0.1)) }
            answers[path + kind] = got ?? "timed out"
        }
        run("/etc/hosts", "pdf")
        check(answers["/etc/hostspdf"]! != nil, "a file outside the folder isn't opened")
        run(styled[0].path, "word")
        check(answers[styled[0].path + "word"]! != nil, "a styled page is PDF only: Word is declined")
        for (file, kind, ext) in [(files[0], "pdf", "pdf"), (files[0], "word", "docx"), (styled[0], "pdf", "pdf")] {
            run(file.path, kind)
            let out = file.deletingPathExtension().appendingPathExtension(ext)
            let size = (try? FileManager.default.attributesOfItem(atPath: out.path)[.size] as? Int) ?? 0
            check(answers[file.path + kind]! == nil && size > 1000, "\(out.lastPathComponent) made (\(size) bytes): \(String(describing: answers[file.path + kind]))")
        }
        print("PDFs in", ChatFiles.dir.path)

        print(fails == 0 ? "ALL PASS" : "\(fails) FAILED")
        exit(fails == 0 ? 0 : 1)
    }
}
