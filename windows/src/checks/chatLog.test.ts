// The chat kept per day: an automation's tasks split out of its reply, the day's memory, Yes / No on a task.
import { test } from "node:test";
import * as assert from "node:assert/strict";
import * as fs from "fs";
import * as os from "os";
import * as path from "path";
import * as ChatLog from "../main/system/chatLog";

test("an automation's reply: the message keeps everything but its TASK lines, at most 5", () => {
  const s = ChatLog.splitTasks("3 mails need you:\n- Ravi: the invoice\nTASK: Reply to Ravi about the invoice\n- TASK: Send Asha the deck\nTASK:   \n");
  assert.equal(s.text, "3 mails need you:\n- Ravi: the invoice");
  assert.deepEqual(s.tasks, ["Reply to Ravi about the invoice", "Send Asha the deck"]);
  assert.equal(ChatLog.splitTasks(Array.from({ length: 8 }, (_, i) => `TASK: t${i}`).join("\n")).tasks.length, 5);
});

test("the day's memory: automation posts and turns, failed answers left out", () => {
  const h = ChatLog.history([{ who: "bot", text: "You have 2 open tasks", from: "Open tasks" }, { who: "me", text: "which is oldest?" },
    { who: "bot", text: "The invoice" }, { who: "me", text: "hm" }, { who: "bot", text: "⚠︎ failed", error: true }]);
  assert.equal(h.length, 2);
  assert.ok(h[0].q.includes("Open tasks"));
  assert.deepEqual(h[1], { q: "which is oldest?", a: "The invoice" });
});

test("today's file, listed; Yes gives the task once and is saved", () => {
  ChatLog.setDir(fs.mkdtempSync(path.join(os.tmpdir(), "cl-")));
  const day = ChatLog.day();
  ChatLog.append({ who: "bot", text: "Mail briefing", from: "Morning mail", tasks: ["Reply to Ravi"] });
  ChatLog.append({ who: "me", text: "thanks" });
  assert.equal(ChatLog.load(day).length, 2);
  assert.deepEqual(ChatLog.days(), [day]);
  assert.deepEqual(ChatLog.answer(day, 0, 0, true), { text: "Reply to Ravi", from: "Morning mail" });
  assert.equal(ChatLog.answer(day, 0, 0, true), null);
  assert.equal(ChatLog.load(day)[0].tasks[0].state, "added");
});

test("unread: only what Nikxel posted itself, since last seen", () => {
  const msgs = [{ who: "bot", text: "a", from: "Mail", t: 100 }, { who: "me", text: "q", t: 200 }, { who: "bot", text: "r", t: 210 }, { who: "bot", text: "b", from: "Tasks", t: 300 }];
  assert.equal(ChatLog.unread(msgs, 150), 1);
  assert.equal(ChatLog.unread(msgs, 0), 2);
  ChatLog.setDir(fs.mkdtempSync(path.join(os.tmpdir(), "cl-")));
  assert.equal(ChatLog.seen(), 0);
  ChatLog.markSeen();
  assert.ok(ChatLog.seen() > 0);
});
