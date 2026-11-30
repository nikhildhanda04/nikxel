import { ChildProcess } from "child_process";
import { spawnProcess, killTree } from "../core/proc";
import { diag } from "../core/diag";

/// The global hook behind the typing animation, in its own small PowerShell process rather than
/// inside Nikxel. uiohook-napi hooked the mouse too and handed every mouse move (up to 1000 a
/// second) to Nikxel's main thread; this hands over only "a key went down" and left-button
/// presses, never which key. The hook thread only queues; a separate thread writes, so a slow
/// reader can never hold up the user's keyboard or mouse. The process exits when its stdin closes
/// (Nikxel quit or crashed).
const CS = String.raw`
using System;
using System.Collections.Concurrent;
using System.Diagnostics;
using System.Runtime.InteropServices;
using System.Threading;
public static class NxHook {
  delegate IntPtr Proc(int n, IntPtr w, IntPtr l);
  [DllImport("user32.dll")] static extern IntPtr SetWindowsHookEx(int id, Proc fn, IntPtr mod, uint tid);
  [DllImport("user32.dll")] static extern IntPtr CallNextHookEx(IntPtr h, int n, IntPtr w, IntPtr l);
  [DllImport("user32.dll")] static extern int GetMessage(out MSG m, IntPtr h, uint a, uint b);
  [DllImport("kernel32.dll")] static extern IntPtr GetModuleHandle(string n);
  [StructLayout(LayoutKind.Sequential)] struct MSG { public IntPtr h; public uint msg; public IntPtr w; public IntPtr l; public uint t; public int x; public int y; }
  static Proc keys, mouse;
  static readonly BlockingCollection<string> q = new BlockingCollection<string>(256);
  public static void Run() {
    new Thread(() => { foreach (var s in q.GetConsumingEnumerable()) { Console.Out.WriteLine(s); Console.Out.Flush(); } }) { IsBackground = true }.Start();
    new Thread(() => { while (Console.In.ReadLine() != null) { } Environment.Exit(0); }) { IsBackground = true }.Start();
    IntPtr mod = GetModuleHandle(Process.GetCurrentProcess().MainModule.ModuleName);
    keys = (n, w, l) => { if (n >= 0 && (w == (IntPtr)0x100 || w == (IntPtr)0x104)) q.TryAdd("k"); return CallNextHookEx(IntPtr.Zero, n, w, l); };
    mouse = (n, w, l) => { if (n >= 0) { if (w == (IntPtr)0x201) q.TryAdd("d"); else if (w == (IntPtr)0x202) q.TryAdd("u"); } return CallNextHookEx(IntPtr.Zero, n, w, l); };
    SetWindowsHookEx(13, keys, mod, 0);
    SetWindowsHookEx(14, mouse, mod, 0);
    MSG m;
    while (GetMessage(out m, IntPtr.Zero, 0, 0) > 0) { }
  }
}
`;

/// Starts the hook; `on` gets "k" per key press, "d"/"u" for the left button. Returns a stop function,
/// or null when it couldn't start (then there's no typing animation, nothing else breaks).
export function startKeyHook(on: (ev: "k" | "d" | "u") => void): (() => void) | null {
  const script = "Add-Type -TypeDefinition @'\n" + CS + "\n'@\n[NxHook]::Run()\n";
  let child: ChildProcess;
  try {
    child = spawnProcess("powershell.exe",
      ["-NoProfile", "-NonInteractive", "-ExecutionPolicy", "Bypass", "-EncodedCommand", Buffer.from(script, "utf16le").toString("base64")],
      { stdio: ["pipe", "pipe", "pipe"] });
  } catch (e) {
    diag("input", `key hook didn't start: ${e}`);
    return null;
  }
  let buf = "";
  child.stdout?.setEncoding("utf8");
  child.stdout?.on("data", (d: string) => {
    buf += d;
    let i: number;
    while ((i = buf.indexOf("\n")) >= 0) {
      const ev = buf.slice(0, i).trim();
      buf = buf.slice(i + 1);
      if (ev === "k" || ev === "d" || ev === "u") on(ev);
    }
  });
  child.stderr?.on("data", (d: Buffer) => diag("input", `key hook: ${String(d).slice(0, 200)}`));
  child.stdin?.on("error", () => { /* gone */ });
  child.on("exit", code => diag("input", `key hook exited (${code})`));
  return () => { try { child.stdin?.end(); } catch { /* gone */ } killTree(child); };
}
