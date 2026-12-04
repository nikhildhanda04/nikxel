// A person renamed on one page ("Shakil" -> "Shakeel") is remembered as a correction, and the People
// list shows them once, under the right name, with every task. Port of check_dashboard_data.swift's case.
import * as os from "os";
import * as fs from "fs";
import * as path from "path";
// Paths read the home dir at load, so point it at a temp dir before importing them.
const home = fs.mkdtempSync(path.join(os.tmpdir(), "nikxel-pr-"));
process.env.HOME = home; process.env.USERPROFILE = home;
import { test } from "node:test";
import * as assert from "node:assert/strict";
import { TwinProfile } from "../main/system/twinProfile";
import * as DashboardData from "../main/system/dashboardData";

test("a renamed person is one person everywhere", () => {
  TwinProfile.addCorrection("Speaker 2", "Ali");
  TwinProfile.addCorrection("Shakil", "Shakeel");
  TwinProfile.addCorrection("shakil", "Someone else");
  assert.deepEqual(TwinProfile.corrections().map(c => c.wrong), ["Shakil"], "a name is kept once; a speaker label isn't");
  const lib = ["Shakil", "Shakeel"].map((who, i) => {
    const f = path.join(home, `m${i}.md`);
    fs.writeFileSync(f, `# Meeting\n\n## Attendees\n- ${who}: dev\n\n## Action Items\n- [ ] **Fix ${i}** — Owner: ${who} — Due: Friday\n`);
    return { kind: "meetings", title: `M${i}`, date: `2026-12-0${i + 1}`, snippet: "", file: f } as any;
  });
  const ppl = DashboardData.tasksAndPeople(lib).people;
  assert.equal(ppl.length, 1);
  assert.equal(ppl[0].name, "Shakeel");
  assert.equal(ppl[0].theirs.length, 2);
});
