import * as fs from "fs";
import * as path from "path";
import { HOME, documentsRoot, readText, resourcePath } from "../core/paths";
import { diag } from "../core/diag";

/// Nikxel's description of itself, for the chat to look things up in (~/.nikxel/self): every screen of the
/// Nikxel window (nx.selfMap), the tray menu, what meeting and day pages offer, where files are kept, and
/// What's new. Generated from the app at every launch. Port of SelfKnowledge.swift; the Electron parts
/// (hidden windows) live in dashboardWindow.ts and are passed in, so this stays testable in node.

let dir = path.join(HOME, ".nikxel", "self");
export function selfDir(): string { return dir; }
export function setSelfDir(d: string): void { dir = d; }   // tests
export function documentsDir(): string { return path.join(documentsRoot(), "nikxel"); }

export interface MenuItemLike { label?: string; type?: string; visible?: boolean; submenu?: { items: MenuItemLike[] } | null }

export function menuMarkdownFromItems(items: MenuItemLike[], indent = ""): string {
  return items.filter(i => i.type !== "separator" && i.visible !== false && i.label)
    .map(i => `${indent}- ${i.label}\n` + (i.submenu ? menuMarkdownFromItems(i.submenu.items, indent + "  ") : "")).join("");
}

export function filesMarkdown(documents: string, settings: string): string {
  const j = (s: string) => path.join(documents, s);
  return `# Where Nikxel keeps things

All on this computer. In the Nikxel window, Library shows the summaries and Advanced opens the folders.

| What | Where |
|---|---|
| Meeting summaries (minutes) | ${j("meetings")}, one file per meeting. Open them in Library → Meetings. |
| Meeting transcripts | ${j("meetings")}, as \`<meeting name>.transcript.txt\` beside that meeting's summary. |
| Notes (lectures, videos, voice notes) | ${j("notes")}. Library → Notes. |
| Day summaries | ${j("daily")}. Library → Days. |
| Week summaries | ${j("weekly")}. Library → Weeks. |
| Settings, profiles and sign-ins | ${settings}. Advanced → Settings file. |
| Logs | Advanced → Logs. |

## Things no screen shows
- Audio is deleted after it's transcribed; only the transcript and the summary are kept.
- Each meeting's transcript is kept as \`<meeting name>.transcript.txt\` beside its summary in meetings/.
- Nothing leaves this computer except what you send to your organization and what your AI tool processes to write summaries and replies.
`;
}

export function pageMarkdown(title: string, extracted: string): string { return `## ${title}\n${extracted}\n`; }

/// A loaded meeting or day page's sections, buttons and notes, as Markdown lines. Same as the Mac's.
export const EXTRACT_JS = `(function () {
  var out = [], seen = {};
  function t(el) { return (el.textContent || '').replace(/\\s+/g, ' ').trim(); }
  document.querySelectorAll('h2, h3, button, footer, .nx-pop p').forEach(function (el) {
    var s = /^H/.test(el.tagName) ? '### ' + t(el) : el.tagName === 'BUTTON' ? '- Button: ' + (t(el) || el.title || el.getAttribute('aria-label') || '') : t(el);
    if (s.replace(/[-#: ]|Button/g, '').length < 2 || s.length > 300 || seen[s]) return;
    seen[s] = 1; out.push(s);
  });
  return out.join('\\n');
})()`;

export const README = `# Nikxel's description of itself

Look here for anything about Nikxel: where something is, how to do something, whether it can do something.

- window.md: every screen of the Nikxel window with its settings and buttons. Start here.
- menus.md: the menu bar (Mac) or tray (Windows) menu.
- pages.md: what an open meeting summary or day summary offers (Share, Send to your organization, Assign in ERP…).
- files.md: where meetings, transcripts, notes, days and settings are saved.
- whatsnew.md: what each update added, in plain words.
`;

/// Writes the six files into `to`.tmp, then swaps it in for `to`. False (old folder kept) on any error.
export function write(window: string, menus: string, pages: string, files: string, whatsNew: string, to: string): boolean {
  const tmp = to + ".tmp", old = to + ".old";
  try {
    fs.rmSync(tmp, { recursive: true, force: true });
    fs.mkdirSync(tmp, { recursive: true });
    for (const [name, text] of [["README.md", README], ["window.md", window], ["menus.md", menus], ["pages.md", pages], ["files.md", files], ["whatsnew.md", whatsNew]])
      fs.writeFileSync(path.join(tmp, name), text);
    fs.rmSync(old, { recursive: true, force: true });
    if (fs.existsSync(to)) fs.renameSync(to, old);
    fs.renameSync(tmp, to);
    fs.rmSync(old, { recursive: true, force: true });
    return true;
  } catch {
    fs.rmSync(tmp, { recursive: true, force: true });
    if (!fs.existsSync(to) && fs.existsSync(old)) try { fs.renameSync(old, to); } catch { /* keep going */ }
    return false;
  }
}

/// README + window map, for AI tools that can't look files up; "" before the first launch wrote them.
export function inlineFallback(): string {
  try { return fs.readFileSync(path.join(dir, "README.md"), "utf8") + "\n" + fs.readFileSync(path.join(dir, "window.md"), "utf8"); }
  catch { return ""; }
}

/// Regenerates the folder. `describe` is the window's nx.selfMap(), `pages` the sample pages' Markdown.
/// Never throws; on failure the previous folder stays and one diag line says why.
export async function refresh(menu: { items: MenuItemLike[] } | null, describe: () => Promise<string | null>, pages: () => Promise<string>): Promise<void> {
  try {
    const window = await describe();
    if (!window) return diag("self", "window map failed; keeping the old one");
    const menus = "# Tray menu\n\nClick the Nikxel icon in the tray by the clock (under the ^ if it's hidden):\n\n" + (menu ? menuMarkdownFromItems(menu.items) : "");
    const whatsNew = readText(resourcePath("whatsnew.md")) ?? "";
    if (!write(window, menus, await pages(), filesMarkdown(documentsDir(), path.join(HOME, ".nikxel")), whatsNew, dir)) diag("self", `couldn't write ${dir}`);
  } catch (e) { diag("self", `failed: ${e}`); }
}
