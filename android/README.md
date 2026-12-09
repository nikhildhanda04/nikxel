# Nikxel for Android

Native Android app (Kotlin + Jetpack Compose). Not Flutter, not a web wrapper.
It records a meeting or your own notes, turns the speech into text on the phone, and has an AI write the minutes.

## Build and run

Needs Android Studio's SDK, NDK 28.2 and CMake 3.22 (the first build downloads whisper.cpp and takes a few minutes).

```
cd android
./gradlew :app:assembleDebug
adb install -r app/build/outputs/apk/debug/app-debug.apk
```

- Package: `com.nikxel.app`, minSdk 30 (Android 11), arm64 only.
- `local.properties` (SDK path) is per machine and not committed.

## Where things are

| File | What it holds |
| --- | --- |
| `Core.kt` | Files on disk, notes, jobs, action items, word fixes |
| `Settings.kt` | Every setting, the encrypted API key |
| `Audio.kt` | Recorder (mic, optional phone audio), whisper transcription |
| `cpp/` | whisper.cpp through JNI |
| `LLM.kt` | The three AI engines: Claude (own key), My Mac (paired), Gemini Nano (on device) |
| `Summarizer.kt` | Prompts and templates (text lives in `assets/`) |
| `AppModel.kt` | Record, transcribe, summarize pipeline; the recording service and notifications |
| `Today.kt` | Phone calendar, Nikxel's reminders, alarms |
| `Chat.kt` | Chat and its tools, day review, automations, message log |
| `Extras.kt` | Floating avatar, quick tile, home widget, call detection |
| `MainActivity.kt`, `ui/` | Screens |

Notes are saved like the Mac and iPhone: `nikxel/meetings` and `nikxel/notes` under the app's files folder, one `.md`, one `.transcript.txt` and one `.m4a` each.

## Testing without tapping

Debug builds take commands, so a run can be scripted:

```
adb shell "am start -n com.nikxel.app/.MainActivity --es cmd 'import /sdcard/Android/data/com.nikxel.app/files/test/meeting.m4a'"
```

Others: `tab home|library|chat|today|settings`, `mode meeting|notes`, `record`, `stop`, `latest`, `retry`, `dayreview`, `chat <message>`, `pairmac <host> <code>`, `float on|off`, `setup`.

The emulator's microphone is silent, so test the pipeline with `import`. From the emulator the host Mac is `10.0.2.2`.

## What Android can't do

- **Record the other side of a phone, WhatsApp or Meet call.** Android blocks every app from capturing call audio. Nikxel records your microphone; "phone audio" capture works only for apps that allow it (video, browser, most players).
- **Google Tasks and Gmail.** They need the Google sign-in service, which is not running yet. Calendar works through the phone's own calendar instead, with no sign-in.
- **Gemini Nano** only exists on some phones (recent Pixel and Galaxy flagships). Elsewhere use Claude or My Mac.
- **My Mac** needs the Mac on the same Wi-Fi with Nikxel open.
