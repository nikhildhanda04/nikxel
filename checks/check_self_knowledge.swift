// The self folder's pieces: the menu walk, the file map, the atomic write, the inline fallback.
// SelfKnowledge.refresh needs the app, so compile against all of src/ with NikxelApp's @main removed:
//   sed 's/^@main$//' src/NikxelApp.swift > /tmp/NikxelApp_sk.swift && swiftc -parse-as-library -target arm64-apple-macos15.0 \
//     -o /tmp/csk $(ls src/*.swift | grep -v NikxelApp.swift) /tmp/NikxelApp_sk.swift checks/check_self_knowledge.swift && /tmp/csk
import Cocoa

@main struct CheckSelfKnowledge {
    static func main() {
        var fails = 0
        func check(_ ok: Bool, _ what: String) { if !ok { fails += 1; print("FAIL: \(what)") } else { print("ok: \(what)") } }
        let fm = FileManager.default

        let m = NSMenu(); m.addItem(withTitle: "Open Nikxel…", action: nil, keyEquivalent: "")
        let sub = NSMenu(); sub.addItem(withTitle: "Work", action: nil, keyEquivalent: "")
        let p = NSMenuItem(title: "Profile", action: nil, keyEquivalent: ""); p.submenu = sub; m.addItem(p)
        m.addItem(.separator())
        let hidden = NSMenuItem(title: "Secret", action: nil, keyEquivalent: ""); hidden.isHidden = true; m.addItem(hidden)
        check(SelfKnowledge.menuMarkdown(m) == "- Open Nikxel…\n- Profile\n  - Work\n", "menu walk with submenu; separator and hidden skipped")

        let f = SelfKnowledge.filesMarkdown(documents: "/Users/a b/Documents/nikxel", settings: "/Users/a b/.nikxel")
        check(f.contains("/Users/a b/Documents/nikxel/meetings") && f.contains(".transcript.txt") && f.contains("deleted"), "files map: real paths, transcript, audio deleted")

        let tmp = NSTemporaryDirectory() + "sk-" + UUID().uuidString
        check(SelfKnowledge.write(window: "W", menus: "M", pages: "P", files: "F", whatsNew: "N", to: tmp), "write ok")
        check(["README.md", "window.md", "menus.md", "pages.md", "files.md", "whatsnew.md"].allSatisfy { fm.fileExists(atPath: tmp + "/" + $0) }, "all six files")
        check(!fm.fileExists(atPath: tmp + ".tmp"), "temp folder swapped away")
        check(SelfKnowledge.write(window: "W2", menus: "M", pages: "P", files: "F", whatsNew: "N", to: tmp)
              && (try? String(contentsOfFile: tmp + "/window.md", encoding: .utf8)) == "W2", "rewrite replaces")

        SelfKnowledge.dir = tmp
        let inline = SelfKnowledge.inlineFallback()
        check(inline.contains("window.md") && inline.contains("W2"), "fallback = README + window")
        SelfKnowledge.dir = tmp + "-missing"
        check(SelfKnowledge.inlineFallback() == "", "missing folder -> empty fallback")
        try? fm.removeItem(atPath: tmp)
        exit(fails > 0 ? 1 : 0)
    }
}
