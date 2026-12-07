// /dashboard sends to the organization picked on the page (any signed in here); /dashboard-state lists them;
// /assign refuses a page opened under another profile.
import { test } from "node:test";
import * as assert from "node:assert/strict";
import * as fs from "fs";
import * as os from "os";
import * as path from "path";

test("PageShare: the day goes to the picked org; /assign needs the active profile's id", async () => {
  const home = fs.mkdtempSync(path.join(os.tmpdir(), "nikxel-ps-"));
  process.env.HOME = home; process.env.USERPROFILE = home; // before paths.ts reads os.homedir()
  fs.mkdirSync(path.join(home, ".nikxel"), { recursive: true });
  fs.writeFileSync(path.join(home, ".nikxel", "share_token"), "t".repeat(64));
  const daily = path.join(home, "Documents", "nikxel", "daily");
  fs.mkdirSync(daily, { recursive: true });
  fs.writeFileSync(path.join(daily, "2026-11-30.html"), "<html></html>");
  // eslint-disable-next-line @typescript-eslint/no-var-requires
  const PR = require("../main/system/profiles"), PS = require("../main/system/pageShare");
  PR.upsertProfile({ id: "PA", name: "PA", google: null, erp: "a.com", orgId: "o1", orgName: "Acme" });
  PR.setActive("PA");
  const call = (route: string, extra: string) => PS.handle(new URL(`http://x${route}?t=${"t".repeat(64)}&path=${encodeURIComponent(path.join(daily, "2026-11-30.html"))}${extra}`));
  PR.upsertProfile({ id: "PB", name: "PB", google: null, erp: null, orgId: "o2", orgName: "Beta" });
  PR.upsertProfile({ id: "PC", name: "PC", google: null, erp: null, orgId: "o3", orgName: "Gamma" });
  // eslint-disable-next-line @typescript-eslint/no-var-requires
  const CS = require("../main/system/cloudSync").CloudSync;
  for (const id of ["PA", "PB"]) { fs.mkdirSync(path.dirname(CS.tokenFile(id)), { recursive: true }); fs.writeFileSync(CS.tokenFile(id), "tok-" + id); }
  const st = await call("/dashboard-state", "");
  assert.deepEqual([st.paired, st.org, st.orgs.map((o: { id: string; name: string }) => o.id + ":" + o.name)], [true, "PA", ["PA:Acme", "PB:Beta"]], "every signed-in org, the open one first");
  const no = "Sign in to that organization first, under Organization in the Nikxel window.";
  assert.equal((await call("/dashboard", "&profile=PC")).error, no, "an org with no token here");
  assert.equal((await call("/dashboard", "")).error, no, "no org picked");
  assert.equal((await call("/assign", "&title=Do%20it&profile=PB")).error, "You switched profile. Reopen this page to assign in PA ERP.", "assign from another profile's page");
  assert.doesNotMatch((await call("/assign", "&title=Do%20it&profile=PA")).error ?? "", /^You switched profile\./, "the active profile's page passes the profile check");
});
