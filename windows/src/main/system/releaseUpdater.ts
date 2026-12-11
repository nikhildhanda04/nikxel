import { app } from "electron";
import { autoUpdater } from "electron-updater";
import { makeStatus, UpdateError, UpdateStatus } from "./updater";
import { diag } from "../core/diag";

/// Self-update for the installed build (the NSIS .exe), which has no clone to
/// pull: electron-updater reads latest.yml from the newest GitHub release
/// (package.json's build.publish), downloads the installer and runs it.
/// Releases come from `npm run release`; it only sees a higher `version`.

autoUpdater.autoDownload = false;
autoUpdater.logger = { info: m => diag("update", String(m)), warn: m => diag("update", String(m)),
  error: m => diag("update", String(m)), debug: () => {} };

export async function check(): Promise<UpdateStatus> {
  let latest: string | null = null;
  try {
    const r = await autoUpdater.checkForUpdates();
    if (r?.isUpdateAvailable) latest = r.updateInfo.version;
  } catch (e) {
    throw new UpdateError(`Couldn't reach GitHub.\n\n${(e as Error)?.message ?? e}`);
  }
  return {
    ...makeStatus({ repo: "", behind: latest ? 1 : 0, subjects: latest ? [`Nikxel ${latest}`] : [],
      currentCommit: app.getVersion(), branch: "main", dirty: false }),
    release: true,
  };
}

/// Downloads the update, then quits into the installer, which starts Nikxel again. Not silent: the
/// installer's own progress window is what shows Nikxel is updating rather than gone.
export function install(onError: (message: string) => void): void {
  autoUpdater.downloadUpdate()
    .then(() => autoUpdater.quitAndInstall(false, true))
    .catch(e => onError(String((e as Error)?.message ?? e)));
}
