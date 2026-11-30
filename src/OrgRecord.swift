import Foundation

/// <day>.sent.json and <meeting>.shared.json hold one record per org: {"<orgId>": {...}}, so a meeting
/// or day sent to two companies remembers both. A file from before profiles is one bare record; it is
/// read as belonging to `legacyOrg` (the migrated profile's org) and rewritten keyed on the next save.
/// "_" stands in when no org id could be resolved (offline). Mirrors orgRecord.ts.
enum OrgRecord {
    static let unknown = "_"

    static func parse(_ data: Data?, legacyOrg: String) -> [String: [String: Any]] {
        guard let d = data, let o = (try? JSONSerialization.jsonObject(with: d)) as? [String: Any], !o.isEmpty else { return [:] }
        if o.values.allSatisfy({ $0 is [String: Any] }) { return o as! [String: [String: Any]] }
        return [legacyOrg: o]
    }

    /// `all` with `org`'s record replaced; every other org's stays.
    static func setting(_ all: [String: [String: Any]], org: String, to record: [String: Any]) -> [String: [String: Any]] {
        var out = all; out[org] = record; return out
    }

    static func read(_ url: URL, org: String, legacyOrg: String) -> [String: Any]? {
        parse(try? Data(contentsOf: url), legacyOrg: legacyOrg)[org]
    }

    static func write(_ url: URL, org: String, legacyOrg: String, record: [String: Any]) {
        let all = setting(parse(try? Data(contentsOf: url), legacyOrg: legacyOrg), org: org, to: record)
        if let d = try? JSONSerialization.data(withJSONObject: all) { try? d.write(to: url, options: .atomic) }
    }
}
