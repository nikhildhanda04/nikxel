// A profile with no ERP of its own (another org's) reads no ERP session, instead of borrowing the
// fallback host's; an explicit host and a profile that has the ERP still read it. Mirrors erpMulti.test.ts.
//   sed 's/^@main$//' src/NikxelApp.swift > /tmp/NikxelApp_ep.swift && swiftc -parse-as-library -target arm64-apple-macos15.0 \
//     -o /tmp/cep $(ls src/*.swift | grep -v NikxelApp.swift) /tmp/NikxelApp_ep.swift checks/check_erp_profile.swift && /tmp/cep
import Foundation

@main struct CheckErpProfile {
    static func main() {
        var fails = 0
        func check(_ ok: Bool, _ what: String) { if !ok { fails += 1; print("FAIL: \(what)") } else { print("ok: \(what)") } }

        Profiles.home = NSTemporaryDirectory() + "erpprofile-\(UUID().uuidString)"
        let host = ERP.host   // the fallback, with no profile yet
        let dir = Profiles.home + "/.nikxel/erp/" + host
        try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        try? "sid-f".write(toFile: dir + "/session", atomically: true, encoding: .utf8)
        check(ERP.storedSession == "sid-f", "no profiles yet: the fallback host's session")

        let p = Profiles.create("Vizion")
        check(ERP.storedSession == nil && !ERP.isConnected, "a profile with no ERP has no session")
        check(ERP.with(host: host) { ERP.storedSession } == "sid-f", "an explicit host still reads its own")
        Profiles.setActiveERP(host)
        check(Profiles.active?.id == p.id && ERP.storedSession == "sid-f", "once the profile has the ERP, it reads it")

        print(fails == 0 ? "ALL PASS" : "\(fails) FAILED")
        exit(fails == 0 ? 0 : 1)
    }
}
