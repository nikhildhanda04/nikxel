// The chat moving ERP tasks between stages: which messages count as a move, and that
// only tasks it was shown can be picked, and hours / links the model returns are sane.
import { test } from "node:test";
import * as assert from "node:assert/strict";
import { looksLikeMoveRequest, parseMove, parseFixes, MoveTask, TaskFix } from "../main/system/erp";

const t = (id: number): MoveTask => ({ id, name: `T${id}`, projectID: 1, project: "P", stage: "Assigned", who: "Nikhil" });

test("move requests", () => {
  for (const s of ["can you change from assigned to inprogess", "move my ERP tasks from assigned to testing", "change it to In Progress", "mark the lease task as delivered", "move them to MR review", "Move the one in progress task, the profile page driving license task, to the two specifications stage."])
    assert.ok(looksLikeMoveRequest(s), s);
  assert.ok(looksLikeMoveRequest("move my tasks from assigned to in progress"));
  for (const s of ["what tasks are in testing?", "make a task to send the invoice", "send it", "add Ravi to the project"])
    assert.ok(!looksLikeMoveRequest(s), s);
});

test("parseMove keeps only ids it was shown", () => {
  const p = parseMove('```json\n{"ids": [2, 99], "stage": "In Progress"}\n```', [t(1), t(2)]);
  assert.deepEqual(p, { tasks: [t(2)], stage: "In Progress" });
  assert.equal(parseMove('{"ids": [99], "stage": "Testing"}', [t(1)]), null);
  assert.equal(parseMove('{"ids": [1], "stage": ""}', [t(1)]), null);
  assert.equal(parseMove("sorry", [t(1)]), null);
});

test("parseFixes fills hours and real links only", () => {
  const f: TaskFix = { task: t(1), reason: "Log time and add MR link", needsTime: true, needsMR: true, hours: 0, note: "", mrLink: "" };
  const [a] = parseFixes('{"fixes":[{"id":1,"hours":2.5,"note":"Reports","mr_link":"https://git.example/mr/4"}]}', [f]);
  assert.equal(a.hours, 2.5); assert.equal(a.note, "Reports"); assert.equal(a.mrLink, "https://git.example/mr/4");
  const [b] = parseFixes('{"fixes":[{"id":1,"hours":40,"mr_link":"none"}]}', [f]);
  assert.equal(b.hours, 0); assert.equal(b.mrLink, "");
});
