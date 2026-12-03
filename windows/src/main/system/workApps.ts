import * as crypto from "crypto";
import { BrowserWindow, session } from "electron";
import { nikxelPath, readText, writeAtomic } from "../core/paths";
import { block, clean, mentioned, WorkApp } from "./workAppsCore";

/// Work apps: any web tool (CRM, ERP, tracker) the user signs in to once in a Nikxel window. When a question
/// or an automation names one, Nikxel opens its page out of sight, as the user, and reads what's on screen.
/// Read-only: nothing is clicked or typed. Each app keeps its own login in its own session partition.
/// Mirrors src/WorkApps.swift; the plain logic is in workAppsCore.ts.
const file = () => nikxelPath("workapps.json");
const partition = (a: WorkApp) => "persist:workapp-" + a.id;

export function all(): WorkApp[] {
  try { const a = JSON.parse(readText(file()) ?? "[]"); return Array.isArray(a) ? a : []; } catch { return []; }
}
function save(apps: WorkApp[]): void { writeAtomic(file(), JSON.stringify(apps)); }

export function add(name: string, url: string): WorkApp | null {
  const u = clean(url);
  if (!u) return null;
  const n = name.trim();
  const app = { id: crypto.randomUUID(), name: n ? n.slice(0, 60) : new URL(u).hostname, url: u };
  save([...all(), app]);
  return app;
}

/// Forgets the app and its login.
export function remove(id: string): void {
  const app = all().find(a => a.id === id);
  save(all().filter(a => a.id !== id));
  if (app) void session.fromPartition(partition(app)).clearStorageData();
}

/// A window on the app's page with its own login. The user signs in the way they always do and closes it.
export function signIn(app: WorkApp): void {
  const w = new BrowserWindow({ width: 1100, height: 760, title: `Sign in to ${app.name}, then close this window`,
    webPreferences: { partition: partition(app), sandbox: true, contextIsolation: true } });
  w.on("page-title-updated", e => e.preventDefault());   // keep the instruction in the title
  void w.loadURL(app.url);
}

/// The page's visible text, read out of sight with the app's login; null if it didn't load in time.
export function read(app: WorkApp, timeoutMs = 25_000): Promise<string | null> {
  return new Promise(resolve => {
    const w = new BrowserWindow({ show: false, width: 1280, height: 900,
      webPreferences: { partition: partition(app), sandbox: true, contextIsolation: true, backgroundThrottling: false } });
    let done = false;
    const finish = (text: string | null) => { if (done) return; done = true; resolve(text); if (!w.isDestroyed()) w.destroy(); };
    const timer = setTimeout(() => finish(null), timeoutMs);
    w.webContents.on("did-fail-load", (_e, _code, _desc, _url, mainFrame) => { if (mainFrame) { clearTimeout(timer); finish(null); } });
    w.webContents.on("did-finish-load", () => {
      // Give a web app a few seconds to draw before taking the text.
      setTimeout(() => {
        if (done || w.isDestroyed()) return;
        w.webContents.executeJavaScript("document.title + '\\n' + (document.body ? document.body.innerText : '')")
          .then(t => { clearTimeout(timer); finish(String(t)); }, () => { clearTimeout(timer); finish(null); });
      }, 4000);
    });
    void w.loadURL(app.url).catch(() => { clearTimeout(timer); finish(null); });
  });
}

/// The work apps a question names, read now, as blocks for the chat ("" when none).
export async function blocks(text: string): Promise<string> {
  const apps = mentioned(text, all());
  const texts = await Promise.all(apps.map(a => read(a)));
  return apps.map((a, i) => block(a, texts[i])).join("\n\n");
}
