// The chat kept per day: an automation's tasks split out of its reply, the day's memory, Yes / No on a task.
//   swiftc src/ChatLog.swift checks/check_chat_log.swift -o /tmp/ccl && /tmp/ccl
import Foundation

@main struct CheckChatLog {
    static func main() {
        var fails = 0
        func check(_ ok: Bool, _ what: String) { if !ok { fails += 1; print("FAIL: \(what)") } else { print("ok: \(what)") } }

        let s = ChatLog.splitTasks("3 mails need you:\n- Ravi: the invoice\nTASK: Reply to Ravi about the invoice\n- TASK: Send Asha the deck\nTASK:   \n")
        check(s.text == "3 mails need you:\n- Ravi: the invoice", "split: the message keeps everything but the TASK lines")
        check(s.tasks == ["Reply to Ravi about the invoice", "Send Asha the deck"], "split: tasks, bullets and blanks handled")
        check(ChatLog.splitTasks((1...8).map { "TASK: t\($0)" }.joined(separator: "\n")).tasks.count == 5, "split: at most 5")

        let h = ChatLog.history([["who": "bot", "text": "You have 2 open tasks", "from": "Open tasks"],
                                 ["who": "me", "text": "which is oldest?"], ["who": "bot", "text": "The invoice"],
                                 ["who": "me", "text": "hm"], ["who": "bot", "text": "⚠︎ failed", "error": true]])
        check(h.count == 2 && h[0].q.contains("Open tasks") && h[1].q == "which is oldest?" && h[1].a == "The invoice", "history: automation posts and turns, errors left out")

        let msgs: [[String: Any]] = [["who": "bot", "text": "a", "from": "Mail", "t": 100.0], ["who": "me", "text": "q", "t": 200.0],
                                     ["who": "bot", "text": "r", "t": 210.0], ["who": "bot", "text": "b", "from": "Tasks", "t": 300.0]]
        check(ChatLog.unread(msgs, seen: 150) == 1 && ChatLog.unread(msgs, seen: 0) == 2, "unread: only what Nikxel posted itself, since last seen")

        ChatLog.dir = FileManager.default.temporaryDirectory.appendingPathComponent("cl-\(UUID().uuidString)")
        let day = ChatLog.day()
        ChatLog.append(who: "bot", text: "Mail briefing", from: "Morning mail", tasks: ["Reply to Ravi"])
        ChatLog.append(who: "me", text: "thanks")
        check(ChatLog.load(day).count == 2 && ChatLog.days() == [day], "append: today's file, listed")
        let added = ChatLog.answer(day: day, message: 0, task: 0, add: true)
        check(added?.text == "Reply to Ravi" && added?.from == "Morning mail", "answer: Yes gives the task and where it came from")
        check(ChatLog.answer(day: day, message: 0, task: 0, add: true) == nil, "answer: only once")
        check((ChatLog.load(day)[0]["tasks"] as? [[String: Any]])?.first?["state"] as? String == "added", "answer: saved")
        check(ChatLog.seen == 0, "seen: never before")
        ChatLog.markSeen()
        check(ChatLog.seen > 0, "seen: marked")
        try? FileManager.default.removeItem(at: ChatLog.dir)

        print(fails == 0 ? "ALL OK" : "\(fails) FAILED"); exit(fails == 0 ? 0 : 1)
    }
}
