// Port of check_erp_multi.swift: one ERP login per host, per-host expiry, the day-summary source tag, per-host ERP facts.
import { test } from "node:test";
import * as assert from "node:assert/strict";
import * as fs from "fs";
import * as os from "os";
import * as path from "path";
import * as P from "../main/system/profiles";
import * as ERP from "../main/system/erp";
import { ErpContext } from "../main/system/erpContext";
import { DayLogger } from "../main/system/dayLogger";
import { CloudSync } from "../main/system/cloudSync";
import { DayPage } from "../main/system/dayPage";

test("ERP per host: hosts, explicit host, expiry, linkERP, source tag, facts", async () => {
  const d = path.join(fs.mkdtempSync(path.join(os.tmpdir(), "nikxel-em-")), ".nikxel");
  P.profileHome.dir = d;
  for (const [h, sid] of [["a.com", "sid-a"], ["b.com", "sid-b"]]) {
    fs.mkdirSync(path.join(d, "erp", h), { recursive: true });
    fs.writeFileSync(path.join(d, "erp", h, "session"), sid);
  }
  P.upsertProfile({ id: "p1", name: "P", google: null, erp: null, orgId: null, orgName: null });
  P.setActive("p1");

  assert.deepEqual(ERP.hosts(), ["a.com", "b.com"]);
  assert.equal(ERP.storedSession("b.com"), "sid-b");
  assert.equal(ERP.activeHost(), null);
  P.linkERP("a.com");
  assert.equal(ERP.activeHost(), "a.com");
  assert.equal(ERP.storedSession(), "sid-a", "resolution follows the active profile");
  P.linkERP("b.com");
  assert.equal(ERP.activeHost(), "a.com", "linkERP keeps an existing ERP");
  assert.equal(ERP.base("b.com"), "https://b.com");
  assert.equal(ERP.partition("b.com"), "persist:nikxel-erp-b.com");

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

  fs.rmSync(path.dirname(d), { recursive: true, force: true });
});
