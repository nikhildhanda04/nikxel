import Cocoa
import WebKit
import AVFoundation

/// The chat a single click on the avatar opens: no panel, just bubbles and a field floating beside it.
/// Ask about your last two weeks of meetings, days, notes and projects. Clicking the avatar again or Esc closes it, and forgets the conversation. Same page and behaviour as
/// windows/src/renderer/avatarChat.html; the mic records natively, as in EditChat.
final class AvatarChat: NSObject, NSWindowDelegate, WKScriptMessageHandler {
    private static var current: AvatarChat?

    static func toggle(near avatar: NSRect, pinnedTo parent: NSWindow, agent: MOMGenerator, recording: @escaping () -> Bool) {
        if let c = current { c.window.close(); return }
        let c = AvatarChat(agent: agent, recording: recording, near: avatar)
        current = c
        c.window.makeKeyAndOrderFront(nil)
        // Follows Nikxel when it moves, re-placed each time so it stays on the side with room and on screen.
        let start = parent.frame.origin
        c.moved = NotificationCenter.default.addObserver(forName: NSWindow.didMoveNotification, object: parent, queue: .main) { [weak c] _ in
            let o = parent.frame.origin
            c?.place(near: avatar.offsetBy(dx: o.x - start.x, dy: o.y - start.y))
        }
        c.window.makeFirstResponder(c.web)  // type and Esc at once, without clicking in first
    }

    /// Borderless panels can't take the keyboard unless they say so.
    private final class KeyPanel: NSPanel { override var canBecomeKey: Bool { true } }

    private let window: NSPanel
    private let web: WKWebView
    private let session: ChatSession
    private let recording: () -> Bool
    private var timer: Timer?
    private var hitTimer: Timer?
    private var moved: NSObjectProtocol?
    private var hits: [NSRect] = []  // page coordinates, top-left origin

    private init(agent: MOMGenerator, recording: @escaping () -> Bool, near avatar: NSRect) {
        self.session = ChatSession(agent: agent)
        self.recording = recording
        let (frame, flip) = AvatarChat.frame(near: avatar, size: NSSize(width: 340, height: 460))
        window = KeyPanel(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        let config = WKWebViewConfiguration()
        config.userContentController.addUserScript(WKUserScript(
            source: "var startRecording = \(recording()); var flip = \(flip);", injectionTime: .atDocumentStart, forMainFrameOnly: true))
        web = EditableWebView(frame: .zero, configuration: config)
        super.init()
        config.userContentController.add(self, name: "nx")

        window.level = .floating
        window.backgroundColor = .clear
        window.isOpaque = false
        window.hasShadow = false  // no panel: the bubbles and field carry their own shadows
        window.hidesOnDeactivate = false  // clicking elsewhere leaves it up
        window.isReleasedWhenClosed = false
        window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        window.delegate = self

        web.setValue(false, forKey: "drawsBackground")
        window.contentView = web
        window.ignoresMouseEvents = true  // until the page says where its bubbles are
        web.loadHTMLString(AvatarChat.page, baseURL: nil)

        // A recording can start or stop while the box is open; the mic follows it.
        timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            guard let self else { return }
            self.web.evaluateJavaScript("setRecording(\(self.recording()))")
        }
        // A clear window still swallows clicks, so it takes them only over what the page reported.
        hitTimer = Timer.scheduledTimer(withTimeInterval: 0.05, repeats: true) { [weak self] _ in
            guard let self else { return }
            let p = self.window.mouseLocationOutsideOfEventStream, h = self.window.frame.height
            let over = self.hits.contains { $0.contains(NSPoint(x: p.x, y: h - p.y)) }
            if self.window.ignoresMouseEvents == over { self.window.ignoresMouseEvents = !over }
        }
    }

    /// Beside the avatar on the side with room (right first), the field level with its bottom, kept on screen.
    /// flip: the box sits left of the avatar, so Nikxel's bubbles go on the right, next to it.
    private static func frame(near avatar: NSRect, size s: NSSize) -> (NSRect, Bool) {
        let scr = NSScreen.screens.first { $0.frame.intersects(avatar) } ?? NSScreen.main ?? NSScreen.screens[0]
        let v = scr.visibleFrame, gap: CGFloat = 4
        let right = v.maxX - avatar.maxX, left = avatar.minX - v.minX
        let flip = right < s.width + gap && left > right
        let x = min(max(flip ? avatar.minX - gap - s.width : avatar.maxX + gap, v.minX), v.maxX - s.width)
        let y = min(max(avatar.minY, v.minY), v.maxY - s.height)
        return (NSRect(origin: NSPoint(x: x, y: y), size: s), flip)
    }

    private func place(near avatar: NSRect) {
        let (f, flip) = AvatarChat.frame(near: avatar, size: window.frame.size)
        window.setFrame(f, display: true)
        web.evaluateJavaScript("document.body.classList.toggle('flip', \(flip))")
    }

    func windowWillClose(_ notification: Notification) {
        timer?.invalidate(); timer = nil
        hitTimer?.invalidate(); hitTimer = nil
        if let m = moved { NotificationCenter.default.removeObserver(m); moved = nil }
        session.stopMic()
        web.configuration.userContentController.removeScriptMessageHandler(forName: "nx")
        if AvatarChat.current === self { AvatarChat.current = nil }
    }

    /// The page asks with {type, id, text}; the answer goes back to nx.resolve(id, value).
    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        guard let body = message.body as? [String: Any], let type = body["type"] as? String else { return }
        let id = body["id"] as? Int ?? 0
        let text = body["text"] as? String ?? ""
        switch type {
        case "close":
            window.close()
        case "copy":
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(text, forType: .string)
        case "hit":
            hits = (body["rects"] as? [[Double]] ?? []).filter { $0.count == 4 }.map { NSRect(x: $0[0], y: $0[1], width: $0[2], height: $0[3]) }
        case "send":
            session.send(text) { [weak self] in self?.resolve(id, $0) }
        case "mic":
            session.mic(meeting: recording()) { [weak self] in self?.resolve(id, $0) }
        case "doc":
            // A document card's button: PDF, Word, or show the file. "" when done, else what went wrong.
            ChatFiles.open(text, as: body["as"] as? String ?? "pdf") { [weak self] in self?.resolve(id, $0 ?? "") }
        default:
            break
        }
    }

    private func resolve(_ id: Int, _ value: Any) {
        let json = (try? JSONSerialization.data(withJSONObject: [value])).flatMap { String(data: $0, encoding: .utf8) } ?? "[\"\"]"
        web.evaluateJavaScript("nx.resolve(\(id), \(json)[0])")
    }

    /// mdEsc(), md(): replies in a small, safe markdown subset. Also used by the
    /// Nikxel window's Chat section (DashboardPage).
    static let markdownJS = #"""
// A small, safe markdown subset so replies (bold, bullets, headings, code) read
// cleanly instead of showing raw ** and - . Everything is escaped first.
function mdEsc(s){return String(s).replace(/[&<>]/g,function(c){return {"&":"&amp;","<":"&lt;",">":"&gt;"}[c];});}
function mdInline(s){return mdEsc(s)
  .replace(/\*\*([^*]+)\*\*/g,"<strong>$1</strong>")
  .replace(/`([^`]+)`/g,"<code>$1</code>")
  .replace(/(^|[^*])\*([^*\n]+)\*/g,"$1<em>$2</em>");}
function md(text){
  var lines=String(text).split(/\r?\n/),out=[],list=null,para=[];
  function fp(){ if(para.length){ out.push("<p>"+para.join("<br>")+"</p>"); para=[]; } }
  function fl(){ if(list){ out.push("<"+list.t+">"+list.i.join("")+"</"+list.t+">"); list=null; } }
  for(var k=0;k<lines.length;k++){
    var t=lines[k].trim(), b=t.match(/^[-*]\s+(.*)/), o=t.match(/^\d+[.)]\s+(.*)/), h=t.match(/^#{1,6}\s+(.*)/);
    if(b){ fp(); if(!list||list.t!=="ul"){fl();list={t:"ul",i:[]};} list.i.push("<li>"+mdInline(b[1])+"</li>"); }
    else if(o){ fp(); if(!list||list.t!=="ol"){fl();list={t:"ol",i:[]};} list.i.push("<li>"+mdInline(o[1])+"</li>"); }
    else if(h){ fp(); fl(); out.push('<span class="h">'+mdInline(h[1])+"</span>"); }
    else if(t===""){ fp(); fl(); }
    else { fl(); para.push(mdInline(t)); }
  }
  fp(); fl(); return out.join("");
}
"""#

    /// Same markup and CSS as windows/src/renderer/avatarChat.html.
    private static let page = #"""
<!doctype html><html><head><meta charset="utf-8">
<style>
:root{--glass:rgba(255,255,255,.66);--rim:rgba(255,255,255,.85);--fg:#0d0d0d;--muted:rgba(60,60,67,.62);--me:rgba(32,32,34,.86);--me-fg:#fff;--line:rgba(0,0,0,.08);--go:#0d0d0d;--go-fg:#fff;--shade:0 6px 22px rgba(0,0,0,.16),0 1px 3px rgba(0,0,0,.08);color-scheme:light dark}
@media (prefers-color-scheme:dark){:root{--glass:rgba(38,38,42,.7);--rim:rgba(255,255,255,.14);--fg:#ececec;--muted:rgba(235,235,245,.55);--me:rgba(255,255,255,.88);--me-fg:#0d0d0d;--line:rgba(255,255,255,.1);--go:#ececec;--go-fg:#0d0d0d;--shade:0 6px 22px rgba(0,0,0,.45)}}
*{box-sizing:border-box}
html,body{height:100%;margin:0;background:transparent;overflow:hidden}
body{display:flex;flex-direction:column;padding:6px 10px 10px;color:var(--fg);font:13.5px/1.5 system-ui,-apple-system,"Segoe UI",sans-serif;-webkit-user-select:none;user-select:none}
#log{flex:1;min-height:0;overflow-y:auto;display:flex;flex-direction:column;gap:8px;padding:28px 4px 10px;scrollbar-width:none;-webkit-mask-image:linear-gradient(to bottom,transparent 0,#000 40px)}
#log::-webkit-scrollbar{display:none}
#log>:first-child{margin-top:auto}
.msg{max-width:86%;padding:8px 13px;border-radius:18px;white-space:pre-wrap;word-wrap:break-word;-webkit-user-select:text;user-select:text;animation:in .22s ease-out;box-shadow:var(--shade)}
.bot{align-self:flex-start;background:var(--glass);border:1px solid var(--rim);border-bottom-left-radius:6px}
.me{align-self:flex-end;background:var(--me);color:var(--me-fg);border-bottom-right-radius:6px}
.msg.md{white-space:normal}
.msg.md p{margin:0 0 6px}.msg.md p:last-child{margin:0}
.msg.md ul,.msg.md ol{margin:4px 0;padding-left:18px}.msg.md li{margin:2px 0}
.msg.md strong{font-weight:650}.msg.md em{font-style:italic}
.msg.md code{font-family:ui-monospace,SFMono-Regular,Menlo,monospace;font-size:12px;background:var(--line);padding:1px 4px;border-radius:4px}
.msg.md .h{display:block;font-weight:650;margin:5px 0 2px}.msg.md .h:first-child{margin-top:0}
body.flip .bot{align-self:flex-end;border-bottom-left-radius:18px;border-bottom-right-radius:6px}
body.flip .me{align-self:flex-start;border-bottom-right-radius:18px;border-bottom-left-radius:6px}
.bot.md{position:relative}
.cp{position:absolute;top:6px;right:8px;border:1px solid var(--rim);background:var(--glass);color:var(--muted);font:500 11px/1 system-ui,-apple-system,"Segoe UI",sans-serif;padding:4px 8px;border-radius:999px;cursor:pointer;opacity:0;transition:opacity .15s;box-shadow:var(--shade);-webkit-backdrop-filter:blur(12px);backdrop-filter:blur(12px)}
.bot.md:hover .cp,.cp:focus-visible{opacity:1}
.cp:hover{color:var(--fg)}
.doc{display:flex;align-items:center;gap:6px;margin-top:8px;padding-top:8px;border-top:1px solid var(--line)}
.doc span{flex:1;min-width:0;overflow:hidden;text-overflow:ellipsis;white-space:nowrap;font-weight:600}
.doc button{border:1px solid var(--rim);background:var(--glass);color:var(--fg);font:500 11.5px/1 system-ui,-apple-system,"Segoe UI",sans-serif;padding:5px 9px;border-radius:999px;cursor:pointer}
.doc button:hover{border-color:var(--muted)}
body.flip .cp{right:auto;left:8px}
.dots{display:inline-flex;gap:4px;padding:4px 0}
.dots i{width:6px;height:6px;border-radius:50%;background:var(--muted);animation:bob 1.1s infinite}
.dots i:nth-child(2){animation-delay:.15s}.dots i:nth-child(3){animation-delay:.3s}
.hint{color:var(--muted);font-size:11.5px;margin-left:6px}
@keyframes bob{0%,70%,100%{opacity:.3;transform:translateY(0)}35%{opacity:1;transform:translateY(-3px)}}
@keyframes in{from{opacity:0;transform:translateY(6px) scale(.98)}}
#offline{display:none;align-self:center;margin-bottom:6px;color:var(--muted);font-size:11px;padding:2px 9px;border-radius:999px;background:var(--glass);border:1px solid var(--rim)}
#offline.on{display:block}
form{flex:none;display:flex;align-items:center;gap:4px;padding:4px 4px 4px 15px;border:1px solid var(--rim);border-radius:999px;background:var(--glass);box-shadow:var(--shade)}
input{flex:1;min-width:0;border:0;outline:0;background:transparent;color:var(--fg);font:inherit;padding:6px 0}
input::placeholder{color:var(--muted)}
.icon{width:32px;height:32px;border-radius:50%;border:0;display:grid;place-items:center;cursor:pointer;background:transparent;color:var(--muted);transition:background .15s,opacity .15s,transform .1s;flex:none}
.icon:hover:not(:disabled){background:var(--line)}
.icon:active:not(:disabled){transform:scale(.94)}
.icon:disabled{opacity:.3;cursor:default}
.icon svg{width:16px;height:16px}
#send{background:var(--go);color:var(--go-fg)}
#send:hover:not(:disabled){background:var(--go);opacity:.85}
#mic.rec{background:#ff3b30;color:#fff;animation:pulse 1.3s infinite}
@keyframes pulse{0%{box-shadow:0 0 0 0 rgba(255,59,48,.55)}100%{box-shadow:0 0 0 10px rgba(255,59,48,0)}}
</style></head><body>
<div id="log"></div>
<span id="offline">projects offline</span>
<form id="f"><input id="input" placeholder="Ask about your meetings, days, projects…" autocomplete="off">
<button type="button" class="icon" id="mic" title="Tap, speak, tap again to send"><svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round"><rect x="9" y="2" width="6" height="12" rx="3"/><path d="M5 10a7 7 0 0 0 14 0M12 17v5"/></svg></button>
<button class="icon" id="send" title="Send"><svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2.4" stroke-linecap="round" stroke-linejoin="round"><path d="M12 19V5M5 12l7-7 7 7"/></svg></button></form>
<script>
var pending = {}, seq = 0;
window.nx = { resolve: function (id, v) { var f = pending[id]; delete pending[id]; if (f) f(v); } };
function ask(type, text) {
  return new Promise(function (r) { var id = ++seq; pending[id] = r; webkit.messageHandlers.nx.postMessage({ type: type, id: id, text: text || "" }); });
}
var api = {
  send: function (t) { return ask("send", t); },
  close: function () { webkit.messageHandlers.nx.postMessage({ type: "close" }); },
  copy: function (t) { webkit.messageHandlers.nx.postMessage({ type: "copy", text: t }); },
  micStart: function () { return ask("mic").then(function (r) { return r === "recording"; }); },
  micStop: function () { return ask("mic"); },
  hit: function (r) { webkit.messageHandlers.nx.postMessage({ type: "hit", rects: r }); },
  doc: function (p, as) { return new Promise(function (r) { var id = ++seq; pending[id] = r; webkit.messageHandlers.nx.postMessage({ type: "doc", id: id, text: p, as: as }); }); }
};
var flipped = typeof flip !== "undefined" && flip;
</script>
<script>
// Shared with windows/src/renderer/avatarChat.ts: everything below uses only `api`.
var log = document.getElementById("log"), input = document.getElementById("input");
var mic = document.getElementById("mic"), send = document.getElementById("send");
var busy = false, listening = false, meeting = false;
function sync() {
  input.disabled = busy || listening;
  mic.disabled = busy || (meeting && !listening);  // a listen already running can still be stopped
  mic.title = meeting ? "Recording — type instead" : "Tap, speak, tap again to send";
  send.disabled = busy || listening || !input.value.trim();
}
function setRecording(on) { if (on !== meeting) { meeting = on; sync(); } }
function bubble(cls, text) {
  var d = document.createElement("div"); d.className = "msg " + cls; d.textContent = text;
  log.appendChild(d); log.scrollTop = log.scrollHeight; return d;
}
function typing(label) {
  var d = bubble("bot", ""); d.innerHTML = '<span class="dots"><i></i><i></i><i></i></span>';
  var s = document.createElement("span"); s.className = "hint"; s.textContent = label; d.appendChild(s);
  return d;
}
\#(AvatarChat.markdownJS)
// A reply gets a Copy button (on hover) that copies its plain text.
function settle(d, text) {
  d.className = "msg bot md"; d.innerHTML = md(text);
  var b = document.createElement("button"); b.type = "button"; b.className = "cp"; b.textContent = "Copy";
  b.onclick = function () { api.copy(text); b.textContent = "Copied"; setTimeout(function () { b.textContent = "Copy"; }, 1200); };
  d.appendChild(b); log.scrollTop = log.scrollHeight;
}
// A document the reply made (ChatFiles): open it as a PDF or Word file, or show where it's saved.
function docs(d, list) {
  (list || []).forEach(function (f) {
    var c = document.createElement("div"); c.className = "doc";
    var n = document.createElement("span"); n.textContent = "📄 " + f.name; n.title = f.path; c.appendChild(n);
    [["pdf", "PDF"], ["word", "Word"], ["show", "Show"]].filter(function (k) { return k[0] !== "word" || !/\.html$/i.test(f.path); }).forEach(function (k) {
      var b = document.createElement("button"); b.type = "button"; b.textContent = k[1];
      b.onclick = function () { api.doc(f.path, k[0]).then(function (err) { if (err) bubble("bot", err); }); };
      c.appendChild(b);
    });
    d.appendChild(c);
  });
  log.scrollTop = log.scrollHeight;
}
// ↑ and ↓ in the field step through earlier questions, like a terminal.
var asked = [], back = 0;
input.addEventListener("keydown", function (e) {
  if ((e.key !== "ArrowUp" && e.key !== "ArrowDown") || !asked.length) return;
  if (e.key === "ArrowUp" && back === 0 && input.value) return;   // a draft isn't replaced
  e.preventDefault();
  back = Math.max(0, Math.min(asked.length, back + (e.key === "ArrowUp" ? 1 : -1)));
  input.value = back ? asked[asked.length - back] : ""; sync();
});
function run(text) {
  if (asked[asked.length - 1] !== text) asked.push(text);
  back = 0;
  bubble("me", text);
  var w = typing("thinking…"); busy = true; sync();
  api.send(text).then(function (r) {
    settle(w, r.text); docs(w, r.docs); document.getElementById("offline").classList.toggle("on", !!r.offline);
    if (r.error && !input.value) input.value = text;  // keep the question to try again
    busy = false; sync(); input.focus();
  });
}
document.getElementById("f").onsubmit = function (e) {
  e.preventDefault(); var t = input.value.trim(); if (!t || busy) return;
  input.value = ""; run(t);
};
input.oninput = sync;
// Only the bubbles and the field take clicks; the clear space around them passes through.
function report() {
  var L = log.getBoundingClientRect(), r = [];
  [].forEach.call(log.querySelectorAll(".msg"), function (e) {
    var b = e.getBoundingClientRect(), t = Math.max(b.top, L.top), u = Math.min(b.bottom, L.bottom);
    if (u > t) r.push([b.left, t, b.width, u - t]);
  });
  [document.getElementById("f"), document.getElementById("offline")].forEach(function (e) {
    var b = e.getBoundingClientRect(); if (b.height) r.push([b.left, b.top, b.width, b.height]);
  });
  api.hit(r);
}
new MutationObserver(report).observe(document.body, { childList: true, subtree: true, characterData: true, attributes: true });
log.onscroll = report; window.onresize = report;
if (flipped) document.body.classList.add("flip");
document.addEventListener("keydown", function (e) { if (e.key === "Escape") api.close(); });
mic.onclick = function () {
  if (!listening) {
    api.micStart().then(function (ok) {
      if (!ok) { bubble("bot", "Couldn't use the microphone."); return; }
      listening = true; mic.classList.add("rec"); input.placeholder = "Listening… tap the mic to send"; sync();
    });
    return;
  }
  listening = false; mic.classList.remove("rec"); input.placeholder = "Ask about your meetings, days, projects…";
  var w = typing("Listening back…"); busy = true; sync();
  api.micStop().then(function (text) {
    busy = false; sync();
    if (!text) { settle(w, "Didn't catch that."); return; }
    log.removeChild(w); run(text);
  });
};
bubble("bot hello", "Ask me anything from the last two weeks.");
setRecording(typeof startRecording !== "undefined" && startRecording);
sync(); input.focus();
</script></body></html>
"""#
}
