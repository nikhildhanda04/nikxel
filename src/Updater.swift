import Foundation
import AppKit

/// Self-update: fetch `origin/main`, and on request pull, rebuild and relaunch.
///
/// Nikxel is built from source in a clone, so "update" is `git pull` plus
/// `./build.sh` -- exactly what the README tells you to run by hand. The only
/// real problem is that **the app cannot do this to itself while running**:
/// build.sh replaces the very binary the process is executing, and `open` on an
/// already-running app just brings it to the front. So the work is handed to a
/// detached script that outlives the app -- it waits for Nikxel to quit, does
/// the update, and launches the new build.
///
/// That script keeps a copy of the previous binary and puts it back if the pull
/// or the build fails. A failed update must never leave somebody with no app.
///
/// A copy installed from the .dmg has no clone, so it updates from GitHub
/// Releases instead: release.sh attaches Nikxel-mac.zip to `v<version>`, and a
/// newer CFBundleShortVersionString there is swapped in by the same kind of script.
enum Updater {

    struct Status {
        let repo: URL
        /// How many commits `origin/main` is ahead of the running build.
        let behind: Int
        /// Their subject lines, newest first.
        let subjects: [String]
        /// The commit this build came from.
        let currentCommit: String
        let branch: String
        /// Uncommitted changes to tracked files, which would stop a pull.
        let dirty: Bool
        /// An installed copy's update: the newer release's Nikxel-mac.zip.
        var release: URL? = nil

        var isUpToDate: Bool { behind == 0 }
        /// A fast-forward pull only works from main with a clean tree.
        var canAutoUpdate: Bool { !dirty && branch == "main" }
    }

    enum Failure: LocalizedError {
        /// The clone is in Desktop/Documents/Downloads and macOS hasn't let
        /// this signature in: a new signing identity starts with no grants.
        case noFolderAccess(URL)
        case git(String)

        var errorDescription: String? {
            switch self {
            case .noFolderAccess(let dir):
                return """
                macOS is keeping Nikxel out of its own folder (\(dir.lastPathComponent)), so it can't see the update.

                Tap here and choose Allow, and Nikxel checks again.
                """
            case .git(let message):
                return message
            }
        }
    }

    /// Shorten a commit subject for a card line, breaking at a word boundary.
    /// A hard `prefix(n)` cut one mid-word ("lacks the signing cer"), which
    /// reads as a rendering fault rather than a deliberate truncation.
    static func shortSubject(_ subject: String, limit: Int = 64) -> String {
        let s = subject.trimmingCharacters(in: .whitespaces)
        guard s.count > limit else { return s }
        let cut = s.prefix(limit)
        // Back up to the last space so a word is never sliced. If there isn't
        // one (a single long token), cut where we are.
        if let space = cut.lastIndex(of: " ") {
            let trimmed = cut[..<space].trimmingCharacters(in: .whitespaces)
            if !trimmed.isEmpty { return trimmed + "…" }
        }
        return cut + "…"
    }

    static let logURL: URL = {
        let dir = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".nikxel", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("update.log")
    }()

    /// The clone this app was built in: the directory holding `Nikxel.app`.
    /// Checked for both `.git` and `build.sh`, because a bundle copied to
    /// /Applications has neither and must not be offered an update.
    /// Falls back to the path build.sh stamped into the bundle, for a copy or
    /// link opened from somewhere else.
    static var repoRoot: URL? {
        let fm = FileManager.default
        let stamped = Bundle.main.url(forResource: "repo_path", withExtension: nil)
            .flatMap { try? String(contentsOf: $0, encoding: .utf8) }
            .map { URL(fileURLWithPath: $0.trimmingCharacters(in: .whitespacesAndNewlines)) }
        let candidates = [Bundle.main.bundleURL.resolvingSymlinksInPath().deletingLastPathComponent(), stamped]
        return candidates.compactMap { $0 }.first {
            fm.fileExists(atPath: $0.appendingPathComponent(".git").path)
                && fm.isExecutableFile(atPath: $0.appendingPathComponent("build.sh").path)
        }
    }

    // MARK: - Checking

    /// Fetches and compares, off the main thread. Completion is on main.
    static func check(_ completion: @escaping (Result<Status, Failure>) -> Void) {
        DispatchQueue.global(qos: .userInitiated).async {
            let result = checkSync()
            DispatchQueue.main.async { completion(result) }
        }
    }

    static func checkSync() -> Result<Status, Failure> {
        guard let repo = repoRoot else {
            let dir = Bundle.main.bundleURL.resolvingSymlinksInPath().deletingLastPathComponent()
            let blocked = (try? FileManager.default.contentsOfDirectory(atPath: dir.path)) == nil
            return blocked ? .failure(.noFolderAccess(dir)) : checkRelease()
        }

        let fetch = git(repo, ["fetch", "origin", "main"])
        guard fetch.ok else {
            // The clone's path can be stat'ed (so repoRoot found it) while
            // macOS still blocks reading inside it; git then fails with
            // "Unable to read current working directory: Operation not permitted".
            if fetch.output.contains("Operation not permitted") { return .failure(.noFolderAccess(repo)) }
            return .failure(.git("Couldn't reach GitHub.\n\n\(fetch.output)"))
        }

        // Compare the build, not HEAD: a failed update restores the old app
        // but leaves HEAD pulled, which read as "up to date" forever.
        // Builds from before the stamp fall back to HEAD.
        let built = Bundle.main.url(forResource: "commit", withExtension: nil)
            .flatMap { try? String(contentsOf: $0, encoding: .utf8) }?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let base = built.flatMap { git(repo, ["cat-file", "-e", $0 + "^{commit}"]).ok ? $0 : nil } ?? "HEAD"
        let count = git(repo, ["rev-list", "--count", "\(base)..origin/main"])
        guard count.ok, let behind = Int(count.output) else {
            return .failure(.git("Couldn't compare against origin/main.\n\n\(count.output)"))
        }

        let subjects = behind == 0 ? [] :
            git(repo, ["log", "--pretty=format:%s", "\(base)..origin/main"])
                .output
                .components(separatedBy: .newlines)
                .filter { !$0.isEmpty }

        return .success(Status(
            repo: repo,
            behind: behind,
            subjects: subjects,
            currentCommit: git(repo, ["rev-parse", "--short", base]).output,
            branch: git(repo, ["rev-parse", "--abbrev-ref", "HEAD"]).output,
            // --porcelain lists untracked files too; -uno drops them, since the
            // built binary and anything else ignored can't block a pull.
            dirty: !git(repo, ["status", "--porcelain", "-uno"]).output.isEmpty))
    }

    // MARK: - Releases

    static let latestRelease = URL(string: "https://api.github.com/repos/nikhildhanda04/nikxel/releases/latest")!
    static let releaseAsset = "Nikxel-mac.zip"

    /// "1.10" is newer than "1.9", and "1.1" is the same as "1.1.0".
    static func isNewer(_ a: String, than b: String) -> Bool {
        let x = a.split(separator: ".").map { Int($0) ?? 0 }, y = b.split(separator: ".").map { Int($0) ?? 0 }
        for i in 0..<max(x.count, y.count) {
            let p = i < x.count ? x[i] : 0, q = i < y.count ? y[i] : 0
            if p != q { return p > q }
        }
        return false
    }

    private static func checkRelease() -> Result<Status, Failure> {
        let current = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0"
        var req = URLRequest(url: latestRelease, timeoutInterval: 30)
        req.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        guard let data = fetch(req),
              let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let tag = json["tag_name"] as? String else {
            return .failure(.git("Couldn't reach GitHub to check for a new version."))
        }
        let latest = tag.hasPrefix("v") ? String(tag.dropFirst()) : tag
        // A release without the Mac zip (Windows-only) isn't an update here.
        let zip = (json["assets"] as? [[String: Any]])?
            .first { $0["name"] as? String == releaseAsset }
            .flatMap { $0["browser_download_url"] as? String }
            .flatMap(URL.init(string:))
        let newer = zip != nil && isNewer(latest, than: current)
        return .success(Status(repo: Bundle.main.bundleURL, behind: newer ? 1 : 0,
                               subjects: newer ? ["Nikxel \(latest)"] : [], currentCommit: current,
                               branch: "main", dirty: false, release: newer ? zip : nil))
    }

    /// Off the main thread: a 200's body, or nil.
    private static func fetch(_ req: URLRequest) -> Data? {
        var out: Data?
        let done = DispatchSemaphore(value: 0)
        URLSession.shared.dataTask(with: req) { data, response, _ in
            if (response as? HTTPURLResponse)?.statusCode == 200 { out = data }
            done.signal()
        }.resume()
        done.wait()
        return out
    }

    @discardableResult
    private static func git(_ repo: URL, _ args: [String]) -> (ok: Bool, output: String) {
        run("/usr/bin/git", ["-C", repo.path] + args)
    }

    @discardableResult
    private static func run(_ tool: String, _ args: [String]) -> (ok: Bool, output: String) {
        let task = Process()
        task.launchPath = tool
        task.arguments = args
        let pipe = Pipe()
        task.standardOutput = pipe
        task.standardError = pipe
        // A clone made over SSH, or a credential helper wanting input, would
        // otherwise hang the fetch forever behind a prompt nobody can see.
        var env = ProcessInfo.processInfo.environment
        env["GIT_TERMINAL_PROMPT"] = "0"
        env["GIT_ASKPASS"] = "/usr/bin/true"
        task.environment = env
        do { try task.run() } catch { return (false, "\(error)") }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        task.waitUntilExit()
        let out = String(data: data, encoding: .utf8)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return (task.terminationStatus == 0, out)
    }

    /// The last update run's failure, once, so Nikxel can say it when it's back: a failed run
    /// restores the old build and reopens it, which otherwise just looks like the update
    /// didn't happen. Marks the log so it isn't told twice. Nil when it worked.
    /// Mirrors lastFailure in windows/src/main/system/updater.ts.
    static func lastFailure(log: URL = logURL) -> String? {
        guard let text = try? String(contentsOf: log, encoding: .utf8),
              let start = text.range(of: "update started", options: .backwards) else { return nil }
        let run = text[start.lowerBound...]
        if run.contains("=== update complete") || run.contains("=== failure shown") { return nil }
        if let h = try? FileHandle(forWritingTo: log) { h.seekToEndOfFile(); h.write(Data("=== failure shown\n".utf8)); try? h.close() }
        let lines = run.split(whereSeparator: \.isNewline).map(String.init)
        let said = lines.filter { $0.hasPrefix("--- ") && !$0.hasPrefix("--- before") && !$0.hasPrefix("--- after") && !$0.hasPrefix("--- restored") }
            .first { $0.range(of: #"fail|couldn't|didn't"#, options: [.regularExpression, .caseInsensitive]) != nil && !$0.contains("restoring") }
            ?? "--- The update stopped part way."
        // git's or the compiler's own words, when there are some.
        let why = lines.first { $0.hasPrefix("fatal:") || $0.hasPrefix("error:") || $0.contains(": error:") }
        return String(said.dropFirst(4)) + (why.map { "\n" + String($0.prefix(160)) } ?? "")
    }

    // MARK: - Updating

    /// Hands the update to a detached script and quits. Returns false if the
    /// script couldn't be started, in which case nothing has happened yet.
    @discardableResult
    static func updateAndRestart(repo: URL) -> Bool {
        let script = """
        #!/bin/zsh
        # Written by Nikxel's "Check for Updates". Runs after Nikxel quits,
        # because build.sh replaces the binary the app is executing.
        exec >> "\(logURL.path)" 2>&1
        echo ""
        echo "=== update started $(date)"
        cd "\(repo.path)" || { echo "repo gone: \(repo.path)"; exit 1; }

        # Back up the whole signed bundle, not just the binary. Restoring only
        # the executable left it unsigned, and re-signing it ad-hoc downgraded
        # a bundle that had been signed with the stable "Nikxel" certificate --
        # measured: Authority=Nikxel before a failed update, Signature=adhoc
        # after. macOS reads that as a different app, so a failed update cost
        # the user every permission they had granted. `ditto` is the macOS tool
        # for copying bundles and keeps the signature intact, so nothing has to
        # be re-signed at all.
        BACKUP="$(mktemp -d -t nikxel-prev)"
        ditto Nikxel.app "$BACKUP/Nikxel.app"

        restore() {
            echo "--- update failed; restoring the previous build"
            if [ -d "$BACKUP/Nikxel.app" ]; then
                rm -rf Nikxel.app
                ditto "$BACKUP/Nikxel.app" Nikxel.app
                echo "--- restored: $(codesign -dvv Nikxel.app 2>&1 | grep -E 'Authority=|Signature=' | head -1)"
            fi
            rm -rf "$BACKUP"
            open Nikxel.app
            exit 1
        }

        # Wait for the old process to go away (up to 30s) so the running binary
        # isn't swapped underneath it.
        for i in {1..60}; do
            pgrep -f "Nikxel.app/Contents/MacOS/Nikxel" > /dev/null || break
            sleep 0.5
        done

        echo "--- before: $(git log --oneline -1)"
        git pull --ff-only || { echo "--- couldn't download the new version (git pull failed)"; restore; }
        echo "--- after:  $(git log --oneline -1)"
        ./build.sh || { echo "--- the new version didn't build"; restore; }

        rm -rf "$BACKUP"
        echo "=== update complete"
        open Nikxel.app
        """
        return launch(script)
    }

    /// Downloads and checks the release, then hands the swap to a detached
    /// script. Completion is on main: nil means quit now, else what went wrong.
    static func installRelease(_ zip: URL, completion: @escaping (String?) -> Void) {
        DispatchQueue.global(qos: .userInitiated).async {
            let error = stageRelease(zip)
            DispatchQueue.main.async { completion(error) }
        }
    }

    private static func stageRelease(_ zip: URL) -> String? {
        let app = Bundle.main.bundleURL.resolvingSymlinksInPath()
        let folder = app.deletingLastPathComponent()
        // Opened straight from Downloads or the .dmg, macOS runs a read-only copy (App Translocation).
        if app.path.contains("/AppTranslocation/") || app.path.hasPrefix("/Volumes/") {
            return "Nikxel is running from Downloads or the disk image, where it can't update itself. Drag Nikxel into Applications, open it from there, then update."
        }
        guard FileManager.default.isWritableFile(atPath: folder.path) else {
            return "Nikxel can't replace itself in \(folder.path). Download the new version from GitHub instead."
        }
        let dir = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("nikxel-release-\(UUID().uuidString)")
        let archive = dir.appendingPathComponent(releaseAsset)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        guard let data = fetch(URLRequest(url: zip, timeoutInterval: 300)),
              (try? data.write(to: archive)) != nil else { return "Couldn't download the update." }
        guard run("/usr/bin/ditto", ["-x", "-k", archive.path, dir.path]).ok else { return "Couldn't unpack the update." }
        let new = dir.appendingPathComponent("Nikxel.app")

        // Only a bundle signed by the same certificate as this one goes in: that's
        // what stops a tampered download, and what keeps macOS's permissions.
        let requirement = run("/usr/bin/codesign", ["-d", "-r-", app.path]).output
            .components(separatedBy: .newlines)
            .first { $0.hasPrefix("designated => ") }
            .map { String($0.dropFirst("designated => ".count)) }
        guard let requirement,
              run("/usr/bin/codesign", ["--verify", "--deep", "--strict", "-R", "=" + requirement, new.path]).ok else {
            return "The update isn't signed like this copy of Nikxel, so it wasn't installed."
        }

        let script = """
        #!/bin/zsh
        # Written by Nikxel's "Check for Updates": swaps in a downloaded release
        # once Nikxel has quit, and puts the old one back if the copy fails.
        exec >> "\(logURL.path)" 2>&1
        echo ""
        echo "=== release update started $(date)"
        osascript -e 'display notification "Nikxel is updating and will reopen in a moment." with title "Nikxel"' 2>/dev/null
        for i in {1..60}; do
            kill -0 \(ProcessInfo.processInfo.processIdentifier) 2>/dev/null || break
            sleep 0.5
        done
        mv "\(app.path)" "\(dir.path)/previous.app" || { echo "--- couldn't move the old app"; open "\(app.path)"; exit 1; }
        if ditto "\(new.path)" "\(app.path)"; then
            echo "=== update complete"
        else
            echo "--- copy failed; restoring the previous version"
            rm -rf "\(app.path)"
            mv "\(dir.path)/previous.app" "\(app.path)"
        fi
        open "\(app.path)"
        osascript -e 'display notification "Nikxel is updated and running again." with title "Nikxel"' 2>/dev/null
        rm -rf "\(dir.path)"
        """
        return launch(script) ? nil : "Nikxel couldn't write its update script."
    }

    /// Runs `script` detached, so it outlives this process quitting.
    private static func launch(_ script: String) -> Bool {
        let url = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("nikxel-update-\(UUID().uuidString).sh")
        guard (try? script.write(to: url, atomically: true, encoding: .utf8)) != nil else {
            return false
        }

        let task = Process()
        task.launchPath = "/bin/zsh"
        task.arguments = [url.path]
        // The script redirects itself into update.log; detach ours so nothing
        // is tied to this process's file handles.
        task.standardOutput = FileHandle(forWritingAtPath: "/dev/null")
        task.standardError = FileHandle(forWritingAtPath: "/dev/null")
        do { try task.run() } catch { return false }
        return true
    }
}
