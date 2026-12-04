// Workspaces (profiles + CloudSync): the current one falls back to the most recently used, a 401 signs a workspace
// out, two workspaces on one org merge keeping its ERP and token, removing a workspace tells the server, and ERP
// disconnect / email removal never leave a workspace pointing at nothing. Port of checks/check_workspaces.swift.
import * as os from "os";
import * as fs from "fs";
import * as path from "path";
const home = fs.mkdtempSync(path.join(os.tmpdir(), "nikxel-ws-"));
process.env.HOME = home; process.env.USERPROFILE = home;
import { test } from "node:test";
import * as assert from "node:assert/strict";
import * as P from "../main/system/profiles";
import { CloudSync } from "../main/system/cloudSync";

test("workspaces", async () => {
  P.profileHome.dir = path.join(home, ".nikxel");
  const cloud = path.join(P.profileHome.dir, "cloud");
  fs.mkdirSync(cloud, { recursive: true });
  const tok = (id: string, t: string) => fs.writeFileSync(path.join(cloud, id), t);
  const ws = (id: string, org: string | null, erp: string | null = null, google: string | null = "a@x.com") =>
    P.upsertProfile({ id, name: "N", google, erp, orgId: org, orgName: org && "Org " + org });

  ws("f", "F", "erp.f"); ws("v", "V"); tok("f", "tf"); tok("v", "tv");
  P.setActive("v"); await new Promise(r => setTimeout(r, 5)); P.setActive("f");
  assert.equal(P.workspaceTitle(P.activeProfile()!), "Org F");
  assert.equal(P.workspaceTitle({ id: "x", name: "N" }), "Just me");

  CloudSync.signedOut("tv");
  assert.equal(P.allProfiles().find(x => x.id === "v")?.signedOut, "revoked", "a 401 signs that workspace out");
  P.setActive("v");
  assert.equal(CloudSync.token(), null, "a signed-out workspace has no token to use");
  P.setSignedOut("v", null); P.setActive("f");

  ws("f2", "F", null, "b@x.com"); tok("f2", "tf2"); P.setActive("f2");
  CloudSync.mergeDuplicates();
  assert.deepEqual(P.allProfiles().map(x => x.id).sort(), ["f", "v"], "duplicates on one org merge");
  assert.equal(P.activeProfile()?.id, "f"); assert.equal(CloudSync.token(), "tf");

  const sent: string[] = [];
  await CloudSync.removeWorkspace("f", async (p, _b, bearer) => { sent.push(`${p} ${bearer}`); return { status: 200, data: null }; });
  assert.deepEqual(sent, ["/api/device/logout tf"], "removing a workspace tells the server");
  assert.equal(P.activeProfile()?.id, "v", "the most recent one becomes current");

  ws("w", "W", "erp.f");
  P.unlinkERP("erp.f");
  assert.ok(P.allProfiles().every(x => !x.erp), "ERP disconnect leaves no workspace pointing at it");
  assert.deepEqual(P.usedBy("a@x.com").map(x => x.id).sort(), ["v", "w"]);
});
