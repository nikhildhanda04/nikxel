import { test } from "node:test";
import * as assert from "node:assert/strict";
import { inviteToken } from "../main/core/invite";

test("inviteToken: only a nikxel://join link's hex token", () => {
  const t = "a".repeat(48);
  assert.equal(inviteToken(["C:\\Nikxel.exe", "--flag", `nikxel://join?token=${t}`]), t);
  assert.equal(inviteToken([`nikxel://join/?x=1&token=${t.toUpperCase()}`]), t);
  assert.equal(inviteToken([`nikxel://join?token=${t}&evil=1`]), t);
  assert.equal(inviteToken(["nikxel://join?token=short"]), null);
  assert.equal(inviteToken([`nikxel://other?token=${t}`]), null);
  assert.equal(inviteToken([`https://x.com/?token=${t}`]), null);
});
