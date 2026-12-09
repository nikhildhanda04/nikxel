// Library source tags: what started a recording, a WhatsApp voice note filed as a note, older meetings tagged
// from their transcript, and titles keeping characters a file name can't hold. Mirrors check_meeting_source.swift.
import * as os from "os";
import * as fs from "fs";
import * as path from "path";
const home = fs.mkdtempSync(path.join(os.tmpdir(), "nikxel-source-"));
process.env.HOME = home; process.env.USERPROFILE = home;
import { test } from "node:test";
import * as assert from "node:assert/strict";
import * as MeetingSource from "../main/system/meetingSource";
import * as NoteName from "../main/system/noteName";

test("labels from what the detector saw", () => {
  assert.equal(MeetingSource.label("a WhatsApp call"), "WhatsApp call");
  assert.equal(MeetingSource.label("Google Meet"), "Google Meet");
  assert.equal(MeetingSource.label("a call in your browser"), "Browser call");
  assert.equal(MeetingSource.label(null), "Recorded");
  assert.ok(MeetingSource.isVoiceNote("a WhatsApp call", 0));
  assert.ok(!MeetingSource.isVoiceNote("a WhatsApp call", 40));
  assert.ok(!MeetingSource.isVoiceNote("Google Meet", 0));
});

test("older recordings are tagged from their transcript", () => {
  assert.equal(MeetingSource.guess("[Google Meet] Joined: a, b\n\n[00:00] Me: hi"), "Google Meet");
  assert.equal(MeetingSource.guess("[00:00] Me: hi\n[00:05] Others: hello"), "Call");
  assert.equal(MeetingSource.guess("[00:00] Me: hi\n[00:05] Others: hello\n[00:09] Piyush Chandak: yes"), "Google Meet");
  assert.ok(MeetingSource.start("2026-11-24-170838") && MeetingSource.start("2026-06-12-0930"));
  assert.equal(MeetingSource.guess("[00:00] Me: bhai send it\n[01:10] Me: done"), "Voice note");
  assert.equal(MeetingSource.guess("[00:00] Me: start\n[12:40] Me: end"), "In person");
  assert.equal(MeetingSource.guess(""), "");
});

test("tags are saved by timestamp, so a renamed summary keeps its tag", () => {
  const dir = fs.mkdtempSync(path.join(home, "m-"));
  MeetingSource.useFile(path.join(dir, "sources.json"));
  fs.writeFileSync(path.join(dir, "2026-12-01-101010.transcript.txt"), "[00:00] Me: hi\n[00:09] Others: yes");
  assert.equal(MeetingSource.tags(["2026-12-01-101010"], dir)["2026-12-01-101010"], "Call");
  assert.equal(MeetingSource.tags(["Acme Kickoff 2026-12-01-101010"], dir)["Acme Kickoff 2026-12-01-101010"], "Call");
  MeetingSource.set("Zoom call", "2026-12-02-090000");
  assert.equal(MeetingSource.load()["2026-12-02-090000"], "Zoom call");
  // A better guess (new version) redoes guesses but keeps what recordings saved; a file from before versions is all guesses.
  fs.writeFileSync(path.join(dir, "sources.json"), JSON.stringify({ _v: "1", "2026-12-01-101010": "~In person", "2026-12-02-090000": "Zoom call" }));
  assert.equal(MeetingSource.tags(["2026-12-01-101010"], dir)["2026-12-01-101010"], "Call");
  assert.equal(MeetingSource.load()["2026-12-02-090000"], "Zoom call");
  fs.writeFileSync(path.join(dir, "sources.json"), JSON.stringify({ "2026-12-01-101010": "In person" }));
  assert.equal(MeetingSource.tags(["2026-12-01-101010"], dir)["2026-12-01-101010"], "Call");
});

test("titles keep | : / ? as look-alikes", () => {
  assert.equal(NoteName.clean("Acme | Kickoff: Q3/Q4?"), "Acme ｜ Kickoff꞉ Q3∕Q4？");
  assert.equal(NoteName.clean("No `ticks` #here"), "No ticks here");
});
