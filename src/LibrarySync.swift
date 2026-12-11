import Foundation
import AppKit
import CryptoKit

/// One Nikxel account, the same library on every device: meetings, notes, day reviews and to-dos go up to
/// /api/device/library, and what the iPhone, Android or Windows app made comes down into ~/Documents/nikxel
/// in this Mac's own format, so Library, Tasks, search and chat show it with nothing else changed.
///
/// What goes up: a meeting's or note's .md (never the transcript or audio), a day review's .md, a WhatsApp or
/// chat task's text. Weekly reviews stay here. Only the current workspace's device token; nothing signed out.
///
/// On this Mac:
///   meetings/<stem>.md  = kind "meeting", id "mac-<stamp>", meta {mode, app, minutes}
///   notes/<stem>.md     = kind "note",    id "mac-<stamp>", meta {mode: "notes", app}
///   daily/<date>.md     = kind "day",     id "mac-day-<date>", meta {date}
///   chat-tasks.json     = kind "todo",    id "mac-todo-<uuid>", meta {done, due, owner, from}
///   ~/.nikxel/sprites.png = kind "avatar", id "avatar", body base64 (the custom sprite sheet; deleted = built-in)
/// A meeting's own action items stay in its .md (ticking one changes the meeting), as on the phones.
/// Pulled items keep their id: library-sync/ids.json maps the file they were written to back to it.
/// Mirrors windows/src/main/system/librarySync.ts.
enum LibrarySync {
    static var root = SummaryLibrary.root
    static var dir = URL(fileURLWithPath: NSHomeDirectory() + "/.nikxel/library-sync")
    /// The server call (tests swap it): status and body, nil when it can't be reached.
    static var net: (_ method: String, _ path: String, _ body: Any?, _ bearer: String) -> (status: Int, data: Data?)? = {
        CloudSync.send($0, $1, $2, $3, timeout: 60)
    }
    /// After pulled items changed the library.
    static var changed: () -> Void = { DispatchQueue.main.async { DashboardWindowController.refresh() } }

    /// One thing in the library, as the server keeps it. `key` is where it lives here ("meetings/<stamp>",
    /// "daily/<stem>", "todo/<task id>"); `mtime` (ms) dates a local edit.
    struct Item {
        var id, kind, title: String
        var at: Double
        var source, body: String
        var meta: [String: Any]
        var key: String
        var mtime: Double
    }

    /// Per workspace: the pull cursor and, per item, the updated_at last pushed or pulled and the hash of what
    /// was here then (nil: known on the server but not kept here, e.g. a phone's to-do that is a meeting's).
    struct Seen: Codable { var u: Double; var h: String?; var k: String; var s: String }
    struct State: Codable { var tok = ""; var since: Double = 0; var items: [String: Seen] = [:] }
    /// A pulled item's file -> its id, the device that made it and its meta.
    struct Pulled: Codable { var id: String; var source: String; var meta: String }

    static let devices = ["ios": "iPhone", "android": "Android", "windows": "Windows", "mac": "Mac"]

    // MARK: - When

    private static let queue = DispatchQueue(label: "nikxel.librarysync", qos: .utility)
    private static var waiting = false

    /// At launch: now, when Nikxel comes to the front, on a workspace switch, and every 5 minutes.
    static func start() {
        soon(1)
        Timer.scheduledTimer(withTimeInterval: 300, repeats: true) { _ in soon(0) }
        NotificationCenter.default.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { _ in soon() }
        NotificationCenter.default.addObserver(forName: Notification.Name("NikxelProfileChanged"), object: nil, queue: .main) { _ in soon() }
        // A custom avatar made or reset here (and the one pulled from another device, which then finds nothing new).
        NotificationCenter.default.addObserver(forName: NikxelSprites.changedNotification, object: nil, queue: .main) { _ in soon() }
    }

    /// Something in the library changed: sync in a few seconds (several changes in a row are one sync).
    static func soon(_ delay: Double = 3) {
        queue.async {
            guard !waiting else { return }
            waiting = true
            queue.asyncAfter(deadline: .now() + delay) { waiting = false; sync() }
        }
    }

    // MARK: - Sync

    /// Push what changed here, then pull what changed elsewhere. Blocking; runs on `queue`. Failures just wait
    /// for the next run.
    static func sync() {
        guard let p = Profiles.active else { return }
        let file = dir.appendingPathComponent(p.id + ".json")
        // Signed out: no sync, and the cursor is forgotten (the files stay).
        guard p.signedOut == nil, let tok = CloudSync.token(for: p.id) else { try? FileManager.default.removeItem(at: file); return }
        let tag = SHA256.hash(data: Data(tok.utf8)).prefix(6).map { String(format: "%02x", $0) }.joined()
        var st = (try? Data(contentsOf: file)).flatMap { try? JSONDecoder().decode(State.self, from: $0) } ?? State()
        if st.tok != tag { st = State(tok: tag) }   // another account: start over
        var touched = Set<String>()

        // Push: everything new or changed since it was last pushed or pulled, and what was deleted here.
        let local = localItems()
        var out: [[String: Any]] = [], hashes: [String: String] = [:]
        for it in local {
            let h = hash(it)
            if st.items[it.id]?.h == h { continue }
            hashes[it.id] = h
            out.append(wire(it, updated: max(it.mtime, (st.items[it.id]?.u ?? 0) + 1)))
        }
        // Deleted here only when the library folder is there: a missing folder (moved, unmounted) deletes nothing.
        if FileManager.default.fileExists(atPath: root.path) {
            let ids = Set(local.map(\.id)), now = Date().timeIntervalSince1970 * 1000
            for (id, s) in st.items where s.h != nil && !ids.contains(id) {
                out.append(["id": id, "kind": s.k, "title": "", "at": 0, "source": s.s, "body": "", "meta": [String: Any](),
                            "deleted": true, "updated_at": max(now, s.u + 1)])
            }
        }
        for batch in batches(out) {
            guard let back = call("POST", "/api/device/library", ["items": batch], tok)?["items"] as? [[String: Any]] else { return save(st, file) }
            let sent = Dictionary(batch.map { ($0["id"] as? String ?? "", num($0["updated_at"])) }) { a, _ in a }
            for r in back {
                guard let id = r["id"] as? String else { continue }
                if num(r["updated_at"]) == sent[id] {
                    st.items[id] = r["deleted"] as? Bool == true ? nil
                        : Seen(u: num(r["updated_at"]), h: hashes[id], k: r["kind"] as? String ?? "", s: r["source"] as? String ?? "mac")
                } else if take(r, &st) { touched.insert(id) }   // the server's copy is newer: it wins
            }
        }

        // Pull: everything changed on the server since the last pull.
        while true {
            guard let got = call("GET", "/api/device/library?since=\(Int64(st.since))", nil, tok),
                  let items = got["items"] as? [[String: Any]] else { break }
            for r in items {
                guard let id = r["id"] as? String, num(r["updated_at"]) > (st.items[id]?.u ?? -1) else { continue }
                if take(r, &st) { touched.insert(id) }
            }
            st.since = num(got["now"])
            if items.count < 5000 { break }
        }

        // What was just written here is what was pulled: remember its hash, so it isn't pushed back.
        if !touched.isEmpty {
            for it in localItems() where touched.contains(it.id) { st.items[it.id]?.h = hash(it) }
            cblog("LibrarySync: \(touched.count) item(s) from other devices")
            changed()
        }
        save(st, file)
    }

    /// Writes (or deletes) a server item here and records it. False when nothing here changed.
    private static func take(_ r: [String: Any], _ st: inout State) -> Bool {
        guard let id = r["id"] as? String else { return false }
        let u = num(r["updated_at"]), kind = r["kind"] as? String ?? "", source = r["source"] as? String ?? ""
        if r["deleted"] as? Bool == true {
            st.items[id] = nil
            return remove(id: id, kind: kind)
        }
        let wrote = write(r)
        st.items[id] = Seen(u: u, h: nil, k: kind, s: source)
        return wrote
    }

    private static func call(_ method: String, _ path: String, _ body: Any?, _ tok: String) -> [String: Any]? {
        guard let r = net(method, path, body, tok), (200..<300).contains(r.status) else { return nil }
        return r.data.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
    }

    /// At most 100 items and about 4 MB a call (the server takes 200 and 5 MB).
    static func batches(_ items: [[String: Any]]) -> [[[String: Any]]] {
        var out: [[[String: Any]]] = [], cur: [[String: Any]] = [], size = 0
        for i in items {
            let n = (i["body"] as? String)?.utf8.count ?? 0
            if !cur.isEmpty, cur.count >= 100 || size + n > 4_000_000 { out.append(cur); cur = []; size = 0 }
            cur.append(i); size += n
        }
        if !cur.isEmpty { out.append(cur) }
        return out
    }

    private static func save(_ st: State, _ file: URL) {
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        if let d = try? JSONEncoder().encode(st) { try? d.write(to: file, options: .atomic) }
    }

    static func num(_ v: Any?) -> Double { (v as? NSNumber)?.doubleValue ?? 0 }

    static func wire(_ it: Item, updated: Double) -> [String: Any] {
        ["id": it.id, "kind": it.kind, "title": String(it.title.prefix(300)), "at": Int64(it.at), "source": it.source,
         "body": it.kind == "avatar" ? it.body : String(it.body.prefix(200_000)), "meta": it.meta, "deleted": false, "updated_at": Int64(updated)]
    }

    static func hash(_ it: Item) -> String {
        let meta = (try? JSONSerialization.data(withJSONObject: it.meta, options: [.sortedKeys])) ?? Data()
        let s = [it.kind, it.title, String(Int64(it.at)), it.body].joined(separator: "\u{1}") + String(decoding: meta, as: UTF8.self)
        return SHA256.hash(data: Data(s.utf8)).prefix(12).map { String(format: "%02x", $0) }.joined()
    }

    // MARK: - This Mac's library as items

    static func loadIds() -> [String: Pulled] {
        (try? Data(contentsOf: dir.appendingPathComponent("ids.json"))).flatMap { try? JSONDecoder().decode([String: Pulled].self, from: $0) } ?? [:]
    }
    private static func saveIds(_ ids: [String: Pulled]) {
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        if let d = try? JSONEncoder().encode(ids) { try? d.write(to: dir.appendingPathComponent("ids.json"), options: .atomic) }
    }

    /// An id the server takes: [A-Za-z0-9_.:@-], up to 200.
    static func safeId(_ s: String) -> String {
        String(String(s.unicodeScalars.map { CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789_.:@-").contains($0) ? Character($0) : "_" }).prefix(200))
    }

    static func localItems() -> [Item] {
        let ids = loadIds()
        func meta(_ key: String) -> [String: Any] {
            ids[key].flatMap { try? JSONSerialization.jsonObject(with: Data($0.meta.utf8)) as? [String: Any] } ?? [:]
        }
        var out: [Item] = []
        for (folder, kind) in [("meetings", "meeting"), ("notes", "note"), ("daily", "day")] {
            for e in SummaryLibrary.scan(kind: folder, in: root.appendingPathComponent(folder)) {
                let md = e.file.deletingPathExtension().appendingPathExtension("md")
                guard let body = try? String(contentsOf: md, encoding: .utf8) else { continue }
                let stem = md.deletingPathExtension().lastPathComponent, stamp = NoteName.stamp(stem)
                let key = folder + "/" + (kind == "day" ? stem : stamp)
                let mtime = ((try? FileManager.default.attributesOfItem(atPath: md.path)[.modificationDate] as? Date) ?? Date()).timeIntervalSince1970 * 1000
                var m = meta(key), at: Double
                if kind == "day" {
                    let day = String(stem.prefix(10))
                    at = (dayFormat.date(from: day) ?? Date(timeIntervalSince1970: mtime / 1000)).timeIntervalSince1970 * 1000
                    if m["date"] == nil { m["date"] = day }
                } else {
                    at = (MeetingSource.start(stamp)?.timeIntervalSince1970 ?? mtime / 1000) * 1000
                    m["mode"] = kind == "note" ? "notes" : "meeting"
                    if m["app"] == nil, !e.source.isEmpty, !e.source.hasPrefix("From ") { m["app"] = e.source }
                    if m["minutes"] == nil, let n = minutes(md.deletingPathExtension().appendingPathExtension("transcript.txt")) { m["minutes"] = n }
                }
                let id = ids[key]?.id ?? safeId(kind == "day" ? "mac-day-" + stem : "mac-" + stamp)
                out.append(Item(id: id, kind: kind, title: e.title, at: at, source: ids[key]?.source ?? "mac", body: body, meta: m, key: key, mtime: mtime))
            }
        }
        for t in ChatTasks.load() {
            var m: [String: Any] = ["done": t.done, "due": t.due ?? "", "owner": t.owner ?? ""]
            if !t.contact.isEmpty { m["from"] = t.contact }
            out.append(Item(id: t.source == nil ? safeId("mac-todo-" + t.id) : t.id, kind: "todo", title: t.text, at: t.at * 1000,
                            source: t.source ?? "mac", body: t.text, meta: m, key: "todo/" + t.id, mtime: Date().timeIntervalSince1970 * 1000))
        }
        // The custom avatar: the phones draw it, and another desktop uses it.
        if let png = try? Data(contentsOf: avatarURL), png.count <= 1_100_000 {
            let mtime = ((try? FileManager.default.attributesOfItem(atPath: avatarURL.path)[.modificationDate] as? Date) ?? Date()).timeIntervalSince1970 * 1000
            out.append(Item(id: "avatar", kind: "avatar", title: "Avatar", at: mtime, source: "mac", body: png.base64EncodedString(),
                            meta: [:], key: "avatar", mtime: mtime))
        }
        return out
    }

    static var avatarURL = NikxelSprites.customURL
    private static func avatarChanged() {
        DispatchQueue.main.async { NotificationCenter.default.post(name: NikxelSprites.changedNotification, object: nil) }
    }

    static let dayFormat: DateFormatter = {
        let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.dateFormat = "yyyy-MM-dd"; return f
    }()
    static let stampFormat: DateFormatter = {
        let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.dateFormat = "yyyy-MM-dd-HHmmss"; return f
    }()

    /// How long the recording ran: the transcript's last "[m:ss]" or "[h:mm:ss]".
    static func minutes(_ transcript: URL) -> Int? {
        guard let h = FileHandle(forReadingAtPath: transcript.path) else { return nil }
        defer { try? h.close() }
        let size = (try? h.seekToEnd()) ?? 0
        try? h.seek(toOffset: size > 4096 ? size - 4096 : 0)
        let tail = String(decoding: h.readDataToEndOfFile(), as: UTF8.self)
        guard let re = try? NSRegularExpression(pattern: #"(?m)^\[(\d+):(\d\d)(?::(\d\d))?\]"#),
              let m = re.matches(in: tail, range: NSRange(tail.startIndex..., in: tail)).last else { return nil }
        let ns = tail as NSString
        let n = (1...3).map { m.range(at: $0).location == NSNotFound ? nil : Int(ns.substring(with: m.range(at: $0))) }
        let secs = n[2].map { n[0]! * 3600 + n[1]! * 60 + $0 } ?? n[0]! * 60 + n[1]!
        return max(1, Int((Double(secs) / 60).rounded()))
    }

    // MARK: - Writing what other devices made

    /// Where an item lives here: the file it was pulled into, or (made on a Mac) where its id says.
    static func key(for id: String, kind: String, _ ids: [String: Pulled]) -> String? {
        if let k = ids.first(where: { $0.value.id == id })?.key { return k }
        if kind == "todo" { return id.hasPrefix("mac-todo-") ? "todo/" + id.dropFirst(9) : "todo/" + id }
        return derived(id, kind: kind)
    }

    /// Where a Mac's own id ("mac-<stamp>", "mac-day-<date>") puts it; nil for any other id, which gets a file of its own.
    static func derived(_ id: String, kind: String) -> String? {
        if kind == "day", id.hasPrefix("mac-day-") {
            let d = String(id.dropFirst(8))
            return d.range(of: #"^\d{4}-\d{2}-\d{2}$"#, options: .regularExpression) != nil ? "daily/" + d : nil
        }
        guard kind != "day", id.hasPrefix("mac-") else { return nil }
        let stamp = String(id.dropFirst(4))
        return stamp.range(of: #"^\d{4}-\d{2}-\d{2}-\d{4}(\d{2})?$"#, options: .regularExpression) != nil ? (kind == "note" ? "notes/" : "meetings/") + stamp : nil
    }

    /// The files of `key` ("meetings/<stamp>": every "<name> <stamp>.*"; "daily/<stem>": "<stem>.*").
    static func files(_ key: String) -> [URL] {
        let parts = key.split(separator: "/", maxSplits: 1).map(String.init)
        guard parts.count == 2 else { return [] }
        let folder = root.appendingPathComponent(parts[0])
        let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
        return names.filter { stem(of: $0, parts[1], day: parts[0] == "daily") != nil }.map { folder.appendingPathComponent($0) }
    }

    /// "<stamp>.md" or "<name> <stamp>.transcript.txt" -> its stem, when the file is `tail`'s; nil otherwise.
    static func stem(of name: String, _ tail: String, day: Bool) -> String? {
        if day { return name.hasPrefix(tail + ".") ? tail : nil }
        guard let r = name.range(of: tail + "."), r.lowerBound == name.startIndex || name[name.index(before: r.lowerBound)] == " " else { return nil }
        return String(name[..<r.lowerBound]) + tail
    }

    @discardableResult
    static func remove(id: String, kind: String) -> Bool {
        if kind == "avatar" {
            // Back to the built-in avatar.
            guard (try? FileManager.default.removeItem(at: avatarURL)) != nil else { return false }
            avatarChanged(); return true
        }
        var ids = loadIds()
        guard let key = key(for: id, kind: kind, ids) else { return false }
        if kind == "todo" { return ChatTasks.remove(String(key.dropFirst(5))) }
        let gone = files(key)
        // To the Trash, like a delete in the Library, so it can be put back from there.
        for f in gone { try? FileManager.default.trashItem(at: f, resultingItemURL: nil) }
        if ids.removeValue(forKey: key) != nil { saveIds(ids) }
        return !gone.isEmpty
    }

    /// Writes a server item into the library in this Mac's format. False when it isn't kept here.
    @discardableResult
    static func write(_ r: [String: Any]) -> Bool {
        guard let id = r["id"] as? String, let kind = r["kind"] as? String else { return false }
        let source = r["source"] as? String ?? "", body = r["body"] as? String ?? "", title = r["title"] as? String ?? ""
        let meta = r["meta"] as? [String: Any] ?? [:], at = Date(timeIntervalSince1970: num(r["at"]) / 1000)
        var ids = loadIds()
        let fm = FileManager.default

        if kind == "avatar" {
            guard let png = Data(base64Encoded: body), !png.isEmpty else { return false }
            if (try? Data(contentsOf: avatarURL)) == png { return true }
            guard (try? png.write(to: avatarURL, options: .atomic)) != nil else { return false }
            avatarChanged(); return true
        }
        if kind == "todo" {
            // A meeting's own action item is already in that meeting's notes, which come down with it.
            if let m = meta["meeting"] as? String, !m.isEmpty { return false }
            let local = id.hasPrefix("mac-todo-") ? String(id.dropFirst(9)) : id
            ChatTasks.upsert(ChatTasks.Task(id: local, contact: meta["from"] as? String ?? "", text: title.isEmpty ? body : title,
                                            at: at.timeIntervalSince1970, done: meta["done"] as? Bool ?? false,
                                            source: id.hasPrefix("mac-todo-") ? nil : source, due: (meta["due"] as? String).flatMap { $0.isEmpty ? nil : $0 },
                                            owner: (meta["owner"] as? String).flatMap { $0.isEmpty ? nil : $0 }))
            return true
        }
        guard ["meeting", "note", "day"].contains(kind) else { return false }
        let folder = kind == "day" ? "daily" : kind == "note" ? "notes" : "meetings"
        let dirURL = root.appendingPathComponent(folder)
        try? fm.createDirectory(at: dirURL, withIntermediateDirectories: true)
        let device = devices[source] ?? source.capitalized

        var key = key(for: id, kind: kind, ids)
        if key == nil {
            if kind == "day" {
                // Never the Mac's own "<date>": its day review would write over it. "<date> iPhone" instead.
                let day = (meta["date"] as? String).flatMap { dayFormat.date(from: $0) != nil ? $0 : nil } ?? dayFormat.string(from: at)
                key = "daily/" + day + " " + device
            } else {
                // A stamp no other meeting or note here has, from when it happened.
                var t = at, stamp = stampFormat.string(from: t)
                while !files("meetings/" + stamp).isEmpty || !files("notes/" + stamp).isEmpty || ids["meetings/" + stamp] != nil || ids["notes/" + stamp] != nil {
                    t += 1; stamp = stampFormat.string(from: t)
                }
                key = folder + "/" + stamp
            }
        }
        guard let key else { return false }
        if derived(id, kind: kind) != key || ids[key] != nil {
            let m = (try? JSONSerialization.data(withJSONObject: meta, options: [.sortedKeys])).map { String(decoding: $0, as: UTF8.self) } ?? "{}"
            ids[key] = Pulled(id: id, source: source, meta: m)
            saveIds(ids)
        }
        let tail = String(key.split(separator: "/", maxSplits: 1)[1])

        // The stem: "<title> <stamp>" for a titled meeting (as a rename here names it), the stamp alone otherwise.
        var stem = tail
        if kind != "day" {
            // No "." in a stem (the Library reads "x.client.html" as part of x): a look-alike dot instead.
            let name = NoteName.clean(title).replacingOccurrences(of: ".", with: "\u{2024}"), heading = SummaryLibrary.parse(String(body.prefix(4096))).heading
            if !name.isEmpty, name != NoteName.clean(heading).replacingOccurrences(of: ".", with: "\u{2024}"), name.contains(where: { $0.isLetter || $0.isNumber }) { stem = name + " " + tail }
            // Renamed elsewhere: every file of it moves to the new name.
            for f in files(key) {
                guard let old = self.stem(of: f.lastPathComponent, tail, day: false), old != stem else { continue }
                try? fm.moveItem(at: f, to: dirURL.appendingPathComponent(stem + f.lastPathComponent.dropFirst(old.count)))
            }
        }
        let md = dirURL.appendingPathComponent(stem + ".md"), page = dirURL.appendingPathComponent(stem + ".html")
        try? body.write(to: md, atomically: true, encoding: .utf8)
        let html = kind == "day" ? DayPage.html(from: body, daily: true) : NotePage.html(from: body)
        try? html.write(to: page, atomically: true, encoding: .utf8)
        // The Library's tag says where it came from.
        if kind != "day" {
            let app = (meta["app"] as? String).flatMap { $0.isEmpty ? nil : $0 }
            MeetingSource.set(source == "mac" ? (app ?? "Recorded") : "From " + device + (app.map { " · " + $0 } ?? ""), stamp: tail)
        }
        return true
    }
}
