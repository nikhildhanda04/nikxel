// /dashboard and /assign refuse a page opened under another profile; /dashboard-state carries the defaults.
import { test } from "node:test";
import * as assert from "node:assert/strict";
import * as fs from "fs";
import * as os from "os";
import * as path from "path";

test("PageShare: /dashboard and /assign need the active profile's id", async () => {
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
  assert.equal((await call("/dashboard", "&profile=PB")).error, "You switched profile. Reopen this page to send to Acme.");
  assert.match((await call("/dashboard", "")).error, /^You switched profile\./);
  assert.equal((await call("/assign", "&title=Do%20it&profile=PB")).error, "You switched profile. Reopen this page to assign in PA ERP.", "assign from another profile's page");
  assert.doesNotMatch((await call("/assign", "&title=Do%20it&profile=PA")).error ?? "", /^You switched profile\./, "the active profile's page passes the profile check");
});
