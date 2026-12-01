// Port of checks/check_chat_tasks.swift.
import { test } from "node:test";
import * as assert from "node:assert/strict";
import * as fs from "fs";
import * as os from "os";
import * as path from "path";
import * as ChatTasks from "../main/whatsapp/chatTasks";

test("ChatTasks: which messages, first list, parsing, store", () => {
  assert.equal(ChatTasks.candidate({ name: "Priya", preview: "You: sent it already" }), null);
  assert.equal(ChatTasks.candidate({ name: "Priya", preview: "ok thanks" }), null);
  assert.deepEqual(ChatTasks.candidate({ name: "Priya", preview: "can you send the deck" }), { contact: "Priya", text: "can you send the deck" });

  assert.deepEqual(ChatTasks.fresh([{ name: "A", preview: "old message here" }]), [], "the first list is what was already there");
  assert.deepEqual(ChatTasks.fresh([{ name: "A", preview: "old message here" }]), [], "unchanged");
  assert.deepEqual(ChatTasks.fresh([{ name: "A", preview: "please book the room" }]).map(c => c.name), ["A"], "a new message");

  assert.deepEqual(ChatTasks.parse("1 | Send the deck by Friday\nnoise\n3. | Book the room\n9 | out of range\n2 | NONE", 3),
    [{ index: 0, task: "Send the deck by Friday" }, { index: 2, task: "Book the room" }]);
  assert.deepEqual(ChatTasks.parse("NONE", 2), []);
  assert.deepEqual(ChatTasks.parse("1 | Join the call. (Not a task; already in call.)", 1), []);
  assert.ok(ChatTasks.prompt([{ contact: "Priya", text: "send it" }], "Sam").includes("1. [Priya] send it"));
  assert.deepEqual(ChatTasks.parse("2 | (deleted message, no task)", 2), []);
  assert.deepEqual(ChatTasks.parseDone("1 | Send it\nDONE | T2\ndone | t1\nDONE | T9\nDONE | 2", 2), [1, 0]);
  const open = [{ id: "x", contact: "Priya", text: "Send the deck", at: 0, done: false }];
  assert.ok(ChatTasks.prompt([{ contact: "Priya", text: "You: sent!" }], "Sam", open).includes("T1. [Priya] Send the deck"));
  assert.ok(!ChatTasks.prompt([{ contact: "Priya", text: "hi" }], "Sam").includes("DONE |"));

  const dir = fs.mkdtempSync(path.join(os.tmpdir(), "nikxel-ct-"));
  ChatTasks.setFile(path.join(dir, "chat-tasks.json"));
  assert.ok(ChatTasks.add("Priya", "Send the deck"));
  assert.ok(!ChatTasks.add("Priya", "send the deck"), "same contact, same task: once");
  assert.ok(ChatTasks.add("Ravi", "Send the deck"), "another contact's is its own");
  const id = ChatTasks.load()[0].id;
  assert.ok(ChatTasks.setDone(id, true) && ChatTasks.load()[0].done);
  assert.ok(!ChatTasks.setDone("gone", true));
  const d = ChatTasks.dicts()[0] as { md: string; mine: boolean; meeting: { id: string; title: string; date: string } };
  assert.equal(d.md, "chat:" + id);
  assert.equal(d.meeting.title, "WhatsApp · Priya");
  assert.equal(d.meeting.id, "");
  assert.match(d.meeting.date, /^\d{4}-\d\d-\d\d \d\d:\d\d$/);
  fs.rmSync(dir, { recursive: true, force: true });
});
