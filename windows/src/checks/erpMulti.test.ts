// Port of check_erp_multi.swift: one ERP login per host, per-host expiry, the day-summary source tag, per-host ERP facts.
import * as os from "os";
import * as fs from "fs";
import * as path from "path";
// Settings and paths read the home dir at load, so point it at a temp dir before importing them.
const home = fs.mkdtempSync(path.join(os.tmpdir(), "nikxel-em-"));
process.env.HOME = home; process.env.USERPROFILE = home;
import { test } from "node:test";
import * as assert from "node:assert/strict";
import * as P from "../main/system/profiles";
import * as ERP from "../main/system/erp";
import { ErpContext } from "../main/system/erpContext";
import { DayLogger } from "../main/system/dayLogger";
import { CloudSync } from "../main/system/cloudSync";
import { Settings } from "../main/core/settings";
import { DayPage } from "../main/system/dayPage";

test("ERP per host: hosts, explicit host, expiry, linkERP, source tag, facts", async () => {
  const d = path.join(home, ".nikxel");
  P.profileHome.dir = d;
  for (const [h, sid] of [["a.com", "sid-a"], ["b.com", "sid-b"]]) {
    fs.mkdirSync(path.join(d, "erp", h), { recursive: true });
    fs.writeFileSync(path.join(d, "erp", h, "session"), sid);
  }
  P.upsertProfile({ id: "p1", name: "P", google: null, erp: null, orgId: null, orgName: null });
  P.setActive("p1");

  assert.deepEqual(ERP.hosts(), [], "hosts excludes dirs no profile references");
  assert.equal(ERP.storedSession("b.com"), "sid-b");
  assert.equal(ERP.activeHost(), null);
  // another org's profile, with no ERP of its own, doesn't borrow the fallback host's session.
  fs.mkdirSync(path.join(d, "erp", "erp.forklyft.in"), { recursive: true });
  fs.writeFileSync(path.join(d, "erp", "erp.forklyft.in", "session"), "sid-f");
  assert.ok(ERP.storedSession() === "" && !ERP.isConnected(), "no ERP on the profile, no session");
  assert.equal(ERP.storedSession("erp.forklyft.in"), "sid-f", "an explicit host still reads its own");
  P.setActiveERP("a.com");
  assert.equal(ERP.activeHost(), "a.com");
  assert.equal(ERP.storedSession(), "sid-a", "resolution follows the active profile");
  assert.deepEqual(ERP.hosts(), ["a.com"]);
  assert.equal(ERP.base("b.com"), "https://b.com");
  assert.equal(ERP.partition("b.com"), "persist:nikxel-erp-b.com");
  const sess = (h: string) => path.join(d, "erp", h, "session");
  const put = (h: string, v: string) => { fs.mkdirSync(path.join(d, "erp", h), { recursive: true }); fs.writeFileSync(sess(h), v); };
  // replace: kept while another profile references the old host, removed when none does.
  P.upsertProfile({ id: "p2", name: "Q", google: null, erp: "a.com", orgId: null, orgName: null });
  P.setActiveERP("b.com");
  assert.ok(ERP.activeHost() === "b.com" && fs.existsSync(sess("a.com")), "old host kept while referenced");
  P.setActiveERP("a.com"); P.removeProfile("p2"); P.setActiveERP("b.com");
  assert.ok(ERP.activeHost() === "b.com" && !fs.existsSync(path.join(d, "erp", "a.com")), "unreferenced old host dir removed");
  put("a.com", "sid-a"); put("b.com", "sid-b"); P.setActiveERP("a.com"); put("b.com", "sid-b");

  // an older build's session in settings moves in once, to the active host; an existing file wins.
  Settings.erpSession = "legacy-1";
  assert.equal(ERP.storedSession("b.com"), "sid-b");
  assert.equal(fs.readFileSync(sess("a.com"), "utf8"), "sid-a", "existing file unchanged");
  assert.equal(Settings.erpSession, "", "setting cleared");
  fs.rmSync(sess("a.com"));
  Settings.erpSession = "legacy-2";
  assert.equal(ERP.storedSession(), "legacy-2");
  assert.equal(fs.readFileSync(sess("a.com"), "utf8"), "legacy-2");
  if (process.platform !== "win32") assert.equal(fs.statSync(sess("a.com")).mode & 0o777, 0o600);
  assert.equal(Settings.erpSession, "");

  ERP.markDisconnected("b.com");
  assert.ok(!fs.existsSync(path.join(d, "erp", "b.com", "session")) && fs.existsSync(path.join(d, "erp", "a.com", "session")), "expiry for b deletes only b's session");
  assert.deepEqual(ERP.hosts(), ["a.com"]);
  ERP.disconnect();
  assert.ok(!fs.existsSync(path.join(d, "erp", "a.com", "session")), "disconnect forgets the resolved host");

  // the source tag.
  const t = { name: "Fix login", project: "Web", stage: "Doing", deadline: "" };
  const sec = DayLogger.erpTasksSection([{ host: "a.com", task: t }, { host: "b.com", task: t }]);
  assert.ok(sec.includes("— Doing {@erp:a.com}\n") && sec.includes("{@erp:b.com}\n"));
  const md = "## What you worked on\n- Coded\n\n## ERP tasks\n- [[Web]] Fix login — Doing {@erp:a.com}\n";
  assert.ok(CloudSync.dayItems(md).items.some(i => i.what === "Fix login — Doing"), "the tag is not part of an item's what");
  assert.ok(!DayPage.html(md, null, false, true).includes("{@erp"), "the daily page doesn't show the tag");

  // ErpContext per host.
  ErpContext.setFacts("A facts", "a.com"); ErpContext.setFacts("B facts", "b.com");
  assert.equal(ErpContext.facts("a.com"), "A facts");
  const ib = ErpContext.injectedBlock;
  assert.ok(ib.includes("A facts") && ib.includes("B facts") && ib.includes("### b.com"));
  assert.equal(await ERP.openTasksBlockAll(5), "", "no sessions, no open-tasks block");

  fs.rmSync(home, { recursive: true, force: true });
});
