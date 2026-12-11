# Nikxel for iPhone (ios/)

Native SwiftUI app, iOS 26. Never Flutter. Internal use only (TestFlight, not the App Store), so things App Store review would reject are allowed (PiP floating avatar). All user data stays on the phone or the user's own Mac, except what the user shares to their Nikxel account (see below).

## Nikxel account (same as the desktop app)
- Decided by the owner on 2026-12-09: the phone signs in to the same Nikxel account as the desktop app, on the same server (`api.nikxel.ai`; it was `nikxel-api.viziontools.com` until 2026-12-09), so nobody signs up twice. This replaces the old "no Nikxel server" rule for the account only.
- Code: `Nikxel/Account.swift` (server calls), `Views/AccountViews.swift` (`AccountPanel` in the welcome step and Settings, `ShareToProjectSheet`), "Share to a Project…" in a note's ⋯ menu (`LibraryView.swift`). Routes and messages copied from `src/CloudSync.swift`; Android's `Account.kt` does the same.
- Sign-in (decided 2026-12-11, after the client stopped at setup thinking he had to make a new account): Google first, "pick the same Google account you use on your computer"; second, a 6-digit code from Nikxel on the computer (Mac and Windows share the page: Organization list, Join page and organization Overview › Connect your phone › Show a code; `GET /api/pairing-code`, 10 minutes, one use). A Google account in no organization is told to use the computer's account or code; Start/Join sit folded under "New to Nikxel, or invited by someone?". Android's `AccountUI.kt` is the same. The desktop pieces the phone needs (this code, Pair iPhone… for "Use my Mac") are only on the `mobile-app` branch until a desktop release includes it.
- Google sign-in reuses `Google.shared`: connects if needed, then `freshIDToken()` goes to `POST /api/auth/app`. 403 means no organization yet: the panel offers Start it (`org_name`) or Join (`invite`).
- What leaves the phone: Google's ID token at sign-in, and a meeting's minutes minus "## Client Summary" (max 20000 characters) when the user shares it; a day review's headline, meetings and Done bullets (minus what the user unticks) when they Send my day. Never the transcript, the audio or open tasks. `meeting_id` is `ios-<stamp>`. Device token in the Keychain (`nikxelDeviceToken`).
- Organization pages and Send my day (`Nikxel/Org.swift`, `Views/OrgViews.swift`), decided 2026-12-10 to match the desktop's Organization pages: Overview, Projects (a project's shared minutes and teammates' day items, by day), Shared by me (Unshare, delete a sent day). Opened from `OrgCard` on Home and a row in Settings. Send my day is in Today's Day in review and Past days (swipe or touch and hold). `DaySend` is the Mac's `CloudSync.dayItems` / `itemID` / `pushDay` carried over; sent record in `daily/<day>.sent.json`. The chat reads `/api/device/projects/feed` and `/api/device/team` before each message. Android's `Org.kt` / `ui/OrgUI.kt` is the same feature, tested on a real phone 2026-12-10; the iPhone version was built and tested on the real iPhone against the stand-in on 2026-12-11.
- The server does not store to-dos; showing them on the phone needs server work (not in this repo).
- Testing while the server is down: run `python3 ios/Tools/account-stand-in.py` on the Mac and launch the Debug app with `-accountServer http://<mac>.local:8787`. Pairing code 123456. `NSAllowsLocalNetworking` in Info.plist lets that plain-HTTP call through. The stand-in also plays a three-person team (projects, shared minutes, a sent day) for the Organization pages, Send my day and the chat. Eyes commands: `server <url>`, `pairorg <code>`, `signout`, `sendday`.
- The stand-in must run with `/usr/bin/python3`: the Mac's firewall lets only that one take incoming connections (Homebrew's Python is blocked, so the phone just can't reach it). Use the Mac's IP if `.local` doesn't resolve.
- Chat with "Use my Mac": the Mac answers in one shot and can't reach the phone, so it asks for the phone's tools in `<tool name="...">{json}</tool>` lines and the phone runs them (`ChatModel.macChat`; Android `Chat.macChat`). Chat turns carry the time they were said (`ChatTurn.at`), so an old answer isn't read as today's.

## Build, install, run on the real iPhone
- Build: `xcodebuild -project Nikxel.xcodeproj -scheme Nikxel -configuration Debug -destination 'generic/platform=iOS' -derivedDataPath <scratch>/dd -allowProvisioningUpdates build`
- Device id: `xcrun devicectl list devices`
- Install: `xcrun devicectl device install app --device <id> <scratch>/dd/Build/Products/Debug-iphoneos/Nikxel.app`
- Launch with args: `xcrun devicectl device process launch --terminate-existing --device <id> com.nikxel.Nikxel -- -eyes YES` (the `--` is required)
- Files in the app: `xcrun devicectl device copy from|to --domain-type appDataContainer --domain-identifier com.nikxel.Nikxel --source ... --destination ...`
- Restart the phone: `xcrun devicectl device reboot --device <id>`

## Seeing and testing the phone yourself (Debug builds only)
- `-eyes YES` (DebugEyes.swift): every 2 s the app writes Documents/nikxel/eyes.png and runs one command from Documents/nikxel/eyes-cmd.txt: `tab X`, `setup`, `dismiss`, `selftest`, `note`, `chat <msg>`, `float`, `welcome N`, `onboarded`, `record [notes]`, `stop`, `library`, `skipai`, `usemac`, `pairmac <code>`, `server <url>`, `pairorg <code>`, `org [home|projects|project|shared]`, `dayreview`, `gsignin [org name]`, `api METHOD path [json]`, `share`, `notesample`, `rename <name>`, `pdf`, `gtask`, `senddayskip`, `sendpast <date>`, `unshare <project> <meeting>`, `deleteday [date]`, `signout` (the real Sign out: server first), `sendday`. Outcomes go to Documents/nikxel/eyes-log.txt.
- Real-server testing (2026-12-11): the owner's Google account owns the test organization "Nikxel Test" with "Test project". A Mac can join it without a Google tap: `api GET /api/pairing-code` on the phone, then `POST /api/pair` from the Mac and the token in ~/.nikxel/cloud/<profile id>.
- Keep the iPhone unlocked while testing (Auto-Lock Never): a locked phone can't launch the app, and the eyes loop stops in the background.
  System pop-ups (permissions, Local Network) are not in the snapshot and need the user's tap.
- `-selfTest YES` (SelfTest.swift): runs every feature end to end and writes Documents/nikxel/selftest.txt (PASS/FAIL per step, ends with `DONE:`). Copy a spoken meeting to Documents/selftest.m4a first. `-selfTestKeep YES` keeps what it made.
- Test features yourself; don't ask the user to check. Don't relaunch the app in a loop on the user's phone: launch once, then read the report.

## AI engines (Settings › Who writes the notes)
- `apple`: Apple Intelligence on the phone. Needs iPhone and Siri language set to a supported one (English US/UK/AU; English (India) is NOT supported), then Apple Intelligence on and downloaded. iOS can report "not enabled" even with the switch on.
- `mac`: the user's own Mac runs Claude Code, no key. Mac side is src/PhoneBridge.swift (port 47121, Bonjour `_nikxel._tcp`, tokens in ~/.nikxel/phone_tokens). Pair: Mac menu bar › Nikxel › Pair iPhone… shows a 6-digit code (and the Mac's address as a fallback); type it on the phone. Same Wi-Fi, Nikxel open on the Mac. iPhone side is Nikxel/MacBridge.swift.
- `claude`: user's own Anthropic API key.

## Setup wizard (Views/OnboardingView.swift)
Mac-style, one step a screen, shown on launch until the required steps are done. Permission pop-ups are asked automatically when the step opens. Apple Intelligence step can be skipped for now ("Skip for now") or switched to "Use my Mac".

## Google
Sign-in goes through api.nikxel.ai (token swap; `Google.backend`). Backend code: github.com/nikhildhanda04/nikxel-api. Sign out also calls `POST /api/device/logout`.

## TestFlight
- Team: Plixr (DEVELOPMENT_TEAM in the project). App record "Nikxel", bundle com.nikxel.Nikxel, already created.
- Internal group "Team" with automatic distribution: every uploaded build goes to it.
- Release: `xcodebuild ... -configuration Release -archivePath <scratch>/Nikxel.xcarchive archive`, then `xcodebuild -exportArchive -archivePath ... -exportOptionsPlist export.plist -allowProvisioningUpdates` with method `app-store-connect`, destination `upload`, signingStyle `automatic`, `manageAppVersionAndBuildNumber` true.
- Adding testers sends Apple invite emails: ask the owner who first.

## What iPhone can't do that the Mac app does (iOS limits)
Record other apps' call audio (only the mic), start recording by itself when a meeting starts, WhatsApp auto-replies, a free-roaming desktop pet (only a PiP window), run Claude Code on the phone (done through "Use my Mac").

## Writing to the owner
Replies in Gujarati written in English letters. Messages they will forward: plain lines, no `>` quote bar, no `---`, no code box, no table, no em dashes, short and human. Client messages in Hinglish when asked.
