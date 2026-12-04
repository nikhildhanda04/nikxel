// Share as a link: the page (without Nikxel's widget) goes to the org's server with a click, and the link comes back;
// not connected to an org, or no answer, says so instead.
import * as os from "os";
import * as fs from "fs";
import * as path from "path";
const home = fs.mkdtempSync(path.join(os.tmpdir(), "nikxel-pl-"));
process.env.HOME = home; process.env.USERPROFILE = home;
import { test } from "node:test";
import * as assert from "node:assert/strict";
import * as P from "../main/system/profiles";
import { link } from "../main/system/pageShare";

test("a page becomes a link", async () => {
  P.profileHome.dir = path.join(home, ".nikxel");
  P.upsertProfile({ id: "p1", name: "P", google: null, erp: null, orgId: "o", orgName: "O" }); P.setActive("p1");
  const page = path.join(home, "Meeting.html");
  fs.writeFileSync(page, "<html><head><title>Meeting with Ali</title></head><body><h1>Hi</h1><!--nikxel-share-->widget<!--/nikxel-share--></body></html>");
  let sent: any = null;
  const send = async (p: string, body: any, bearer: string | null) => { sent = { p, body, bearer }; return { status: 200, data: { url: "https://x/p/abc" } }; };
  assert.match((await link(page, send)).error, /organization/, "no org, no link");
  fs.mkdirSync(path.join(P.profileHome.dir, "cloud"), { recursive: true });
  fs.writeFileSync(path.join(P.profileHome.dir, "cloud", "p1"), "tok");
  const r = await link(page, send);
  assert.deepEqual([r.url, r.title], ["https://x/p/abc", "Meeting with Ali"]);
  assert.equal(sent.p, "/api/device/pages"); assert.equal(sent.bearer, "tok"); assert.equal(sent.body.key, "Meeting.html");
  assert.ok(!sent.body.html.includes("widget"), "Nikxel's own buttons stay off the shared page");
  assert.match((await link(page, async () => null)).error, /internet/);
});
