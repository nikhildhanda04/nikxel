// LibrarySync against an in-memory server: the Mac's meetings, days and chat tasks go up; a phone's meeting, day
// and to-do come down in the Mac's format (a meeting's own to-do doesn't); nothing pulled is pushed back; an edit
// and a delete here go up; a delete there trashes the files; signed out forgets the cursor.
// LibrarySync needs the app, so compile against all of src/ with NikxelApp's @main removed:
//   sed 's/^@main$//' src/NikxelApp.swift > /tmp/NikxelApp_ls.swift && swiftc -parse-as-library -target arm64-apple-macos15.0 \
//     -o /tmp/cls $(ls src/*.swift | grep -v NikxelApp.swift) /tmp/NikxelApp_ls.swift checks/check_library_sync.swift && /tmp/cls
import Foundation

@main struct CheckLibrarySync {
    static func main() {
        var fails = 0
        func check(_ ok: Bool, _ what: String) { if !ok { fails += 1; print("FAIL: \(what)") } else { print("ok: \(what)") } }
        let fm = FileManager.default
        let tmp = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("nikxel-ls-\(UUID().uuidString)")
        let lib = tmp.appendingPathComponent("nikxel"), home = tmp.appendingPathComponent("home")
        for d in ["meetings", "notes", "daily"] { try! fm.createDirectory(at: lib.appendingPathComponent(d), withIntermediateDirectories: true) }
        try! fm.createDirectory(at: URL(fileURLWithPath: home.path + "/.nikxel/cloud"), withIntermediateDirectories: true)
        Profiles.home = home.path
        LibrarySync.root = lib
        LibrarySync.dir = tmp.appendingPathComponent("state")
        LibrarySync.avatarURL = tmp.appendingPathComponent("sprites.png")
        LibrarySync.changed = {}
        ChatTasks.file = tmp.appendingPathComponent("chat-tasks.json").path
        MeetingSource.file = tmp.appendingPathComponent("meeting-sources.json")
        let p = Profiles.create("Test")
        Profiles.setActive(p.id)
        try! "tok".write(toFile: home.path + "/.nikxel/cloud/" + p.id, atomically: true, encoding: .utf8)

        // The server: last write wins by updated_at, GET returns what changed after `since`.
        var server: [String: [String: Any]] = [:], clock = 1000.0, posts = 0
        LibrarySync.net = { method, path, body, _ in
            clock += 1
            if method == "POST" {
                posts += 1
                let items = (body as? [String: Any])?["items"] as? [[String: Any]] ?? []
                let back = items.map { i -> [String: Any] in
                    let id = i["id"] as! String
                    if let old = server[id], LibrarySync.num(old["updated_at"]) >= LibrarySync.num(i["updated_at"]) { return old }
                    var row = i; row["synced"] = clock; server[id] = row; return row
                }
                return (200, try? JSONSerialization.data(withJSONObject: ["items": back]))
            }
            let since = Double(path.components(separatedBy: "since=").last ?? "0") ?? 0
            let rows = server.values.filter { LibrarySync.num($0["synced"]) > since }
            return (200, try? JSONSerialization.data(withJSONObject: ["items": rows, "now": clock]))
        }
        func put(_ i: [String: Any]) { clock += 1; var r = i; r["synced"] = clock; server[i["id"] as! String] = r }

        // This Mac's library goes up.
        try! "# Budget\n\n## Action Items\n- [ ] Send it — Owner: Me\n".write(to: lib.appendingPathComponent("meetings/2026-12-01-100000.md"), atomically: true, encoding: .utf8)
        try! "# Lecture\n\nNotes.\n".write(to: lib.appendingPathComponent("notes/Physics 2026-12-02-090000.md"), atomically: true, encoding: .utf8)
        try! "# 2026-12-01 — Day in review\n".write(to: lib.appendingPathComponent("daily/2026-12-01.md"), atomically: true, encoding: .utf8)
        ChatTasks.upsert(ChatTasks.Task(id: "u1", contact: "Priya", text: "Send the deck", at: 1_765_000_000, done: false))
        LibrarySync.sync()
        check(server["mac-2026-12-01-100000"]?["kind"] as? String == "meeting", "a meeting goes up as mac-<stamp>")
        check(server["mac-2026-12-02-090000"]?["title"] as? String == "Physics" && server["mac-2026-12-02-090000"]?["kind"] as? String == "note", "a named note goes up with its name")
        check(server["mac-day-2026-12-01"]?["kind"] as? String == "day", "a day review goes up")
        check(server.values.contains { $0["kind"] as? String == "todo" && $0["title"] as? String == "Send the deck" }, "a chat task goes up")
        check(!(server["mac-2026-12-01-100000"]?["body"] as? String ?? "").isEmpty, "with its notes as the body")

        // A phone's meeting, day and to-dos come down.
        put(["id": "ios-1", "kind": "meeting", "title": "Phone Call", "at": 1_765_000_000_000.0, "source": "ios", "body": "# Standup\n\nShort.\n",
             "meta": ["mode": "meeting", "app": "Zoom"], "deleted": false, "updated_at": 5000.0])
        put(["id": "ios-day-2026-12-03", "kind": "day", "title": "Day", "at": 1_765_000_000_000.0, "source": "ios", "body": "# 2026-12-03\n",
             "meta": ["date": "2026-12-03"], "deleted": false, "updated_at": 5000.0])
        put(["id": "ios-t1", "kind": "todo", "title": "Buy paper", "at": 1_765_000_000_000.0, "source": "ios", "body": "Buy paper",
             "meta": ["done": false, "due": "2026-12-05", "owner": "Me"], "deleted": false, "updated_at": 5000.0])
        put(["id": "ios-1.t1", "kind": "todo", "title": "In the meeting", "at": 1_765_000_000_000.0, "source": "ios", "body": "x",
             "meta": ["meeting": "ios-1"], "deleted": false, "updated_at": 5000.0])
        LibrarySync.sync()
        let meetings = (try? fm.contentsOfDirectory(atPath: lib.appendingPathComponent("meetings").path)) ?? []
        check(meetings.contains { $0.hasPrefix("Phone Call ") && $0.hasSuffix(".md") } && meetings.contains { $0.hasPrefix("Phone Call ") && $0.hasSuffix(".html") }, "a phone's meeting is written as <title> <stamp>.md and .html")
        check(fm.fileExists(atPath: lib.appendingPathComponent("daily/2026-12-03 iPhone.md").path), "a phone's day is written beside the Mac's, never over it")
        check(ChatTasks.load().contains { $0.id == "ios-t1" && $0.source == "ios" && $0.due == "2026-12-05" }, "a phone's to-do joins the tasks")
        check(!ChatTasks.load().contains { $0.id == "ios-1.t1" }, "a meeting's own to-do isn't added twice")
        check(MeetingSource.load().values.contains("From iPhone · Zoom"), "the Library tag says where it came from")
        check(SummaryLibrary.scan(lib).contains { $0.title == "Phone Call" }, "the Library lists it")
        posts = 0
        LibrarySync.sync()
        check(posts == 0, "nothing pulled is pushed back")

        // An edit and a delete here go up.
        let md = lib.appendingPathComponent("meetings/2026-12-01-100000.md")
        try! "# Budget\n\n## Action Items\n- [x] Send it — Owner: Me\n".write(to: md, atomically: true, encoding: .utf8)
        try! fm.removeItem(at: lib.appendingPathComponent("daily/2026-12-01.md"))
        LibrarySync.sync()
        check((server["mac-2026-12-01-100000"]?["body"] as? String ?? "").contains("[x]"), "a tick here goes up")
        check(server["mac-day-2026-12-01"]?["deleted"] as? Bool == true, "a delete here goes up")

        // A delete there takes it away here.
        put(["id": "ios-1", "kind": "meeting", "title": "", "at": 0.0, "source": "ios", "body": "", "meta": [String: Any](), "deleted": true, "updated_at": 9000.0])
        put(["id": "ios-t1", "kind": "todo", "title": "", "at": 0.0, "source": "ios", "body": "", "meta": [String: Any](), "deleted": true, "updated_at": 9000.0])
        LibrarySync.sync()
        let left = (try? fm.contentsOfDirectory(atPath: lib.appendingPathComponent("meetings").path)) ?? []
        check(!left.contains { $0.hasPrefix("Phone Call") }, "deleted on the phone, gone here")
        check(!ChatTasks.load().contains { $0.id == "ios-t1" }, "a deleted to-do goes")

        // Ids and file names.
        check(LibrarySync.derived("mac-2026-12-01-100000", kind: "meeting") == "meetings/2026-12-01-100000", "a Mac's id says where it is")
        check(LibrarySync.derived("mac-ios-test-1", kind: "meeting") == nil, "any other id gets a file of its own")
        check(LibrarySync.stem(of: "Q3 Plan 2026-12-01-100000.transcript.txt", "2026-12-01-100000", day: false) == "Q3 Plan 2026-12-01-100000", "a named file's stem")
        check(LibrarySync.stem(of: "x2026-12-01-100000.md", "2026-12-01-100000", day: false) == nil, "never a neighbour's")
        check(LibrarySync.safeId("mac-day-2026-12-03 iPhone") == "mac-day-2026-12-03_iPhone", "ids keep to what the server takes")

        // Signed out: no calls, and the cursor is forgotten.
        var p2 = Profiles.active!; p2.signedOut = "revoked"; Profiles.upsert(p2)
        posts = 0
        LibrarySync.sync()
        check(posts == 0 && !fm.fileExists(atPath: LibrarySync.dir.appendingPathComponent(p.id + ".json").path), "signed out: nothing sent, cursor forgotten")

        try? fm.removeItem(at: tmp)
        print(fails == 0 ? "All checks passed." : "\(fails) check(s) failed.")
        exit(fails == 0 ? 0 : 1)
    }
}
