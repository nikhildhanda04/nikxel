// Port of check_profiles.swift: migration, active, remove refcounts, owner, fillGoogleEmail.
import { test } from "node:test";
import * as assert from "node:assert/strict";
import * as fs from "fs";
import * as os from "os";
import * as path from "path";
import * as P from "../main/system/profiles";

function fresh(): string {
  const d = path.join(fs.mkdtempSync(path.join(os.tmpdir(), "nikxel-pr-")), ".nikxel");
  fs.mkdirSync(path.join(d, "twin"), { recursive: true });
  P.profileHome.dir = d;
  return d;
}
const w = (f: string, s: string) => fs.writeFileSync(f, s);
const r = (f: string) => { try { return fs.readFileSync(f, "utf8"); } catch { return null; } };
const ex = (f: string) => fs.existsSync(f);

test("Profiles: migrate, fill email, remove refcounts, owner", () => {
  let d = fresh();
  w(path.join(d, "google_token.json"), "{}"); w(path.join(d, "erp_session"), "abc"); w(path.join(d, "cloud-token"), "tok"); w(path.join(d, "twin/erp.md"), "x");
  w(path.join(d, "settings.json"), JSON.stringify({ erpURL: "https://erp.forklyft.in/odoo", userName: "Asha", orgName: "Acme" }));
  P.migrateProfiles();
  assert.equal(P.allProfiles().length, 1);
  const a = P.activeProfile()!;
  assert.deepEqual([a.erp, a.google, a.name], ["erp.forklyft.in", "_pending", "Asha"], "named after the user, not the org");
  assert.ok(ex(path.join(d, "google/_pending.json")));
  assert.equal(r(path.join(d, "erp/erp.forklyft.in/session")), "abc");
  assert.equal(r(path.join(d, "cloud", a.id)), "tok");
  assert.ok(ex(path.join(d, "twin/erp-erp.forklyft.in.md")));
  for (const f of ["google_token.json", "erp_session", "cloud-token", "twin/erp.md"]) assert.ok(!ex(path.join(d, f)), f);
  if (process.platform !== "win32") for (const f of ["google/_pending.json", "erp/erp.forklyft.in/session", `cloud/${a.id}`]) assert.equal(fs.statSync(path.join(d, f)).mode & 0o777, 0o600, f);
  P.migrateProfiles();
  assert.equal(P.allProfiles().length, 1);

  P.fillGoogleEmail("a@x.com");
  assert.equal(P.activeProfile()!.google, "a@x.com");
  assert.ok(ex(path.join(d, "google/a@x.com.json")) && !ex(path.join(d, "google/_pending.json")));
  P.upsertProfile({ ...a, id: "bbbb", name: "B", google: "a@x.com" });
  assert.deepEqual(fs.readdirSync(d).filter(f => f.startsWith("profiles.json")), ["profiles.json"], "saved atomically: no temp file left");
  P.removeProfile("bbbb");
  assert.ok(ex(path.join(d, "google/a@x.com.json")));
  assert.equal(P.profileForSource("erp:erp.forklyft.in")?.id, a.id);
  assert.equal(P.profileForSource("g:a@x.com")?.id, a.id);
  P.removeProfile(a.id);
  assert.ok(!ex(path.join(d, "google/a@x.com.json")) && !ex(path.join(d, "erp/erp.forklyft.in")) && !ex(path.join(d, "cloud", a.id)));

  d = fresh();
  P.migrateProfiles();
  const e = P.activeProfile()!;
  assert.deepEqual([P.allProfiles().length, e.name, e.google, e.erp], [1, P.ownerName(), null, null]);

  // A profile that took its org's name gets the user's back, once; a later rename sticks.
  d = fresh();
  w(path.join(d, "settings.json"), JSON.stringify({ userName: "Asha" }));
  w(path.join(d, "profiles.json"), JSON.stringify({ active: "x", profiles: [{ id: "x", name: "Acme", orgId: "o1", orgName: "Acme" }, { id: "y", name: "Work", orgId: "o2", orgName: "Beta" }] }));
  P.migrateProfiles();
  assert.deepEqual(P.allProfiles().map(x => x.name), ["Asha", "Work"], "org-named profile renamed to the user; own name kept");
  P.upsertProfile({ ...P.allProfiles()[0], name: "Acme" }); P.migrateProfiles();
  assert.equal(P.allProfiles()[0].name, "Acme", "renamed only once");

  d = fresh();
  w(path.join(d, "google_token.json"), "{}"); w(path.join(d, "google_creds.json"), '{"client_id":"other.apps.googleusercontent.com"}');
  P.migrateProfiles();
  assert.equal(P.activeProfile()!.google, null);
  for (const f of ["google/_pending.json", "google_creds.json", "google_token.json"]) assert.ok(!ex(path.join(d, f)), f);

  d = fresh();
  w(path.join(d, "google_token.json"), "{}"); w(path.join(d, "google_creds.json"), '{"client_id":"565089263477-94ghbjslgfp64b7pvgh69vcascqob8os.apps.googleusercontent.com"}');
  P.migrateProfiles();
  assert.equal(P.activeProfile()!.google, "_pending");
  assert.ok(ex(path.join(d, "google/_pending.json")) && !ex(path.join(d, "google_creds.json")));

  d = fresh();
  w(path.join(d, "erp_session"), "abc"); w(path.join(d, "twin/erp.md"), "x");
  P.migrateProfiles();
  assert.equal(P.activeProfile()!.erp, "erp.forklyft.in");
  assert.equal(r(path.join(d, "erp/erp.forklyft.in/session")), "abc");
  assert.ok(ex(path.join(d, "twin/erp-erp.forklyft.in.md")) && !ex(path.join(d, "erp_session")));
});
