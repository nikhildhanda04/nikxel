// The chat's team section: everyone in each org, their projects, sent days and measured time; who sent nothing says so.
// Mirrors check_team_context.swift.
import * as os from "os";
import * as fs from "fs";
import * as path from "path";
const home = fs.mkdtempSync(path.join(os.tmpdir(), "nikxel-team-"));
process.env.HOME = home; process.env.USERPROFILE = home;
import { test } from "node:test";
import * as assert from "node:assert/strict";
import { teamBlock } from "../main/system/chatContext";
import { CloudSync } from "../main/system/cloudSync";
import * as P from "../main/system/profiles";

const team = { org: "Forklyft", days: 14, people: [
  { name: "Piyush", email: "p@f.in", role: "member", projects: ["POS", "ERP"], last_sent: "2026-12-06", days: [
    { date: "2026-12-06", headline: "Shipped POS sync", stats: { coding: 150, computer: 330, messages: 40 }, items: [{ what: "Fixed sync", project: "POS", minutes: 90 }, { what: "Standup", project: "", minutes: 0 }] },
    { date: "2026-12-05", headline: "", stats: { coding: 30 }, items: [] }] },
  { name: "", email: "prince@f.in", role: "admin", projects: [], last_sent: "2026-11-20", days: [] },
  { name: "Shakil", email: "s@f.in", role: "member", projects: ["POS"], last_sent: null, days: [] }] };

test("teamBlock: people, projects, days, totals, and who sent nothing", () => {
  const b = teamBlock([team]);
  assert.ok(b.startsWith("### team: Forklyft (everyone in this organization"));
  assert.ok(b.includes("**Piyush** (p@f.in, member) · projects: POS, ERP · sent 2 days · 3h coding, 5h 30m at the computer, 40 messages"), b);
  assert.ok(b.includes("- 2026-12-06 · 2h 30m coding, 5h 30m at the computer, 40 messages: Shipped POS sync"));
  assert.ok(b.includes("  - [POS] Fixed sync (1h 30m)\n  - Standup\n- 2026-12-05 · 30m coding\n"));
  assert.ok(b.includes("**prince@f.in** (prince@f.in, admin) · projects: none · sent no day in this window (last sent 2026-11-20)"), "no name: the email");
  assert.ok(b.includes("**Shakil** (s@f.in, member) · projects: POS · sent no day in this window (never sent one)"));
  assert.equal(teamBlock([]), "");
});

test("CloudSync.teams: every signed-in org with a token; refused ones left out", async () => {
  P.profileHome.dir = path.join(home, ".nikxel");
  for (const [id, org] of [["A", "o1"], ["B", "o2"], ["C", null], ["D", "o4"]] as const) P.upsertProfile({ id, name: "N", google: null, erp: null, orgId: org, orgName: org });
  for (const id of ["A", "B", "C"]) { fs.mkdirSync(path.dirname(CloudSync.tokenFile(id)), { recursive: true }); fs.writeFileSync(CloudSync.tokenFile(id), "tok-" + id); }
  const asked: string[] = [];
  const t = await CloudSync.teams(async (p, bearer) => { asked.push(`${p} ${bearer}`); return bearer === "tok-A" ? team : null; });
  assert.deepEqual(asked, ["/api/device/team?days=14 tok-A", "/api/device/team?days=14 tok-B"], "no org or no token: not asked");
  assert.deepEqual(t.map(x => x.org), ["Forklyft"]);
  fs.rmSync(home, { recursive: true, force: true });
});
