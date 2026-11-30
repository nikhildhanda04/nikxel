// Port of check_meeting_account.swift: the account line, note -> profile routing, per-org sent/shared records.
import { test } from "node:test";
import * as assert from "node:assert/strict";
import * as fs from "fs";
import * as os from "os";
import * as path from "path";
import * as P from "../main/system/profiles";
import { GoogleSync } from "../main/google/googleSync";
import * as OrgRecord from "../main/system/orgRecord";

test("meetingAccount + profileForNote", () => {
  const d = path.join(fs.mkdtempSync(path.join(os.tmpdir(), "nikxel-ma-")), ".nikxel");
  fs.mkdirSync(d, { recursive: true });
  P.profileHome.dir = d;
  P.upsertProfile({ id: "a", name: "Personal", google: "a@x.com" });
  P.upsertProfile({ id: "b", name: "Nikxel", google: "hi@nikxel.ai" });
  P.setActive("a");

  assert.equal(GoogleSync.meetingAccount("# Standup\naccount: hi@nikxel.ai\n[Google Meet] Joined: A\n"), "hi@nikxel.ai");
  assert.equal(GoogleSync.meetingAccount("account: hi@nikxel.ai\n\n[Google Meet] Joined: A"), "hi@nikxel.ai");
  assert.equal(GoogleSync.meetingAccount("# Standup\nno line here\n"), null);
  assert.equal(GoogleSync.profileForNote("# S\naccount: hi@nikxel.ai\n")?.id, "b");
  assert.equal(GoogleSync.profileForNote("# S\n")?.id, "a");
  assert.equal(GoogleSync.profileForNote("# S\n", "account: hi@nikxel.ai\n\nhello")?.id, "b");
  assert.equal(GoogleSync.profileForNote("# S\naccount: gone@x.com\n")?.id, "a");
  assert.equal(GoogleSync.profileForNote("# S\n", "[Google Meet] Joined: A\n\nThem: account: hi@nikxel.ai\n")?.id, "a", "an account: said in the transcript body is not the header");
});

test("OrgRecord: old shape belongs to the migrated org; writing keeps the others", () => {
  const read = OrgRecord.parse('{"skip":["x"],"sentAt":1}', "o1");
  assert.deepEqual(read, { o1: { skip: ["x"], sentAt: 1 } });
  const two = OrgRecord.setting(read, "o2", { skip: [], sentAt: 2 });
  assert.equal(two.o1.sentAt, 1); assert.equal(two.o2.sentAt, 2);
  assert.deepEqual(Object.keys(OrgRecord.parse(JSON.stringify(two), "zzz")).sort(), ["o1", "o2"]);
  assert.deepEqual(OrgRecord.parse(null, "o1"), {});

  const f = path.join(fs.mkdtempSync(path.join(os.tmpdir(), "nikxel-or-")), "m.shared.json");
  fs.writeFileSync(f, '{"skip":["x"],"sentAt":1}');
  OrgRecord.write(f, OrgRecord.unknown, OrgRecord.unknown, { project: "p" });
  assert.deepEqual(OrgRecord.read(f, "_", "_"), { project: "p" });
});
