// After a failed update, Nikxel says once what the update window said; a finished update says nothing.
import * as os from "os";
import * as fs from "fs";
import * as path from "path";
const home = fs.mkdtempSync(path.join(os.tmpdir(), "nikxel-upd-"));
process.env.HOME = home; process.env.USERPROFILE = home;
import { test } from "node:test";
import * as assert from "node:assert/strict";
import { lastFailure } from "../main/system/updater";

test("a failed update is told once; a finished one never", () => {
  const log = path.join(home, "update.log");
  fs.writeFileSync(log, "=== update started 1\n--- Step 1\n=== update complete\n\n=== update started 2\n--- Step 2 of 3: downloading the update...\nfatal: not possible to fast-forward\n--- Couldn't download the update. Starting the current version again.\n--- relaunch: x\n");
  assert.equal(lastFailure(log), "Couldn't download the update. Starting the current version again.");
  assert.equal(lastFailure(log), null);
  fs.appendFileSync(log, "\n=== update started 3\n--- Step 1\n=== update complete\n");
  assert.equal(lastFailure(log), null);
  assert.equal(lastFailure(path.join(home, "none.log")), null);
});
