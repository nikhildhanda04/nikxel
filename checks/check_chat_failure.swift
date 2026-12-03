// What the chat says when the AI tool fails. Compile against all of src/ with NikxelApp's @main removed:
//   sed 's/^@main$//' src/NikxelApp.swift > /tmp/NikxelApp_cf.swift && swiftc -parse-as-library -target arm64-apple-macos15.0 \
//     -o /tmp/ccf $(ls src/*.swift | grep -v NikxelApp.swift) /tmp/NikxelApp_cf.swift checks/check_chat_failure.swift && /tmp/ccf
import Foundation

@main struct CheckChatFailure {
    static func main() {
        var fails = 0
        func check(_ ok: Bool, _ what: String) { if !ok { fails += 1; print("FAIL: \(what)") } else { print("ok: \(what)") } }
        check(ChatContext.failureText("ERROR codex_models_manager::manager: failed to refresh available models: Connection failed: error sending request").contains("internet is down"), "codex offline")
        check(ChatContext.failureText("getaddrinfo ENOTFOUND api.anthropic.com").contains("internet is down"), "dns failure")
        check(ChatContext.failureText("claude did not finish within 60 s and was killed.").contains("too long"), "timeout")
        let other = ChatContext.failureText("exit 1: weird")
        check(other.contains("Settings → Logs") && !other.contains("weird"), "anything else: plain words, no stderr")
        // WhatsApp from the day logs when the live read is empty: why first, then each chat's latest preview, newest first.
        let wa = ChatContext.waLogBlock([["name": "Asha", "t": 100.0, "preview": "old"], ["name": "Ravi", "t": 200.0, "preview": "can we meet at 4?"],
                                         ["name": "Asha", "t": 300.0, "preview": "send the deck"], ["preview": "no name"]], why: "WHY.")
        check(wa.hasPrefix("### whatsapp") && wa.contains("WHY.") && wa.contains("send the deck") && !wa.contains("old"), "wa log: why + latest per chat")
        check((wa.range(of: "Asha")?.lowerBound ?? wa.endIndex) < (wa.range(of: "Ravi")?.lowerBound ?? wa.startIndex), "wa log: newest first")
        check(ChatContext.waLogBlock([], why: "WHY.").contains("Nothing from WhatsApp was logged"), "wa log: nothing logged says so")
        check(ChatContext.waUnreadable(connected: false, running: false, loggedIn: false).contains("isn't connected"), "wa why: never connected")
        check(ChatContext.waUnreadable(connected: true, running: false, loggedIn: false).contains("window isn't running"), "wa why: window down")
        check(ChatContext.waUnreadable(connected: true, running: true, loggedIn: false).contains("signed this computer out"), "wa why: logged out")
        check(ChatContext.waUnreadable(connected: true, running: true, loggedIn: true).contains("Settings → Logs"), "wa why: open but unreadable")
        exit(fails > 0 ? 1 : 0)
    }
}
