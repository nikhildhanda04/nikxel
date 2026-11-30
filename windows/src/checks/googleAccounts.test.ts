// Port of check_google_accounts.swift: id_token email, account cache, file listing, auth URL.
import { test } from "node:test";
import * as assert from "node:assert/strict";
import * as fs from "fs";
import * as os from "os";
import * as path from "path";
import * as P from "../main/system/profiles";
import { GoogleAuth } from "../main/google/googleAuth";

const jwt = (payload: string) => `eyJhbGciOiJub25lIn0.${Buffer.from(payload).toString("base64url")}.sig`;

test("GoogleAuth: email from id_token", () => {
  assert.equal(GoogleAuth.emailFromIDToken(jwt('{"email":"Hi@Nikxel.ai"}')), "hi@nikxel.ai");
  assert.equal(GoogleAuth.emailFromIDToken("garbage"), null);
  assert.equal(GoogleAuth.emailFromIDToken(jwt('{"sub":"1"}')), null);
});

test("GoogleAuth: accounts are cached and read their own file", () => {
  const d = path.join(fs.mkdtempSync(path.join(os.tmpdir(), "nikxel-ga-")), ".nikxel");
  fs.mkdirSync(path.join(d, "google"), { recursive: true });
  for (const e of ["a@x.com", "b@y.com"]) fs.writeFileSync(path.join(d, "google", `${e}.json`), JSON.stringify({ refresh_token: `r-${e}` }));
  P.profileHome.dir = d;
  assert.deepEqual(GoogleAuth.all.map(a => a.email).sort(), ["a@x.com", "b@y.com"]);
  assert.equal(GoogleAuth.account("a@x.com"), GoogleAuth.account("a@x.com"));
  assert.ok(GoogleAuth.account("a@x.com").isAuthorized);
  assert.ok(!GoogleAuth.account("c@z.com").isAuthorized);
});

test("GoogleAuth: auth URL prompt and login_hint", () => {
  const q = (selectAccount: boolean, loginHint?: string) =>
    new URL(GoogleAuth.authURL({ clientId: "cid", redirect: "http://127.0.0.1:1/callback", challenge: "ch", selectAccount, state: "st", loginHint })).searchParams;
  assert.equal(q(true).get("prompt"), "select_account consent");
  assert.equal(q(false).get("prompt"), "consent");
  assert.equal(q(false).get("login_hint"), null);
  assert.equal(q(false, "a@x.com").get("login_hint"), "a@x.com");
  assert.deepEqual([q(true).get("client_id"), q(true).get("code_challenge"), q(true).get("state")], ["cid", "ch", "st"]);
});

test("GoogleAuth: link to active profile; reconnect keeps the cached instance", () => {
  const d = path.join(fs.mkdtempSync(path.join(os.tmpdir(), "nikxel-ga-")), ".nikxel");
  fs.mkdirSync(path.join(d, "google"), { recursive: true });
  P.profileHome.dir = d;
  P.upsertProfile({ id: "p1", name: "Personal", google: null });
  P.setActive("p1");
  const act = () => GoogleAuth.active;
  assert.equal(act(), null);
  P.linkGoogle("n@x.com");
  assert.equal(act()?.email, "n@x.com");
  P.linkGoogle("other@x.com");
  assert.equal(act()?.email, "n@x.com", "an already linked profile is left alone");

  const old = GoogleAuth.account("r@x.com");
  fs.writeFileSync(path.join(d, "google", "r@x.com.json"), JSON.stringify({ refresh_token: "old" }));
  assert.ok(old.isAuthorized);
  fs.writeFileSync(path.join(d, "google", "_pending.json"), JSON.stringify({ refresh_token: "new" }));
  const fresh = (GoogleAuth as any).account("_pending") as GoogleAuth;
  assert.ok(fresh.isAuthorized);
  GoogleAuth.completeAdd(fresh, "r@x.com");
  assert.equal(GoogleAuth.account("r@x.com"), old);
  assert.equal(JSON.parse(fs.readFileSync(path.join(d, "google", "r@x.com.json"), "utf8")).refresh_token, "new");
});
