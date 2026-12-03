// The Nikxel window's page (from src/DashboardPage.swift) is one big script: a function declared twice
// silently replaces the first. That's how the People tab stopped opening (the org chart's personCard won).
import { test } from "node:test";
import * as assert from "node:assert/strict";
import * as fs from "fs";
import * as path from "path";

test("the dashboard page declares each function once", () => {
  const html = fs.readFileSync(path.join(__dirname, "..", "renderer", "dashboard.html"), "utf8");
  const seen = new Set<string>(), twice: string[] = [];
  for (const m of html.matchAll(/^function (\w+)\(/gm)) { if (seen.has(m[1])) twice.push(m[1]); seen.add(m[1]); }
  assert.deepEqual(twice, []);
});
