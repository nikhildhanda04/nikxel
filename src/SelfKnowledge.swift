import Cocoa
import WebKit

/// Nikxel's description of itself, for the chat to look things up in (~/.nikxel/self): every screen of the
/// Nikxel window (nx.selfMap), the menu bar menu, what meeting and day pages offer, where files are kept,
/// and What's new. Generated from the app at every launch, so new features are known without anyone
/// writing docs. Mirrors windows/src/main/system/selfKnowledge.ts.
enum SelfKnowledge {
    static var dir = NSHomeDirectory() + "/.nikxel/self"
    static var documents: String { NSHomeDirectory() + "/Documents/nikxel" }

    static func menuMarkdown(_ menu: NSMenu, indent: String = "") -> String {
        menu.items.filter { !$0.isSeparatorItem && !$0.isHidden && !$0.title.isEmpty }.map { i in
            "\(indent)- \(i.title)\n" + (i.submenu.map { menuMarkdown($0, indent: indent + "  ") } ?? "")
        }.joined()
    }

    static func filesMarkdown(documents: String, settings: String) -> String {
        """
        # Where Nikxel keeps things

        All on this computer. In the Nikxel window, Library shows the summaries and Advanced opens the folders.

        | What | Where |
        |---|---|
        | Meeting summaries (minutes) | \(documents)/meetings, one file per meeting. Open them in Library → Meetings. |
        | Meeting transcripts | \(documents)/meetings, as `<meeting name>.transcript.txt` beside that meeting's summary. |
        | Notes (lectures, videos, voice notes) | \(documents)/notes. Library → Notes. |
        | Day summaries | \(documents)/daily. Library → Days. |
        | Week summaries | \(documents)/weekly. Library → Weeks. |
        | Settings, profiles and sign-ins | \(settings). Advanced → Settings file. |
        | Logs | Advanced → Logs. |

        ## Things no screen shows
        - Audio is deleted after it's transcribed; only the transcript and the summary are kept.
        - Each meeting's transcript is kept as `<meeting name>.transcript.txt` beside its summary in meetings/.
        - Nothing leaves this computer except what you send to your organization and what your AI tool processes to write summaries and replies.

        """
    }

    static func pageMarkdown(title: String, extracted: String) -> String { "## \(title)\n\(extracted)\n" }

    /// A loaded meeting or day page's sections, buttons and notes, as Markdown lines.
    static let extractJS = #"""
    (function () {
      var out = [], seen = {};
      function t(el) { return (el.textContent || '').replace(/\s+/g, ' ').trim(); }
      document.querySelectorAll('h2, h3, button, footer, .nx-pop p').forEach(function (el) {
        var s = /^H/.test(el.tagName) ? '### ' + t(el) : el.tagName === 'BUTTON' ? '- Button: ' + (t(el) || el.title || el.getAttribute('aria-label') || '') : t(el);
        if (s.replace(/[-#: ]|Button/g, '').length < 2 || s.length > 300 || seen[s]) return;
        seen[s] = 1; out.push(s);
      });
      return out.join('\n');
    })()
    """#

    static let readme = """
        # Nikxel's description of itself

        Look here for anything about Nikxel: where something is, how to do something, whether it can do something.

        - window.md: every screen of the Nikxel window with its settings and buttons. Start here.
        - menus.md: the menu bar (Mac) or tray (Windows) menu.
        - pages.md: what an open meeting summary or day summary offers (Share, Send to your organization, Assign in ERP…).
        - files.md: where meetings, transcripts, notes, days and settings are saved.
        - whatsnew.md: what each update added, in plain words.

        """

    /// Writes the six files into `dir`.tmp, then swaps it in for `dir`. False (old folder kept) on any error.
    static func write(window: String, menus: String, pages: String, files: String, whatsNew: String, to dir: String) -> Bool {
        let fm = FileManager.default, tmp = dir + ".tmp"
        try? fm.removeItem(atPath: tmp)
        do {
            try fm.createDirectory(atPath: tmp, withIntermediateDirectories: true)
            for (name, text) in [("README.md", readme), ("window.md", window), ("menus.md", menus), ("pages.md", pages), ("files.md", files), ("whatsnew.md", whatsNew)] {
                try text.write(toFile: tmp + "/" + name, atomically: false, encoding: .utf8)
            }
            if fm.fileExists(atPath: dir) { _ = try fm.replaceItemAt(URL(fileURLWithPath: dir), withItemAt: URL(fileURLWithPath: tmp)) }
            else { try fm.moveItem(atPath: tmp, toPath: dir) }
            return true
        } catch {
            try? fm.removeItem(atPath: tmp)
            return false
        }
    }

    /// README + window map, for AI tools that can't look files up; "" before the first launch wrote them.
    static func inlineFallback() -> String {
        guard let r = try? String(contentsOfFile: dir + "/README.md", encoding: .utf8),
              let w = try? String(contentsOfFile: dir + "/window.md", encoding: .utf8) else { return "" }
        return r + "\n" + w
    }

    // MARK: generating

    private static var pageView: WKWebView?
    private static var pageLoader: PageLoader?

    /// Regenerates the folder; call on the main thread once the menu bar menu exists. Never blocks launch;
    /// on any failure the previous folder stays and one diag line says why.
    static func refresh(menu: NSMenu?) {
        let menus = "# Menu bar menu\n\nClick the Nikxel icon in the menu bar:\n\n" + (menu.map { menuMarkdown($0) } ?? "")
        DashboardWindowController.describeSelf { window in
            guard let window, !window.isEmpty else { return Diag.log("self", "window map failed; keeping the old one") }
            samplePages { pages in
                let whatsNew = Bundle.main.url(forResource: "whatsnew", withExtension: "md").flatMap { try? String(contentsOf: $0, encoding: .utf8) } ?? ""
                let files = filesMarkdown(documents: documents, settings: NSHomeDirectory() + "/.nikxel")
                DispatchQueue.global(qos: .utility).async {
                    if !write(window: window, menus: menus, pages: pages, files: files, whatsNew: whatsNew, to: dir) { Diag.log("self", "couldn't write \(dir)") }
                }
            }
        }
    }

    private static let sampleMeeting = "# Weekly sync — 2026-11-30 10:00\n\n## Summary\nThe team agreed the plan.\n\n## Action Items\n- [ ] Send the deck (You)\n"
    private static let sampleDay = "# Day — 2026-11-30\n\n## What you worked on\n- Coded the login page\n\n## ERP tasks\n- [[Web]] Fix login — Doing\n"

    /// A sample meeting page and day page, loaded hidden, their buttons and notes read off.
    private static func samplePages(_ done: @escaping (String) -> Void) {
        let pages = [("An open meeting summary (Library → Meetings → a meeting)", NotePage.html(from: sampleMeeting)),
                     ("An open day summary (Library → Days → a day)", DayPage.html(from: sampleDay, daily: true))]
        let loader = PageLoader(), web = WKWebView(frame: NSRect(x: 0, y: 0, width: 900, height: 700))
        web.navigationDelegate = loader
        pageView = web; pageLoader = loader
        var out = "# Meeting and day pages\n\nWhat an open summary offers.\n\n"
        func next(_ i: Int) {
            guard i < pages.count else { pageView = nil; pageLoader = nil; return done(out) }
            loader.onLoad = {
                web.evaluateJavaScript(extractJS) { r, _ in
                    out += pageMarkdown(title: pages[i].0, extracted: r as? String ?? "") + "\n"
                    next(i + 1)
                }
            }
            web.loadHTMLString(pages[i].1, baseURL: nil)
        }
        next(0)
    }

    private final class PageLoader: NSObject, WKNavigationDelegate {
        var onLoad: (() -> Void)?
        func webView(_ w: WKWebView, didFinish n: WKNavigation!) { let f = onLoad; onLoad = nil; f?() }
        func webView(_ w: WKWebView, didFail n: WKNavigation!, withError e: Error) { let f = onLoad; onLoad = nil; f?() }
    }
}
