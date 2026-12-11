# Nikxel for Android (android/)

Native Kotlin + Jetpack Compose. Never Flutter, never a web wrapper. A port of the iPhone app in `ios/`, plus what Android allows that iOS doesn't. All user data stays on the phone or the user's own Mac, except what the user shares to their Nikxel account (see below).

## Nikxel account (same as the desktop app)
- Decided by the owner on 2026-12-09: the phone signs in to the same Nikxel account as the desktop app, on the same server (`api.nikxel.ai`; it was `nikxel-api.viziontools.com` until 2026-12-09), so nobody signs up twice. This replaces the old "no Nikxel server" rule for the account only.
- Code: `Account.kt` (server calls, Google sign-in), `ui/AccountUI.kt` (the card in the setup wizard and Settings), "Share to a project…" in a note's ⋮ menu (`ui/Screens.kt`). Routes and messages copied from `src/CloudSync.swift` / `windows/src/main/system/cloudSync.ts`.
- Google sign-in: the published "Desktop app" client, PKCE, loopback redirect `http://127.0.0.1:<port>`, code swapped by `POST /api/google/token`. Only scopes openid email profile. The browser page after sign-in has a Back to Nikxel button (`nikxel://signin`).
- What leaves the phone: Google's ID token at sign-in, and a meeting's minutes minus "## Client Summary" (max 20000 characters) when the user shares it; a day review's headline, meetings and Done bullets (minus what the user unticks) when they Send my day. Never the transcript, the audio, open tasks or messages. `meeting_id` is `android-<stamp>`.
- Organization pages and Send my day (`Org.kt`, `ui/OrgUI.kt`), decided 2026-12-10 to match the desktop's Organization pages: Overview, Projects (a project's shared minutes and teammates' day items, by day), Shared by me (Unshare, delete a sent day). Opened from a card on Home and a row in Settings (`AppModel.openOrg`). Roles, org chart and org settings stay on the desktop. Device tokens work on the dashboard routes (`/api/org`, `/api/members`, `/api/projects`, `/api/shared/mine`, `/api/roles`) because the server's `currentSession` accepts them.
- Send my day (`DaySend` in `Org.kt`) is a port of `CloudSync.dayItems` / `itemID` / `pushDay`: same item ids (SHA-256 of section + text), same sections plus the phone's `done`, sent record in `daily/<day>.sent.json` (org, skip, sentAt). Verified 2026-12-10 that ids match the desktop's and the real server's `cleanDay` accepts the body.
- The chat reads `/api/device/projects/feed` and `/api/device/team` (403 for roles without day_summaries) before each message, cached in `.cache/org-*.json`, written as the desktop's `ChatContext.projectBlocks` / `teamBlock`.
- Library sync (2026-12-11, `LibrarySync.kt`): meetings, notes, day reviews, to-dos and the desktop's avatar are the same on every device of one account, through `GET/POST /api/device/library` (server: nikxel-api branch `library-sync`, `library.js`; not on api.nikxel.ai until it is deployed). Ids `android-<stamp>`, `android-day-<date>`, `<meeting id>.t<fnv>` for action items, `android-r-<uuid>` for reminders; bookkeeping in `support/sync-ids.json` and `support/sync-state.json`. Pulled items show "From Mac" etc. Tested on the emulator against a local server.
- The floating avatar comes out only while the mic is busy (a call, or Nikxel recording) unless "Only while the mic is busy" is off, as the team asked on 2026-12-08.
- Debug commands: `server <url>` (a stand-in server; `server` alone goes back to the real one), `pairorg <code>`, `signout`, `org` / `org off` (the Organization pages), `sendday [yyyy-MM-dd]` (sends that day with nothing unticked, result in logcat), `orgblock` (prints the chat's team briefing to logcat, tag NikxelOrg). Debug builds allow plain HTTP (`src/debug/AndroidManifest.xml`) for the stand-in.
- Verified 2026-12-09 on the real phone against a stand-in server: pairing code (right and wrong), Google page opens and names Nikxel, the redirect back with a code, "not in an organization" then Start it, projects list, share (Client Summary left out), sign out. Against the real `api.nikxel.ai`: the build is pointed there, not yet tried on the phone. Sign out also calls `POST /api/device/logout`. Backend code: github.com/nikhildhanda04/nikxel-api (cloned beside this repo).

## Repo
- URL: https://github.com/nikhildhanda04/nikxel
- Phone work (android/ and ios/) is on branch `mobile-app`, based on `main`. Commit only phone files there: this folder's desktop code is older than `main`.
- Commit and push only when asked.

## Build and install
- Debug: `cd android && ./gradlew :app:assembleDebug`, then `adb install -r app/build/outputs/apk/debug/app-debug.apk`
- Release (what testers get): `./gradlew :app:assembleRelease` → `app/build/outputs/apk/release/app-release.apk`
- Package `com.nikxel.app`, minSdk 30, arm64 only, NDK 28.2 (16 KB pages), CMake 3.22. The first build fetches whisper.cpp and is slow.
- If the machine is short on memory, run `./gradlew --stop` first. The Gradle heap is kept at 2 GB on purpose.

## Release signing
- The key is not in the repo. The build reads `~/.nikxel-signing/keystore.properties` (storeFile, storePassword, keyAlias, keyPassword). Ask the owner for that folder, privately.
- Without it, release is signed with the debug key. Testers who installed a build signed with the real key then have to uninstall first. Don't hand out such a build.
- Never commit the keystore or its passwords.

## Testing it yourself (don't ask the user to check)
- Debug builds take commands: `adb shell "am start -n com.nikxel.app/.MainActivity --es cmd '<command>'"`.
  Commands: `tab home|library|chat|today|settings`, `mode meeting|notes`, `import <audio path>`, `record`, `stop`, `latest`, `retry`, `dayreview`, `chat <message>`, `pairmac <host> <code>`, `engine <name>`, `model <name>`, `float on|off`, `setup`, `onboarded`, `server <url>`, `pairorg <code>`, `signout`, `org`, `sendday`, `orgblock`, `librarysync` (one round, counts in logcat tag NikxelSync).
- Release builds ignore those. Drive them with taps, and bring audio in with a share intent:
  `adb shell "am start -n com.nikxel.app/.MainActivity -a android.intent.action.SEND -t audio/mp4 --eu android.intent.extra.STREAM file://<path>"`
- The emulator's microphone is silent, so a live recording ends in "Nothing was heard". Test the pipeline with a spoken audio file placed under `/sdcard/Android/data/com.nikxel.app/files/`.
- From the emulator the host Mac is `10.0.2.2`. The My Mac engine talks to port 47121 (`src/PhoneBridge.swift` on the Mac side).
- `run-as` only works on debug builds.
- After a fresh emulator boot the keyboard may show a stylus tutorial over the app: `adb shell settings put secure stylus_handwriting_enabled 0`.

## AI engines (Settings › Who writes the notes)
- `claude`: the user's own Anthropic API key, kept encrypted with the Android Keystore.
- `mac`: the user's Mac writes the notes with Claude Code. Found over Wi-Fi (`_nikxel._tcp`) or by typed address, paired with a 6-digit code.
- `gemini`: Gemini Nano on the phone (ML Kit Prompt API). Only some recent Pixel and Galaxy phones have it.

## Where things are
See `README.md` for the file map. Prompts and templates are text files in `app/src/main/assets/`, copied word for word from the iPhone app: change them in both places.

## Verified on 2026-12-08 (emulator, Android 15)
Setup wizard, speech model download, pairing, audio file → transcript → minutes, note edit / undo / PDF, reminders, add to calendar (creates a local calendar when the phone has none), day review, live recording service with Mute/Stop in the notification, floating avatar, quick tile. Debug and release builds both.

The AI text in those runs came from a canned stand-in for the Mac, not from a real model.

## Verified on 2026-12-09 (real phone: Realme, ColorOS, Android 11, over wireless adb)
Recording a real voice and transcribing it on the phone, the floating avatar's tap-to-chat and double-tap record/stop.
- ColorOS kills an app that uses lots of CPU in the background (logcat: `OppoGuardElf ... Cpu too high`, then `o-kill ... reason: 59`), even with a foreground service. Whisper on 4 threads ≈ 50% CPU was killed 4 of 4 times with the user in another app, once even with the battery-optimization exemption (`dumpsys deviceidle whitelist +com.nikxel.app`), so that exemption is not the fix. On 2 threads it was never killed (3 of 3), only a little slower. Keep whisper at 2 threads (`Transcriber.transcribe` in Audio.kt); it also keeps the phone cooler.
- On that phone `pm grant` / `appops set` are refused over adb; go through permissions by tapping. Wireless adb drops every few commands: reconnect with `adb disconnect` then `adb connect`.

## Not verified yet
Claude with a real key, a real Mac pairing, Gemini Nano, phone-audio capture, the home widget, call detection, alarms firing on time, automations, the "App was denied access" block (Android 13+, only for apps installed from a file).

## What Android can't do
- Record the other side of a phone, WhatsApp or Meet call: Android blocks every app from call audio. Only the microphone is recorded; phone-audio capture works for apps that allow it.
- Google Tasks and Gmail: they need the Google sign-in service, which is not running. Calendar uses the phone's own calendar, with no sign-in.

## Privacy
Nothing personal in files that get shared: no emails, names, GitHub usernames of the owner, IPs, keys. The native library is built with `-ffile-prefix-map` so the build machine's folder names don't end up in the APK; keep that line in `cpp/CMakeLists.txt`.
