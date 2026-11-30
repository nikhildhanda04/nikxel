# Chat Self-Knowledge Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Nikxel's chat answers any question about Nikxel itself and about the user's saved files by looking them up in a self-description generated from the app, instead of a hand-written guide.

**Architecture:** At launch a hidden web view renders the real Nikxel window page and calls a new `nx.selfMap()` that turns every screen into Markdown; the host adds the menu, the meeting/day page buttons, the file layout and What's New, and writes `~/.nikxel/self/` atomically. The interactive chat run gives Claude Code read-only tools scoped to that folder and `~/Documents/nikxel`; other CLIs get README + window inlined. The hand guide (`appHelp` / `APP_HELP`) is replaced by a short orientation.

**Tech Stack:** Swift (AppKit, WKWebView) in `src/`; Electron + TypeScript in `windows/src/main/`; the window page is the Swift raw string `DashboardPage.html`, copied to Windows by `windows/scripts/copy-static.js`.

**Spec:** `docs/superpowers/specs/2026-11-30-chat-self-knowledge-design.md`

## Global Constraints

- Every `src/` change is mirrored in `windows/src/main/` in the same commit (repo rule). The window page JS lives only in `src/DashboardPage.swift`; Windows gets it through `copy-static.js`.
- Self folder: `~/.nikxel/self/` (Windows `path.join(HOME, ".nikxel", "self")`), files `README.md`, `window.md`, `menus.md`, `pages.md`, `files.md`, `whatsnew.md`. Regenerated at every launch, off the main path of launch, written to a temp sibling folder then swapped in by rename.
- Tools only on the interactive chat run (`ChatSession` final `runPrompt` when `automation == false`). Claude Code args for it: `--allowed-tools "Read,Grep,Glob"`, `--add-dir <self>`, `--add-dir <documents>/nikxel`, working directory `<self>`; keep `--setting-sources ""`, `--strict-mcp-config`, `--disable-slash-commands`, `--no-session-persistence`, `--output-format json`. Every other run keeps `--allowed-tools ""` exactly as today.
- Codex, OpenCode, Antigravity: no tools; the prompt inlines `README.md` + `window.md` instead (fallback).
- Interactive chat timeout 60 s (was 30); automations keep 180 s; models unchanged (haiku chat, sonnet automation).
- No routing by wording: nothing matches keywords to decide on lookups; the AI decides.
- The prompt orientation must say, in substance: look in the self folder (start with README.md) for anything about Nikxel itself; search the documents folder when the notes in the prompt don't answer (older meetings/days/notes, a file's location) and name the actual file and where to open it in the Nikxel window; point to the Nikxel window first; never answer questions about Nikxel from git commits or code in the notes; if it isn't in the self folder, say you're not sure and suggest What's new. Keep the existing "answer from notes" and "end Nikxel answers with the stays-on-this-computer line" rules.
- Hand-written facts appear only in `files.md` under "Things no screen shows": audio is deleted after transcription; each meeting's transcript is kept as `<meeting name>.transcript.txt` beside its summary in `meetings/`; nothing leaves the computer except what you send to your organization and what your AI tool processes.

## Review Focus

- First launch ever / self folder missing or half-written when a chat starts → chat still answers (fallback text says to answer from what it has); never errors on a missing file.
- Hidden web view fails or times out (page JS error) → launch is unaffected, previous self folder kept, one diag line logged.
- A setting row whose help text is empty or whose control is only an icon → still listed by its title; no "undefined" in the Markdown.
- Paths with spaces (Windows user names, "Documents" redirected to OneDrive) → `--add-dir` values passed as single argv entries, `files.md` shows the real path.
- Claude CLI too old to know `--add-dir` → the run fails like any agent failure today (reported, no retry loop); test pins that lookup args are only used for the chat run.

---

### Task 1: `nx.selfMap()` — the window describes itself

**Files:**
- Modify: `src/DashboardPage.swift` (page JS: add `SELF_STATE`, `selfMap`, expose `nx.selfMap`)
- Create: `checks/check_self_map.swift`

**Interfaces:**
- Produces: JS `window.nx.selfMap(): string` — Markdown. Works with no host state (does not touch the live `S`/`O`/`P` after returning: save and restore them). Format: `## <Section title>` per sidebar section in `SECTIONS` order (skip `null` separators), then `# Organization` with `## <title>` per `ORG_SECTIONS`, then `## Add a profile`. Inside: `### <group h2 text>` per `.group`; each `.row` → `- **<b text>** — <small text> (<control labels joined by " / ">)`; omit the dash part when there is no help and the parentheses when there are no labels. Control labels = visible text of buttons, links, segmented options, and `title` of icon-only buttons. Plain paragraphs (`.lead`) → a line under the section heading.
- `SELF_STATE`: a complete sample state literal sufficient for every `VIEWS[x](s)` and org renderer to run, in an "everything shown" shape: 2 profiles (so Remove shows), 2 Google accounts, one ERP connected, an org with one project and two members, a few library entries, one automation, one suggestion, What's new with one release. Names are generic ("Work", "Side project", "you@example.com").

- [ ] **Step 1: Write the failing check** `checks/check_self_map.swift` (header comment with its `swiftc` line: `swiftc -parse-as-library src/AvatarChat.swift src/DashboardPage.swift checks/check_self_map.swift -o /tmp/csm && /tmp/csm`; if `DashboardPage.swift` needs more files to compile, list them there). It loads `DashboardPage.html` into an offscreen `WKWebView` (spin `RunLoop.main` until `didFinish`, 15 s cap), evaluates `nx.selfMap()`, and checks:

```swift
check(md.contains("## Connections"), "sidebar sections become headings")
check(md.contains("### Profiles") && md.contains("Remove"), "profiles group with Remove (2 sample profiles)")
check(md.contains("**Day summary time**"), "setting titles listed")
check(md.contains("When I write up your day"), "setting help listed")
check(md.contains("# Organization") && md.contains("## Shared by me"), "organization side included")
check(md.contains("## Add a profile"), "add-profile screen included")
check(!md.contains("undefined") && !md.contains("[object"), "no JS junk")
check(md.count > 4000, "substantial map")
```
Exit 1 on any FAIL.

- [ ] **Step 2: Run it, expect FAIL** (`nx.selfMap is not a function`).

- [ ] **Step 3: Implement** in the page JS. Render each section by temporarily setting `S = SELF_STATE` (and the org state used by org renderers to sample values), calling the same render path `show()` uses (`render()` for `current`), parsing into a detached `div`, and walking it as specified. Restore `S`, `O`, `P`, `current` in a `finally`.

- [ ] **Step 4: Run the check, expect all ok.** Also `cd windows && npm run typecheck && npm run check` (copy-static must still splice the page; 0 fail).

- [ ] **Step 5: Commit** `feat: the Nikxel window can describe every screen as Markdown (nx.selfMap)`.

---

### Task 2: The self folder, written at launch (Mac + Windows)

**Files:**
- Create: `src/SelfKnowledge.swift`, `windows/src/main/system/selfKnowledge.ts`
- Modify: `src/NikxelApp.swift` (call after the status menu is built), `windows/src/main/main.ts` (call after the tray is set up)
- Create: `checks/check_self_knowledge.swift`, `windows/src/checks/selfKnowledge.test.ts`

**Interfaces:**
- Consumes: `nx.selfMap()` (Task 1); `NotePage.html(from:)`, `DayPage.html(from:daily:true)` (Mac) and `NotePage` / `DayPage` (Windows) for sample pages; bundled `whatsnew.md`.
- Produces (Mac):
  - `enum SelfKnowledge { static var dir: String /* ~/.nikxel/self, overridable for tests */ }`
  - `static func menuMarkdown(_ menu: NSMenu) -> String` — `- Title` per item, submenus indented two spaces, separators and hidden items skipped, `…` kept.
  - `static func filesMarkdown(documents: String, settings: String) -> String` — folder table + "Things no screen shows" (Global Constraints text).
  - `static func pageMarkdown(title: String, extracted: String) -> String`
  - `static let extractJS: String` — returns `## headings`, button labels, and short help paragraphs of a loaded page as Markdown lines.
  - `static func write(window: String, menus: String, pages: String, files: String, whatsNew: String, to dir: String) -> Bool` — writes all six files (README generated: one line per file saying what it holds) into `dir + ".tmp"`, then replaces `dir` by rename; returns false and leaves the old folder on any error.
  - `static func refresh(menu: NSMenu?)` — main thread entry: hidden `WKWebView` loads `DashboardPage.html` → `nx.selfMap()`; then loads each sample page HTML → `extractJS`; then `write` on a background queue. 20 s overall cap; on failure `Diag` one line and keep the old folder.
  - `static func inlineFallback() -> String` — `README.md` + `window.md` contents, or "" when missing.
- Produces (Windows): same names in camelCase as module exports: `selfDir()`, `menuMarkdown(menu: Electron.Menu)`, `filesMarkdown(documents, settings)`, `pageMarkdown`, `EXTRACT_JS`, `write(...)`, `refresh(menu)`, `inlineFallback()`. Hidden `BrowserWindow({ show: false })` with the dashboard preload loads `rendererPath("dashboard")`; sample pages via `loadURL("data:text/html;charset=utf-8," + encodeURIComponent(html))`; `webContents.executeJavaScript`.

- [ ] **Step 1: Write failing checks** (pure parts only; the web view part is covered by Task 1's check):

```swift
// check_self_knowledge.swift
let m = NSMenu(); m.addItem(withTitle: "Open Nikxel…", action: nil, keyEquivalent: "")
let sub = NSMenu(); sub.addItem(withTitle: "Work", action: nil, keyEquivalent: ""); let p = NSMenuItem(title: "Profile", action: nil, keyEquivalent: ""); p.submenu = sub; m.addItem(p)
m.addItem(.separator())
check(SelfKnowledge.menuMarkdown(m) == "- Open Nikxel…\n- Profile\n  - Work\n", "menu walk with submenu, separator skipped")
let f = SelfKnowledge.filesMarkdown(documents: "/Users/a b/Documents/nikxel", settings: "/Users/a b/.nikxel")
check(f.contains("/Users/a b/Documents/nikxel/meetings") && f.contains(".transcript.txt") && f.contains("deleted"), "files map: real paths, transcript, audio deleted")
let tmp = NSTemporaryDirectory() + "sk-" + UUID().uuidString
check(SelfKnowledge.write(window: "W", menus: "M", pages: "P", files: "F", whatsNew: "N", to: tmp), "write ok")
check(["README.md","window.md","menus.md","pages.md","files.md","whatsnew.md"].allSatisfy { FileManager.default.fileExists(atPath: tmp + "/" + $0) }, "all six files")
check(!FileManager.default.fileExists(atPath: tmp + ".tmp"), "temp folder swapped away")
check(SelfKnowledge.write(window: "W2", menus: "M", pages: "P", files: "F", whatsNew: "N", to: tmp) && (try? String(contentsOfFile: tmp + "/window.md")) == "W2", "rewrite replaces")
SelfKnowledge.dir = tmp + "-missing"; check(SelfKnowledge.inlineFallback() == "", "missing folder -> empty fallback")
```
Windows `selfKnowledge.test.ts`: same assertions for `filesMarkdown` (use `"C:\\Users\\a b\\Documents\\nikxel"`), `write`, `inlineFallback`, and `menuMarkdown(Menu.buildFromTemplate(...))` only if Electron's `Menu` is importable in the test runner; otherwise test a `menuMarkdownFromItems(items: { label?: string; type?: string; visible?: boolean; submenu?: ... }[])` helper that `menuMarkdown` delegates to.

- [ ] **Step 2: Run, expect FAIL** (missing symbols).
- [ ] **Step 3: Implement** both modules per Interfaces; call `SelfKnowledge.refresh(menu: statusItem.menu)` at the end of the status menu setup in `NikxelApp`, and `refresh(this.buildMenu())` after the tray is created on Windows (wrapped so a throw never breaks launch).
- [ ] **Step 4: Run** the Swift check (0 FAIL), `cd windows && npm run typecheck && npm run check` (0 fail), `./build.sh`, then restore nothing (the user is testing this branch's build) and confirm `~/.nikxel/self/window.md` exists after launching the built app and contains `## Connections`.
- [ ] **Step 5: Commit** `feat: Nikxel writes a description of itself to ~/.nikxel/self at launch (Mac + Windows)`.

---

### Task 3: The chat looks things up (Mac + Windows)

**Files:**
- Modify: `src/MOMGenerator.swift` (`runPrompt`/`executeAgent` gain `lookup: Bool = false`), `src/ChatContext.swift` (remove `appHelp`, new orientation, `prompt` gains `selfInline: String`), `src/ChatSession.swift:138`
- Modify: `windows/src/main/recording/momGenerator.ts`, `windows/src/main/system/chatContext.ts` (remove `APP_HELP`), `windows/src/main/system/chatSession.ts:140`
- Test: extend `check_*` covering ChatContext if one exists, else create `checks/check_chat_lookup.swift`; extend `windows/src/checks/chatContext.test.ts`; add a Windows args test next to `agy.test.ts`.

**Interfaces:**
- Consumes: `SelfKnowledge.dir`, `SelfKnowledge.inlineFallback()` / `selfDir()`, `inlineFallback()` (Task 2); documents root (`~/Documents/nikxel`, Windows `path.join(documentsRoot(), "nikxel")`).
- Produces:
  - Mac `static func claudeArgs(lookup: Bool, selfDir: String, documentsDir: String) -> [String]` (on `AgentBackend` or `MOMGenerator`, used by the `.claude` backend's `buildArgs`); `lookup == false` returns today's array unchanged. Windows `claudeArgs(lookup, selfDir, documentsDir)` likewise.
  - `runPrompt(..., lookup: Bool = false)`: when `lookup && agent == .claude`, uses `claudeArgs(lookup: true, …)` and sets the process working directory to `selfDir` (create it if missing). For other agents `lookup` changes nothing in the args.
  - `ChatContext.prompt(context:history:question:today:selfInline:)` / `prompt(context, history, question, today, selfInline)`: the HOW NIKXEL WORKS block is replaced by the orientation (Global Constraints wording); when `selfInline` is non-empty it is appended under `NIKXEL'S DESCRIPTION OF ITSELF:` (fallback CLIs), otherwise the orientation names the folder paths.
  - `ChatSession` final run: `lookup: !automation`, `timeout: automation ? 180 : 60`, `selfInline: currentAgent == .claude && !automation ? "" : SelfKnowledge.inlineFallback()`.

- [ ] **Step 1: Write failing tests:**

```swift
let off = MOMGenerator.claudeArgs(lookup: false, selfDir: "/s", documentsDir: "/d")
check(off.contains("--allowed-tools") && off[off.firstIndex(of: "--allowed-tools")! + 1] == "", "no lookup: no tools, as today")
let on = MOMGenerator.claudeArgs(lookup: true, selfDir: "/s x", documentsDir: "/d")
check(on[on.firstIndex(of: "--allowed-tools")! + 1] == "Read,Grep,Glob", "lookup: read-only tools")
check(on.contains("/s x") && on.contains("/d") && on.filter { $0 == "--add-dir" }.count == 2, "both folders added, path with space as one arg")
check(["--setting-sources", "--strict-mcp-config", "--no-session-persistence", "--disable-slash-commands"].allSatisfy(on.contains), "isolation kept")
let p = ChatContext.prompt(context: "N", history: [], question: "q", today: Date(), selfInline: "")
check(!p.contains("HOW NIKXEL WORKS") && p.contains("README.md") && p.contains("git commits"), "orientation replaces the guide")
check(ChatContext.prompt(context: "N", history: [], question: "q", today: Date(), selfInline: "## Connections").contains("## Connections"), "fallback inlines the description")
```
Windows: the same in `chatContext.test.ts` and an args test.

- [ ] **Step 2: Run, expect FAIL.**
- [ ] **Step 3: Implement** per Interfaces; delete `appHelp`/`APP_HELP` and every reference (including the lines added in commit 010c0b5).
- [ ] **Step 4: Run** the Swift checks (0 FAIL; re-run `check_*` that compile `ChatContext.swift`), `cd windows && npm run typecheck && npm run check` (0 fail), `./build.sh`, relaunch. Manual: ask the chat "from where can I delete my extra profile" and "where is the transcript of my last meeting"; expect Connections → Profiles → Remove, and the real `.transcript.txt` path.
- [ ] **Step 5: Commit** `feat: the chat looks Nikxel and your files up instead of a fixed guide (Mac + Windows)`, and add a WHATSNEW.md entry under a new `## 2026-11-30.3` heading: "Ask Nikxel anything about itself" with one plain sentence.
