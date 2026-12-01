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
        check(other.contains("Advanced → Logs") && !other.contains("weird"), "anything else: plain words, no stderr")
        exit(fails > 0 ? 1 : 0)
    }
}
