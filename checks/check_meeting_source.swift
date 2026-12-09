import Foundation

// Run: sed 's/^@main$//' src/NikxelApp.swift > /tmp/NikxelApp_ms.swift && swiftc -parse-as-library -target arm64-apple-macos15.0 \
//   -o /tmp/cms $(ls src/*.swift | grep -v NikxelApp.swift) /tmp/NikxelApp_ms.swift checks/check_meeting_source.swift && /tmp/cms
@main struct CheckMeetingSource {
    static func main() {
        var fails = 0
        func check(_ ok: Bool, _ what: String) { if !ok { fails += 1; print("FAIL:", what) } }

        check(MeetingSource.label(detected: "a WhatsApp call") == "WhatsApp call", "WhatsApp label")
        check(MeetingSource.label(detected: "Google Meet") == "Google Meet", "Meet label")
        check(MeetingSource.label(detected: "a call in your browser") == "Browser call", "browser label")
        check(MeetingSource.label(detected: nil) == "Recorded", "manual label")
        check(MeetingSource.isVoiceNote(detected: "a WhatsApp call", callWords: 0), "voice note")
        check(!MeetingSource.isVoiceNote(detected: "a WhatsApp call", callWords: 40), "real WhatsApp call")
        check(!MeetingSource.isVoiceNote(detected: "Google Meet", callWords: 0), "silent Meet isn't a voice note")

        check(MeetingSource.guess(transcript: "[Google Meet] Joined: a, b\n\n[00:00] Me: hi") == "Google Meet", "guess Meet")
        check(MeetingSource.guess(transcript: "[00:00] Me: hi\n[00:05] Others: hello") == "Call", "guess call")
        check(MeetingSource.guess(transcript: "[00:00] Me: bhai send it\n[01:10] Me: done") == "Voice note", "guess voice note")
        check(MeetingSource.guess(transcript: "[00:00] Me: start\n[12:40] Me: end") == "In person", "guess in person")
        check(MeetingSource.guess(transcript: "[1:02:03] Me: long\n[00:00] Me: x") != "", "hour stamps parse")
        check(MeetingSource.guess(transcript: "") == "", "no transcript, no tag")

        // Tags persist by timestamp, so a renamed summary keeps its tag; older ones are guessed once.
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("ms-check-\(UUID().uuidString)")
        try! FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        MeetingSource.file = dir.appendingPathComponent("sources.json")
        try! "[00:00] Me: hi\n[00:09] Ali: yes".write(to: dir.appendingPathComponent("2026-12-01-101010.transcript.txt"), atomically: true, encoding: .utf8)
        check(MeetingSource.tags(for: [("2026-12-01-101010", dir)])["2026-12-01-101010"] == "Call", "backfill")
        check(MeetingSource.tags(for: [("Acme Kickoff 2026-12-01-101010", dir)])["Acme Kickoff 2026-12-01-101010"] == "Call", "renamed keeps tag")
        MeetingSource.set("Zoom call", stamp: "2026-12-02-090000")
        check(MeetingSource.load()["2026-12-02-090000"] == "Zoom call", "saved tag")

        check(NoteName.clean("Acme | Kickoff: Q3/Q4?") == "Acme ｜ Kickoff꞉ Q3∕Q4？", "look-alikes keep the characters")
        check(NoteName.clean("No `ticks` #here") == "No ticks here", "backticks and # still go")

        print(fails == 0 ? "ALL PASS" : "\(fails) FAILED")
        exit(fails == 0 ? 0 : 1)
    }
}
