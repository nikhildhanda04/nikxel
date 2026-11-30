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
  P.linkGoogle("n@x.com", "p1");
  assert.equal(act()?.email, "n@x.com");
  P.linkGoogle("other@x.com", "p1");
  assert.equal(act()?.email, "n@x.com", "an already linked profile is left alone");
  // Add profile → "Add another account": the profile being set up gets it, even when another is active.
  P.upsertProfile({ id: "p2", name: "Side", google: null });
  P.linkGoogle("side@x.com", "p2");
  assert.deepEqual([P.allProfiles().find(x => x.id === "p2")?.google, act()?.email], ["side@x.com", "n@x.com"], "linkGoogle targets the profile that asked");

  const old = GoogleAuth.account("r@x.com");
  fs.writeFileSync(path.join(d, "google", "r@x.com.json"), JSON.stringify({ refresh_token: "old" }));
  assert.ok(old.isAuthorized);
  fs.writeFileSync(path.join(d, "google", "_pending.json"), JSON.stringify({ refresh_token: "new" }));
  const fresh = (GoogleAuth as any).account("_pending") as GoogleAuth;
  assert.ok(fresh.isAuthorized);
  GoogleAuth.completeAdd(fresh, "r@x.com");
  assert.equal(GoogleAuth.account("r@x.com"), old);
  assert.equal(JSON.parse(fs.readFileSync(path.join(d, "google", "r@x.com.json"), "utf8")).refresh_token, "new");
  // A reconnect that returns no refresh token keeps the old one.
  (GoogleAuth as any).cache.delete("_pending");
  fs.writeFileSync(path.join(d, "google", "_pending.json"), JSON.stringify({ access_token: "a2" }));
  GoogleAuth.completeAdd((GoogleAuth as any).account("_pending"), "r@x.com");
  assert.equal(JSON.parse(fs.readFileSync(path.join(d, "google", "r@x.com.json"), "utf8")).refresh_token, "new", "adopt keeps the refresh token when the new one is nil");
  // Disconnect: the cached instance is evicted and inert, so it can't write the file back.
  const ev = GoogleAuth.account("ev@x.com");
  fs.writeFileSync(path.join(d, "google", "ev@x.com.json"), JSON.stringify({ refresh_token: "e" }));
  assert.ok(ev.isAuthorized);
  GoogleAuth.evict("ev@x.com");
  assert.ok(!ev.isAuthorized && GoogleAuth.account("ev@x.com") !== ev && GoogleAuth.account("ev@x.com").isAuthorized, "evict: the old instance is inert; a new one reads the file");
});

test("GoogleAuth: a _pending profile is never replaced; its email comes from calendars/primary", async () => {
  const d = path.join(fs.mkdtempSync(path.join(os.tmpdir(), "nikxel-ga-")), ".nikxel");
  fs.mkdirSync(path.join(d, "google"), { recursive: true });
  P.profileHome.dir = d;
  P.upsertProfile({ id: "pm", name: "Migrated", google: "_pending" });
  fs.writeFileSync(path.join(d, "google", "_pending.json"), JSON.stringify({ refresh_token: "mig" }));
  P.linkGoogle("new@x.com", "pm");
  assert.equal(P.allProfiles().find(x => x.id === "pm")?.google, "_pending", "linkGoogle leaves a _pending profile alone");
  assert.ok(fs.existsSync(path.join(d, "google", "_pending.json")), "and its token file");

  (GoogleAuth as any).cache.delete("_pending"); // the earlier test's instance
  const real = GoogleAuth.primaryCalendar;
  GoogleAuth.primaryCalendar = async () => ({ id: "Mig@X.com", summary: "Mig" });
  const pend = GoogleAuth.account("_pending");
  assert.ok(pend.isAuthorized);
  await pend.resolvePendingEmail("at");
  assert.equal(pend.email, "mig@x.com");
  assert.equal(P.allProfiles().find(x => x.id === "pm")?.google, "mig@x.com", "rekey from calendars/primary fills the profile");
  assert.equal(GoogleAuth.account("mig@x.com"), pend);
  assert.equal(JSON.parse(fs.readFileSync(path.join(d, "google", "mig@x.com.json"), "utf8")).refresh_token, "mig");
  assert.ok(!fs.existsSync(path.join(d, "google", "_pending.json")));
  GoogleAuth.primaryCalendar = async () => ({ id: "primary" });
  const pend2 = GoogleAuth.account("_pending");
  await pend2.resolvePendingEmail("at");
  assert.equal(pend2.email, "_pending", "a calendar id that isn't an email leaves it pending");
  GoogleAuth.primaryCalendar = real;
});
