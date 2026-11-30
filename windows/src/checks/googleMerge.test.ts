// Port of check_google_merge.swift: the multi-account calendar merge and Gmail account tagging.
import { test } from "node:test";
import * as assert from "node:assert/strict";
import { GoogleCalendarWatcher } from "../main/google/googleCalendarWatcher";
import { parse } from "../main/google/gmail";
import { searchBlock, tag } from "../main/google/mailIntent";

const ev = (uid: string | null, id: string) => (uid ? { id, iCalUID: uid } : { id });

test("merge: same iCalUID across accounts keeps the first account (sorted)", () => {
  const m = GoogleCalendarWatcher.merge({ "b@y.com": [ev("1", "b1"), ev("2", "b2")], "a@x.com": [ev("1", "a1")] });
  assert.equal(m.length, 2);
  assert.equal(m.find(e => e.event.iCalUID === "1")?.account, "a@x.com");
  assert.equal(m.find(e => e.event.iCalUID === "2")?.account, "b@y.com");
});

test("merge: events without an iCalUID are all kept", () => {
  assert.equal(GoogleCalendarWatcher.merge({ "a@x.com": [ev(null, "x"), ev(null, "y")] }).length, 2);
});

test("Gmail parser tags each message with its account", () => {
  const msg = parse({ threadId: "t", snippet: "hi", payload: { headers: [{ name: "Subject", value: "S" }] } }, "i1", "a@x.com", false);
  assert.equal(msg.account, "a@x.com");
  assert.equal(msg.subject, "S");
  assert.equal(tag(msg, true), "[a@x.com] ");
  assert.equal(tag(msg, false), "");
  assert.ok(searchBlock("q", [msg], true).includes("[a@x.com] [i1]"));
});
