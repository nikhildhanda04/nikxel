# Nikxel for iPhone

The native iOS version of Nikxel: SwiftUI, iOS 26, no third-party dependencies.
Open `Nikxel.xcodeproj` in Xcode 26 or later.

## Run it on your iPhone

1. Open `ios/Nikxel.xcodeproj`.
2. Select the **Nikxel** target › Signing & Capabilities, and pick your Team.
   Do the same for **NikxelWidgetsExtension**. If `com.nikxel.Nikxel` is taken,
   change the bundle ID (and the widget's to `<yours>.Widgets`), and the App Group
   `group.com.nikxel.Nikxel` in both `Config/*.entitlements` and `Shared/SharedModels.swift`.
3. Choose your iPhone and press Run.

## What it does

| Feature | How it works on iPhone |
|---|---|
| The avatar | Same sprite sheet and poses as the Mac. Drag it (it stretches like mochi), tap to pet it, double-tap to start or stop recording. |
| Recording: Meeting or Notes | The microphone, with Mute inside the recording pill. Keeps recording when the phone is locked, and resumes after a phone call. |
| Live Activity | Lock Screen and Dynamic Island show the timer with **Mute** and **Stop** buttons, then "Writing the minutes…" and "Minutes ready". |
| Transcription | On the device with iOS 26 SpeechAnalyzer. The long-form model when the language has one, the dictation model otherwise. No whisper, nothing uploaded. |
| Minutes and notes | **Apple Intelligence** (on device, free) or **Claude** (your API key). Claude gets the Mac's prompts, adapted for a single phone mic. Apple's small model reads long meetings in parts, then fills a typed structure that's rendered into the same Markdown. |
| Library | `Documents/nikxel/{meetings,notes}`, in the Files app (On My iPhone › Nikxel). Same file names as the Mac (`<Title> yyyy-MM-dd-HHmmss.md` + `.transcript.txt`, `.m4a`). Search, rename, share as Markdown or PDF, transcript, audio playback, "Write It Again", copy buttons on Agent Prompts. |
| Unfinished work | The transcript is saved before the summary is attempted. A failure keeps the recording under Unfinished with a Retry. With iOS 26 continued processing, the summary keeps going after you leave the app. |
| Google | Same published client and nikxel-api token swap as the Mac. Today's events, and a meeting's action items sent to Google Tasks and follow-ups to Google Calendar with a Meet link. The list is always shown first, and items already sent are marked. |
| Today | Google Calendar plus the phone's own calendars (deduplicated), Join links, and Apple Reminders you can tick off. A notification fires a couple of minutes before each meeting, with a **Record this meeting** action. |
| Chat | Ask the avatar about your day, meetings, tasks and mail. It looks things up itself with tools (search and read notes and transcripts, tasks, calendar, reminders, Gmail, day review) and can add a reminder, a Google task or a calendar event, tick a task, edit a note, and draft a mail. Mail is sent only when your own message says "send it". Works with Claude and with Apple Intelligence (fewer, shorter tools). |
| Summary templates | Default, Developer, Project Manager, HR, Co-founder, or your own (`Documents/nikxel/templates/*.txt`, same as the Mac's). Write It Again As… tries another on any note. |
| Edit a note | "Speaker 2 is Rahul", "make it shorter": the model rewrites the Markdown; Undo steps back one edit at a time. Renamed speakers stick in the transcript. |
| Tasks | Every meeting's action items on Today, Mine or Everyone's; a tick writes `- [x]` back into the note. |
| Day in review | Today's meetings, calendar and tasks into `Documents/nikxel/daily/yyyy-MM-dd.md`, with an evening nudge. |
| Automations | After every meeting / notes, or daily (as a notification you tap): an instruction carried out with the chat's tools. |
| Word fixes | Names the transcription mishears, fixed before every summary. |
| Organization | Pair with a code or sign in with Google, then Share to Project sends a meeting's minutes (never the transcript or audio) to the dashboard. |
| Widgets & shortcuts | Home Screen / Lock Screen widget (next meeting, latest note, Record). Control Center / Lock Screen / Action button control. Siri: "Record a meeting with Nikxel". URL scheme: `nikxel://record?mode=notes`, `nikxel://stop`. |

## What iOS doesn't allow

- **Floating over other apps.** The avatar lives in the app, the widget and the Dynamic Island.
- **Recording another app's audio** (a Zoom or Meet call on the same phone). Meeting mode is for meetings in the room, or a call on another device's speaker.
- **Watching AI agents, the typing overheat, the day summary from app usage, the WhatsApp bot and WhatsApp tasks, Slack in the day summary.** iOS gives no access to other apps' processes, keystrokes, windows or chats. The day review here is built from meetings, calendar and tasks instead.
- **The ERP (Odoo) connection and running shell commands from chat.** The ERP sign-in drives a real desktop browser; iOS apps can't run commands.
- **Automations at an exact time without a tap.** iOS doesn't let an app wake itself to run a model, so daily ones arrive as a notification.

## Notes for development

- The Simulator has no long-form speech model and no Apple Intelligence safety assets, so there transcription falls back to dictation and on-device summaries fail with "model isn't ready". Test summaries on a device, or use the Claude engine.
- Debug builds accept `-openTab library|chat|today|settings`, `-openLatest YES` and `-retryJobs YES` as launch arguments, which help with screenshots and pipeline tests.
