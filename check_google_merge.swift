// Runnable check for the multi-account calendar merge and Gmail account tagging.
//   swiftc -parse-as-library -target arm64-apple-macos15.0 -o /tmp/cgm src/Profiles.swift src/GoogleAuth.swift src/GoogleCalendarWatcher.swift src/Gmail.swift src/MailIntent.swift check_google_merge.swift && /tmp/cgm
import Foundation

// The sources also reference these; stand-ins keep the check compiling with few source files.
enum Diag { static func log(_ tag: String, _ msg: String) {} }
enum CloudSync { static let backendBase = "" }
enum NikxelView { static func tell(icon: String, title: String, lines: [String], lifetime: Double) {} }
func cblog(_ s: String) {}
class StateMachine { func triggerAlert() {} }

@main struct Check {
    static var fails = 0
    static func check(_ ok: Bool, _ what: String) { if !ok { fails += 1; print("FAIL: \(what)") } else { print("ok: \(what)") } }
    static func ev(_ uid: String?, _ id: String, start: String = "t0") -> [String: Any] {
        var e: [String: Any] = ["id": id, "start": ["dateTime": start]]; if let uid { e["iCalUID"] = uid }; return e
    }
    static func main() {
        let m = GoogleCalendarWatcher.merge(["b@y.com": [ev("1", "b1"), ev("2", "b2")], "a@x.com": [ev("1", "a1")]])
        check(m.count == 2, "same iCalUID across accounts merges to one")
        check(m.first { $0.event["iCalUID"] as? String == "1" }?.account == "a@x.com", "first account (sorted) wins")
        check(m.first { $0.event["iCalUID"] as? String == "2" }?.account == "b@y.com", "unique event keeps its account")
        let n = GoogleCalendarWatcher.merge(["a@x.com": [ev(nil, "x"), ev(nil, "y")]])
        check(n.count == 2, "events without iCalUID are both kept")

        let rec = GoogleCalendarWatcher.merge(["a@x.com": [ev("s", "d1", start: "mon"), ev("s", "d2", start: "tue")]])
        check(rec.count == 2, "recurring instances (same uid, different start) are both kept")
        let dup = GoogleCalendarWatcher.merge(["b@y.com": [ev("s", "b", start: "mon")], "a@x.com": [ev("s", "a", start: "mon")]])
        check(dup.count == 1 && dup[0].account == "a@x.com", "same uid and start across accounts collapse to the first account")

        let raw: [String: Any] = ["threadId": "t", "snippet": "hi", "payload": ["headers": [["name": "Subject", "value": "S"]]]]
        let msg = Gmail.parse(raw, id: "i1", account: "a@x.com", full: false)
        check(msg.account == "a@x.com" && msg.subject == "S" && msg.id == "i1", "Gmail parser tags the message with its account")
        check(MailIntent.tag(msg, true) == "[a@x.com] " && MailIntent.tag(msg, false) == "", "line prefix only with several accounts")
        check(MailIntent.searchBlock(query: "q", [msg], tagAccounts: true).contains("[a@x.com] [i1]"), "search block carries the prefix")
        // A chat draft: a reply from the account that got it; a new one only from the active profile's own account.
        check(MailIntent.draftAccount(replyFrom: "b@y.com", active: "a@x.com") == "b@y.com", "reply goes from the account that got the mail")
        check(MailIntent.draftAccount(replyFrom: nil, active: "a@x.com") == "a@x.com", "new draft from the active profile's account")
        check(MailIntent.draftAccount(replyFrom: nil, active: nil) == nil && MailIntent.draftAccount(replyFrom: nil, active: "_pending") == nil, "no account of its own: no draft (no other company's fallback)")
        check(MailIntent.draftLink(account: "a@x.com", messageId: "m1")?.absoluteString == "https://mail.google.com/mail/u/a@x.com/#drafts?compose=m1", "draft link opens that account, not /u/0")
        print(fails == 0 ? "all ok" : "\(fails) failed")
        exit(fails == 0 ? 0 : 1)
    }
}
