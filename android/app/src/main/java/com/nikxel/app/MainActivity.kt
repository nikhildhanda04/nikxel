package com.nikxel.app

import android.Manifest
import android.app.Application
import android.content.Intent
import android.content.pm.PackageManager
import android.net.Uri
import android.os.Build
import android.os.Bundle
import android.provider.Settings as SystemSettings
import androidx.activity.ComponentActivity
import androidx.activity.compose.BackHandler
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.compose.setContent
import androidx.activity.enableEdgeToEdge
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.animation.AnimatedVisibility
import androidx.compose.foundation.Image
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.gestures.detectTapGestures
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.imePadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.systemBarsPadding
import androidx.compose.foundation.layout.consumeWindowInsets
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.outlined.AutoAwesome
import androidx.compose.material.icons.outlined.CalendarToday
import androidx.compose.material.icons.outlined.ChatBubbleOutline
import androidx.compose.material.icons.outlined.Close
import androidx.compose.material.icons.outlined.Description
import androidx.compose.material.icons.outlined.ErrorOutline
import androidx.compose.material.icons.outlined.FolderOpen
import androidx.compose.material.icons.outlined.Home
import androidx.compose.material.icons.outlined.Mic
import androidx.compose.material.icons.outlined.MicOff
import androidx.compose.material.icons.outlined.Settings
import androidx.compose.material3.Icon
import androidx.compose.material3.LinearProgressIndicator
import androidx.compose.material3.NavigationBar
import androidx.compose.material3.NavigationBarItem
import androidx.compose.material3.NavigationBarItemDefaults
import androidx.compose.material3.Scaffold
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableLongStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.alpha
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.scale
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.dp
import androidx.core.content.ContextCompat
import androidx.lifecycle.compose.LifecycleResumeEffect
import com.google.mlkit.genai.common.FeatureStatus
import com.nikxel.app.ui.AnimatedSprite
import com.nikxel.app.ui.C
import com.nikxel.app.ui.Card
import com.nikxel.app.ui.ChatScreen
import com.nikxel.app.ui.Field
import com.nikxel.app.ui.LibraryScreen
import com.nikxel.app.ui.MacPairPanel
import com.nikxel.app.ui.NikxelTheme
import com.nikxel.app.ui.NoteScreen
import com.nikxel.app.ui.OrgScreen
import com.nikxel.app.ui.PrimaryButton
import com.nikxel.app.ui.RestrictedSettingsHint
import com.nikxel.app.ui.AccountCard
import com.nikxel.app.ui.SectionLabel
import com.nikxel.app.ui.Segmented
import com.nikxel.app.ui.SettingsScreen
import com.nikxel.app.ui.SoftButton
import com.nikxel.app.ui.T
import com.nikxel.app.ui.TodayScreen
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import java.io.File
import java.time.LocalDate
import java.time.LocalDateTime
import java.time.format.DateTimeFormatter

class App : Application() {
    override fun onCreate() {
        super.onCreate()
        Paths.init(this)
        Settings.init(this)
        Notify.init(this)
        SummaryTemplates.seedIfMissing()
        Today.init()
        Automations.init()
        ChatModel.init()
        Library.init()
        CallWatcher.start(this)
        AppModel.scope.launch { GeminiNano.refresh(); Today.refresh() }
    }
}

class MainActivity : ComponentActivity() {
    companion object {
        const val RECORD = "com.nikxel.app.RECORD"
    }

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        enableEdgeToEdge()
        setContent {
            NikxelTheme {
                Box(Modifier.fillMaxSize().background(C.paper)) {
                    if (Settings.onboarded) Root() else Onboarding()
                }
            }
        }
        if (savedInstanceState == null) handle(intent)
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        handle(intent)
    }

    override fun onStop() {
        FloatingAvatar.covered("app", false)
        LibrarySync.background()
        super.onStop()
    }

    override fun onStart() {
        super.onStart()
        FloatingAvatar.covered("app", true)
        FloatingAvatar.sync(this)
        LibrarySync.foreground()   // the same library as the other devices: now, then every 5 minutes
        AppModel.scope.launch {
            Today.refresh()
            if (Settings.engine == Engine.gemini) GeminiNano.refresh()
            AppModel.retryWaiting()
        }
    }

    private fun handle(intent: Intent?) {
        intent ?: return
        when (intent.action) {
            RECORD -> startActivity(RecordActivity.intent(this, intent.getStringExtra("mode")?.let { CaptureMode.of(it) }))
            Intent.ACTION_SEND, Intent.ACTION_VIEW -> {
                @Suppress("DEPRECATION")
                val uri = intent.getParcelableExtra<Uri>(Intent.EXTRA_STREAM) ?: intent.data
                if (uri != null && uri.scheme != "nikxel") AppModel.importAudio(uri, Settings.captureMode)
                if (uri?.scheme == "nikxel") when (uri.host) {
                    "record" -> startActivity(RecordActivity.intent(this, uri.getQueryParameter("mode")?.let { CaptureMode.of(it) }))
                    "stop" -> AppModel.stopRecording()
                }
            }
        }
        intent.getStringExtra("note")?.let { path -> Library.reload(); Library.note(File(path))?.let { AppModel.tab = AppTab.library; AppModel.openNote = it } }
        intent.getStringExtra("tab")?.let { t -> AppTab.entries.firstOrNull { it.name == t }?.let { AppModel.tab = it; AppModel.openNote = null } }
        if (intent.getBooleanExtra("writeDayReview", false)) AppModel.scope.launch { runCatching { DayReview.write() } }
        if (BuildConfig.DEBUG) debug(intent)
    }

    /**
     * Debug builds can be driven from adb, so the app can be tested without taps:
     * `adb shell am start -n com.nikxel.app/.MainActivity --es cmd "<command>"`.
     */
    private fun debug(intent: Intent) {
        val cmd = intent.getStringExtra("cmd") ?: return
        val arg = cmd.substringAfter(" ", "")
        when (cmd.substringBefore(" ")) {
            "onboarded" -> Settings.onboarded = true
            "org" -> { AppModel.openNote = null; AppModel.openOrg = arg != "off" }
            "orgblock" -> AppModel.scope.launch { Org.refreshForChat(); Org.chatBlock(30_000).lines().forEach { android.util.Log.d("NikxelOrg", it) } }
            "sendday" -> AppModel.scope.launch { val d = arg.ifEmpty { DaySend.today() }; android.util.Log.d("Nikxel", "sendday $d: " + (DayReview.existing(LocalDate.parse(d))?.let { DaySend.send(d, it, emptySet()) ?: "sent" } ?: "no review")) }
            "setup" -> Settings.onboarded = false
            "tab" -> AppTab.entries.firstOrNull { it.name == arg }?.let { AppModel.tab = it; AppModel.openNote = null }
            "import" -> AppModel.importAudio(Uri.fromFile(File(arg)), Settings.captureMode)
            "mode" -> Settings.captureMode = CaptureMode.of(arg)
            "record" -> startActivity(RecordActivity.intent(this, if (arg.isEmpty()) null else CaptureMode.of(arg)))
            "stop" -> AppModel.stopRecording()
            "chat" -> { AppModel.tab = AppTab.chat; ChatModel.send(arg) }
            "pairmac" -> AppModel.scope.launch {
                val (host, code) = arg.split(" ").let { it[0] to it[1] }
                val ok = MacBridge.pair(host, code)
                if (ok) Settings.engine = Engine.mac
                AppModel.say(Bubble(Bubble.Kind.info, if (ok) "Paired with ${Settings.macName}" else "Pairing failed", MacBridge.lastError ?: ""))
                AppModel.retryWaiting()
            }
            "engine" -> Engine.entries.firstOrNull { it.name == arg }?.let { Settings.engine = it }
            "model" -> { Settings.speechModel = arg; AppModel.scope.launch { runCatching { Transcriber.download(Transcriber.model(arg)) } } }
            "latest" -> Library.notes.firstOrNull()?.let { AppModel.tab = AppTab.library; AppModel.openNote = it }
            "retry" -> Library.jobs.forEach { j -> AppModel.scope.launch { AppModel.process(j) } }
            "dayreview" -> AppModel.scope.launch {
                AppModel.tab = AppTab.today
                runCatching { DayReview.write() }.onFailure { AppModel.say(Bubble(Bubble.Kind.failure, "Day review", it.userMessage(), seconds = null)) }
            }
            "float" -> { Settings.floatingAvatar = arg != "off"; FloatingAvatar.sync(this) }
            // Account: point at a test server, pair with a dashboard code, sign out.
            "server" -> Settings.accountServer = arg
            "pairorg" -> AppModel.scope.launch {
                val err = Account.pair(arg)
                AppModel.say(Bubble(Bubble.Kind.info, if (err == null) "Signed in to ${Settings.orgName}" else "Pairing failed", err ?: ""))
            }
            "signout" -> Account.signOut()
            "librarysync" -> AppModel.scope.launch { android.util.Log.d("NikxelSync", "librarysync: " + LibrarySync.sync()) }
        }
    }
}

@Composable
fun Root() {
    val note = AppModel.openNote
    BackHandler(note != null || AppModel.tab != AppTab.home) {
        if (note != null) AppModel.openNote = null else AppModel.tab = AppTab.home
    }
    if (note != null) { NoteScreen(note); return }
    if (AppModel.openOrg) { OrgScreen { AppModel.openOrg = false }; return }
    Scaffold(
        containerColor = C.paper,
        bottomBar = {
            NavigationBar(containerColor = C.card, tonalElevation = 0.dp) {
                val items = listOf(
                    Triple(AppTab.home, "Home", Icons.Outlined.Home), Triple(AppTab.library, "Library", Icons.Outlined.FolderOpen),
                    Triple(AppTab.chat, "Chat", Icons.Outlined.ChatBubbleOutline), Triple(AppTab.today, "Today", Icons.Outlined.CalendarToday),
                    Triple(AppTab.settings, "Settings", Icons.Outlined.Settings),
                )
                for ((tab, label, icon) in items) {
                    NavigationBarItem(AppModel.tab == tab, { AppModel.tab = tab }, icon = { Icon(icon, label) }, label = { T(label, 11, color = if (AppModel.tab == tab) C.ink else C.muted) },
                        colors = NavigationBarItemDefaults.colors(selectedIconColor = C.ink, unselectedIconColor = C.muted, indicatorColor = C.cloud))
                }
            }
        },
    ) { pad ->
        Box(Modifier.padding(pad).consumeWindowInsets(pad).fillMaxSize()) {
            when (AppModel.tab) {
                AppTab.home -> HomeScreen()
                AppTab.library -> LibraryScreen()
                AppTab.chat -> ChatScreen()
                AppTab.today -> TodayScreen()
                AppTab.settings -> SettingsScreen()
            }
        }
    }
}

/** The avatar, big, with its speech card. Tap to pet it, double-tap to start or stop recording. */
@Composable
fun AvatarStage(size: Int = 190) {
    val context = LocalContext.current
    var petted by remember { mutableLongStateOf(0L) }
    val level = AppModel.recorder.level
    Column(horizontalAlignment = Alignment.CenterHorizontally) {
        val b = AppModel.bubble
        val working = AppModel.status.entries.firstOrNull()
        Box(Modifier.height(96.dp).fillMaxWidth().padding(horizontal = 24.dp), contentAlignment = Alignment.BottomCenter) {
            if (b != null) {
                val tint = when (b.kind) { Bubble.Kind.failure -> C.red; Bubble.Kind.ready -> C.green; else -> C.accent }
                Card(padding = 12.dp, onClick = { AppModel.tapBubble() }) {
                    Row(verticalAlignment = Alignment.CenterVertically) {
                        Icon(when (b.kind) { Bubble.Kind.failure -> Icons.Outlined.ErrorOutline; Bubble.Kind.ready -> Icons.Outlined.Description; else -> Icons.Outlined.AutoAwesome },
                            null, Modifier.size(20.dp), tint = tint)
                        Spacer(Modifier.width(10.dp))
                        Column(Modifier.weight(1f)) {
                            T(b.title, 15, bold = true)
                            if (b.body.isNotEmpty()) T(b.body, 13, color = C.ink2, maxLines = 3)
                        }
                        Icon(Icons.Outlined.Close, "Dismiss", Modifier.size(18.dp).clip(CircleShape).clickable { AppModel.dismissBubble() }, tint = C.faint)
                    }
                }
            } else if (working != null) {
                Card(padding = 12.dp) {
                    T(working.value, 14, bold = true)
                    AppModel.progress[working.key]?.let {
                        LinearProgressIndicator({ it.toFloat() }, Modifier.fillMaxWidth().padding(top = 8.dp).height(4.dp).clip(CircleShape), color = C.accent, trackColor = C.paper2)
                    }
                }
            }
        }
        val pose = if (System.currentTimeMillis() - petted < 1500 && !AppModel.isRecording) AvatarPose.petted else AppModel.pose
        LaunchedEffect(petted) { if (petted > 0) { delay(1600); petted = 0 } }
        AnimatedSprite(pose, Modifier.size(size.dp).scale(1f + if (AppModel.isRecording) level * 0.08f else 0f).pointerInput(Unit) {
            detectTapGestures(
                onTap = { petted = System.currentTimeMillis() },
                onDoubleTap = { if (AppModel.isRecording) AppModel.stopRecording() else context.startActivity(RecordActivity.intent(context)) },
            )
        })
    }
}

@Composable
fun HomeScreen() {
    val context = LocalContext.current
    val recording = AppModel.isRecording
    var now by remember { mutableLongStateOf(System.currentTimeMillis()) }
    LaunchedEffect(recording) { while (recording) { now = System.currentTimeMillis(); delay(500) } }
    Box(Modifier.fillMaxSize()) {
        Image(painterResource(R.drawable.clouds), null, Modifier.fillMaxWidth().height(260.dp).alpha(0.55f), contentScale = ContentScale.Crop)
        Column(Modifier.fillMaxSize().verticalScroll(rememberScrollState()).padding(horizontal = 18.dp, vertical = 14.dp),
            horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.spacedBy(12.dp)) {
            T(if (Settings.userName.isBlank()) "Hi there" else "Hi ${Settings.userName.trim().split(" ").first()}", 26, bold = true,
                modifier = Modifier.fillMaxWidth().padding(top = 6.dp))
            AvatarStage()
            if (recording) {
                val secs = ((now - AppModel.recorder.startedAt) / 1000).coerceAtLeast(0)
                T(Transcriber.clock(secs.toDouble()), 40, bold = true, color = C.red)
                T(when {
                    AppModel.recorder.isMuted -> "Mic muted"
                    AppModel.recorder.withPhoneAudio -> "Recording ${AppModel.currentMode.title.lowercase()}: the mic and this phone's sound"
                    else -> "Recording ${AppModel.currentMode.title.lowercase()}"
                }, 14, color = C.muted)
                Row(horizontalArrangement = Arrangement.spacedBy(10.dp)) {
                    SoftButton(if (AppModel.recorder.isMuted) "Unmute" else "Mute") { AppModel.toggleMute() }
                    PrimaryButton("Stop", color = C.red) { AppModel.stopRecording() }
                }
            } else {
                Segmented(CaptureMode.entries.map { it to it.title }, Settings.captureMode, Modifier.fillMaxWidth()) { Settings.captureMode = it }
                T(Settings.captureMode.blurb, 13, color = C.muted)
                PrimaryButton("Record ${Settings.captureMode.title.lowercase()}", Modifier.fillMaxWidth()) { context.startActivity(RecordActivity.intent(context)) }
            }

            if (!LLM.ready && !recording) {
                Card(onClick = { AppModel.tab = AppTab.settings }) {
                    T("The AI isn't set up yet", 15, bold = true)
                    T((LLM.notReadyReason ?: "") + " Recordings are saved and written up once it's ready.", 13, color = C.ink2)
                }
            }
            if (Transcriber.changes >= 0 && Transcriber.usable == null) {
                val m = Transcriber.current
                val pct = Transcriber.downloading[m.id]
                Card {
                    T("Speech model", 15, bold = true)
                    T(if (pct != null) "Downloading… $pct%" else "Nikxel turns speech into text on this phone. It needs a one-time download (${m.megabytes} MB).", 13, color = C.ink2)
                    if (pct == null) {
                        val scope = rememberCoroutineScope()
                        SoftButton("Download now", Modifier.padding(top = 8.dp)) {
                            scope.launch { runCatching { Transcriber.download(m) }.onFailure { AppModel.say(Bubble(Bubble.Kind.failure, "Download failed", it.userMessage(), seconds = null)) } }
                        }
                    }
                }
            }

            if (Account.signedIn && !recording) {
                Card(onClick = { AppModel.openOrg = true }) {
                    T(Settings.orgName.ifEmpty { "Your organization" }, 15, bold = true)
                    T("Your projects and the minutes your teammates shared to them.", 13, color = C.ink2)
                }
            }

            val jobs = Library.jobs
            if (jobs.isNotEmpty()) {
                SectionLabel("Unfinished")
                for (j in jobs) JobRow(j)
            }
            val next = Today.events.firstOrNull { !it.allDay && it.end.isAfter(LocalDateTime.now()) }
            if (next != null) {
                SectionLabel("Next up")
                Card(onClick = { AppModel.tab = AppTab.today }) {
                    T(next.title, 15, bold = true)
                    T(next.start.format(DateTimeFormatter.ofPattern("EEE HH:mm")) + (if (next.link != null) " · video call" else ""), 13, color = C.muted)
                }
            }
            Library.notes.firstOrNull()?.let { n ->
                SectionLabel("Latest")
                Card(onClick = { AppModel.openNote = n }) {
                    T(n.title, 15, bold = true)
                    T(n.headline, 13, color = C.ink2, maxLines = 3)
                }
            }
            Spacer(Modifier.height(8.dp))
        }
    }
}

@Composable
fun JobRow(j: Job) {
    val scope = rememberCoroutineScope()
    val working = AppModel.status[j.id]
    Card(padding = 12.dp) {
        T("${j.mode.title} · ${j.startedAt.format(DateTimeFormatter.ofPattern("d MMM HH:mm"))} · ${Summarizer.durationText(j.duration)}", 14, bold = true)
        if (working != null) {
            T(working, 13, color = C.accent)
            AppModel.progress[j.id]?.let {
                LinearProgressIndicator({ it.toFloat() }, Modifier.fillMaxWidth().padding(top = 6.dp).height(4.dp).clip(CircleShape), color = C.accent, trackColor = C.paper2)
            }
        } else {
            T(j.error ?: "Waiting.", 13, color = C.ink2)
            Row(Modifier.padding(top = 8.dp), horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                SoftButton("Try again") { scope.launch { AppModel.process(j) } }
                SoftButton("Delete", color = C.red) { Library.discard(j) }
            }
        }
    }
}

/**
 * The setup wizard: Mac-style, one step a screen, shown on launch until it's
 * finished. Each permission is asked when its step opens.
 */
@Composable
fun Onboarding() {
    val context = LocalContext.current
    val scope = rememberCoroutineScope()
    var step by remember { mutableIntStateOf(0) }
    var tick by remember { mutableIntStateOf(0) }
    LifecycleResumeEffect(Unit) { tick++; onPauseOrDispose {} }
    fun has(p: String) = ContextCompat.checkSelfPermission(context, p) == PackageManager.PERMISSION_GRANTED
    val ask = rememberLauncherForActivityResult(ActivityResultContracts.RequestMultiplePermissions()) { tick++ }
    val steps = buildList {
        add("welcome"); add("mic")
        if (Build.VERSION.SDK_INT >= 33) add("notifications")
        add("speech"); add("ai"); add("calendar"); add("floating"); add("done")
    }
    val name = steps[step.coerceIn(0, steps.lastIndex)]
    fun next() { if (step < steps.lastIndex) step++ else { Settings.onboarded = true; AppModel.scope.launch { Today.refresh() } } }
    BackHandler(step > 0) { step-- }

    Column(Modifier.fillMaxSize().systemBarsPadding().imePadding().padding(22.dp), horizontalAlignment = Alignment.CenterHorizontally) {
        Row(Modifier.fillMaxWidth().padding(bottom = 8.dp), horizontalArrangement = Arrangement.spacedBy(5.dp)) {
            for (i in steps.indices) Box(Modifier.weight(1f).height(4.dp).clip(CircleShape).background(if (i <= step) C.ink else C.line))
        }
        Column(Modifier.weight(1f).fillMaxWidth().verticalScroll(rememberScrollState()), horizontalAlignment = Alignment.CenterHorizontally,
            verticalArrangement = Arrangement.spacedBy(12.dp)) {
            AnimatedSprite(when (name) { "welcome" -> AvatarPose.petted; "mic" -> AvatarPose.recording; "ai" -> AvatarPose.thinking; "done" -> AvatarPose.momReady; else -> AvatarPose.idle },
                Modifier.padding(top = 18.dp).size(150.dp))
            @Composable fun Title(t: String, body: String) {
                T(t, 26, bold = true, modifier = Modifier.fillMaxWidth())
                T(body, 15, color = C.ink2, modifier = Modifier.fillMaxWidth())
            }
            when (name) {
                "welcome" -> {
                    Title("Hi, I'm Nikxel", "I sit in your meetings, listen, and write the minutes: who said what, what was decided, and who does what by when.")
                    AccountCard(showSignOut = false)
                    if (!Account.signedIn || Settings.userName.isBlank()) {
                        if (!Account.signedIn) T("Or start without an account:", 14, color = C.muted, modifier = Modifier.fillMaxWidth())
                        Field(Settings.userName, { Settings.userName = it }, "Your name (so I know which tasks are yours)")
                    }
                }
                "mic" -> {
                    Title("Let me hear the room", "I need the microphone to record your meetings. I only listen while you're recording, and you can mute me any time.")
                    LaunchedEffect(Unit) { if (!has(Manifest.permission.RECORD_AUDIO)) ask.launch(arrayOf(Manifest.permission.RECORD_AUDIO)) }
                    StatusLine(tick, has(Manifest.permission.RECORD_AUDIO), "Microphone allowed", "Microphone not allowed yet") {
                        ask.launch(arrayOf(Manifest.permission.RECORD_AUDIO))
                    }
                }
                "notifications" -> {
                    Title("Let me tell you when it's ready", "While I record you'll see the timer with Mute and Stop on your lock screen, and I'll tell you when the minutes are written.")
                    LaunchedEffect(Unit) { if (!Notify.allowed) ask.launch(arrayOf(Manifest.permission.POST_NOTIFICATIONS)) }
                    StatusLine(tick, Notify.allowed, "Notifications allowed", "Notifications are off") { ask.launch(arrayOf(Manifest.permission.POST_NOTIFICATIONS)) }
                }
                "speech" -> {
                    Title("Turning speech into text", "This happens on your phone, nothing is uploaded. Pick a speech model to download once. You can change it later in Settings.")
                    SpeechModels()
                }
                "ai" -> {
                    Title("Who writes the notes?", "The transcript goes to an AI that writes the minutes. Pick the one you want.")
                    AiChoice()
                }
                "calendar" -> {
                    Title("Your day", "With your calendar I can show today's meetings, remind you just before one starts with a Record button, and put follow-ups on it.")
                    val ok = has(Manifest.permission.READ_CALENDAR)
                    StatusLine(tick, ok, "Calendar allowed", "Calendar not allowed (optional)") {
                        ask.launch(arrayOf(Manifest.permission.READ_CALENDAR, Manifest.permission.WRITE_CALENDAR))
                    }
                }
                "floating" -> {
                    Title("Float over other apps", "I can stay on screen as a small avatar while you use other apps: tap me to chat, double-tap me to record, and see when the notes are ready. Optional.")
                    val ok = tick >= 0 && FloatingAvatar.allowed
                    StatusLine(tick, ok && Settings.floatingAvatar, "Floating avatar is on", if (ok) "Allowed. Turn it on?" else "Not allowed yet (optional)") {
                        if (ok) Settings.floatingAvatar = true
                        else context.startActivity(Intent(SystemSettings.ACTION_MANAGE_OVERLAY_PERMISSION, Uri.parse("package:${context.packageName}")))
                    }
                    LaunchedEffect(tick) { if (FloatingAvatar.allowed && tick > 1) Settings.floatingAvatar = true }
                    if (!ok) RestrictedSettingsHint()
                }                "done" -> Title("All set", "Press Record when your meeting starts, or double-tap me. Lock the phone if you like: I keep listening, and I'll tell you when the minutes are ready.")
            }
        }
        val blocked = when (name) {
            "mic" -> tick >= 0 && !has(Manifest.permission.RECORD_AUDIO)
            "speech" -> Transcriber.changes >= 0 && Transcriber.usable == null && Transcriber.downloading.isEmpty()
            "ai" -> !LLM.ready && !Settings.aiSkipped
            else -> false
        }
        Row(Modifier.fillMaxWidth().padding(top = 10.dp), verticalAlignment = Alignment.CenterVertically) {
            if (step > 0) SoftButton("Back") { step-- }
            Spacer(Modifier.weight(1f))
            if (name == "ai" && !LLM.ready) SoftButton("Skip for now", Modifier.padding(end = 8.dp)) { Settings.aiSkipped = true; next() }
            PrimaryButton(if (name == "done") "Start" else "Continue", enabled = !blocked) { next() }
        }
    }
}

@Composable
private fun StatusLine(tick: Int, ok: Boolean, yes: String, no: String, fix: () -> Unit) {
    Card {
        Row(verticalAlignment = Alignment.CenterVertically) {
            Box(Modifier.size(10.dp).clip(CircleShape).background(if (ok && tick >= 0) C.green else C.red))
            T(if (ok) yes else no, 15, bold = true, modifier = Modifier.padding(start = 10.dp).weight(1f))
            if (!ok) SoftButton("Allow") { fix() }
        }
    }
}

/** The speech models, each with Download / Use / Delete. Used by the wizard and Settings. */
@Composable
fun SpeechModels() {
    val scope = rememberCoroutineScope()
    val changes = Transcriber.changes
    for (m in Transcriber.models) {
        val here = changes >= 0 && Transcriber.isDownloaded(m)
        val pct = Transcriber.downloading[m.id]
        val selected = Settings.speechModel == m.id
        Card(padding = 12.dp, onClick = { Settings.speechModel = m.id }) {
            Row(verticalAlignment = Alignment.CenterVertically) {
                Box(Modifier.size(18.dp).clip(CircleShape).border(2.dp, if (selected) C.accent else C.line2, CircleShape).padding(4.dp)
                    .background(if (selected) C.accent else Color.Transparent, CircleShape))
                Column(Modifier.weight(1f).padding(horizontal = 10.dp)) {
                    T("${m.name} · ${m.megabytes} MB", 15, bold = true)
                    T(m.blurb, 12, color = C.muted)
                    if (pct != null) LinearProgressIndicator({ pct / 100f }, Modifier.fillMaxWidth().padding(top = 6.dp).height(4.dp).clip(CircleShape), color = C.accent, trackColor = C.paper2)
                }
                when {
                    pct != null -> T("$pct%", 13, color = C.accent)
                    here -> SoftButton("Delete", color = C.muted) { Transcriber.delete(m) }
                    else -> SoftButton("Download") {
                        Settings.speechModel = m.id
                        scope.launch { runCatching { Transcriber.download(m) }.onFailure { AppModel.say(Bubble(Bubble.Kind.failure, "Download failed", it.userMessage(), seconds = null)) } }
                    }
                }
            }
        }
    }
}

/** Picking the engine and setting it up, for the wizard and Settings. */
@Composable
fun AiChoice() {
    val scope = rememberCoroutineScope()
    val engines = buildList {
        add(Engine.mac to "Your own Mac writes the notes with Claude Code. No key, nothing to pay. The Mac needs Nikxel open, on the same Wi-Fi.")
        add(Engine.claude to "Claude writes them through your own Anthropic API key. Works anywhere with internet.")
        if (GeminiNano.isSupported) add(Engine.gemini to "Gemini Nano writes them on this phone: free and private, but a smaller model, best for short recordings.")
    }
    for ((e, blurb) in engines) {
        val selected = Settings.engine == e && Settings.enginePicked
        Card(padding = 12.dp, onClick = { Settings.engine = e; AppModel.retryWaiting() }) {
            Row(verticalAlignment = Alignment.CenterVertically) {
                Box(Modifier.size(18.dp).clip(CircleShape).border(2.dp, if (selected) C.accent else C.line2, CircleShape).padding(4.dp)
                    .background(if (selected) C.accent else Color.Transparent, CircleShape))
                Column(Modifier.padding(start = 10.dp)) {
                    T(e.title, 15, bold = true)
                    T(blurb, 12, color = C.muted)
                }
            }
            if (selected) {
                Spacer(Modifier.height(10.dp))
                when (e) {
                    Engine.mac -> MacPairPanel()
                    Engine.claude -> {
                        Field(Settings.claudeKey, { Settings.claudeKey = it.trim(); AppModel.retryWaiting() }, "sk-ant-…  (your Anthropic API key)", secret = true)
                        T("The key is kept encrypted on this phone and only ever sent to Anthropic.", 12, color = C.muted, modifier = Modifier.padding(top = 6.dp))
                    }
                    Engine.gemini -> {
                        val dl = GeminiNano.downloading
                        when {
                            GeminiNano.isAvailable -> T("Gemini Nano is ready on this phone.", 13, color = C.green)
                            dl != null || GeminiNano.status == FeatureStatus.DOWNLOADING -> T(dl ?: "Downloading…", 13, color = C.accent)
                            else -> SoftButton("Download Gemini Nano's model") { scope.launch { GeminiNano.download(); AppModel.retryWaiting() } }
                        }
                    }
                }
            }
        }
    }
}
