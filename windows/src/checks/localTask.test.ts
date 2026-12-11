// A task asked for in the chat goes in the Tasks tab: what it says, and when it's the ERP's instead.
// Mirrors ChatTasks.taskText / localRequest in src/ChatTasks.swift.
import * as os from "os";
import * as fs from "fs";
import * as path from "path";
const home = fs.mkdtempSync(path.join(os.tmpdir(), "nikxel-localtask-"));
process.env.HOME = home; process.env.USERPROFILE = home;
import { test } from "node:test";
import * as assert from "node:assert/strict";
import { taskText, localRequest, load } from "../main/whatsapp/chatTasks";

test("what the task says", () => {
  assert.equal(taskText("make a task to send Piyush the invoice by Friday"), "Send Piyush the invoice by Friday");
  assert.equal(taskText("add a to-do: call Sam in Nikxel"), "Call Sam");
  assert.equal(taskText("create a task in nikxel only to renew the domain"), "Renew the domain");
  assert.equal(taskText("I want you to create a to-do in nikxel only"), null);
  assert.equal(taskText("create the task in task section in nikxel"), null);
});

test("Nikxel's own task, or the ERP's", () => {
  assert.equal(localRequest("create an ERP task to chase the vendor", false), null);
  assert.equal(localRequest("make a task to chase the vendor", true), null, "ERP connected and nothing says Nikxel: the ERP's");
  assert.match(localRequest("make a task to chase the vendor", false)!, /^Added to your Tasks/);
  assert.match(localRequest("add a to-do to book flights", true)!, /^Added to your Tasks/);
  assert.match(localRequest("create a task in nikxel only", false)!, /^What should the task say/);
  assert.match(localRequest("make a task to chase the vendor", false)!, /^That's already/);
  assert.equal(load().filter(t => t.contact === "Nikxel · You").length, 2);
});
