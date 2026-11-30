// Port of check_google_merge.swift: the multi-account calendar merge and Gmail account tagging.
import { test } from "node:test";
import * as assert from "node:assert/strict";
import { GoogleCalendarWatcher } from "../main/google/googleCalendarWatcher";
import { parse } from "../main/google/gmail";
import { draftAccount, draftLink, searchBlock, tag } from "../main/google/mailIntent";

const ev = (uid: string | null, id: string, start = "t0") => (uid ? { id, iCalUID: uid, start: { dateTime: start } } : { id, start: { dateTime: start } });

test("merge: same iCalUID across accounts keeps the first account (sorted)", () => {
  const m = GoogleCalendarWatcher.merge({ "b@y.com": [ev("1", "b1"), ev("2", "b2")], "a@x.com": [ev("1", "a1")] });
  assert.equal(m.length, 2);
  assert.equal(m.find(e => e.event.iCalUID === "1")?.account, "a@x.com");
  assert.equal(m.find(e => e.event.iCalUID === "2")?.account, "b@y.com");
});

test("merge: events without an iCalUID are all kept", () => {
  assert.equal(GoogleCalendarWatcher.merge({ "a@x.com": [ev(null, "x"), ev(null, "y")] }).length, 2);
});

test("merge: recurring instances (same uid, different start) are both kept", () => {
  assert.equal(GoogleCalendarWatcher.merge({ "a@x.com": [ev("s", "d1", "mon"), ev("s", "d2", "tue")] }).length, 2);
});

test("merge: same uid and start across accounts collapse to the first account", () => {
  const m = GoogleCalendarWatcher.merge({ "b@y.com": [ev("s", "b", "mon")], "a@x.com": [ev("s", "a", "mon")] });
  assert.equal(m.length, 1);
  assert.equal(m[0].account, "a@x.com");
});

test("Gmail parser tags each message with its account", () => {
  const msg = parse({ threadId: "t", snippet: "hi", payload: { headers: [{ name: "Subject", value: "S" }] } }, "i1", "a@x.com", false);
  assert.equal(msg.account, "a@x.com");
  assert.equal(msg.subject, "S");
  assert.equal(tag(msg, true), "[a@x.com] ");
  assert.equal(tag(msg, false), "");
  assert.ok(searchBlock("q", [msg], true).includes("[a@x.com] [i1]"));
});

test("chat draft: from the account that got the mail, else only the active profile's own", () => {
  assert.equal(draftAccount("b@y.com", "a@x.com"), "b@y.com", "reply goes from the account that got the mail");
  assert.equal(draftAccount(null, "a@x.com"), "a@x.com", "new draft from the active profile's account");
  assert.deepEqual([draftAccount(null, null), draftAccount(null, "_pending")], [null, null], "no account of its own: no draft (no other company's fallback)");
  assert.equal(draftLink("a@x.com", "m1"), "https://mail.google.com/mail/u/a@x.com/#drafts?compose=m1", "draft link opens that account, not /u/0");
});
