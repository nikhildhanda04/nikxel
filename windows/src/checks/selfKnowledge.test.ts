// Port of check_self_knowledge.swift.
import { test } from "node:test";
import * as assert from "node:assert/strict";
import * as fs from "fs";
import * as os from "os";
import * as path from "path";
import { menuMarkdownFromItems, filesMarkdown, write, inlineFallback, setSelfDir } from "../main/system/selfKnowledge";

test("SelfKnowledge: menu walk, file map, atomic write, fallback", () => {
  const md = menuMarkdownFromItems([
    { label: "Open Nikxel…" },
    { label: "Profile", submenu: { items: [{ label: "Work" }] } },
    { type: "separator" },
    { label: "Secret", visible: false },
  ]);
  assert.equal(md, "- Open Nikxel…\n- Profile\n  - Work\n");

  const docs = path.join("C:", "Users", "a b", "Documents", "nikxel");
  const f = filesMarkdown(docs, path.join("C:", "Users", "a b", ".nikxel"));
  assert.ok(f.includes(path.join(docs, "meetings")) && f.includes(".transcript.txt") && f.includes("deleted"));

  const tmp = path.join(os.tmpdir(), `sk-${process.pid}-${Date.now()}`);
  assert.ok(write("W", "M", "P", "F", "N", tmp));
  for (const n of ["README.md", "window.md", "menus.md", "pages.md", "files.md", "whatsnew.md"]) assert.ok(fs.existsSync(path.join(tmp, n)), n);
  assert.ok(!fs.existsSync(tmp + ".tmp"));
  assert.ok(write("W2", "M", "P", "F", "N", tmp));
  assert.equal(fs.readFileSync(path.join(tmp, "window.md"), "utf8"), "W2");

  setSelfDir(tmp);
  const inline = inlineFallback();
  assert.ok(inline.includes("window.md") && inline.includes("W2"));
  setSelfDir(tmp + "-missing");
  assert.equal(inlineFallback(), "");
  fs.rmSync(tmp, { recursive: true, force: true });
});
