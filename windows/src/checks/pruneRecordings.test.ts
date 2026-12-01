import { test } from "node:test";
import * as assert from "node:assert/strict";
import * as fs from "fs";
import * as os from "os";
import * as path from "path";
import { pruneOldRecordings } from "../main/recording/audioRecorder";

test("pruneOldRecordings: files older than the limit go, newer ones stay", async () => {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), "nikxel-rec-"));
  const old = path.join(dir, "old_sys.wav"), fresh = path.join(dir, "new_sys.wav");
  fs.writeFileSync(old, ""); fs.writeFileSync(fresh, "");
  const t = (Date.now() - 2 * 86_400_000) / 1000;
  fs.utimesSync(old, t, t);
  await pruneOldRecordings(1, dir);
  assert.ok(!fs.existsSync(old));
  assert.ok(fs.existsSync(fresh));
  fs.rmSync(dir, { recursive: true, force: true });
});
