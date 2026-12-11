import { shell } from "electron";
import * as path from "path";
import { cblog } from "../core/diag";
import { Settings } from "../core/settings";
import { documentsRoot } from "../core/paths";
import { MOMError, MOMGenerator } from "../recording/momGenerator";
import { CAP, build, failureText, localBlocks, openTarget, projectBlocks, prompt, teamBlock, waLogBlock, waUnreadable } from "./chatContext";
import { WhatsAppActivityLogger } from "../whatsapp/whatsAppActivityLogger";
import * as SummaryLibrary from "./summaryLibrary";
import * as ChatLog from "./chatLog";
import * as WorkApps from "./workApps";
import { CloudSync } from "./cloudSync";
import * as ERP from "./erp";
import * as ChatTasks from "../whatsapp/chatTasks";
import { looksLikeReminder } from "./automation";
import { Automations } from "./automations";
import * as Attachments from "./attachments";
import * as ChatFiles from "./chatFiles";
import * as Slack from "./slack";
import { ChromeWhatsApp, WAMessage } from "../whatsapp/chromeWhatsApp";
import { ChatbotEngine } from "../whatsapp/chatbotEngine";
import * as WAChatMatch from "../whatsapp/waChatMatch";
import { DayLogger } from "./dayLogger";
import { MeetingDetector } from "../whatsapp/meetingDetector";
import { GoogleAuth } from "../google/googleAuth";
import * as Gmail from "../google/gmail";
import * as MailIntent from "../google/mailIntent";
import { activeProfile, allProfiles, workspaceTitle } from "./profiles";
import { inlineFallback } from "./selfKnowledge";

/// One conversation with Nikxel: what the avatar's floating chat runs (and, on
/// the Mac, the Nikxel window's Chat section). It reads the inbox and the project
/// feed once as it starts, WhatsApp again for each question (and opens any chat
/// the question names, waChatMatch.ts), then answers
/// from those, what Nikxel knows about the user, what's happening right now, and
/// the last two weeks of summaries (ChatContext). Mail commands and "make a task
/// to …" are handled here, never by the model. Port of src/ChatSession.swift;
/// the mic stays in avatarChat.ts, since Windows records in the renderer.

const root = () => path.join(documentsRoot(), "nikxel");

type MailOutcome = { kind: "none" } | { kind: "reply"; text: string } | { kind: "context"; text: string };

export class ChatSession {
  /// Today's thread so far (ChatLog), so the chat picks up where it left off; the last 20 turns.
  history: { q: string; a: string }[] = ChatLog.history(ChatLog.load(ChatLog.day())).slice(-20);
  private waSnapshot = "";   // the latest read of WhatsApp (unread, recent chats, open thread)
  private mailSnapshot = ""; // the inbox at open time, when Gmail is connected
  private knownMailIds = new Map<string, string>(); // id -> account, for what the chat has shown the model; labels only touch these
  private lastDraft: { id: string; account: string } | null = null; // what "send it" sends
  private pendingMove: { tasks: ERP.MoveTask[]; stage: string } | null = null;   // listed, waiting for a yes
  private pendingFix: { fixes: ERP.TaskFix[]; stage: string } | null = null;      // refused by the ERP, waiting for hours / MR links
  private files: string[] = [];              // what the user attached in this chat (attachments ids); in every answer's context
  private feed: { feed: any[]; offline: boolean } = { feed: [], offline: true };
  private teams: any[] = [];   // CloudSync.teams: everyone in the orgs where the user reads teammates' days
  private readonly ready: Promise<void>;

  constructor(readonly agent: MOMGenerator) {
    this.ready = Promise.all([
      CloudSync.projectFeed(CloudSync.getter(3000)).then(f => { this.feed = f; }).catch(() => {}),
      CloudSync.teams(CloudSync.getter(4000)).then(t => { this.teams = t; }).catch(() => {}),
      ChatSession.waContextBlock().then(s => { this.waSnapshot = s; }),
      this.mailContextBlock().then(s => { this.mailSnapshot = s; }),
    ]).then(() => {});
  }

  /// What this chat can see, for the window's context panel: [{name, detail, on}].
  /// Waits for the start-up reads.
  async sources(): Promise<{ name: string; detail: string; on: boolean }[]> {
    await this.ready;
    const local = localBlocks(root(), new Date());
    const count = (kind: string, one: string) => {
      const n = local.filter(b => b.kind === kind).length;
      return n === 0 ? "None in the last 14 days" : `${n} ${one}${n === 1 ? "" : "s"} from the last 14 days`;
    };
    const has = (kind: string) => local.some(b => b.kind === kind);
    const about = Settings.userContext.trim();
    const projects = projectBlocks(this.feed.feed);
    const waLive = !!this.waSnapshot && !this.waSnapshot.includes("can't be read live");
    return [
      { name: "About you", detail: about ? about.slice(0, 140) : "Nothing yet. Add it under You.", on: !!about },
      { name: "Right now", detail: "The app you're in and what you've done today.", on: DayLogger.current !== null },
      { name: "Meetings", detail: count("meeting", "set of minutes"), on: has("meeting") },
      { name: "Days", detail: count("daily", "day summary").replace("summarys", "summaries"), on: has("daily") },
      { name: "Notes", detail: count("note", "note"), on: has("note") },
      { name: "Projects", detail: this.feed.offline ? "Team dashboard not reachable." : `${new Set(projects.map(p => p.name)).size} projects on your team dashboard.`, on: !this.feed.offline && projects.length > 0 },
      { name: "Team", detail: this.teams.length ? this.teams.map(t => `${t.people.length} people in ${t.org}`).join(", ") + ", from the days they sent." : "Only owners, and roles that read teammates' days, see their team here.", on: this.teams.length > 0 },
      { name: "WhatsApp", detail: waLive ? "Unread, recent chats and the open thread." : "Can't read it live; I'll say why and use today's log.", on: waLive },
      { name: "Gmail", detail: this.mailSnapshot ? "Your inbox: search, draft, label, send." : (GoogleAuth.active?.isAuthorized ? "Reconnect Google to give me your mail." : "Connect Google to search, draft and tidy mail."), on: !!this.mailSnapshot },
      { name: "ERP", detail: ERP.isConnected() ? "I read its open tasks live; say “make a task to …” to create one, or “move … to In Progress”." : "Not connected.", on: ERP.isConnected() },
    ];
  }

  /// Answers `text` with {text, offline, error}. `attach` goes into the context
  /// only (an automation's meeting summary), so what it says can't be taken as a
  /// mail or ERP command. `automation`: an automation running, whose "remind me…"
  /// mustn't make another automation.
  /// `files`: newly attached ones (attachments ids), kept for the rest of this chat.
  async send(text: string, attach = "", automation = false, files: string[] = []): Promise<{ text: string; offline: boolean; error: boolean }> {
    for (const f of files) if (!this.files.includes(f)) this.files.push(f);
    const attached = [...this.files];
    // "open my latest meeting summary": opened here, never left to the model, which can only answer in words.
    const library = SummaryLibrary.scan(), i = attach || files.length ? null : openTarget(text, library);
    if (i !== null) {
      const e = library[i];
      // Required here: dashboardWindow imports this file.
      (require("./dashboardWindow") as typeof import("./dashboardWindow")).openSummary(e.file);
      const shelf = ({ meetings: "Meetings", daily: "Days", weekly: "Weeks", notes: "Notes" } as Record<string, string>)[e.kind] ?? "Library";
      const reply = `Opened “${e.title}” in the Nikxel window. You'll find it any time under Library → ${shelf}. It's saved only on this computer.`;
      this.history.push({ q: text, a: reply });
      if (!automation) { ChatLog.append({ who: "me", text }); ChatLog.append({ who: "bot", text: reply }); }
      return { text: reply, offline: false, error: false };
    }
    // An automation answers on its own, not as part of today's conversation.
    const history = automation ? [] : [...this.history], today = new Date();
    await this.ready;
    const { feed, offline } = this.feed;
    // WhatsApp as it is now, not as it was when the chat opened, plus
    // any chat the question names, opened and read in full.
    this.waSnapshot = await ChatSession.waContextBlock();
    const named = (await this.waNamedThreads(text)) ?? "";
    // `docs`: documents the answer made (chatFiles), shown as cards and remembered by path for a revision.
    const finish = (reply: string, answered: boolean, docs: string[] = []) => {
      if (answered) this.history.push({ q: text, a: reply + ChatLog.docsNote(docs) });
      // Kept in today's thread; an automation's own run is posted by Automations, once, as its result.
      if (!automation) { ChatLog.append({ who: "me", text }); ChatLog.append({ who: "bot", text: reply, docs, error: !answered }); }
      return { text: reply, offline, error: !answered, docs: docs.map(p => ({ name: path.basename(p, ".md"), path: p })) };
    };
    // What Nikxel has learned about the user (names, projects, people) goes first.
    // What Nikxel is doing right now and has done today (apps, code, agent asks),
    // then the WhatsApp read, then the written summaries/notes/projects.
    const live = DayLogger.current ? "### right now\n" + (await DayLogger.current.liveContextAsync(MeetingDetector.shared.isInMeeting)) : "";
    // Live connection state, so "is my Gmail connected?" isn't answered from old notes.
    const g = GoogleAuth.active, yn = (b: boolean) => b ? "connected" : "not connected";
    const status = "### connected right now (live; trust this over anything in older notes)\n" +
      `Google: ${yn(!!g?.isAuthorized)}; Gmail: ${yn(!!g?.isAuthorized && g.hasScope("https://www.googleapis.com/auth/gmail.modify"))}; ` +
      `Calendar: ${yn(!!g?.isAuthorized && g.hasScope("https://www.googleapis.com/auth/calendar.readonly"))}; ` +
      `WhatsApp: ${yn(Settings.whatsappConnected)}; WhatsApp auto-reply: ${Settings.botEnabled ? "on" : "off"}; ` +
      `Slack: ${yn(Slack.isConnected())}; ERP: ${yn(ERP.isConnected())}; Organization: ${yn(CloudSync.token() !== null)}` +
      `\nOrganizations you're in: ${allProfiles().filter(p => p.orgId).map(p => workspaceTitle(p) + (p.id === activeProfile()?.id ? " (open)" : "")).join(", ")}` +
      `\nWork apps (read when a question names one, or the CRM / ERP): ${WorkApps.all().map(a => a.name).join(", ") || "none"}` +
      (ERP.isConnected() ? "\nWith ERP connected, I read its open tasks live (below, when the question is about tasks) and I create a task when asked to make or draft one, and move tasks between stages when asked (I list them and wait for a yes; if the ERP wants time logged or an MR link first, I suggest them, ask, then log them and move it). Never say I can't reach the ERP." : "");
    // ERP tasks as they are now, when the question (or automation) is about them.
    const erp = ERP.asksAboutTasks(text) ? await ERP.openTasksBlockAll() : "";
    // Work apps the question (or automation) names, read now as the user sees them.
    const apps = await WorkApps.blocks(text);
    // What they attached comes first after who they are: it's what the question is usually about.
    const fileBlocks = attached.map(f => Attachments.block(f)).filter((b): b is string => !!b).join("\n\n");
    let context = [Settings.userContextBlock, fileBlocks, attach, live, status, teamBlock(this.teams), erp, apps, named, this.waSnapshot, this.mailSnapshot,
      build([...localBlocks(root(), today), ...projectBlocks(feed)], CAP)].filter(x => x).join("\n\n");
    // Mail: "send it", drafts and labels answer here; a search adds to the context.
    const m = await this.handleMail(text, context, history, today);
    if (m.kind === "reply") return finish(m.text, true);
    if (m.kind === "context") context += "\n\n" + m.text;
    // "remind me tomorrow to …" becomes a one-time automation, so it really happens.
    if (!automation && looksLikeReminder(text)) return finish(await Automations.remind(text, this.agent, attached), true);
    // "make a task to …" creates one in ERP, drafted from the same
    // meeting/WhatsApp/project context, then opens it to review.
    // "move my tasks to In Progress": listed first, moved on a yes.
    if (!automation) { const mv = await this.handleMove(text, context, today); if (mv !== null) return finish(mv, true); }
    // Not an ERP task (none connected, or "to-do" / "in Nikxel" said): it goes in the Tasks tab.
    if (!automation) { const own = ChatTasks.localRequest(text, ERP.isConnected()); if (own !== null) return finish(own, true); }
    if (ERP.looksLikeTaskRequest(text)) return finish(await ChatSession.makeERPTask(text, context, today, this.agent), true);
    try {
      // An automation writes more (an SOP, a follow-up email) and nobody's waiting on it.
      // The chat looks Nikxel and the user's files up itself (Claude Code); other AI tools get the description inlined.
      const lookup = !automation && Settings.connectedAgent === "claude";
      // "make a SOW from this": written in full on Sonnet, handed over as a file (chatFiles).
      const doc = !automation && ChatFiles.isDocumentTurn(text, history[history.length - 1]?.a);
      const ask = (look: boolean) => this.agent.runPrompt(prompt(context, history, doc ? text + "\n\n" + ChatFiles.instructions : text, today, look || automation ? "" : inlineFallback()),
        "chat", automation || doc ? "sonnet" : "haiku", automation ? 180 : doc ? 240 : 60, look);
      // A Claude Code too old for the lookup flags fails the run; answer the old way instead.
      const a = (lookup ? await ask(true).catch(() => ask(false)) : await ask(false)).trim();
      cblog(`ChatSession: ${context.length} chars of context, answered`);
      const made = ChatFiles.extract(a);
      return finish(made.text, true, made.files);
    } catch (e) {
      if (e instanceof MOMError && e.kind === "agentNotFound") return finish("Connect Claude in Settings to use chat.", false);
      cblog(`ChatSession: ${context.length} chars of context, failed — ${(e as Error).message}`);
      return finish("⚠︎ " + failureText((e as Error).message), false);
    }
  }

  private static isYes(t: string): boolean { return /^(yes|yep|yeah|y|ok(ay)?|sure|go ahead|do it|confirm(ed)?|move (them|it)|please do|log (it|them)|go)\b/i.test(t.trim()); }
  private static isNo(t: string): boolean { return /^(no|nope|cancel|stop|don'?t|never ?mind|leave (it|them))\b/i.test(t.trim()); }
  private static hours(h: number): string { return (Number.isInteger(h) ? String(h) : h.toFixed(1)) + "h"; }

  /// ERP stage moves, decided here and never by the model: nothing moves until the user says yes
  /// to the list, and time / MR links are only logged after they've seen them. null: not about a move.
  private async handleMove(text: string, context: string, today: Date): Promise<string | null> {
    const ask = (p: string, ms = 30) => this.agent.runPrompt(p, "erp-move", "haiku", ms).catch(() => "");
    const p = this.pendingFix;
    if (p) {
      if (ChatSession.isNo(text)) { this.pendingFix = null; return "Okay, I left them where they are."; }
      const answer = ChatSession.isYes(text) ? null : text;
      // Something else entirely (no hours, no link): drop it and answer that instead.
      this.pendingFix = null;
      if (answer !== null && !/\d|https?:\/\//.test(text)) return null;
      const fixes = answer === null ? p.fixes : ERP.parseFixes(await ask(ERP.fixPrompt(p.fixes, answer, "")), p.fixes);
      const done: string[] = [], left: ERP.TaskFix[] = [], lines: string[] = [];
      for (const f of fixes) {
        const why = await ERP.applyFix(f, p.stage, today);
        if (why) { left.push(f); lines.push(`- “${f.task.name}”: ${why}`); }
        else done.push(`- “${f.task.name}”` + (f.needsTime ? ` · logged ${ChatSession.hours(f.hours)}` : "") + (f.needsMR ? " · MR link set" : ""));
      }
      const out = done.length ? [`Moved to ${p.stage}:`, ...done] : [];
      if (left.length) { this.pendingFix = { fixes: left, stage: p.stage }; out.push("Still not moved:", ...lines, "Tell me what's missing and I'll try again."); }
      return out.join("\n");
    }
    const m = this.pendingMove;
    if (m) {
      this.pendingMove = null;
      if (ChatSession.isNo(text)) return "Okay, nothing moved.";
      if (ChatSession.isYes(text)) return this.runMoves(m.tasks, m.stage, context);
    }
    if (!ERP.looksLikeMoveRequest(text)) return null;
    if (!ERP.isConnected()) return "Connect your ERP under Connections in Nikxel first, then ask again.";
    if (!(await ERP.hasLiveSession())) return "Your ERP session has ended. Reconnect it under Connections in Nikxel, then try again.";
    const tasks = await ERP.movableTasks();
    if (!tasks.length) return `I couldn't read your ERP tasks just now: ${ERP.lastError}`;
    const plan = ERP.parseMove(await ask(await ERP.movePrompt(text, tasks)), tasks);
    if (!plan) return "I couldn't tell which tasks to move. Name them or the stage they're in, like “move my Assigned tasks to In Progress”.";
    this.pendingMove = plan;
    return `Move ${plan.tasks.length === 1 ? "this task" : `these ${plan.tasks.length} tasks`} to ${plan.stage}?\n` +
      plan.tasks.map(t => `- “${t.name}” (${t.project}, now ${t.stage})`).join("\n") + "\nSay “yes” to move them, or “no”.";
  }

  private async runMoves(tasks: ERP.MoveTask[], stage: string, context: string): Promise<string> {
    const moved: string[] = [], failed: string[] = [], blocked: ERP.TaskFix[] = [];
    for (const t of tasks) {
      const why = await ERP.moveTask(t, stage);
      if (!why) { moved.push(`- “${t.name}”`); continue; }
      const f = await ERP.fixFor(t, why);
      if (f) blocked.push(f); else failed.push(`- “${t.name}”: ${why}`);
    }
    const out = moved.length ? [`Moved to ${stage}:`, ...moved] : [];
    if (failed.length) out.push("Not moved:", ...failed);
    if (blocked.length) {
      const s = ERP.parseFixes(await this.agent.runPrompt(ERP.fixPrompt(blocked, null, context), "erp-move", "haiku", 45).catch(() => ""), blocked);
      this.pendingFix = { fixes: s, stage };
      out.push(`The ERP needs more before ${s.length === 1 ? "this one goes" : "these go"} to ${stage}:`, ...s.map(f =>
        `- “${f.task.name}”: ${f.reason}` +
        (f.needsTime ? "\n  Log: " + (f.hours > 0 ? `${ChatSession.hours(f.hours)}, “${f.note || f.task.name}”` : "how many hours?") : "") +
        (f.needsMR ? "\n  MR link: " + (f.mrLink || "send it to me") : "")), "Say “yes” to log these and move them, or tell me the right hours and MR link.");
    }
    return out.join("\n");
  }

  /// Draft an ERP task from the chat request plus context, create it, and open
  /// the record to review — the chat-side twin of the summary's Assign button.
  private static async makeERPTask(request: string, context: string, today: Date, agent: MOMGenerator): Promise<string> {
    if (!ERP.isConnected()) return "Connect your ERP under Connections in Nikxel first, then ask again.";
    if (!(await ERP.hasLiveSession())) return "Your ERP session has ended — reconnect it under Connections in Nikxel, then try again.";
    let draftReply: string; // context already carries the live activity + WhatsApp read
    try {
      draftReply = await agent.runPrompt(ERP.taskDraftPrompt(request, context, today), "erp-task", "haiku", 30);
    } catch (e) {
      if (e instanceof MOMError && e.kind === "agentNotFound") return "Connect Claude in Settings to use chat.";
      cblog(`ChatSession: ERP task draft failed — ${(e as Error).message}`);
      return "⚠︎ " + failureText((e as Error).message);
    }
    const draft = ERP.parseTaskDraft(draftReply);
    if (!draft) return "I couldn't turn that into a task. Try naming what to do, e.g. “make a task to send Piyush the invoice by Friday”.";
    const r = await ERP.createTaskFromDraft(draft);
    if (!r.url) return r.error ?? "ERP didn't create the task.";
    void shell.openExternal(r.url);
    // Names where it went: the profile (when there are several) and the ERP's host.
    let line = `Created “${draft.title}” in ${allProfiles().length > 1 ? (activeProfile()?.name ?? "") + " " : ""}ERP (${ERP.hostOf()})`;
    if (draft.assignee) line += ` · for ${draft.assignee}`;
    if (draft.reviewer) line += ` · reviewer ${draft.reviewer}`;
    if (draft.project) line += ` · ${draft.project}`;
    if (draft.due) line += ` · due ${draft.due}`;
    return line + ". Opening it so you can review and edit.";
  }

  /// Sending is decided here, never by the model: only "send it" for the draft this
  /// chat made. Everything else mail-like goes through the router.
  private async handleMail(text: string, context: string, history: { q: string; a: string }[], today: Date): Promise<MailOutcome> {
    const reply = (t: string): MailOutcome => ({ kind: "reply", text: t });
    if (MailIntent.isSendCommand(text)) {
      if (!this.lastDraft) return reply("There's no draft from this chat to send.");
      if (!(await Gmail.sendDraft(this.lastDraft.id, this.lastDraft.account))) return reply("Gmail didn't send it. The draft is still in your Drafts.");
      this.lastDraft = null;
      return reply("Sent.");
    }
    if (!MailIntent.looksLikeMail(text) || !GoogleAuth.all.some(g => g.isAuthorized)) return { kind: "none" };
    if (!Gmail.isReady()) return reply("Reconnect Google from the Nikxel menu to give me your mail.");
    let routed: string;
    try {
      routed = await this.agent.runPrompt(MailIntent.routerPrompt(text, context, history, today), "mail", "haiku", 30);
    } catch { return { kind: "none" }; }
    const a = MailIntent.parseAction(routed);
    switch (a.kind) {
      case "answer":
        return { kind: "none" };
      case "search": {
        const found = await Gmail.search(a.query);
        for (const m of found) this.knownMailIds.set(m.id, m.account);
        return { kind: "context", text: MailIntent.searchBlock(a.query, found, Gmail.accounts().length > 1) };
      }
      case "draft": {
        const replyAccount = a.draft.replyTo ? this.knownMailIds.get(a.draft.replyTo) : undefined;
        const original = a.draft.replyTo && replyAccount ? await Gmail.message(a.draft.replyTo, replyAccount) : null;
        const draft = { ...a.draft };
        if (original) {
          if (!draft.to) draft.to = original.from;
          if (!draft.subject) draft.subject = /^re:/i.test(original.subject) ? original.subject : `Re: ${original.subject}`;
        }
        if (!draft.to) return reply("Who should it go to? Give me a name from your mail or an address.");
        const account = MailIntent.draftAccount(original?.account, GoogleAuth.active?.email);
        if (!account) return reply(`${activeProfile()?.name ?? "This profile"} has no Google account yet. Connect one under Connections to draft new mail from it.`);
        const made = await Gmail.createDraft(draft, original, account);
        if (!made) return reply("Gmail didn't save the draft.");
        this.lastDraft = { id: made.draftId, account };
        void shell.openExternal(MailIntent.draftLink(account, made.messageId));
        return reply(`Draft from ${account} to ${draft.to} — “${draft.subject}”. Opened in Gmail; say “send it” to send.`);
      }
      case "label": {
        const known = a.ids.filter(id => this.knownMailIds.has(id));
        if (!known.length) return reply("I couldn't tell which emails you meant.");
        const byAccount = new Map<string, string[]>();
        for (const id of known) { const acc = this.knownMailIds.get(id)!; byAccount.set(acc, [...(byAccount.get(acc) ?? []), id]); }
        for (const [acc, list] of byAccount) {
          if (!(await Gmail.modify(list, a.op, acc))) return reply("Gmail didn't make that change.");
        }
        const verb = { archive: "Archived", read: "Marked read:", unread: "Marked unread:", star: "Starred" }[a.op];
        return reply(`${verb} ${known.length} email${known.length === 1 ? "" : "s"}.`);
      }
    }
  }

  /// The inbox at open time, when Gmail is connected; its ids go into knownMailIds.
  private async mailContextBlock(): Promise<string> {
    if (!Gmail.isReady()) return "";
    try {
      const { unread, recent } = await Gmail.inbox();
      for (const m of [...unread, ...recent]) this.knownMailIds.set(m.id, m.account);
      return MailIntent.contextBlock(unread, recent, Gmail.accounts().length > 1);
    } catch { return ""; }
  }

  /// A read of WhatsApp for the chat: who's waiting (unread), the recent chats,
  /// and the thread on screen in full — best-effort, no chat switching, only when
  /// WA is up and logged in. null when there's nothing.
  private static async waContextBlock(): Promise<string> {
    // When WhatsApp Web can't be read: why (so the chat can tell the user) and today's and
    // yesterday's logged chats, so "any asks in my recent chats?" isn't answered with nothing.
    const running = ChromeWhatsApp.window !== null;
    const loggedIn = running && await ChromeWhatsApp.isLoggedIn().catch(() => false);
    const live = loggedIn ? await ChatSession.waLiveBlock() : null;
    if (live) return live;
    const now = new Date();
    return waLogBlock([...WhatsAppActivityLogger.readLog("chats", new Date(now.getTime() - 86_400_000)), ...WhatsAppActivityLogger.readLog("chats", now)],
      waUnreadable(Settings.whatsappConnected, running, loggedIn));
  }

  private static async waLiveBlock(): Promise<string | null> {
    try {
      if (!(await ChromeWhatsApp.isLoggedIn())) return null;
      const parts: string[] = [];
      const unread = await ChromeWhatsApp.unreadChats();
      if (unread.length) parts.push("Unread (who's waiting on you):\n" + unread.slice(0, 15).map(c => `- ${c.name} (${c.unread}): ${c.preview.slice(0, 140)}`).join("\n"));
      const recent = await ChromeWhatsApp.allChatsPreview(25);
      if (recent.length) parts.push("Recent chats (newest first):\n" + recent.map(c => `- ${c.name}: ${c.preview.slice(0, 140)}`).join("\n"));
      // readThread (not readMessages) keeps direction, so each line is labelled by
      // who sent it — otherwise the chat can't tell your words from theirs.
      const thread = await ChromeWhatsApp.readThread();
      if (thread.length) {
        const who = (await ChromeWhatsApp.conversationHeader()) ?? "them";
        const lines = thread.slice(-14).map(m => `${m.outgoing ? "You" : m.sender || who}: ${m.text}`);
        parts.push(`Open thread with ${who} (each line is labelled with who sent it):\n` + lines.join("\n"));
      }
      if (!parts.length) return null;
      return "### whatsapp\n" + parts.join("\n\n");
    } catch { return null; }
  }

  /// The chats a question names, opened and read now: "what did Piyush say
  /// in the Nikxel group" reads the chats whose names share a word with it.
  /// Opening a chat marks it read in WhatsApp, as it would on the phone.
  /// Afterwards the chat that was open before is opened again.
  /// The chats the last question read: "and yesterday?" reads them again.
  private lastWANames: string[] = [];

  private async waNamedThreads(question: string): Promise<string | null> {
    try {
      if (!(await ChromeWhatsApp.isLoggedIn())) return null;
      const day = WAChatMatch.day(question);
      let names = WAChatMatch.named(question, (await ChromeWhatsApp.allChatsPreview(60)).map(c => c.name));
      if (!names.length && day) names = this.lastWANames;
      if (!names.length) return null;
      this.lastWANames = names;
      const when = (d: Date) => d.toLocaleString("en-IN", { day: "numeric", month: "short", hour: "numeric", minute: "2-digit" }) + " ";
      const parts: string[] = [];
      await ChatbotEngine.shared.withPollingHeld(async () => {
        const back = await ChromeWhatsApp.conversationHeader();
        for (const name of names) {
          if (!(await ChromeWhatsApp.clickChat(name)) || !(await ChromeWhatsApp.waitForMessages())) continue;
          // A day asked about: scroll back to it and read that day; else the latest 40.
          let thread: WAMessage[];
          if (day) {
            const end = new Date(day.getFullYear(), day.getMonth(), day.getDate() + 1);
            // Bubbles in a run carry no stamp: they take the one above.
            let last: Date | null = null;
            thread = (await ChromeWhatsApp.readBack(day)).map(m => ({ ...m, at: (last = m.at ?? last) }))
              .filter(m => m.at && m.at >= day && m.at < end);
          } else {
            thread = (await ChromeWhatsApp.readThread()).slice(-40);
          }
          if (!thread.length) continue;
          parts.push(`${name}, read just now (each line: when, who, what):\n` + thread.slice(-200).map(m =>
            `${m.at ? when(m.at) : ""}${m.outgoing ? "You" : m.sender || name}: ${m.text.slice(0, 500)}`).join("\n"));
        }
        if (back && !names.includes(back)) await ChromeWhatsApp.clickChat(back);
        return true;
      });
      cblog(`ChatSession: read ${parts.length} of ${names.length} WhatsApp chats the question named${day ? ` (back to ${day.toISOString()})` : ""}`);
      return parts.length ? "### whatsapp chats you asked about\n" + parts.join("\n\n") : null;
    } catch { return null; }
  }
}
