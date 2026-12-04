// Documents the chat makes (chatFiles): which asks are document requests, the file taken out of the reply and
// saved, a revision replacing it, safe file names, and that only files in the documents folder are opened.
import { test } from "node:test";
import * as assert from "node:assert/strict";
import * as fs from "fs";
import * as os from "os";
import * as path from "path";
import * as ChatFiles from "../main/system/chatFiles";

test("document requests", () => {
  assert.ok(ChatFiles.wantsDocument("make a SOW from this meeting summary"));
  assert.ok(ChatFiles.wantsDocument("Draft a proposal for Ali"));
  assert.ok(ChatFiles.wantsDocument("turn it into a PDF"));
  assert.ok(!ChatFiles.wantsDocument("what happened in the last POS call"));
  assert.ok(!ChatFiles.wantsDocument("make a task to call Ali"));
});

test("the document leaves the reply and is saved; a revision replaces it", async () => {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), "chatfiles-"));
  const r = ChatFiles.extract("Here's the SOW. Fill in the dates.\n\n<<<FILE: SOW – Produce POS.pdf>>>\n# Statement of Work\n\nScope: the POS.\n<<<END>>>\n", dir);
  assert.equal(r.text, "Here's the SOW. Fill in the dates.");
  assert.deepEqual(r.files, [path.join(dir, "SOW – Produce POS.md")]);
  assert.equal(fs.readFileSync(r.files[0], "utf8"), "# Statement of Work\n\nScope: the POS.\n");
  const again = ChatFiles.extract("<<<FILE: SOW – Produce POS>>>\n# Statement of Work v2\n<<<END>>>", dir);
  assert.deepEqual(again.files, r.files);
  assert.equal(again.text, "Here it is.");
  assert.ok(fs.readFileSync(r.files[0], "utf8").includes("v2"));
  assert.deepEqual(ChatFiles.extract("Just words.", dir).files, []);
  assert.equal(await ChatFiles.open(path.join(os.tmpdir(), "elsewhere.md"), "pdf", dir), "That file isn't there any more.");
});

test("a follow-up on a document stays one; a styled page saves as .html", () => {
  assert.ok(ChatFiles.isDocumentTurn("make it look like this file", "Here's the SOW.\n(Saved as C:\\x\\SOW.md.)"));
  assert.ok(!ChatFiles.isDocumentTurn("what's on today", "Two meetings."));
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), "chatfiles-"));
  const r = ChatFiles.extract("<<<FILE: Brief.html>>>\n<html><body><h1>Brief</h1></body></html>\n<<<END>>>", dir);
  assert.deepEqual(r.files, [path.join(dir, "Brief.html")]);
});

test("a styled page is PDF only: Word is declined", async () => {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), "chatfiles-"));
  const r = ChatFiles.extract("<<<FILE: Brief.html>>>\n<html><body><h1>Brief</h1></body></html>\n<<<END>>>", dir);
  assert.match((await ChatFiles.open(r.files[0], "word", dir)) ?? "", /PDF/);
});

test("safe file names", () => {
  assert.equal(ChatFiles.fileName("../../etc/passwd"), "etc passwd");
  assert.equal(ChatFiles.fileName("  "), "Document");
});
