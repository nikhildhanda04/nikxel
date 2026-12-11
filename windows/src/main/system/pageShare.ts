import { app, clipboard, dialog } from "electron";
import * as crypto from "crypto";
import * as fs from "fs";
import * as http from "http";
import * as path from "path";
import { pathToFileURL } from "url";
import { cblog } from "../core/diag";
import { documentsRoot, nikxelPath, readText, writeAtomic } from "../core/paths";
import { Settings } from "../core/settings";
import { TourCoach } from "./tourCoach";
import { ChatbotEngine } from "../whatsapp/chatbotEngine";
import { ChromeWhatsApp } from "../whatsapp/chromeWhatsApp";
import * as PageEdit from "./pageEdit";
import * as Attachments from "./attachments";
import * as ERP from "./erp";
import { NotePage } from "../recording/notePage";
import { DayPage } from "./dayPage";
import { CloudSync } from "./cloudSync";
import { activeProfile, allProfiles, workspaceTitle } from "./profiles";
import * as OrgRecord from "./orgRecord";
import { DayLogger } from "./dayLogger";
import * as DashboardData from "./dashboardData";
import * as Dashboard from "./dashboardWindow";
import * as ProjectShare from "./projectShare";
import * as NoteName from "./noteName";

/// The Share button on summary pages. The page is a local file, so it can't
/// reach WhatsApp itself: it asks Nikxel over localhost. Sharing (a click) puts
/// the page on the org's server as a link anyone who has it can open, phones
/// included; Nikxel sends that link from the WhatsApp window it already drives,
/// or "Copy link" puts it on the clipboard for any chat or group.
///
/// Any web page can call localhost, so every request carries a per-install
/// token that only pages Nikxel wrote contain, and only .html files under
/// Documents/nikxel can be sent.
export const port = 47120;

const tokenPath = nikxelPath("share_token");
let cachedToken: string | null = null;
function token(): string {
  if (cachedToken) return cachedToken;
  const saved = (readText(tokenPath) ?? "").trim();
  if (saved.length >= 32) return (cachedToken = saved);
  cachedToken = crypto.randomBytes(32).toString("hex");
  writeAtomic(tokenPath, cachedToken);
  return cachedToken;
}

/// Goes right before </body>. Marked, so a sent copy goes out without it.
/// `editable` adds the "tell Nikxel what to change" chat bar (PageEdit).
/// The inline chat bar docked at the bottom of an editable summary (replaces
/// the old Edit window). Same markup as chatBar in PageShare.swift.
const chatBar = String.raw`<div id="nx-chat"><div class="nxc-log" hidden><div class="nxc-head"><button type="button" class="nxc-undo" title="Undo the last change">↺ Undo</button><button type="button" class="nxc-clear" title="Clear the chat">Clear</button></div><div class="nxc-msgs"></div></div><form class="nxc-form"><button type="button" class="nxc-att" title="Attach a document or image" aria-label="Attach a file"><svg viewBox="0 0 24 24" width="17" height="17" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round"><path d="M12 5v14M5 12h14"/></svg></button><button type="button" class="nxc-mic" title="Speak" aria-label="Speak"><svg viewBox="0 0 24 24" width="17" height="17" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round"><rect x="9" y="2" width="6" height="12" rx="3"/><path d="M5 10a7 7 0 0 0 14 0M12 17v5"/></svg></button><input class="nxc-in" placeholder="Tell Nikxel what to change…" autocomplete="off"><button class="nxc-send" title="Send" aria-label="Send">↑</button></form></div>`;

export function widget(editable: boolean): string {
  return widgetTemplate.replace("__NIKXEL_TOKEN__", token())
    .replace("__NIKXEL_CHAT__", editable ? chatBar : "");
}

/// The page as a link anyone who has it can open: posted to the org's server (sharing again updates the
/// same link). Needs this computer connected to an organization. Mirrors PageShare.link(for:).
export async function link(file: string, send = CloudSync.httpSend): Promise<{ url?: string; title: string; error: string }> {
  const token = CloudSync.token();
  if (!token) return { title: "", error: "Connect this computer to your organization to share a link." };
  const html = readText(file);
  if (html === null) return { title: "", error: "Couldn't read the page." };
  const title = (/<title>([^<]*)/.exec(html)?.[1] ?? "").trim();
  const r = await send("/api/device/pages", { key: path.basename(file), title, html: strip(html) }, token);
  const url = r && r.status >= 200 && r.status < 300 ? (r.data as any)?.url : undefined;
  return typeof url === "string" ? { url, title, error: "" } : { title, error: "Couldn't make the link. Check your internet, then try again." };
}

export function strip(html: string): string {
  return html.replace(/<!--nikxel-share-->[\s\S]*?<!--\/nikxel-share-->/g, "");
}

// MARK: - Server

export function start(): void {
  token();
  const s = http.createServer((req, res) => {
    void handle(new URL(req.url ?? "/", "http://127.0.0.1")).then(body => {
      const json = JSON.stringify(body);
      res.writeHead(200, { "Content-Type": "application/json", "Access-Control-Allow-Origin": "*", "Content-Length": Buffer.byteLength(json) });
      res.end(json);
    });
  });
  s.on("error", () => cblog(`PageShare: port ${port} is busy — Share buttons won't work`));
  s.listen(port, "127.0.0.1");
  setImmediate(migrateWidgets); // give existing pages the Assign button
}

// One send at a time: two would fight over the open chat.
let chain: Promise<unknown> = Promise.resolve();

export async function handle(url: URL): Promise<Record<string, unknown>> {
  const q = (k: string) => url.searchParams.get(k);
  if (q("t") !== token()) return { error: "This page can only be shared from the PC that made it." };
  const file = allowedFile(q("path"));
  if (!file) return { error: "Only Nikxel's own pages can be shared." };

  switch (url.pathname) {
    case "/edit":
      if (!PageEdit.editable(file)) return { error: "This summary can't be edited." };
      if (q("undo") === "1") {
        let ok = false;
        try { ok = PageEdit.undo(file); } catch { /* reported as nothing to undo */ }
        return { note: ok ? "Undone — back to before the last change." : "Nothing to undo." };
      }
      if (!q("text")?.trim()) return { error: "Nothing to change." };
      try { return { note: await PageEdit.apply(q("text")!, file, (q("files") ?? "").split(",").filter(Boolean)) }; } catch (e) { return { error: (e as Error).message }; }
    case "/attach": {
      // The chat bar's +: a file picker here (the bridge can't carry the bytes), read like the main chat's files.
      if (!PageEdit.editable(file)) return { error: "This summary can't be edited." };
      app.focus({ steal: true });
      const r = await dialog.showOpenDialog({ properties: ["openFile", "multiSelections"], message: "Give Nikxel a document or image to use for this summary" });
      return { files: r.canceled ? [] : r.filePaths.map(Attachments.addFile) };
    }
    case "/mic":
      // ponytail: the page runs in the user's browser and this server is GET-only, so
      // Windows has no way to hear it yet; record in a hidden window if people ask for it.
      return { error: "Voice isn't on Windows yet. Type it instead." };
    case "/task": {
      // A ticked box on a day page. The .md is what tomorrow's summary
      // and the morning card read, so "— done" there drops the task.
      const raw = q("i"), i = raw ? Number(raw) : NaN;
      if (!Number.isInteger(i) || !DayPage.tick(file, i, q("done") === "1")) return { error: "Couldn't update that task." };
      return { ok: true };
    }
    case "/mtask": {
      // A ticked box on a meeting page: the same tick as the Tasks tab's, in the .md beside it.
      const raw = q("i"), i = raw ? Number(raw) : NaN;
      if (!Number.isInteger(i) || !DashboardData.tickMeetingTask(file.replace(/\.[^.\\/]+$/, ".md"), i, q("done") === "1")) return { error: "Couldn't update that task." };
      Dashboard.refresh();
      return { ok: true };
    }
    case "/name": {
      // A summary still named by its timestamp: suggest a title, or rename to the one picked.
      if (!PageEdit.editable(file)) return { error: "This summary can't be renamed." };
      const to = q("to");
      if (to !== null) {
        try { return { url: pathToFileURL(NoteName.rename(file, to, PageEdit.backups())).href }; }
        catch (e) { return { error: (e as Error).message }; }
      }
      const name = await PageEdit.suggestName(file);
      return name ? { name } : { error: "Nikxel couldn't think of a name — type one." };
    }
    case "/version":
      try { return { v: fs.statSync(file).mtimeMs / 1000 }; } catch { return { v: 0 }; }
    case "/copy": {
      const l = await link(file);
      if (!l.url) return { error: l.error };
      clipboard.writeText(l.url);
      return { ok: true, url: l.url };
    }
    case "/chats":
    case "/send": {
      if (!Settings.whatsappConnected) return { error: "WhatsApp isn't connected in Nikxel." };
      let result: Record<string, unknown> = {};
      const run = chain.then(() => ChatbotEngine.shared.withPollingHeld(async () => {
        if (url.pathname === "/chats") { result = { chats: await ChromeWhatsApp.searchChats(q("q") ?? "") }; return true; }
        const to = q("to") ?? "";
        if (!to) { result = { error: "Nothing to send." }; return true; }
        const l = await link(file);
        if (!l.url) { result = { error: l.error }; return true; }
        if (!(await ChromeWhatsApp.openChatBySearch(to))) { result = { error: `Couldn't open ${to}'s chat in WhatsApp.` }; return true; }
        result = (await ChromeWhatsApp.sendMessage(l.title ? `${l.title}\n${l.url}` : l.url))
          ? { ok: true } : { error: "WhatsApp didn't take the message." };
        cblog(`PageShare: ${path.basename(file)} → '${to}': ${result.ok ? "sent" : result.error}`);
        return true;
      }));
      chain = run.catch(() => {});
      await run;
      return result;
    }
    case "/client": {
      // Render the client-facing page from the meeting's "## Client Summary"
      // section and hand back its file URL. The page carries its own Share
      // buttons, so the user previews it, then sends it.
      const mdPath = file.replace(/\.html$/i, ".md");
      const md = readText(mdPath);
      const clientMd = md ? NotePage.clientMarkdown(md) : null;
      if (!clientMd) return { error: "This summary has no client version." };
      const clientFile = file.replace(/\.html$/i, ".client.html");
      try { writeAtomic(clientFile, NotePage.html(clientMd)); }
      catch { return { error: "Couldn't build the client summary." }; }
      return { url: pathToFileURL(clientFile).href };
    }
    case "/coach": {
      // A What's new tour step for this page (the meeting the window just opened for it), once.
      const c = TourCoach.pending;
      if (!c || path.resolve(c.file) !== path.resolve(file)) return { step: null };
      TourCoach.pending = null;
      return { step: c.step };
    }
    case "/coach-done":
      TourCoach.resume(q("skip") === "1");
      return { ok: true };
    case "/projects":
    case "/share-project":
      // A meeting page's Share to project dialog (list + exact body), then its Send.
      return ProjectShare.handle(url.pathname === "/projects" ? null : q("project") ?? "", file, q("org"));
    case "/dashboard-state":
    case "/dashboard": {
      // The daily page's Send bar. <stem>.sent.json beside it remembers what was crossed out.
      if (path.basename(path.dirname(file)) !== "daily") return { error: "Only a daily summary can be sent to the dashboard." };
      const stem = path.basename(file).replace(/\.html$/i, ""), sentFile = path.join(path.dirname(file), `${stem}.sent.json`);
      // Any organization signed in here; the page picks one (the open one first). Sent state is per org.
      const signedIn = allProfiles().filter(p => p.orgId && !p.signedOut && CloudSync.tokenFor(p.id));
      const md = readText(file.replace(/\.html$/i, ".md"));
      const legacy = await ProjectShare.legacyOrgKey();
      if (url.pathname === "/dashboard-state") {
        const items = md == null ? [] : CloudSync.dayItems(md).items, sources = md == null ? [] : CloudSync.meetingSources(md);
        const orgs = [];
        for (const p of signedIn) {
          const sent = (OrgRecord.read(sentFile, await ProjectShare.orgKey(p), legacy) ?? {}) as { skip?: string[]; sentAt?: number };
          orgs.push({ id: p.id, name: workspaceTitle(p), skip: sent.skip ?? [], sentAt: sent.sentAt ?? null, defaultSkip: CloudSync.defaultSkip(items, sources, p.id) });
        }
        const first = signedIn.find(p => p.id === activeProfile()?.id) ?? signedIn[0];
        return { paired: signedIn.length > 0, orgs, org: first?.id ?? null };
      }
      // The org picked on the page, with its token taken now, so a switch while it sends can't move it.
      const target = signedIn.find(p => p.id === q("profile"));
      const tok = target ? CloudSync.tokenFor(target.id) : null;
      if (!target || !tok) return { error: "Sign in to that organization first, under Organization in the Nikxel window." };
      const org = await ProjectShare.orgKey(target);
      if (md == null) return { error: "Couldn't read this day's summary." };
      const skip = (q("skip") ?? "").split(",").filter(Boolean);
      const items = CloudSync.dayItems(md).items;
      const resend = OrgRecord.read(sentFile, org, legacy) !== null;
      if (!resend && items.every(i => skip.includes(i.id))) return { error: "Nothing left to send." };
      // Measured tiles so the dashboard shows the same numbers as this page: the day's stats, with any
      // owner <!--stat--> marker overriding them (meetings come from what's ticked).
      const today: Record<string, number> = {};
      const s = DayLogger.current?.dayStats(new Date(stem + "T00:00"));
      if (s) {
        if (s.activeSeconds >= 60) today.computer = Math.round(s.activeSeconds / 60);
        if (s.codingSeconds >= 60) today.coding = Math.round(s.codingSeconds / 60);
        if (s.messages > 0) today.messages = s.messages;
      }
      const stats = CloudSync.sentStats(CloudSync.statsFromMarkers(md), items, new Set(skip), today);
      if (!(await CloudSync.pushDay(tok, md, stem, new Set(skip), Object.keys(stats).length ? stats : null, undefined, resend))) return { error: "Couldn't reach the dashboard. Try again." };
      OrgRecord.write(sentFile, org, legacy, { skip, sentAt: Date.now() / 1000 });
      return { ok: true };
    }
    case "/erp":
      // Just whether Assign buttons should show. Matching + create happen
      // server-side on /assign, so the page needs no roster.
      return { connected: ERP.isConnected(), label: allProfiles().length > 1 ? `Assign in ${activeProfile()?.name ?? ""} ERP` : "Assign in ERP",
        profile: activeProfile()?.id ?? "" };
    case "/assign": {
      // The button names the profile it was drawn for; after a switch it would land in another ERP.
      if ((q("profile") ?? "") !== (activeProfile()?.id ?? "")) return { error: `You switched profile. Reopen this page to assign in ${activeProfile()?.name ?? "this profile’s"} ERP.` };
      if (!ERP.isConnected()) return { error: "Connect your ERP under Connections in Nikxel first." };
      if (!(await ERP.hasLiveSession())) return { error: "Your ERP session has ended. Reconnect it under Connections in Nikxel, then try again." };
      // The page sends the full action-item text; we make a short title and a
      // context-rich description, since the assignee may not have been in the
      // meeting. Only the title is required in Odoo.
      const item = q("title");
      if (!item) return { error: "No task text." };
      const who = q("who") ?? "";
      const uid = who ? (ERP.matchUser(who, await ERP.assignableUsers())?.id ?? null) : null;
      const due = q("due");
      const deadline = due ? `${due} 17:00:00` : null; // date → datetime
      const title = ERP.shortTitle(item);
      const mdPath = file.replace(/\.html$/i, ".md");
      // Prefer the rich brief Nikxel already wrote for software tasks; fall
      // back to the plain task + meeting origin for the rest.
      const desc = ERP.briefFromAgentPrompts(item, mdPath) ?? ERP.taskDescription(item, meetingContext(file));
      const tid = await ERP.createTask(title, desc, uid, deadline);
      if (tid == null) return { error: "ERP didn't create the task." };
      cblog(`ERP: created task ${tid} — ${title.slice(0, 60)}`);
      return { url: ERP.taskURL(tid) };
    }
    default:
      return { error: "Unknown request." };
  }
}

/// A one-line meeting context for a task description: the summary headline and
/// the meeting date. Mirrors PageShare.meetingContext in src/PageShare.swift.
function meetingContext(file: string): string {
  const stem = path.basename(file).replace(/\.[^.]+$/, ""); // 2026-11-12-103105
  const date = NoteName.stamp(stem).slice(0, 10);
  let headline = "";
  const html = readText(file);
  if (html) {
    const m = html.match(/<h1[^>]*>[\s\S]*?<\/h1>/);
    if (m) headline = m[0].replace(/<[^>]+>/g, "").trim();
  }
  if (!headline) return `Came out of a team meeting on ${date}.`;
  return `Came out of a team meeting on ${date}: ${headline}`;
}

/// Re-inject the current widget into pages Nikxel already wrote, so old
/// summaries gain new buttons (Assign). Idempotent via the version marker
/// (<!--nxw:N-->): bump N whenever the widget's JS changes, as the Mac does.
function migrateWidgets(): void {
  const root = path.join(documentsRoot(), "nikxel");
  const walk = (d: string) => {
    let entries: fs.Dirent[];
    try { entries = fs.readdirSync(d, { withFileTypes: true }); } catch { return; }
    for (const e of entries) {
      const full = path.join(d, e.name);
      if (e.isDirectory()) { walk(full); continue; }
      if (!e.name.toLowerCase().endsWith(".html")) continue;
      const html = readText(full);
      if (!html || !html.includes("<!--nikxel-share-->") || html.includes("<!--nxw:9-->")) continue;
      const block = widget(html.includes("nx-edit") || html.includes("nx-chat"));
      // Replacer function so "$1" inside the block isn't treated specially.
      const out = html.replace(/<!--nikxel-share-->[\s\S]*?<!--\/nikxel-share-->/, () => block);
      // Meeting pages written before ticks reached the .md kept them in the browser and restored them
      // over the file's; that script goes, so the page shows what Tasks shows.
      const fixed = out.split(OLD_TICK_SCRIPT).join("");
      try { writeAtomic(full, fixed); } catch { /* leave the page as it was */ }
    }
  };
  walk(root);
}

const OLD_TICK_SCRIPT = String.raw`  var key = "nikxel:" + location.pathname;
  var saved = {};
  try { saved = JSON.parse(localStorage.getItem(key) || "{}"); } catch (e) {}
  document.querySelectorAll(".task input").forEach(function (box) {
    if (box.id in saved) box.checked = saved[box.id];
    box.addEventListener("change", function () {
      saved[box.id] = box.checked;
      try { localStorage.setItem(key, JSON.stringify(saved)); } catch (e) {}
    });
  });
`;

/// The page's own path, if it's an .html file Nikxel writes.
function allowedFile(p: string | null): string | null {
  if (!p) return null;
  try {
    const root = fs.realpathSync(path.join(documentsRoot(), "nikxel")) + path.sep;
    let file = path.resolve(p);
    // A page still open under its date name after it was renamed: its
    // buttons carry the old path, so follow it to "<name> <stamp>.html".
    if (!fs.existsSync(file)) {
      const stem = path.basename(file, ".html"), dir = path.dirname(file);
      const renamed = NoteName.isUnnamed(stem) ? fs.readdirSync(dir).find(f => f.endsWith(` ${stem}.html`)) : undefined;
      if (!renamed) return null;
      file = path.join(dir, renamed);
    }
    file = fs.realpathSync(file);
    return file.toLowerCase().startsWith(root.toLowerCase()) && file.toLowerCase().endsWith(".html") ? file : null;
  } catch { return null; }
}

// MARK: - The button

/// Same markup as src/PageShare.swift.
const widgetTemplate = String.raw`<!--nikxel-share--><!--nxw:9--><p id="nx-local" style="margin:40px auto 24px;max-width:720px;padding:0 24px;text-align:center;font:13px/1.5 system-ui,-apple-system,'Segoe UI',sans-serif;color:#8a8a8e">🔒 Saved only on this computer. Nothing here leaves it unless you push or share it.</p><div id="nx-share"><button class="nx-btn nx-sharebtn" type="button">Share</button><div class="nx-pop" hidden>
<button class="nx-copy" type="button">Copy link</button><div class="nx-or">or send on WhatsApp to</div>
<input class="nx-q" placeholder="Search a chat or contact"><div class="nx-list"></div><div class="nx-msg"></div></div></div>
__NIKXEL_CHAT__
<style>
#nx-share{position:fixed;right:20px;bottom:20px;z-index:99;font:14px/1.4 system-ui,-apple-system,"Segoe UI",sans-serif;color:#1d1d1f}
#nx-share .nx-btn{background:#1d1d1f;color:#fff;border:0;border-radius:999px;padding:10px 18px;font:inherit;font-weight:600;cursor:pointer;box-shadow:0 4px 16px rgba(0,0,0,.18)}
#nx-chat{position:fixed;left:50%;transform:translateX(-50%);bottom:18px;width:min(720px,calc(100vw - 32px));z-index:98;font:14px/1.45 system-ui,-apple-system,"Segoe UI",sans-serif}
#nx-chat .nxc-log{max-height:44vh;overflow:auto;margin-bottom:8px;background:rgba(255,255,255,.66);-webkit-backdrop-filter:blur(20px) saturate(1.7);backdrop-filter:blur(20px) saturate(1.7);border:1px solid rgba(0,0,0,.08);border-radius:18px;box-shadow:0 12px 44px rgba(0,0,0,.18)}
#nx-chat .nxc-log[hidden]{display:none}
#nx-chat .nxc-head{position:sticky;top:0;display:flex;justify-content:space-between;gap:8px;padding:8px 12px;background:inherit;border-bottom:1px solid rgba(0,0,0,.06)}
#nx-chat .nxc-head button{border:0;background:none;color:#6e6e73;font:inherit;font-size:12px;cursor:pointer;padding:3px 8px;border-radius:7px}
#nx-chat .nxc-head button:hover{background:rgba(0,0,0,.06);color:#1d1d1f}
#nx-chat .nxc-msgs{display:flex;flex-direction:column;gap:8px;padding:12px}
#nx-chat .nxc-msg{max-width:85%;padding:8px 12px;border-radius:14px;white-space:pre-wrap;font-size:13.5px}
#nx-chat .nxc-me{align-self:flex-end;background:#1d1d1f;color:#fff;border-bottom-right-radius:5px}
#nx-chat .nxc-bot{align-self:flex-start;background:rgba(0,0,0,.06);color:#1d1d1f;border-bottom-left-radius:5px}
#nx-chat .nxc-form{display:flex;align-items:center;gap:4px;padding:5px 5px 5px 8px;background:rgba(255,255,255,.58);-webkit-backdrop-filter:blur(20px) saturate(1.7);backdrop-filter:blur(20px) saturate(1.7);border:1px solid rgba(0,0,0,.1);border-radius:999px;box-shadow:0 8px 30px rgba(0,0,0,.16)}
#nx-chat .nxc-in{flex:1;min-width:0;border:0;outline:0;background:transparent;font:inherit;color:#1d1d1f;padding:9px 6px}
#nx-chat .nxc-att,#nx-chat .nxc-mic,#nx-chat .nxc-send{width:34px;height:34px;border:0;border-radius:50%;cursor:pointer;flex:none;display:grid;place-items:center}
#nx-chat .nxc-att,#nx-chat .nxc-mic{background:transparent;color:#6e6e73}
#nx-chat .nxc-att:hover,#nx-chat .nxc-mic:hover{background:rgba(0,0,0,.08)}
#nx-chat .nxc-mic.rec{background:#ff3b30;color:#fff;animation:nxc-pulse 1.3s infinite}
#nx-chat .nxc-send{background:#5e5ce6;color:#fff;font:17px/1 system-ui}
#nx-chat .nxc-send:disabled{opacity:.5;cursor:default}
@keyframes nxc-pulse{0%{box-shadow:0 0 0 0 rgba(255,59,48,.5)}100%{box-shadow:0 0 0 10px rgba(255,59,48,0)}}
body.nx-has-chat{padding-bottom:104px}
@media (prefers-color-scheme:dark){
#nx-chat .nxc-log{background:rgba(28,28,32,.62);border-color:rgba(255,255,255,.1)}
#nx-chat .nxc-head{border-bottom-color:rgba(255,255,255,.08)}
#nx-chat .nxc-head button{color:#a0a0a8}
#nx-chat .nxc-head button:hover{background:rgba(255,255,255,.1);color:#fff}
#nx-chat .nxc-bot{background:rgba(255,255,255,.12);color:#f5f5f7}
#nx-chat .nxc-form{background:rgba(36,36,40,.55);border-color:rgba(255,255,255,.14)}
#nx-chat .nxc-in{color:#f5f5f7}
#nx-chat .nxc-att,#nx-chat .nxc-mic{color:#a0a0a8}
#nx-chat .nxc-att:hover,#nx-chat .nxc-mic:hover{background:rgba(255,255,255,.1)}
}
@media print{#nx-chat{display:none}}
#nx-share .nx-pop{position:absolute;right:0;bottom:52px;width:290px;background:#fff;border-radius:14px;padding:12px;box-shadow:0 10px 40px rgba(0,0,0,.22)}
#nx-share .nx-pop[hidden]{display:none}
#nx-share .nx-copy{width:100%;padding:9px;border:1px solid #d2d2d7;border-radius:9px;background:#f5f5f7;font:inherit;cursor:pointer}
#nx-share .nx-or{margin:12px 2px 6px;color:#6e6e73;font-size:12px}
#nx-share .nx-q{width:100%;box-sizing:border-box;padding:8px 10px;border:1px solid #d2d2d7;border-radius:9px;font:inherit}
#nx-share .nx-list{max-height:230px;overflow:auto;margin-top:6px}
#nx-share .nx-list button{display:block;width:100%;text-align:left;padding:8px 10px;border:0;border-radius:8px;background:none;font:inherit;color:inherit;cursor:pointer}
#nx-share .nx-list button:hover{background:#f0f0f3}
#nx-share .nx-msg{margin-top:8px;font-size:12px;color:#6e6e73}
#nx-share .nx-msg:empty{display:none}
@media print{#nx-share{display:none}}
#nx-name{display:flex;flex-wrap:wrap;align-items:center;gap:8px;margin:0 0 18px;padding:10px 12px;border:1px solid rgba(94,92,230,.25);border-radius:14px;background:rgba(94,92,230,.06);font:14px/1.4 system-ui,-apple-system,"Segoe UI",sans-serif}
#nx-name .nxn-l{font-weight:600;color:#5e5ce6}
#nx-name .nxn-in{flex:1;min-width:180px;padding:8px 10px;border:1px solid #d2d2d7;border-radius:9px;font:inherit;background:#fff;color:#1d1d1f}
#nx-name button{border:0;border-radius:999px;padding:8px 14px;font:inherit;font-weight:600;cursor:pointer}
#nx-name .nxn-ok{background:#1d1d1f;color:#fff}
#nx-name button:disabled{opacity:.5;cursor:default}
#nx-name .nxn-msg{width:100%;font-size:12px;color:#6e6e73}
#nx-name .nxn-msg:empty{display:none}
@media (prefers-color-scheme:dark){#nx-name .nxn-in{background:#1c1c1e;color:#f5f5f7;border-color:#3a3a3c}#nx-name .nxn-ok{background:#f5f5f7;color:#1d1d1f}}
@media print{#nx-name{display:none}}
li.task .nx-assign{margin-left:8px;vertical-align:middle;background:#1d1d1f;color:#fff;border:0;border-radius:999px;padding:3px 11px;font:600 12px/1 system-ui,-apple-system,"Segoe UI",sans-serif;cursor:pointer;opacity:.85}
li.task .nx-assign:hover{opacity:1}
li.task .nx-assign:disabled{opacity:.6;cursor:default}
li.task .nx-assign.done{background:#34c759;opacity:1}
@media print{li.task .nx-assign{display:none}}
</style>
<script>(function(){
  var T = "__NIKXEL_TOKEN__", P = "http://127.0.0.1:47120/";
  var path = decodeURIComponent(location.pathname).replace(/^\/([A-Za-z]:)/, "$1");
  var root = document.getElementById("nx-share"), pop = root.querySelector(".nx-pop");
  var q = root.querySelector(".nx-q"), list = root.querySelector(".nx-list"), msg = root.querySelector(".nx-msg");
  function call(route, extra) {
    var p = new URLSearchParams(extra || {}); p.set("t", T); p.set("path", path);
    return fetch(P + route + "?" + p).then(function (r) { return r.json(); },
      function () { return { error: "Open Nikxel to share." }; });
  }
  function say(t) { msg.textContent = t || ""; }
  // A meeting page's task boxes are its .md's: a tick here is a tick in the Tasks tab, and the
  // other way round. Ticks once kept only in this browser are written to the file, once.
  var boxes = document.querySelectorAll('.task input[id^="task-"]');
  if (boxes.length) {
    var tkey = "nikxel:" + location.pathname, old = {};
    try { old = JSON.parse(localStorage.getItem(tkey) || "{}"); } catch (e) {}
    boxes.forEach(function (box) {
      var sendTick = function () {
        call("mtask", { i: box.id.slice(5), done: box.checked ? "1" : "0" }).then(function (r) {
          if (r && r.error) { box.checked = !box.checked; box.title = r.error === "Open Nikxel to share." ? "Open Nikxel to tick tasks." : r.error; }
        });
      };
      box.addEventListener("change", sendTick);
      if (old[box.id] === true && !box.checked) { box.checked = true; sendTick(); }
    });
    try { localStorage.removeItem(tkey); } catch (e) {}
  }
  var timer, asked = 0;
  function load() {
    var n = ++asked; say("Looking…");
    call("chats", { q: q.value.trim() }).then(function (r) {
      if (n !== asked) return;
      list.innerHTML = ""; say(r.error || (r.chats.length ? "" : "No chats found."));
      (r.chats || []).forEach(function (name) {
        var b = document.createElement("button"); b.type = "button"; b.textContent = name;
        b.onclick = function () {
          if (!confirm("Send " + name + " a link to this page on WhatsApp? Anyone with the link can open it.")) return;
          say("Sending to " + name + "…");
          call("send", { to: name }).then(function (r) { say(r.error || "Sent to " + name + " ✓"); });
        };
        list.appendChild(b);
      });
    });
  }
  // After Edit, watch the file and reload when the chat window changes it.
  // sessionStorage keeps the watch going across that reload.
  var v = 0;
  function watch() {
    call("version").then(function (r) {
      // No answer (Nikxel restarting): keep asking rather than give up.
      if (r.v && v && r.v !== v) { location.reload(); return; }
      if (r.v) v = r.v;
      setTimeout(watch, 2000);
    });
  }
  try { if (sessionStorage.getItem("nx-editing")) watch(); } catch (e) {}
  // Inline "tell Nikxel what to change" bar (replaces the old Edit dialog).
  // Talks to /edit over the same bridge; the chat log survives the reload that
  // shows each applied change, via sessionStorage.
  var chat = document.getElementById("nx-chat");
  if (chat) {
    document.body.classList.add("nx-has-chat");
    var clog = chat.querySelector(".nxc-log"), cmsgs = chat.querySelector(".nxc-msgs"), cin = chat.querySelector(".nxc-in");
    var csend = chat.querySelector(".nxc-send"), cmic = chat.querySelector(".nxc-mic");
    var cundo = chat.querySelector(".nxc-undo"), cclear = chat.querySelector(".nxc-clear"), LK = "nx-chatlog";
    var cbubble = function (role, text) {
      var d = document.createElement("div"); d.className = "nxc-msg " + (role === "me" ? "nxc-me" : "nxc-bot");
      d.textContent = text; cmsgs.appendChild(d); clog.hidden = false; clog.scrollTop = clog.scrollHeight; return d;
    };
    var cstore = function (role, text) { try { var a = JSON.parse(sessionStorage.getItem(LK) || "[]"); a.push([role, text]); sessionStorage.setItem(LK, JSON.stringify(a.slice(-20))); } catch (e) {} };
    try { JSON.parse(sessionStorage.getItem(LK) || "[]").forEach(function (m) { cbubble(m[0], m[1]); }); } catch (e) {}
    var cbusy = false, rec = false, cfiles = [], catt = chat.querySelector(".nxc-att");
    var csync = function () { csend.disabled = cbusy || (!cin.value.trim() && !cfiles.length); cin.disabled = cbusy; cmic.disabled = cbusy; if (catt) catt.disabled = cbusy; };
    var creload = function () { setTimeout(function () { location.reload(); }, 600); };
    var crun = function (text) {
      cbubble("me", text); cstore("me", text);
      var w = cbubble("bot", "…"); cbusy = true; csync();
      var ids = cfiles.map(function (f) { return f.id; }).join(","); cfiles = [];
      call("edit", ids ? { text: text, files: ids } : { text: text }).then(function (r) {
        var note = (r && (r.note || r.error)) || "Something went wrong.";
        w.textContent = note; cstore("bot", note); cbusy = false; csync();
        if (r && r.note) creload();   // applied — reload to show it; the log survives in sessionStorage
      });
    };
    // Files go with the next message; the summary agent reads their text.
    if (catt) catt.onclick = function () {
      if (cbusy) return; cbusy = true; csync();
      call("attach").then(function (r) {
        cbusy = false;
        ((r && r.files) || []).forEach(function (f) {
          if (f.id) { cfiles.push(f); cbubble("bot", "Attached " + f.name + ". Say what to do with it, or just send."); }
          else if (f.error) cbubble("bot", f.error);
        });
        if (r && r.error) cbubble("bot", r.error);
        csync(); cin.focus();
      });
    };
    chat.querySelector(".nxc-form").onsubmit = function (e) { e.preventDefault(); var t = cin.value.trim() || (cfiles.length ? "Update the summary with what I attached." : ""); if (!t || cbusy) return; cin.value = ""; csync(); crun(t); };
    cin.oninput = csync;
    cundo.onclick = function () {
      if (cbusy) return; cbusy = true; csync();
      call("edit", { undo: "1" }).then(function (r) {
        var note = (r && (r.note || r.error)) || "Nothing to undo."; cbubble("bot", note); cstore("bot", note);
        cbusy = false; csync(); if (r && r.note && r.note.indexOf("Nothing") < 0) creload();
      });
    };
    cclear.onclick = function () { cmsgs.innerHTML = ""; clog.hidden = true; try { sessionStorage.removeItem(LK); } catch (e) {} };
    // Voice: recorded and transcribed on-device by Nikxel (no audio leaves the machine).
    cmic.onclick = function () {
      if (cbusy) return;
      if (!rec) {
        call("mic", { do: "start" }).then(function (r) {
          if (r && r.ok) { rec = true; cmic.classList.add("rec"); cin.placeholder = "Listening… tap the mic to stop"; }
          else cbubble("bot", (r && r.error) || "Couldn't use the microphone.");
        });
        return;
      }
      rec = false; cmic.classList.remove("rec"); cin.placeholder = "Tell Nikxel what to change…";
      cbusy = true; csync();
      call("mic", { do: "stop" }).then(function (r) {
        cbusy = false; csync();
        var heard = (r && r.text) || "";
        if (heard) { cin.value = (cin.value ? cin.value + " " : "") + heard; cin.focus(); csync(); }
      });
    };
    csync();
    // On open: a quick hand-drawn arrow from the title down to the chat bar, so
    // people notice they can edit. Draws in, holds, fades out (~2.5s total).
    function cHint() {
      if (window.__nxCoach) return;   // a tour step is showing on this page
      try {
        var titleEl = document.querySelector(".date") || document.querySelector("h1") || document.querySelector("main");
        if (!titleEl) return;
        var tr = titleEl.getBoundingClientRect(), cr = chat.getBoundingClientRect(), NS = "http://www.w3.org/2000/svg";
        var sx = tr.left, sy = tr.bottom + 4, ex = cr.left + 26, ey = cr.top - 14;
        var leftX = Math.max(8, Math.min(sx, ex) - 90);    // bow well out into the left gutter
        var svg = document.createElementNS(NS, "svg");
        svg.setAttribute("width", innerWidth); svg.setAttribute("height", innerHeight);
        svg.style.cssText = "position:fixed;inset:0;z-index:97;pointer-events:none";
        svg.innerHTML = '<defs><marker id="nxc-ah" markerWidth="10" markerHeight="10" refX="6.5" refY="5" orient="auto"><path d="M0,0 L10,5 L0,10 z" fill="#5e5ce6"/></marker></defs>';
        var p = document.createElementNS(NS, "path");
        p.setAttribute("d", "M " + sx + " " + sy + " C " + leftX + " " + (sy + 50) + " " + leftX + " " + (ey - 70) + " " + ex + " " + ey);
        p.setAttribute("fill", "none"); p.setAttribute("stroke", "#5e5ce6"); p.setAttribute("stroke-width", "3");
        p.setAttribute("stroke-linecap", "round"); p.setAttribute("marker-end", "url(#nxc-ah)");
        svg.appendChild(p); document.body.appendChild(svg);
        var cap = document.createElement("div"); cap.textContent = "Edit anything here";
        cap.style.cssText = "position:fixed;left:" + ex + "px;top:" + (ey - 46) + "px;z-index:97;pointer-events:none;background:#5e5ce6;color:#fff;font:600 12px/1 system-ui,-apple-system,sans-serif;padding:6px 11px;border-radius:999px;white-space:nowrap;box-shadow:0 6px 20px rgba(94,92,230,.45)";
        document.body.appendChild(cap);
        var reduce = matchMedia("(prefers-reduced-motion: reduce)").matches, len = p.getTotalLength();
        p.style.strokeDasharray = len; p.style.strokeDashoffset = reduce ? 0 : len;
        if (!reduce) p.animate([{ strokeDashoffset: len }, { strokeDashoffset: 0 }], { duration: 850, fill: "forwards", easing: "ease-out" });
        cap.animate([{ opacity: 0, transform: "translateY(6px)" }, { opacity: 1, transform: "translateY(0)" }], { duration: 400, delay: reduce ? 0 : 500, fill: "both", easing: "ease-out" });
        setTimeout(function () {
          [svg, cap].forEach(function (el) { var f = el.animate([{ opacity: 1 }, { opacity: 0 }], { duration: 500, fill: "forwards" }); f.onfinish = function () { el.remove(); }; });
        }, 2500);
      } catch (e) {}
    }
    setTimeout(cHint, 500);   // let layout and fonts settle first
  }
  document.querySelectorAll("input.nx-todo").forEach(function (b) {
    b.disabled = false;
    b.onchange = function () {
      call("task", { i: b.getAttribute("data-i"), done: b.checked ? "1" : "0" }).then(function (r) {
        if (r.error) { b.checked = !b.checked; alert(r.error); }
      });
    };
  });
  root.querySelector(".nx-sharebtn").onclick = function () {
    pop.hidden = !pop.hidden; if (!pop.hidden) { q.focus(); load(); }
  };
  q.oninput = function () { clearTimeout(timer); timer = setTimeout(load, 500); };
  root.querySelector(".nx-copy").onclick = function () {
    say("Making the link…");
    call("copy").then(function (r) { say(r.error || "Link copied. Anyone with it can open this page, on a phone too."); });
  };
  document.addEventListener("click", function (e) { if (!root.contains(e.target)) pop.hidden = true; });

  // --- "Preview & share client summary": build the client-facing page from
  // this meeting's Client Summary section and open it (it has its own Share).
  var clientBtn = document.querySelector(".nx-client");
  if (clientBtn) clientBtn.onclick = function () {
    var old = clientBtn.textContent; clientBtn.disabled = true; clientBtn.textContent = "Preparing…";
    call("client").then(function (r) {
      clientBtn.disabled = false; clientBtn.textContent = old;
      if (r && r.url) window.open(r.url, "_blank");
      else alert((r && r.error) || "Couldn't build the client summary.");
    });
  };

  // A named summary ("<name> <stamp>.html") shows its name on the tab, not the heading's date.
  var named = /^(.+) \d{4}-\d\d-\d\d-\d{4,6}\.html$/.exec(path.split(/[\\/]/).pop());
  if (named) document.title = named[1];

  // --- A summary still named by its timestamp: Nikxel suggests a title on
  // the page; the user saves it as is or edits it first.
  var NK = "nx-named:" + path, kept = false;
  try { kept = !!localStorage.getItem(NK); } catch (e) {}
  if (/^\d{4}-\d\d-\d\d-\d{6}\.html$/.test(path.split(/[\\/]/).pop()) && !kept) {
    var nb = document.createElement("div"); nb.id = "nx-name";
    nb.innerHTML = '<span class="nxn-l">Name this file</span><input class="nxn-in" placeholder="Nikxel is thinking of a name…" disabled>'
      + '<button type="button" class="nxn-ok" disabled>Save name</button><span class="nxn-msg"></span>';
    var nmain = document.querySelector("main") || document.body; nmain.insertBefore(nb, nmain.firstChild);
    var nin = nb.querySelector(".nxn-in"), nok = nb.querySelector(".nxn-ok"), nmsg = nb.querySelector(".nxn-msg");
    call("name").then(function (r) {
      nin.disabled = nok.disabled = false; nin.placeholder = "Type a name";
      if (r.name) nin.value = r.name; else nmsg.textContent = r.error || "";
    });
    var nsave = function () {
      var v = nin.value.trim(); if (!v) { nin.focus(); return; }
      nok.disabled = true; nmsg.textContent = "Renaming…";
      call("name", { to: v }).then(function (r) {
        if (r.url) {
          location.replace(r.url);
          // Renamed on disk either way; if this page wasn't swapped for the new one, say so instead of hanging.
          setTimeout(function () { nin.disabled = true; nok.remove(); nmsg.textContent = "Renamed to \u201c" + v + "\u201d. It shows under that name in Library."; }, 2000);
          return;
        }
        nok.disabled = false; nmsg.textContent = r.error || "Couldn't rename.";
      });
    };
    nok.onclick = nsave;
    nin.onkeydown = function (e) { if (e.key === "Enter") nsave(); };
  }

  // A dropdown in the page's own look, shared by Push to dashboard and the daily Send bar.
  function el(tag, css, text) { var e = document.createElement(tag); if (css) e.style.cssText = css; if (text != null) e.textContent = text; return e; }
  if (!document.getElementById("nx-dd-css")) {
    var css = el("style"); css.id = "nx-dd-css";
    css.textContent = ".nx-dd{position:relative;display:inline-block}" +
      ".nx-dd>button{display:inline-flex;align-items:center;gap:8px;font:600 14px/1 var(--sans);padding:9px 12px;border-radius:10px;border:1px solid var(--line);background:var(--surface);color:var(--ink);cursor:pointer;max-width:240px}" +
      ".nx-dd>button span{overflow:hidden;text-overflow:ellipsis;white-space:nowrap}.nx-dd>button:after{content:'';border:4px solid transparent;border-top-color:currentColor;margin-top:4px;opacity:.6}" +
      ".nx-dd>button:disabled{opacity:.5;cursor:default}.nx-dd>button:focus-visible{outline:2px solid var(--ink);outline-offset:2px}" +
      ".nx-dd ul{position:absolute;z-index:50;left:0;top:calc(100% + 6px);min-width:100%;max-height:260px;overflow:auto;margin:0;padding:6px;list-style:none;background:var(--surface);color:var(--ink);border:1px solid var(--line);border-radius:12px;box-shadow:0 12px 36px rgba(0,0,0,.16)}" +
      ".nx-dd li{padding:8px 10px;border-radius:8px;font:500 14px/1.3 var(--sans);cursor:pointer;white-space:nowrap}" +
      ".nx-dd li:hover,.nx-dd li[aria-selected=true]{background:color-mix(in srgb,var(--ink) 8%,transparent)}.nx-dd li.on{font-weight:700}";
    document.head.appendChild(css);
  }
  function dropdown(label, empty) {
    var wrap = el("div"), btn = el("button"), list = el("ul"), items = [], value = "", onpick = null;
    wrap.className = "nx-dd"; btn.type = "button"; btn.setAttribute("aria-haspopup", "listbox"); btn.setAttribute("aria-label", label);
    list.setAttribute("role", "listbox"); list.hidden = true; btn.appendChild(el("span", "", empty));
    wrap.appendChild(btn); wrap.appendChild(list);
    function close() { list.hidden = true; btn.setAttribute("aria-expanded", "false"); }
    function draw() {
      list.innerHTML = "";
      items.forEach(function (it) {
        var li = el("li", "", it.name); li.setAttribute("role", "option"); if (it.id === value) li.className = "on";
        li.onclick = function () { set(it.id); close(); btn.focus(); if (onpick) onpick(it.id); };
        list.appendChild(li);
      });
    }
    function set(id) { value = id; var it = items.filter(function (x) { return x.id === id; })[0]; btn.firstChild.textContent = it ? it.name : empty; draw(); }
    btn.onclick = function () { if (list.hidden) { list.hidden = false; btn.setAttribute("aria-expanded", "true"); var on = list.querySelector(".on") || list.firstChild; if (on) on.scrollIntoView({ block: "nearest" }); } else close(); };
    btn.onkeydown = function (e) {
      if (e.key !== "ArrowDown" && e.key !== "ArrowUp") return;
      e.preventDefault(); var i = items.map(function (x) { return x.id; }).indexOf(value);
      var it = items[Math.max(0, Math.min(items.length - 1, i + (e.key === "ArrowDown" ? 1 : -1)))]; if (it && it.id !== value) { set(it.id); if (onpick) onpick(it.id); }
    };
    document.addEventListener("click", function (e) { if (!wrap.contains(e.target)) close(); });
    document.addEventListener("keydown", function (e) { if (e.key === "Escape") close(); });
    return { el: wrap, get value() { return value; }, set: set, disable: function (d) { btn.disabled = d; },
      items: function (xs, v, empty2) { items = xs; if (empty2) empty = empty2; set(v || ""); }, onpick: function (f) { onpick = f; },
      name: function () { var it = items.filter(function (x) { return x.id === value; })[0]; return it ? it.name : ""; } };
  }
  // --- "Push to dashboard": one click. Nikxel picks the project it thinks these minutes are
  // from (already pushed: where they went); the dropdown changes it. See what's sent shows exactly
  // what goes (the minutes minus the client summary).
  var projBtn = document.querySelector(".nx-project");
  if (projBtn) (function () {
    var box = projBtn.parentNode, note = box.querySelector("p");
    function el(tag, css, text) { var e = document.createElement(tag); if (css) e.style.cssText = css; if (text != null) e.textContent = text; return e; }
    var hhmm = function (s) { var d = new Date(s * 1000); return d.toLocaleDateString(undefined, { day: "numeric", month: "short" }) + ", " + ("0" + d.getHours()).slice(-2) + ":" + ("0" + d.getMinutes()).slice(-2); };
    projBtn.textContent = "Push to dashboard"; projBtn.disabled = true;
    if (note) note.textContent = "Finding your organizations…";
    call("projects").then(function (r) {
      if (!r || r.error) { if (note) note.textContent = (r && r.error) || "Couldn't reach Nikxel."; return; }
      if (!r.paired || !r.orgs || !r.orgs.length) { if (note) note.textContent = "Sign in to an organization first, under Organization in the Nikxel window."; return; }
      // First the organization, then a project in it.
      var orgPick = dropdown("Organization", "Pick an organization"), pick = dropdown("Project", "Pick a project");
      box.insertBefore(orgPick.el, projBtn); box.insertBefore(pick.el, projBtn);
      var peek = el("button", "border:0;background:none;color:var(--muted);font:500 13px var(--sans);text-decoration:underline;cursor:pointer;padding:0", "See what's sent");
      peek.type = "button"; box.insertBefore(peek, projBtn.nextSibling);
      function org() { return r.orgs.filter(function (o) { return o.id === orgPick.value; })[0]; }
      function status() {
        var o = org(), name = pick.name();
        projBtn.disabled = !pick.value;
        if (!note) return;
        if (!o) note.textContent = "Which organization is this meeting for?";
        else if (!o.projects.length) note.textContent = "You're not on any project in " + o.name + " yet. Make one under Organization → Projects.";
        else if (o.sent && o.sent.project === pick.value) note.textContent = "Pushed to " + (o.sent.name || name) + " in " + o.name + " on " + hhmm(o.sent.at) + " ✓ Push again to update it.";
        else if (pick.value && pick.value === o.suggested && o.why) note.textContent = "Suggested: " + o.why + " Not right? Pick another.";
        else note.textContent = pick.value ? "Sends these minutes to " + name + " in " + o.name + ", without the client summary or transcript." : "Which project in " + o.name + "?";
      }
      function showOrg() { var o = org(); pick.items(o ? o.projects : [], o && o.suggested, o && !o.projects.length ? "No projects yet" : "Pick a project"); pick.disable(!o || !o.projects.length); status(); }
      orgPick.items(r.orgs, r.org); orgPick.onpick(showOrg); pick.onpick(status);
      if (r.orgs.length === 1) orgPick.disable(true);
      showOrg();
      projBtn.onclick = function () {
        var o = org(); if (!o) return;
        projBtn.disabled = true; pick.disable(true); orgPick.disable(true); if (note) note.textContent = "Pushing…";
        call("share-project", { project: pick.value, org: o.id }).then(function (s) {
          projBtn.disabled = false; pick.disable(false); orgPick.disable(r.orgs.length === 1);
          if (s && s.ok) { o.sent = s.sent; status(); }
          else if (note) note.textContent = (s && s.error) || "Couldn't push it.";
        });
      };
      peek.onclick = function () {
        var dlg = el("dialog", "width:min(560px,calc(100vw - 32px));box-sizing:border-box;border:0;border-radius:16px;padding:20px;font:14px/1.45 system-ui,-apple-system,'Segoe UI',sans-serif;color:#1d1d1f;background:#fff;box-shadow:0 20px 60px rgba(0,0,0,.3)");
        dlg.onclose = function () { dlg.remove(); };
        dlg.appendChild(el("h3", "margin:0 0 10px;font-size:16px", "Exactly what's sent"));
        dlg.appendChild(el("pre", "max-height:60vh;overflow:auto;white-space:pre-wrap;margin:0 0 14px;padding:10px 12px;background:#f5f5f7;color:#1d1d1f;opacity:1;border-radius:10px;font:12px/1.5 ui-monospace,Menlo,Consolas,monospace", r.body));
        var close = el("button", "border:0;border-radius:10px;padding:9px 16px;font:600 14px/1 system-ui,-apple-system,'Segoe UI',sans-serif;cursor:pointer;background:#1d1d1f;color:#fff;float:right", "Close");
        close.type = "button"; close.onclick = function () { dlg.close(); }; dlg.appendChild(close);
        document.body.appendChild(dlg); dlg.showModal();
      };
    });
  })();

  // --- A What's new tour step on this page: the Nikxel window opened this meeting to show where
  // Push to dashboard is. Dims the rest, points at the bar, then Next hands the tour back.
  call("coach").then(function (r) {
    var st = r && r.step, target = document.querySelector(".nx-project");
    if (!st) return;
    target = target && target.closest(".client-cta");
    if (!target) return call("coach-done");
    window.__nxCoach = true;
    target.scrollIntoView({ block: "center" });
    var hole = document.createElement("div"), tip = document.createElement("div"), font = "system-ui,-apple-system,'Segoe UI',sans-serif";
    hole.style.cssText = "position:fixed;z-index:98;border-radius:18px;box-shadow:0 0 0 9999px rgba(10,12,16,.55);pointer-events:none";
    tip.style.cssText = "position:fixed;z-index:99;width:min(340px,calc(100vw - 32px));box-sizing:border-box;padding:16px 18px;border-radius:14px;background:#5e5ce6;color:#fff;font:14px/1.45 " + font + ";box-shadow:0 12px 40px rgba(0,0,0,.35)";
    var b = document.createElement("b"), p = document.createElement("p"), row = document.createElement("div"), n = document.createElement("span");
    b.style.cssText = "display:block;font-size:15px;margin-bottom:4px"; b.textContent = st.title;
    p.style.cssText = "margin:0 0 12px"; p.textContent = st.text;
    row.style.cssText = "display:flex;align-items:center;gap:14px"; n.style.cssText = "opacity:.8;font-size:12px;margin-right:auto"; n.textContent = st.n + " of " + st.of;
    row.appendChild(n); tip.append(b, p, row);
    function place() {
      var rc = target.getBoundingClientRect(), pad = 6;
      Object.assign(hole.style, { left: rc.left - pad + "px", top: rc.top - pad + "px", width: rc.width + pad * 2 + "px", height: rc.height + pad * 2 + "px" });
      var below = rc.bottom + 14 + tip.offsetHeight < innerHeight;
      tip.style.left = Math.max(16, Math.min(rc.left, innerWidth - tip.offsetWidth - 16)) + "px";
      tip.style.top = (below ? rc.bottom + 14 : Math.max(16, rc.top - tip.offsetHeight - 14)) + "px";
    }
    function button(label, primary, skip) {
      var x = document.createElement("button"); x.type = "button"; x.textContent = label;
      x.style.cssText = "border:0;cursor:pointer;font:600 13px " + font + ";border-radius:999px;" + (primary ? "padding:7px 16px;background:#fff;color:#3a38b8" : "padding:7px 0;background:none;color:#fff;text-decoration:underline");
      x.onclick = function () {
        hole.remove(); tip.remove(); removeEventListener("resize", place); removeEventListener("scroll", place, true);
        call("coach-done", skip ? { skip: "1" } : {});
      };
      row.appendChild(x);
    }
    if (!st.last) button("Skip", false, true);
    button(st.last ? "Done" : "Next", true, false);
    document.body.append(hole, tip); place(); setTimeout(place, 400);   // after the scroll settles
    addEventListener("resize", place); addEventListener("scroll", place, true);
  });

  // --- Daily page: cross out what stays private, pick the organization, then send the day to
  // its dashboard. What was crossed out comes back per org from <day>.sent.json.
  var bar = document.querySelector(".nx-send");
  if (bar) {
    var sendBtn = bar.querySelector("button"), sentMsg = bar.querySelector(".nx-sent"), dayOrgs = [], orgPick = null;
    var statsRow = bar.querySelector(".nx-stats"), statsBox = statsRow.querySelector("input");
    var hhmm = function (s) { var d = new Date(s * 1000); return ("0" + d.getHours()).slice(-2) + ":" + ("0" + d.getMinutes()).slice(-2); };
    var dayOrg = function () { return dayOrgs.filter(function (o) { return o.id === (orgPick ? orgPick.value : ""); })[0]; };
    // What this org got last time (or, never sent there, other companies' items unticked).
    function showOrg() {
      var o = dayOrg(); if (!o) return;
      sendBtn.textContent = "Send to " + o.name;
      var skipped = (o.sentAt ? o.skip : o.defaultSkip) || [];
      document.querySelectorAll("[data-id]").forEach(function (el) {
        var x = skipped.indexOf(el.getAttribute("data-id")) >= 0;
        el.classList.toggle("x", x);
        if (el === statsRow) statsBox.checked = !x;
      });
      sentMsg.textContent = o.sentAt ? "Sent " + hhmm(o.sentAt) : "";
    }
    call("dashboard-state").then(function (r) {
      if (!r || r.error || !r.orgs || !r.orgs.length) return;
      bar.hidden = false;
      dayOrgs = r.orgs;
      orgPick = dropdown("Organization", "Pick an organization");
      orgPick.items(r.orgs, r.org);
      orgPick.onpick(showOrg);
      // Last in the bar, so the preview's Send (the bar's first button) is still Send; shown before it.
      if (r.orgs.length > 1) {
        [sendBtn, bar.querySelector(".nx-prev"), sentMsg].forEach(function (x) { if (x) x.style.order = 2; });
        orgPick.el.style.order = 1; bar.appendChild(orgPick.el);
      }
      showOrg();
    });
    statsBox.onchange = function () { statsRow.classList.toggle("x", !statsBox.checked); };
    document.addEventListener("click", function (e) {
      if (bar.hidden || e.target.closest("a, input, button, .nx-dd")) return;
      var item = e.target.closest("[data-id]"); if (!item || item === statsRow) return;
      e.preventDefault();   // a click on a task's text crosses it out rather than ticking it
      item.classList.toggle("x");
    });
    sendBtn.onclick = function () {
      var o = dayOrg(); if (!o) return;
      var skip = [].map.call(document.querySelectorAll("[data-id].x"), function (el) { return el.getAttribute("data-id"); });
      sendBtn.disabled = true; sentMsg.textContent = "Sending…";
      call("dashboard", { skip: skip.join(","), profile: o.id }).then(function (r) {
        sendBtn.disabled = false;
        if (r && r.error) { sentMsg.textContent = r.error; return; }
        o.sentAt = Date.now() / 1000; o.skip = skip;
        sentMsg.textContent = "Sent ✓ " + hhmm(o.sentAt);
      });
    };
  }

  // --- One-click ERP "Assign" on each action item, when the ERP is
  // connected. Creates the task (title + matched assignee + due) and opens it
  // in this browser; the user sets the project and the rest in Odoo.
  call("erp").then(function (r) {
    if (!r || !r.connected) return;
    var mon = { jan:0,feb:1,mar:2,apr:3,may:4,jun:5,jul:6,aug:7,sep:8,oct:9,nov:10,dec:11 };
    function pad(n){ return (n<10?"0":"")+n; }
    function parseDue(t){
      var m=(t||"").match(/(\d{1,2})\s+([A-Za-z]{3})/); if(!m) return "";
      var mo=mon[m[2].toLowerCase()]; if(mo==null) return "";
      var d=new Date(), dt=new Date(d.getFullYear(),mo,parseInt(m[1],10));
      if(dt.getTime()<d.getTime()-30*864e5) dt.setFullYear(d.getFullYear()+1); // roll to next year if clearly past
      return dt.getFullYear()+"-"+pad(dt.getMonth()+1)+"-"+pad(dt.getDate());
    }
    document.querySelectorAll("li.task").forEach(function(li){
      var tEl=li.querySelector(".t"); if(!tEl) return;
      var title=tEl.textContent.trim();
      var whoEl=li.querySelector(".chip.who"), who="";
      if(whoEl){ var cl=whoEl.cloneNode(true), av=cl.querySelector(".av"); if(av)av.remove(); who=cl.textContent.trim(); }
      var dueEl=li.querySelector(".chip.due"), dueText=dueEl?dueEl.textContent.replace(/^Due\s*/,"").trim():"";
      var btn=document.createElement("button"); btn.type="button"; btn.className="nx-assign"; var lbl=r.label||"Assign in ERP"; btn.textContent=lbl;
      btn.onclick=function(e){
        e.preventDefault(); e.stopPropagation();
        if(btn.classList.contains("done")){ if(btn._url) window.open(btn._url,"_blank"); return; }
        if(btn.disabled) return;
        btn.textContent="Creating…"; btn.disabled=true;
        call("assign",{ title:title, who:who, due:parseDue(dueText), profile:r.profile||"" }).then(function(r){
          btn.disabled=false;
          if(r && r.url){ btn._url=r.url; btn.classList.add("done"); btn.textContent="Open in ERP ✓"; window.open(r.url,"_blank"); }
          else { btn.textContent=lbl; alert((r&&r.error)||"Couldn't create the task in ERP."); }
        });
      };
      (li.querySelector("label")||li).appendChild(btn);
    });
  });
})();</script><!--/nikxel-share-->`;
