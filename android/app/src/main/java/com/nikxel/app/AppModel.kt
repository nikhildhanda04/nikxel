package com.nikxel.app

import android.Manifest
import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.content.pm.ServiceInfo
import android.media.projection.MediaProjection
import android.media.projection.MediaProjectionManager
import android.net.Uri
import android.os.Build
import android.os.IBinder
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import androidx.core.app.NotificationCompat
import androidx.core.content.ContextCompat
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.ProcessLifecycleOwner
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job as CoJob
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import java.io.File
import java.time.LocalDateTime
import java.time.ZoneId

/**
 * A speech card above the avatar (the Mac's NikxelCard): one at a time, newest wins.
 * Ready cards fade; failures stay until tapped, because a failure shouldn't scroll past unseen.
 */
data class Bubble(
    val kind: Kind, val title: String, val body: String = "", val action: Action? = null,
    val seconds: Double? = 25.0, val id: Long = System.nanoTime(),
) {
    enum class Kind { ready, info, failure }
    sealed interface Action {
        data class OpenNote(val file: File) : Action
        data object OpenLibrary : Action
        data object OpenSettings : Action
        data class Retry(val jobId: String) : Action
    }
}

enum class AppTab { home, library, chat, today, settings }

object AppModel {
    val scope = CoroutineScope(SupervisorJob() + Dispatchers.Main.immediate)
    val recorder = Recorder()

    var tab by mutableStateOf(AppTab.home)
    var openNote by mutableStateOf<Note?>(null)
    /** The Organization pages (projects, shared minutes, Shared by me), over the tabs. */
    var openOrg by mutableStateOf(false)
    var bubble by mutableStateOf<Bubble?>(null)
        private set
    /** Job id → what it's doing now, for the avatar's card, the notification and the Library rows. */
    var status by mutableStateOf(mapOf<String, String>())
        private set
    var progress by mutableStateOf(mapOf<String, Double>())
        private set
    private var transient by mutableStateOf<Pair<AvatarPose, Long>?>(null)
    private var currentStamp: String? = null
    var currentMode by mutableStateOf(CaptureMode.meeting)
        private set
    private var bubbleJob: CoJob? = null

    val isRecording: Boolean get() = recorder.isRecording
    val isBusy: Boolean get() = status.isNotEmpty()

    /** What the avatar is doing right now, in the Mac's priority order. */
    val pose: AvatarPose
        get() {
            if (recorder.isRecording) return AvatarPose.recording
            transient?.let { if (it.second > System.currentTimeMillis()) return it.first }
            if (bubble?.kind == Bubble.Kind.failure) return AvatarPose.alert
            if (isBusy) return AvatarPose.typing
            return AvatarPose.idle
        }

    fun flash(pose: AvatarPose, seconds: Double = 2.0) {
        val until = System.currentTimeMillis() + (seconds * 1000).toLong()
        transient = pose to until
        scope.launch { delay((seconds * 1000).toLong() + 50); if ((transient?.second ?: 0) <= System.currentTimeMillis()) transient = null }
    }

    fun say(b: Bubble) {
        bubble = b
        bubbleJob?.cancel()
        b.seconds?.let { s -> bubbleJob = scope.launch { delay((s * 1000).toLong()); if (bubble?.id == b.id) bubble = null } }
    }

    fun dismissBubble() { bubble = null }

    fun tapBubble() {
        val b = bubble ?: return
        bubble = null
        when (val a = b.action) {
            is Bubble.Action.OpenNote -> { Library.reload(); Library.note(a.file)?.let { tab = AppTab.library; openNote = it } }
            Bubble.Action.OpenLibrary -> tab = AppTab.library
            Bubble.Action.OpenSettings -> tab = AppTab.settings
            is Bubble.Action.Retry -> Library.jobs.firstOrNull { it.id == a.jobId }?.let { j -> scope.launch { process(j) } }
            null -> {}
        }
    }

    fun setStatus(id: String, text: String?, p: Double? = null) {
        status = if (text == null) status - id else status + (id to text)
        progress = if (text == null || p == null) (if (text == null) progress - id else progress) else progress + (id to p)
        RecordService.sync()
        FloatingAvatar.refresh()
    }

    // Recording

    /** Called by RecordService once it is in the foreground (which is what lets the mic run in the background). */
    fun beginRecording(mode: CaptureMode, projection: MediaProjection?) {
        if (recorder.isRecording) return
        val stamp = LocalDateTime.now().format(Paths.stamp)
        try {
            recorder.start(File(Paths.recordings, "$stamp.m4a"), projection)
        } catch (e: Exception) {
            say(Bubble(Bubble.Kind.failure, "Recording didn't start", e.userMessage(), seconds = null))
            RecordService.sync()
            return
        }
        currentStamp = stamp
        currentMode = mode
        tab = AppTab.home
        say(Bubble(Bubble.Kind.info, "Recording ${mode.title.lowercase()}",
            if (recorder.withPhoneAudio) "The mic and this phone's sound. Lock the phone if you like." else "Lock the phone if you like. I'll keep listening.",
            seconds = 4.0))
        RecordService.sync()
        FloatingAvatar.sync(Paths.app)
        FloatingAvatar.refresh()
        NikxelWidget.refresh()
        RecordTile.refresh()
    }

    fun stopRecording() {
        val stamp = currentStamp ?: return
        if (!recorder.isRecording) return
        val started = LocalDateTime.ofInstant(java.time.Instant.ofEpochMilli(recorder.startedAt), ZoneId.systemDefault())
        val duration = recorder.stop()
        currentStamp = null
        val job = Job(stamp, currentMode, started, duration, Job.Stage.transcribing)
        Library.upsert(job)
        FloatingAvatar.sync(Paths.app)
        FloatingAvatar.refresh()
        NikxelWidget.refresh()
        RecordTile.refresh()
        if (duration < 2) {
            Library.discard(job)
            say(Bubble(Bubble.Kind.info, "That was too short to keep", seconds = 4.0))
            RecordService.sync()
            return
        }
        scope.launch { process(job) }
    }

    fun toggleMute() {
        if (!recorder.isRecording) return
        recorder.isMuted = !recorder.isMuted
        RecordService.sync()
    }

    /** A recording made somewhere else (shared into Nikxel, or picked in the Library): copy it in and write it up. */
    fun importAudio(uri: Uri, mode: CaptureMode) {
        scope.launch {
            val stamp = LocalDateTime.now().format(Paths.stamp)
            val file = File(Paths.recordings, "$stamp.m4a")
            try {
                withContext(Dispatchers.IO) {
                    Paths.app.contentResolver.openInputStream(uri)!!.use { input -> file.outputStream().use { input.copyTo(it) } }
                }
                val seconds = Transcriber.duration(file)
                if (seconds <= 0) throw AppError("Nikxel can't read the sound in that file.")
                val job = Job(stamp, mode, LocalDateTime.now(), seconds, Job.Stage.transcribing)
                Library.upsert(job)
                tab = AppTab.home
                say(Bubble(Bubble.Kind.info, "Got it", "Listening to the file now.", seconds = 4.0))
                process(job)
            } catch (e: Exception) {
                file.delete()
                say(Bubble(Bubble.Kind.failure, "That file couldn't be opened", e.userMessage(), seconds = null))
            }
        }
    }

    // Turning a recording into a note

    /** Recordings that stopped because the AI wasn't ready: finish them now that it is. */
    fun retryWaiting() {
        if (!LLM.ready) return
        for (j in Library.jobs) {
            if (j.stage == Job.Stage.failed && status[j.id] == null && (j.error ?: "").startsWith("Waiting for the AI")) {
                scope.launch { process(j) }
            }
        }
    }

    suspend fun process(original: Job) {
        var job = original
        if (status[job.id] != null) return
        val meeting = job.mode == CaptureMode.meeting
        try {
            if (!job.hasTranscript) {
                job = job.copy(stage = Job.Stage.transcribing, error = null); Library.upsert(job)
                if (Transcriber.usable == null) {
                    setStatus(job.id, "Getting the speech model…", 0.01)
                    val m = Transcriber.current
                    val watcher = scope.launch {
                        while (true) { delay(500); Transcriber.downloading[m.id]?.let { setStatus(job.id, "Getting the speech model… $it%", 0.01) } }
                    }
                    try { Transcriber.download(m) } finally { watcher.cancel() }
                }
                setStatus(job.id, "Listening back…", 0.02)
                var last = -1
                val text = Transcriber.transcribe(job.audioFile, timestamps = meeting) { p ->
                    val pct = (p * 100).toInt()
                    if (pct != last) { last = pct; scope.launch { setStatus(job.id, "Listening back… $pct%", p * 0.6) } }
                }
                withContext(Dispatchers.IO) { job.transcriptFile.writeText(text) }
            }
            val transcript = withContext(Dispatchers.IO) { runCatching { job.transcriptFile.readText() }.getOrNull() }
                ?: throw AppError("The transcript couldn't be read.")
            // Say so now, not after waiting for the AI: a silent recording has nothing to wait for.
            Summarizer.requireSpeech(transcript)
            job = job.copy(stage = Job.Stage.summarizing, error = null); Library.upsert(job)
            if (Settings.engine == Engine.gemini) GeminiNano.refresh()
            LLM.notReadyReason?.let { why ->
                // Not a failure of the recording: it waits, and finishes when the AI is ready.
                job = job.copy(stage = Job.Stage.failed, error = "Waiting for the AI: $why"); Library.upsert(job)
                setStatus(job.id, null)
                say(Bubble(Bubble.Kind.info, "Saved. I'll write it once the AI is ready", why, Bubble.Action.OpenSettings, 12.0))
                return
            }
            setStatus(job.id, if (meeting) "Writing the minutes…" else "Writing the notes…", 0.65)
            val out = Summarizer.summarize(transcript, job.mode, job.startedAt, job.duration) { s ->
                scope.launch { if (status[job.id] != null) setStatus(job.id, s, minOf(0.95, (progress[job.id] ?: 0.65) + 0.05)) }
            }
            val file = withContext(Dispatchers.IO) { save(job, out.markdown, out.title) }
            Library.finish(job)
            Library.reload()
            setStatus(job.id, null)
            val headline = Note.headline(out.markdown)
            flash(AvatarPose.momReady, 3.0)
            val title = if (meeting) "Minutes ready" else "Notes ready"
            say(Bubble(Bubble.Kind.ready, title, headline, Bubble.Action.OpenNote(file)))
            Notify.ready(title, headline, file)
            Automations.fire(job.mode, file)
        } catch (e: kotlinx.coroutines.CancellationException) {
            setStatus(job.id, null)
            throw e
        } catch (e: Throwable) {
            android.util.Log.e("Nikxel", "process", e)
            setStatus(job.id, null)
            val message = e.userMessage()
            job = job.copy(stage = Job.Stage.failed, error = message); Library.upsert(job)
            say(Bubble(Bubble.Kind.failure,
                if (job.hasTranscript) "The summary didn't finish" else "Transcription didn't finish",
                "$message${if (job.hasTranscript) " The transcript is saved, tap to try again." else " Tap to try again."}",
                Bubble.Action.Retry(job.id), null))
            Notify.ready("Nikxel couldn't finish", message, null)
        }
    }

    /** Writes "<stamp>.md" beside its transcript (and the audio, if kept), then names it. */
    private fun save(job: Job, markdown: String, title: String?): File {
        val dir = Paths.folder(job.mode)
        val md = File(dir, "${job.stamp}.md")
        md.writeText(markdown.trimEnd() + "\n")
        val tx = File(dir, "${job.stamp}.transcript.txt")
        tx.delete()
        if (!job.transcriptFile.renameTo(tx)) { job.transcriptFile.copyTo(tx, true); job.transcriptFile.delete() }
        if (Settings.keepAudio) job.audioFile.renameTo(File(dir, "${job.stamp}.m4a")) else job.audioFile.delete()
        if (title != null && NoteName.clean(title).isNotEmpty()) runCatching { return NoteName.rename(md, title) }
        return md
    }

    /** Regenerates a finished note from its transcript (e.g. after switching engine or template). */
    suspend fun regenerate(note: Note, template: String? = null): Note? {
        if (!note.hasTranscript) throw AppError("This note has no transcript beside it.")
        val transcript = withContext(Dispatchers.IO) { note.transcriptFile.readText() }
        val id = note.id
        setStatus(id, "Rewriting…")
        try {
            val duration = if (note.hasAudio) Transcriber.duration(note.audioFile) else 0.0
            val out = Summarizer.summarize(transcript, note.mode, note.date, duration, template) { s -> scope.launch { if (status[id] != null) setStatus(id, s) } }
            NoteEdit.backup(note)
            note.file.writeText(out.markdown.trimEnd() + "\n")
            Library.reload()
            return Library.note(note.file)
        } finally { setStatus(id, null) }
    }

    val inForeground: Boolean get() = ProcessLifecycleOwner.get().lifecycle.currentState.isAtLeast(Lifecycle.State.STARTED)
}

/** Notifications: the recording one lives in RecordService; these are the ones that come and go. */
object Notify {
    const val RECORDING = "recording"
    const val READY = "ready"
    const val REMINDERS = "reminders"
    private var next = 1000

    fun init(context: Context) {
        val nm = context.getSystemService(NotificationManager::class.java)
        nm.createNotificationChannel(NotificationChannel(RECORDING, "Recording", NotificationManager.IMPORTANCE_LOW).apply {
            description = "Shown while Nikxel records and while it writes the notes."
        })
        nm.createNotificationChannel(NotificationChannel(READY, "Notes ready", NotificationManager.IMPORTANCE_DEFAULT))
        nm.createNotificationChannel(NotificationChannel(REMINDERS, "Meetings and reminders", NotificationManager.IMPORTANCE_HIGH))
    }

    val allowed: Boolean
        get() = Build.VERSION.SDK_INT < 33 ||
            ContextCompat.checkSelfPermission(Paths.app, Manifest.permission.POST_NOTIFICATIONS) == PackageManager.PERMISSION_GRANTED

    fun open(extras: Intent.() -> Unit = {}): PendingIntent {
        val i = Intent(Paths.app, MainActivity::class.java).addFlags(Intent.FLAG_ACTIVITY_SINGLE_TOP or Intent.FLAG_ACTIVITY_NEW_TASK).apply(extras)
        return PendingIntent.getActivity(Paths.app, next++, i, PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE)
    }

    fun post(channel: String, title: String, body: String, intent: PendingIntent = open(), id: Int = next++,
             build: NotificationCompat.Builder.() -> Unit = {}) {
        if (!allowed) return
        val n = NotificationCompat.Builder(Paths.app, channel).setSmallIcon(R.drawable.ic_stat_nikxel)
            .setContentTitle(title).setContentText(body).setStyle(NotificationCompat.BigTextStyle().bigText(body))
            .setContentIntent(intent).setAutoCancel(true).apply(build).build()
        Paths.app.getSystemService(NotificationManager::class.java).notify(id, n)
    }

    /** Only when Nikxel isn't on screen: the avatar's card says it otherwise. */
    fun ready(title: String, body: String, note: File?) {
        if (AppModel.inForeground) return
        post(READY, title, body, open { if (note != null) putExtra("note", note.path) })
    }
}

/**
 * The foreground service that keeps Nikxel alive while it records (with the screen
 * locked or another app in front) and while it writes the notes. Its notification
 * is the phone's version of the iPhone's Live Activity: the timer with Mute and
 * Stop, then "Writing the minutes…".
 */
class RecordService : Service() {
    companion object {
        const val START = "com.nikxel.app.START"
        const val STOP = "com.nikxel.app.STOP"
        const val MUTE = "com.nikxel.app.MUTE"
        const val WORK = "com.nikxel.app.WORK"
        private const val ID = 1
        private var live: RecordService? = null

        /** Starts recording. Call with the app on screen: Android only lets the mic start then. */
        fun start(context: Context, mode: CaptureMode, resultCode: Int = 0, projection: Intent? = null) {
            val i = Intent(context, RecordService::class.java).setAction(START).putExtra("mode", mode.name)
                .putExtra("code", resultCode).putExtra("projection", projection)
            ContextCompat.startForegroundService(context, i)
        }

        fun send(context: Context, action: String) {
            if (live != null) context.startService(Intent(context, RecordService::class.java).setAction(action))
        }

        /** Something changed: refresh the notification, start the service for background work, or let it go. */
        fun sync() {
            val s = live
            if (s != null) { s.refresh(); return }
            if (AppModel.isBusy) {
                runCatching {
                    ContextCompat.startForegroundService(Paths.app, Intent(Paths.app, RecordService::class.java).setAction(WORK))
                }
            }
        }
    }

    private var projection: MediaProjection? = null

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onCreate() { super.onCreate(); live = this }

    override fun onDestroy() {
        live = null
        projection?.stop()
        if (AppModel.isRecording) AppModel.stopRecording()
        super.onDestroy()
    }

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        when (intent?.action) {
            START -> {
                val mode = CaptureMode.of(intent.getStringExtra("mode"))
                @Suppress("DEPRECATION") val data = intent.getParcelableExtra<Intent>("projection")
                val wantsPhone = data != null
                val ok = foreground(recording = true, phoneAudio = wantsPhone, mode = mode)
                if (!ok) {
                    AppModel.say(Bubble(Bubble.Kind.failure, "Recording didn't start",
                        "Android didn't let the microphone start. Open Nikxel and try again.", seconds = null))
                    stopSelf(); return START_NOT_STICKY
                }
                if (data != null) {
                    projection = runCatching {
                        getSystemService(MediaProjectionManager::class.java).getMediaProjection(intent.getIntExtra("code", 0), data)
                    }.getOrNull()
                    projection?.registerCallback(object : MediaProjection.Callback() {}, null)
                }
                AppModel.beginRecording(mode, projection)
                refresh()
            }
            STOP -> AppModel.stopRecording()
            MUTE -> AppModel.toggleMute()
            WORK -> if (!foreground(recording = false, phoneAudio = false, mode = AppModel.currentMode)) stopSelf()
        }
        return START_NOT_STICKY
    }

    private fun foreground(recording: Boolean, phoneAudio: Boolean, mode: CaptureMode): Boolean {
        var type = if (recording) ServiceInfo.FOREGROUND_SERVICE_TYPE_MICROPHONE else ServiceInfo.FOREGROUND_SERVICE_TYPE_DATA_SYNC
        if (recording && phoneAudio) type = type or ServiceInfo.FOREGROUND_SERVICE_TYPE_MEDIA_PROJECTION
        return runCatching { startForeground(ID, notification(recordingMode = if (recording) mode else null), type) }
            .onFailure { android.util.Log.e("Nikxel", "foreground", it) }.isSuccess
    }

    private fun action(action: String) = PendingIntent.getService(this, action.hashCode(),
        Intent(this, RecordService::class.java).setAction(action), PendingIntent.FLAG_IMMUTABLE)

    private fun notification(recordingMode: CaptureMode? = if (AppModel.isRecording) AppModel.currentMode else null): Notification {
        val b = NotificationCompat.Builder(this, Notify.RECORDING).setSmallIcon(R.drawable.ic_stat_nikxel)
            .setOngoing(true).setOnlyAlertOnce(true).setContentIntent(Notify.open())
            .setForegroundServiceBehavior(NotificationCompat.FOREGROUND_SERVICE_IMMEDIATE)
        if (recordingMode != null) {
            val r = AppModel.recorder
            b.setContentTitle("Recording ${recordingMode.title.lowercase()}")
                .setContentText(if (r.isMuted) "Mic muted" else if (r.withPhoneAudio) "Listening to the mic and this phone…" else "Listening…")
                .setUsesChronometer(true).setWhen(if (r.startedAt > 0) r.startedAt else System.currentTimeMillis())
                .setColor(0xFFC2410C.toInt()).setColorized(true)
                .addAction(0, if (r.isMuted) "Unmute" else "Mute", action(MUTE))
                .addAction(0, "Stop", action(STOP))
        } else {
            val id = AppModel.status.keys.firstOrNull()
            val text = id?.let { AppModel.status[it] } ?: "Finishing up…"
            b.setContentTitle(text).setContentText("Nikxel is working on your recording")
            val p = id?.let { AppModel.progress[it] }
            if (p != null) b.setProgress(100, (p * 100).toInt(), false) else b.setProgress(0, 0, true)
        }
        return b.build()
    }

    fun refresh() {
        if (!AppModel.isRecording && !AppModel.isBusy) {
            projection?.stop(); projection = null
            stopForeground(STOP_FOREGROUND_REMOVE)
            stopSelf()
            return
        }
        if (!AppModel.isRecording && projection != null) { projection?.stop(); projection = null }
        runCatching { getSystemService(NotificationManager::class.java).notify(ID, notification()) }
    }
}
