import Foundation

/// Role-shaped summary templates (the Mac's SummaryTemplates.swift): plain text files
/// in Documents/nikxel/templates, so they show in the Files app and can be edited
/// there too. A template is a list of instructions injected as
/// {{custom_instructions}}; it never carries the speaker rules, so it keeps working
/// when those improve. `#` lines are comments.
enum SummaryTemplates {
    struct Template {
        let slug: String
        let name: String
        let body: String
    }

    static var dir: URL { Paths.ensure(Paths.root.appendingPathComponent("templates", isDirectory: true)) }
    static func url(for slug: String) -> URL { dir.appendingPathComponent("\(slug).txt") }

    static func raw(_ slug: String) -> String { (try? String(contentsOf: url(for: slug), encoding: .utf8)) ?? "" }

    /// The instructions in `slug` with `#` lines stripped; empty for "default".
    static func instructions(in slug: String) -> String {
        raw(slug).components(separatedBy: .newlines)
            .filter { !$0.trimmingCharacters(in: .whitespaces).hasPrefix("#") }
            .joined(separator: "\n")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Shipped ones first in their order, then the user's own, alphabetically.
    static func available() -> [(slug: String, name: String)] {
        seedIfMissing()
        let found = ((try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? [])
            .filter { $0.hasSuffix(".txt") }.map { String($0.dropLast(4)) }
        var out = shipped.filter { found.contains($0.slug) }.map { (slug: $0.slug, name: $0.name) }
        for slug in found.filter({ s in !shipped.contains { $0.slug == s } }).sorted() {
            out.append((slug: slug, name: displayName(for: slug)))
        }
        return out
    }

    static func displayName(for slug: String) -> String {
        if let s = shipped.first(where: { $0.slug == slug }) { return s.name }
        return slug.split(separator: "-").map { w -> String in
            w.count <= 2 ? w.uppercased() : w.prefix(1).uppercased() + w.dropFirst()
        }.joined(separator: " ")
    }

    static func isShipped(_ slug: String) -> Bool { shipped.contains { $0.slug == slug } }
    static func exists(_ slug: String) -> Bool { FileManager.default.fileExists(atPath: url(for: slug).path) }

    /// Writes any shipped template that isn't there. Never overwrites an edited one.
    static func seedIfMissing() {
        for t in shipped where !exists(t.slug) {
            try? t.body.write(to: url(for: t.slug), atomically: true, encoding: .utf8)
        }
    }

    static func save(_ slug: String, body: String) {
        try? body.write(to: url(for: slug), atomically: true, encoding: .utf8)
    }

    /// A new template from a display name; its slug, or nil when the name is unusable or taken.
    @discardableResult
    static func create(named name: String, copying from: String? = nil) -> String? {
        let slug = slugify(name)
        guard !slug.isEmpty, !exists(slug) else { return nil }
        var body = """
        # \(name)
        # How you want your summaries written, as plain instructions, one per line,
        # the way you'd tell a person. Lines starting with # are ignored.
        #
        # These override the built-in structure: drop a section you don't use, add
        # one you do, change the order, or set the length and tone.
        #
        # Keep "## Action Items" and "## Follow-Up Meetings" spelled exactly like
        # that if you keep them: they're read by name for Tasks and Google.

        """
        if let from {
            let copied = instructions(in: from)
            if !copied.isEmpty { body += "# Copied from \(displayName(for: from)):\n\n" + copied + "\n" }
        }
        save(slug, body: body)
        return slug
    }

    @MainActor static func delete(_ slug: String) {
        try? FileManager.default.removeItem(at: url(for: slug))
        if Settings.shared.summaryTemplate == slug { Settings.shared.summaryTemplate = "default" }
    }

    @discardableResult
    static func reset(_ slug: String) -> Bool {
        guard let t = shipped.first(where: { $0.slug == slug }) else { return false }
        save(slug, body: t.body)
        return true
    }

    static func slugify(_ name: String) -> String {
        var out = ""
        for ch in name.lowercased().trimmingCharacters(in: .whitespacesAndNewlines) {
            if ch.isLetter || ch.isNumber { out.append(ch) }
            else if ch == " " || ch == "-" || ch == "_" { if !out.hasSuffix("-") { out.append("-") } }
        }
        while out.hasPrefix("-") { out.removeFirst() }
        while out.hasSuffix("-") { out.removeLast() }
        return String(out.prefix(40))
    }

    static let shipped: [Template] = [
        Template(slug: "default", name: "Default (balanced)", body: defaultBody),
        Template(slug: "developer", name: "Developer", body: developerBody),
        Template(slug: "project-manager", name: "Project Manager", body: projectManagerBody),
        Template(slug: "hr", name: "HR", body: hrBody),
        Template(slug: "co-founder", name: "Co-founder", body: coFounderBody),
    ]

    private static let defaultBody = """
    # Default -- the built-in structure, unchanged.
    #
    # Every line below is a comment, so this template adds nothing to the prompt
    # and you get the standard summary: Summary, Speakers, Per-Speaker
    # Highlights, Decisions, Blockers & Risks, Open Questions, Action Items,
    # Follow-Up Meetings, Agent Prompts.
    #
    # To tweak it, delete the # from a line below or write your own. To start
    # from a role instead, pick one from Settings › Summary template.
    #
    #   Keep the summary to three sentences.
    #   Drop the Agent Prompts section, I don't use a coding agent.
    #   Write owners as first names only.
    """

    private static let developerBody = """
    # Developer -- for standups, design discussions, debugging sessions and
    # handoffs. Keeps the agent prompts and the exact technical wording.

    Keep the Agent Prompts section — it is the main reason this call was recorded.

    In Decisions, record the option that was chosen AND the options that were
    rejected, each with the reason given. "Chose Postgres over DynamoDB because
    the access pattern is relational" is the useful form; "chose Postgres" is not.

    Preserve technical wording exactly as it was spoken: endpoint paths, table
    and column names, flag names, env vars, version numbers, error messages and
    error codes. Do not tidy them into prose or guess at a spelling you did not
    hear clearly — write what you heard and flag it as uncertain.

    Add a "## Technical Context" section for the constraints and facts that
    aren't tasks: current numbers (latency, error rates, row counts, cost),
    version and compatibility limits, known broken behaviour, and anything
    stated about how the existing system works. This is the section that saves
    re-asking a week later.

    In Blockers & Risks, say what the dependency actually is, who owns it, and
    what specifically would unblock it.

    In Action Items, separate work that can start now from work that is waiting
    on a decision. Mark the second kind as blocked and name the decision it is
    waiting on.

    If the call reviewed code or a PR, add a "## Review Notes" section listing
    what was asked for, agreed, and explicitly waved through.
    """

    private static let projectManagerBody = """
    # Project Manager -- for status calls, planning and cross-team syncs.
    # Optimised for owners, dates, dependencies and what moved.

    Open with a "## Status at a Glance" section: three to five bullets covering
    what is on track, what slipped, and what needs attention this week.

    Every action item must carry an owner and a date. Where the meeting did not
    give one, write "Owner: Unassigned" or "Due: Not specified" and also list it
    under a "## Gaps" section at the end — an item nobody owns is the thing most
    likely to be missed, and it should be visible rather than blank.

    Add a "## Scope & Timeline Changes" section for anything that moved a date,
    added scope, or cut scope. Write each as before → after, with who agreed to
    it. If nothing moved, write "- None."

    Add a "## Dependencies" section: who is waiting on whom, across people and
    teams, and what each one is waiting for.

    Order Blockers & Risks by how many people or workstreams each one is
    holding up, worst first.

    Keep Per-Speaker Highlights brief — one or two lines per person covering
    what they own and what they reported.

    Keep the Agent Prompts section; it is what gets forwarded to the engineers.
    """

    private static let hrBody = """
    # HR -- for 1:1s, interviews, performance and policy conversations.
    # Careful with commitments and wording; no engineering sections.

    Drop the Agent Prompts section entirely.

    Rename "Per-Speaker Highlights" to "## Per-Person Notes".

    Add a "## Commitments Made" section near the top: anything promised to a
    person — compensation, title, leave, timelines, headcount, training,
    support, a review date. Quote the promise in the words it was made in, and
    name who made it. These are the lines that get revisited months later, so
    accuracy matters more here than anywhere else in the document.

    Add a "## Concerns Raised" section for what people said was bothering them,
    in their own words. Record what was actually said and how strongly it was
    put. Do not diagnose anyone, do not speculate about how they were feeling
    beyond what they stated, and do not infer anything about health, family,
    beliefs or any other personal characteristic that was not explicitly and
    voluntarily raised as relevant by the person themselves.

    Where something is contested, disputed, or likely to be revisited, quote the
    exact wording rather than paraphrasing it, and attribute it clearly.

    In Action Items, separate administrative follow-ups (paperwork, scheduling,
    approvals) from conversations that need to be had with a person, and give
    the second kind a named owner and a date.

    Keep the tone factual and neutral throughout. This note may end up being
    read by the person it is about.
    """

    private static let coFounderBody = """
    # Co-founder -- for investor calls, partner meetings, hiring debriefs and
    # leadership syncs. Short, decision-first, money-aware.

    Lead the Summary with the decision or the number that mattered, not with the
    chronology of the call. Three or four sentences, no more.

    Put a "## Needs a Decision From Me" section immediately after the Summary,
    before everything else. One bullet per thing waiting on you, each with the
    options as they were presented, what is at stake, and any deadline that was
    mentioned. If nothing is waiting on you, write "- None." and move on.

    Add a "## Money" section for every figure that came up — revenue, burn,
    runway, pricing, cost, salary, valuation, raise size. Record each with its
    units and the period it refers to, exactly as it was said. Never round, never
    convert, and never carry a number into this section that was not stated.

    In Decisions, record the reasoning and what was traded away to get there,
    not just the outcome.

    Add a "## Commitments to Outsiders" section for anything promised to a
    customer, investor, candidate, partner or vendor, with who promised it and
    by when.

    Drop Per-Speaker Highlights unless there was real disagreement on the call —
    if there was, keep it and make the disagreement explicit.

    Drop the Agent Prompts section.

    Keep the whole document tight. If it does not change a decision, a number or
    an owner, leave it out.
    """
}
