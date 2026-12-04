// Port of check_cloud_sync.swift: day parser, stable id, no-token no-op, pair stores token, pushDay body.
import { test } from "node:test";
import * as assert from "node:assert/strict";
import * as fs from "fs";
import * as os from "os";
import * as path from "path";

test("CloudSync: dayItems, stable id, no-token no-op, pair, pushDay body", async () => {
  const home = fs.mkdtempSync(path.join(os.tmpdir(), "nikxel-cs-"));
  process.env.HOME = home; process.env.USERPROFILE = home; // before paths.ts reads os.homedir()
  // eslint-disable-next-line @typescript-eslint/no-var-requires
  const CS = require("../main/system/cloudSync").CloudSync;

  const md = "## Summary\nBig day on the dashboard.\n\n## What you worked on\n- [coding] **Fixed typing lag** — 1h 30m\n  - found the missing tap re-enable\n- Planning Q4 ~2h\n\n## Meetings\n- 10:30 — Standup 15m\n- None today.\n\n## WhatsApp\n- No calls today.\n- Ravi asked you to send the deck — open\n\n## Open tasks\n- Send deck — for Ravi — open";
  const { headline, items } = CS.dayItems(md);
  assert.equal(headline, "Big day on the dashboard.");
  assert.equal(items.length, 3); // work + meetings only
  assert.deepEqual({ ...items[0], id: "" }, { id: "", section: "what you worked on", what: "Fixed typing lag", type: "coding", minutes: 90, details: ["found the missing tap re-enable"], project: "", source: "" });
  assert.deepEqual([items[1].type, items[1].minutes], ["other", 120]);
  assert.equal(items.find((i: any) => i.section === "meetings").type, "meeting");
  assert.ok(!items.some((i: any) => ["whatsapp", "open tasks"].includes(i.section)), "chats and open tasks never sent");
  assert.deepEqual(CS.dayItems(md).items, items);
  assert.equal(items[0].id.length, 12);
  assert.equal(CS.itemID("a", "X"), CS.itemID("a", "x"));
  assert.notEqual(CS.itemID("a", "x"), CS.itemID("b", "x"));

  const w = CS.dayItems("## Summary\nLine one\nline two.\n\nignored\n\n## What you worked on\n- [gaming] Played chess");
  assert.equal(w.headline, "Line one line two.");
  assert.deepEqual([w.items[0].what, w.items[0].type], ["Played chess", "other"]);
  const pm = CS.dayItems("## What you worked on\n- [coding] [[Produce POS]] Fixed sign-out 1h\n- [other] No project here\n\n## ERP tasks\n- [[Produce POS]] Sign-out button — In Progress (due 2026-11-25)\n- [[A ]] weird]] name]] Task — Done").items;
  assert.equal(pm.length, 4);
  assert.deepEqual([pm[0].project, pm[0].what, pm[0].minutes, pm[0].type], ["Produce POS", "Fixed sign-out", 60, "coding"]);
  assert.equal(pm[1].project, "");
  assert.deepEqual([pm[2].section, pm[2].type, pm[2].project, pm[2].what], ["erp tasks", "planning", "Produce POS", "Sign-out button — In Progress (due 2026-11-25)"]);
  assert.equal(pm[3].project, "A");

  const est = CS.dayItems("## What you worked on\n- Debugged after the 2h meeting with Ravi (~45m)\n- Wrote report (~1h 20m).\n- Fixed login 30m — Done\n\n## ERP tasks\n- [[Produce POS]] Raise SLA to 2h — In Progress").items;
  assert.equal(est.length, 4);
  assert.deepEqual([est[0].minutes, est[0].what], [45, "Debugged after the 2h meeting with Ravi"]);
  assert.deepEqual([est[1].minutes, est[1].what], [80, "Wrote report."]);
  assert.equal(est[2].minutes, 30);
  assert.deepEqual([est[3].minutes, est[3].what], [0, "Raise SLA to 2h — In Progress"]);

  const PR = require("../main/system/profiles");
  PR.upsertProfile({ id: "A", name: "A", google: "a@x.com", erp: null, orgId: null, orgName: null }); PR.setActive("A");
  let calls = 0;
  assert.equal(await CS.pushDay(CS.token(), md, "2026-11-20", new Set(), null, async () => { calls++; return null; }), false);
  assert.equal(calls, 0); // no token: no-op

  assert.equal(await CS.pair("123456", async () => null), false);
  fs.mkdirSync(path.dirname(CS.projectsFile()), { recursive: true });
  fs.writeFileSync(CS.projectsFile(), '[{"id":"old","name":"Old Org"}]');
  assert.equal(await CS.pair("123456", async () => null), false);
  assert.ok(fs.existsSync(CS.projectsFile()), "failed pair keeps the cache");
  assert.deepEqual(await CS.projectFeed(async () => []), { feed: [], offline: false }, "no token");
  const ok = await CS.pair("123456", async (p: string, b: any) =>
    p === "/api/pair" && b.code === "123456" ? { deviceToken: "tok123" } : null, async () => null);
  assert.equal(ok, true);
  assert.equal(CS.token(), "tok123");
  assert.ok(!fs.existsSync(CS.projectsFile()), "pair clears this profile's previous project cache");

  let sent: any, bearer: any;
  const r = await CS.pushDay(CS.token(), md, "2026-11-20", new Set([items[0].id]), null, async (_p: string, b: any, t: any) => { sent = b; bearer = t; return {}; });
  assert.equal(r, true);
  assert.equal(bearer, "tok123");
  assert.deepEqual(Object.keys(sent).sort(), ["date", "headline", "items", "kind"]);
  assert.equal(sent.kind, "day");
  assert.equal(sent.items.length, 2);
  assert.ok(!sent.items.some((i: any) => i.id === items[0].id));
  assert.deepEqual(Object.keys(sent.items[0]).sort(), ["details", "id", "minutes", "project", "section", "type", "what"]);
  assert.equal(await CS.pushDay(CS.token(), md, "2026-11-20", new Set(), null, async () => null), false);
  const all = new Set(items.map((i: any) => i.id));
  assert.equal(await CS.pushDay(CS.token(), md, "d", all, null, async () => ({})), false, "all skipped, never sent");
  let e: any, h: any;
  assert.equal(await CS.pushDay(CS.token(), md, "d", all, null, async (_p: string, b: any) => { e = b; return {}; }, true), true);
  assert.deepEqual(e.items, []);
  await CS.pushDay(CS.token(), md, "d", new Set(["headline"]), null, async (_p: string, b: any) => { h = b; return {}; });
  assert.equal(h.headline, "");
  assert.equal(h.items.length, 3);

  // measured stats: owner markers parse to minutes/counts; pushDay carries them, omits when none
  const sm = CS.statsFromMarkers("# D\n<!--stat computer=17h 6m-->\n<!--stat coding=14h 2m-->\n<!--stat meetings=3-->");
  assert.deepEqual(sm, { computer: 1026, coding: 842, meetings: 3 });
  assert.deepEqual([CS.statMinutes("45m"), CS.statMinutes("2h"), CS.statMinutes("9h 7m split")], [45, 120, 547]);
  let ws: any;
  await CS.pushDay(CS.token(), md, "d", new Set(), { coding: 842 }, async (_p: string, b: any) => { ws = b; return {}; });
  assert.deepEqual(ws.stats, { coding: 842 });
  assert.equal(sent.stats, undefined); // earlier push had no stats
  let capBearer: any;
  await CS.pushDay("captured", md, "d", new Set(), null, async (_p: string, _b: any, t: any) => { capBearer = t; return {}; });
  assert.deepEqual([capBearer, CS.token()], ["captured", "tok123"], "pushDay sends with the token it was handed, not the live one");

  const mom = "# Meeting — 21 Nov\n\n## Summary\nShipped it.\n\n## Client Summary\nDear client, all good.\n### Next\n- more\n\n## Action Items\n- [ ] Ravi: fix login";
  const sb = CS.meetingShareBody(mom);
  assert.ok(!sb.includes("Client Summary") && !sb.includes("Dear client") && !sb.includes("### Next"), "drops the client summary");
  assert.ok(sb.startsWith("# Meeting") && sb.includes("## Summary\nShipped it.") && sb.includes("## Action Items\n- [ ] Ravi: fix login"), "keeps the rest");
  assert.equal(CS.meetingShareBody("## Client Summary\nonly").trim(), "");
  assert.equal(CS.meetingShareBody("é".repeat(25000)).length, 20000);

  // projects(): token is "tok123" from the pair above.
  assert.deepEqual(await CS.projects(async () => null), [], "no cache, fetch fails");
  let gp: any, gb: any;
  const fresh = await CS.projects(async (p: string, t: any) => { gp = p; gb = t; return [{ id: "p1", name: "Produce POS" }, { id: "p2", name: "Nikxel" }]; });
  assert.deepEqual(fresh, [{ id: "p1", name: "Produce POS" }, { id: "p2", name: "Nikxel" }]);
  assert.deepEqual([gp, gb], ["/api/device/projects", "tok123"]);
  assert.deepEqual(await CS.projects(async () => null), fresh, "fetch fails: cached list");
  let sp: any, sh: any;
  assert.equal(await CS.shareMeeting("p1", "2026-11-21-101500", "Meeting — 21 Nov", "2026-11-21", sb, async (p: string, b: any) => { sp = p; sh = b; return {}; }), true);
  assert.equal(sp, "/api/projects/p1/meetings");
  assert.deepEqual(sh, { meeting_id: "2026-11-21-101500", title: "Meeting — 21 Nov", date: "2026-11-21", body: sb });
  assert.equal(await CS.shareMeeting("p1", "m", "t", "2026-11-21", "b", async () => null), false);

  const feedFile = require("path").join(require("path").dirname(CS.projectsFile()), "project-feed-A.json");
  assert.equal((await CS.projectFeed(async () => null)).offline, true, "no cache, fetch fails");
  let fp: any;
  const ff = await CS.projectFeed(async (p: string) => { fp = p; return [{ id: "p1", name: "POS", days: [] }]; });
  assert.deepEqual([ff.feed.length, ff.offline, fp], [1, false, "/api/device/projects/feed?days=14"]);
  assert.ok(fs.existsSync(feedFile));
  const fc = await CS.projectFeed(async () => null);
  assert.deepEqual([fc.feed.length, fc.offline], [1, false], "cached feed");
  await CS.pair("123456", async () => ({ deviceToken: "tok123" }), async () => null);
  assert.ok(!fs.existsSync(feedFile), "pair clears the feed cache");

  // per-profile tokens, caches, and another org adding a profile
  const dir = path.dirname(CS.projectsFile());
  PR.upsertProfile({ id: "B", name: "B", google: "b@x.com", erp: null, orgId: null, orgName: null });
  fs.writeFileSync(path.join(dir, "projects-B.json"), "[]");
  await CS.pair("1", async () => ({ deviceToken: "tokA2" }), async () => null);
  assert.deepEqual([CS.tokenFor("A"), CS.tokenFor("B")], ["tokA2", null], "save writes cloud/A, cloud/B untouched");
  assert.ok(fs.existsSync(path.join(dir, "projects-B.json")), "save leaves B's caches");
  PR.setActive("B");
  await CS.pair("1", async () => ({ deviceToken: "tokB" }), async () => null);
  assert.deepEqual([CS.token(), CS.tokenFor("A")], ["tokB", "tokA2"], "setActive(B): token reads B's");
  PR.setActive("A");
  PR.upsertProfile({ ...PR.allProfiles().find((x: any) => x.id === "A"), orgId: "o1" });
  let asked: any;
  const fake = async (_p: string, b: any) => { asked = b; return { status: 200, data: { deviceToken: "t2", org: "Vizion" } }; };
  assert.equal(await CS.addOrgProfile({ org: "o2" }, async () => "idtok", fake, async () => null), null);
  const np = PR.activeProfile();
  assert.deepEqual([PR.allProfiles().length, np.orgId, np.orgName, np.google, np.erp], [3, "o2", "Vizion", "a@x.com", null], "addOrgProfile adds a profile for o2 and activates it");
  assert.deepEqual(asked, { org: "o2", id_token: "idtok", name: PR.ownerName() });
  assert.deepEqual([CS.tokenFor(np.id), CS.tokenFor("A")], ["t2", "tokA2"], "new profile has its own token, A's kept");
  assert.equal(PR.allProfiles().find((x: any) => x.id === "A").orgId, "o1", "A's orgId unchanged");
  assert.equal(await CS.addOrgProfile({ org: "o1" }, async () => assert.fail("no sign-in"), fake, async () => null), null);
  assert.deepEqual([PR.allProfiles().length, PR.activeProfile().id], [3, "A"], "existing org's profile: none created, switches to it");
  assert.ok(await CS.addOrgProfile({ org: "o3" }, async () => null, fake, async () => null));
  assert.deepEqual([PR.allProfiles().length, PR.activeProfile().id], [3, "A"], "failed sign-in removes the new profile, restores A");
  // a token but no orgId (paired by code / migrated): filled from GET /api/org, then picking it creates nothing
  PR.setActive("B");
  let gp2: any, gb2: any;
  await CS.fillOrg("B", async (p: string, t: string) => { gp2 = p; gb2 = t; return { org: { id: "o9", name: "Nine" }, me: {} }; });
  const bp = PR.allProfiles().find((x: any) => x.id === "B");
  assert.deepEqual([gp2, gb2, bp.orgId, bp.orgName], ["/api/org", "tokB", "o9", "Nine"], "token without orgId: org filled from GET /api/org");
  assert.equal(await CS.addOrgProfile({ org: "o9" }, async () => assert.fail("no sign-in"), fake, async () => null), null);
  assert.deepEqual([PR.allProfiles().length, PR.activeProfile().id], [3, "B"], "picking the filled org creates nothing");
  await CS.pair("1", async () => ({ deviceToken: "tokB3" }), async () => ({ org: { id: "o7", name: "Seven" } }));
  assert.equal(PR.allProfiles().find((x: any) => x.id === "B").orgId, "o7", "pair fills the org");
  // Credentials go to the profile that started the action, whatever is active when the answer comes.
  PR.setActive("A");
  await CS.pair("1", async () => ({ deviceToken: "tokB4" }), async () => null, "B");
  assert.deepEqual([CS.tokenFor("B"), CS.tokenFor("A")], ["tokB4", "tokA2"], "pair saves to the profile it was asked for, not the active one");
  assert.equal(await CS.signIn("x", {}, "B", async () => ({ status: 200, data: { deviceToken: "tokB5", org: "Bee" } }), async () => null), null);
  assert.deepEqual([CS.tokenFor("B"), CS.tokenFor("A"), PR.allProfiles().find((x: any) => x.id === "B").orgName], ["tokB5", "tokA2", "Bee"], "signIn saves to the profile that started it");
  // Start (or join) an org from a profile that has one: a new profile, never /me/switch; a switch mid-sign-in can't move it.
  const paths: string[] = []; let gotFor: any;
  const startSend = async (p: string, b: any) => { paths.push(p); asked = b; return { status: 200, data: { deviceToken: "tN", org: "Newco" } }; };
  const before = PR.allProfiles().length;
  assert.equal(await CS.addOrgProfile({ org_name: "Newco" }, async (pid: string) => { gotFor = pid; PR.setActive("A"); return "idtok"; }, startSend, async () => null), null);
  const nc = PR.allProfiles().find((x: any) => x.id === gotFor);
  assert.deepEqual([PR.allProfiles().length, nc.name, nc.orgName, nc.google, nc.erp], [before + 1, PR.ownerName(), "Newco", "a@x.com", null], "start from a profile with an org: new profile named after the user, not the org");
  assert.deepEqual([paths, asked], [["/api/auth/app"], { org_name: "Newco", id_token: "idtok", name: PR.ownerName() }], "signed in via /api/auth/app with {org_name, id_token}");
  assert.deepEqual([CS.tokenFor(gotFor), CS.tokenFor("A")], ["tN", "tokA2"], "token lands on the new profile though A became active mid-sign-in");
  // Leave while in other orgs: the token moved, so the org id is cleared and read again.
  PR.setActive("B");
  await CS.orgMoved("B", async () => ({ org: { id: "o8", name: "Eight" } }));
  const bm = PR.allProfiles().find((x: any) => x.id === "B");
  assert.deepEqual([bm.orgId, bm.orgName], ["o8", "Eight"], "orgMoved re-reads the org");
  // A profile is the user's: reading its org never renames it.
  PR.upsertProfile({ ...bm, name: "Personal" });
  await CS.orgMoved("B", async () => ({ org: { id: "o8", name: "Eight" } }));
  assert.deepEqual([PR.allProfiles().find((x: any) => x.id === "B").name, PR.allProfiles().find((x: any) => x.id === "A").name], ["Personal", "A"], "fillOrg never renames a profile to its org");
  PR.setActive("A");
  CS.unpair();
  assert.deepEqual([CS.token(), CS.tokenFor("B")], [null, "tokB5"], "unpair clears only the active profile");

  // Source tags: kept as `source`, never part of `what`, ids unchanged; defaultSkip = other profiles' items; sent stats follow the ticks.
  const tagMd = "## ERP tasks\n- Fix bug — Done {@erp:a.com}\n## Meetings\n- Standup (30m) {@g:hi@nikxel.ai}\n- Planning 1h\n";
  const plainMd = "## ERP tasks\n- Fix bug — Done\n## Meetings\n- Standup (30m)\n- Planning 1h\n";
  const tagged = CS.dayItems(tagMd).items;
  assert.deepEqual(tagged.map((i: any) => i.source), ["erp:a.com", "g:hi@nikxel.ai", ""], "dayItems keeps the {@…} tag as source");
  assert.ok(tagged.every((i: any) => !i.what.includes("{@")) && JSON.stringify(tagged.map((i: any) => i.id)) === JSON.stringify(CS.dayItems(plainMd).items.map((i: any) => i.id)), "tag not in what; ids equal the untagged lines'");
  PR.upsertProfile({ id: "PA", name: "PA", google: null, erp: "a.com", orgId: null, orgName: null });
  PR.upsertProfile({ id: "PB", name: "PB", google: "hi@nikxel.ai", erp: null, orgId: null, orgName: null });
  PR.setActive("PA");
  assert.deepEqual(CS.defaultSkip(tagged), [tagged[1].id], "defaultSkip: only the other profile's item");
  assert.deepEqual(CS.defaultSkip([{ id: "gh", section: "meetings", what: "Ghost", type: "meeting", minutes: 5, details: [], project: "", source: "g:nobody@x.com" }]), [], "a source no profile owns is not skipped");
  // A tag the model moved mid-line is still the source, and never shows in what.
  const mid = CS.dayItems("## Meetings\n- Standup {@g:hi@nikxel.ai} with Ravi (30m)\n").items;
  assert.deepEqual([mid[0].source, mid[0].what], ["g:hi@nikxel.ai", "Standup with Ravi"], "mid-line tag: source kept, stripped from what");
  // The app's meeting-sources line fails closed when the model dropped a meeting's tag.
  const marker = CS.meetingSourcesMarker(["g:hi@nikxel.ai", "g:hi@nikxel.ai", "g:me@a.com"]);
  assert.equal(marker, "\n<!--meeting-sources g:hi@nikxel.ai,g:me@a.com-->\n");
  assert.deepEqual(CS.meetingSources("# D\n" + marker), ["g:hi@nikxel.ai", "g:me@a.com"], "meeting-sources marker round-trips, deduped");
  assert.deepEqual([CS.meetingSourcesMarker([]), CS.meetingSources("# D\n")], ["", []], "no meetings with an account: no marker");
  const dropped = CS.dayItems("## Meetings\n- Vizion sync (30m)\n## What you worked on\n- Coding 1h\n").items;
  assert.deepEqual(CS.defaultSkip(dropped, ["g:hi@nikxel.ai"]), [dropped[0].id], "another profile's meeting that day: untagged meeting unticked, other work stays");
  assert.deepEqual([CS.defaultSkip(dropped, ["g:nobody@x.com"]), CS.defaultSkip(dropped)], [[], []], "unowned or no sources: nothing unticked");
  assert.equal(CS.keepMeetingSources("# D\n" + marker, "# D edited\n"), "# D edited\n" + marker, "an edit keeps the marker the model dropped");
  assert.equal(CS.keepMeetingSources("# D\n" + marker, "# D\n" + marker), "# D\n" + marker);
  // Two profiles on one Google account: the active one owns its meetings.
  PR.upsertProfile({ id: "PB2", name: "PB2", google: "hi@nikxel.ai", erp: null, orgId: null, orgName: null });
  PR.setActive("PB2");
  assert.equal(PR.profileForSource("g:hi@nikxel.ai")?.id, "PB2");
  assert.ok(!CS.defaultSkip(tagged).includes(tagged[1].id), "shared account: active profile owns it, its meeting stays ticked");
  assert.deepEqual(CS.defaultSkip(dropped, ["g:hi@nikxel.ai"]), [], "shared account: its untagged meeting stays ticked");
  PR.setActive("PA");
  assert.equal(PR.profileForSource("g:hi@nikxel.ai")?.id, "PB", "not the active one's: first profile using it");
  const meetIds = tagged.filter((i: any) => i.section === "meetings").map((i: any) => i.id);
  const today = { coding: 30, computer: 90, messages: 4 };
  assert.deepEqual(CS.sentStats({}, tagged, new Set(), today), { meetings: 2, meetingMinutes: 90, coding: 30, computer: 90, messages: 4 });
  assert.deepEqual(CS.sentStats({}, tagged, new Set([meetIds[0], "stats"]), today), { meetings: 1, meetingMinutes: 60 });
  assert.equal(CS.sentStats({ meetings: 7, coding: 11 }, tagged, new Set(), today).meetings, 7, "stat marker wins for the count");
  assert.equal(CS.sentStats({ coding: 11 }, tagged, new Set(), today).coding, 11, "stat marker wins for coding");
});
