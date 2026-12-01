// Tasks from WhatsApp chats: which messages, the first list, parsing the AI's lines, the store.
// ChatTasks.scan needs the app, so compile against all of src/ with NikxelApp's @main removed:
//   sed 's/^@main$//' src/NikxelApp.swift > /tmp/NikxelApp_ct.swift && swiftc -parse-as-library -target arm64-apple-macos15.0 \
//     -o /tmp/cct $(ls src/*.swift | grep -v NikxelApp.swift) /tmp/NikxelApp_ct.swift checks/check_chat_tasks.swift && /tmp/cct
import Foundation

@main struct CheckChatTasks {
    static func main() {
        var fails = 0
        func check(_ ok: Bool, _ what: String) { if !ok { fails += 1; print("FAIL: \(what)") } else { print("ok: \(what)") } }

        check(ChatTasks.candidate(WAChatPreview(name: "Priya", preview: "You: sent it already")) == nil, "your own message isn't read")
        check(ChatTasks.candidate(WAChatPreview(name: "Priya", preview: "ok thanks")) == nil, "a two-word reply isn't read")
        check(ChatTasks.candidate(WAChatPreview(name: "Priya", preview: "can you send the deck"))?.contact == "Priya", "an ask is read")

        check(ChatTasks.fresh([WAChatPreview(name: "A", preview: "old message here")]).isEmpty, "the first list is what was already there")
        check(ChatTasks.fresh([WAChatPreview(name: "A", preview: "old message here")]).isEmpty, "unchanged")
        check(ChatTasks.fresh([WAChatPreview(name: "A", preview: "please book the room")]).map(\.name) == ["A"], "a new message")

        let p = ChatTasks.parse("1 | Send the deck by Friday\nnoise\n3. | Book the room\n9 | out of range\n2 | NONE", count: 3)
        check(p.map(\.index) == [0, 2] && p.map(\.task) == ["Send the deck by Friday", "Book the room"], "parse keeps numbered lines in range")
        check(ChatTasks.parse("NONE", count: 2).isEmpty, "NONE -> nothing")
        check(ChatTasks.parse("1 | Join the call. (Not a task; already in call.)", count: 1).isEmpty, "a line the model calls not a task is dropped")
        check(ChatTasks.prompt([(contact: "Priya", text: "send it")], user: "Sam").contains("1. [Priya] send it"), "prompt numbers the messages")
        check(ChatTasks.parse("2 | (deleted message, no task)", count: 2).isEmpty, "a deleted message is no task")
        check(ChatTasks.parseDone("1 | Send it\nDONE | T2\ndone | t1\nDONE | T9\nDONE | 2", count: 2) == [1, 0], "DONE lines name open tasks in range")
        let open = [ChatTasks.Task(id: "x", contact: "Priya", text: "Send the deck", at: 0, done: false)]
        check(ChatTasks.prompt([(contact: "Priya", text: "You: sent!")], open: open, user: "Sam").contains("T1. [Priya] Send the deck"), "prompt lists open tasks")
        check(!ChatTasks.prompt([(contact: "Priya", text: "hi")], user: "Sam").contains("DONE |"), "no open tasks, no DONE rule")

        let dir = NSTemporaryDirectory() + "cct-" + UUID().uuidString
        try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        ChatTasks.file = dir + "/chat-tasks.json"
        check(ChatTasks.add(contact: "Priya", text: "Send the deck"), "added")
        check(!ChatTasks.add(contact: "Priya", text: "send the deck"), "same contact, same task: once")
        check(ChatTasks.add(contact: "Ravi", text: "Send the deck"), "another contact's is its own")
        let id = ChatTasks.load()[0].id
        check(ChatTasks.setDone(id, done: true) && ChatTasks.load()[0].done, "ticked")
        check(!ChatTasks.setDone("gone", done: true), "unknown id")
        let d = ChatTasks.dicts()[0], m = d["meeting"] as? [String: Any]
        check(d["md"] as? String == "chat:" + id && m?["title"] as? String == "WhatsApp · Priya" && m?["id"] as? String == "", "Tasks tab shape")
        check((m?["date"] as? String)?.range(of: #"^\d{4}-\d\d-\d\d \d\d:\d\d$"#, options: .regularExpression) != nil, "date like a meeting's")
        try? FileManager.default.removeItem(atPath: dir)
        exit(fails > 0 ? 1 : 0)
    }
}
