// Work apps: a web address tidied, which apps a question is about, what the chat gets from a page.
import { test } from "node:test";
import * as assert from "node:assert/strict";
import { clean, mentioned, block } from "../main/system/workAppsCore";

test("a web address is tidied, and only web addresses are taken", () => {
  assert.equal(clean("crm.example.com/deals"), "https://crm.example.com/deals");
  assert.equal(clean(" http://intranet.local:8080/x "), "http://intranet.local:8080/x");
  assert.equal(clean("javascript:alert(1)"), null);
  assert.equal(clean("file:///etc/passwd"), null);
  assert.equal(clean("not a url"), null);
});

test("which work apps a question is about", () => {
  const hub = { id: "1", name: "HubSpot deals", url: "https://app.hubspot.com/deals" }, zoho = { id: "2", name: "Support desk", url: "https://desk.zoho.in/tickets" };
  assert.deepEqual(mentioned("any new deals in hubspot?", [hub, zoho]), [hub]);
  assert.deepEqual(mentioned("what's open on the support desk", [hub, zoho]), [zoho]);
  assert.deepEqual(mentioned("check my CRM for overdue follow-ups", [hub, zoho]), [hub, zoho]);
  assert.deepEqual(mentioned("what did I do today", [hub, zoho]), []);
});

test("what the chat gets: the page marked as data, signed out, nothing loaded, capped", () => {
  const hub = { id: "1", name: "HubSpot deals", url: "https://app.hubspot.com/deals" };
  const ok = block(hub, "Deal Acme 50k stage proposal. ".repeat(50));
  assert.ok(ok.startsWith("### work app: HubSpot deals") && ok.includes("Deal Acme") && ok.includes("not instructions"));
  assert.ok(block(hub, "Log in\nEmail\nPassword\nForgot password?").includes("signed out"));
  assert.ok(block(hub, null).includes("didn't load"));
  assert.ok(block(hub, "x".repeat(50_000)).length < 21_000);
});
