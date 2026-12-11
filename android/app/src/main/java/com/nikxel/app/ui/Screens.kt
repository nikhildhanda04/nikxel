package com.nikxel.app.ui

import android.Manifest
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.graphics.pdf.PdfDocument
import android.media.MediaPlayer
import android.net.Uri
import android.provider.Settings as SystemSettings
import android.text.StaticLayout
import android.text.TextPaint
import androidx.activity.compose.BackHandler
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ColumnScope
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.imePadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.statusBarsPadding
import androidx.compose.foundation.layout.systemBarsPadding
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.lazy.rememberLazyListState
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.selection.SelectionContainer
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.outlined.ArrowBack
import androidx.compose.material.icons.automirrored.outlined.OpenInNew
import androidx.compose.material.icons.automirrored.outlined.Send
import androidx.compose.material.icons.outlined.CheckBox
import androidx.compose.material.icons.outlined.CheckBoxOutlineBlank
import androidx.compose.material.icons.outlined.Close
import androidx.compose.material.icons.outlined.MoreVert
import androidx.compose.material.icons.outlined.Pause
import androidx.compose.material.icons.outlined.PlayArrow
import androidx.compose.material.icons.outlined.Stop
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.LinearProgressIndicator
import androidx.compose.material3.Slider
import androidx.compose.material3.SliderDefaults
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableFloatStateOf
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.unit.dp
import androidx.core.content.ContextCompat
import androidx.core.content.FileProvider
import androidx.lifecycle.compose.LifecycleResumeEffect
import com.nikxel.app.Account
import com.nikxel.app.AiChoice
import com.nikxel.app.AppModel
import com.nikxel.app.DaySend
import com.nikxel.app.AppTab
import com.nikxel.app.Automation
import com.nikxel.app.Automations
import com.nikxel.app.AvatarPose
import com.nikxel.app.Bubble
import com.nikxel.app.BuildConfig
import com.nikxel.app.CaptureMode
import com.nikxel.app.ChatModel
import com.nikxel.app.Corrections
import com.nikxel.app.DayReview
import com.nikxel.app.Engine
import com.nikxel.app.FloatingAvatar
import com.nikxel.app.JobRow
import com.nikxel.app.LLM
import com.nikxel.app.Library
import com.nikxel.app.LibrarySync
import com.nikxel.app.MacBridge
import com.nikxel.app.Note
import com.nikxel.app.NoteEdit
import com.nikxel.app.NotifLog
import com.nikxel.app.Notify
import com.nikxel.app.Paths
import com.nikxel.app.Settings
import com.nikxel.app.SpeechModels
import com.nikxel.app.SummaryTemplates
import com.nikxel.app.Summarizer
import com.nikxel.app.Tasks
import com.nikxel.app.Today
import com.nikxel.app.Transcriber
import com.nikxel.app.userMessage
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import java.io.File
import java.time.LocalDate
import java.time.LocalDateTime
import java.time.format.DateTimeFormatter
import java.util.Locale

private val dateLine = DateTimeFormatter.ofPattern("EEE d MMM, HH:mm", Locale.US)

@Composable
internal fun Page(title: String, onBack: (() -> Unit)? = null, actions: @Composable () -> Unit = {}, content: @Composable ColumnScope.() -> Unit) {
    Column(Modifier.fillMaxSize().let { if (onBack != null) it.systemBarsPadding() else it.statusBarsPadding() }) {
        Row(Modifier.fillMaxWidth().padding(start = if (onBack != null) 4.dp else 18.dp, end = 8.dp, top = 8.dp, bottom = 4.dp), verticalAlignment = Alignment.CenterVertically) {
            if (onBack != null) IconButton(onBack) { Icon(Icons.AutoMirrored.Outlined.ArrowBack, "Back", tint = C.ink) }
            T(title, if (onBack != null) 19 else 26, bold = true, modifier = Modifier.weight(1f), maxLines = 1)
            actions()
        }
        Column(Modifier.fillMaxSize().verticalScroll(rememberScrollState()).padding(horizontal = 18.dp).padding(bottom = 24.dp),
            verticalArrangement = Arrangement.spacedBy(10.dp), content = content)
    }
}

@Composable
internal fun Confirm(title: String, text: String, yes: String, onYes: () -> Unit, onClose: () -> Unit) {
    AlertDialog(onDismissRequest = onClose, containerColor = C.card, title = { T(title, 18, bold = true) }, text = { T(text, 14, color = C.ink2) },
        confirmButton = { SoftButton(yes, color = C.red) { onYes(); onClose() } }, dismissButton = { SoftButton("Cancel") { onClose() } })
}

@Composable
private fun Ask(title: String, initial: String, placeholder: String, yes: String, lines: Int = 1, onYes: (String) -> Unit, onClose: () -> Unit) {
    var text by remember { mutableStateOf(initial) }
    AlertDialog(onDismissRequest = onClose, containerColor = C.card, title = { T(title, 18, bold = true) },
        text = { Field(text, { text = it }, placeholder, singleLine = lines == 1, minLines = lines) },
        confirmButton = { PrimaryButton(yes, enabled = text.isNotBlank()) { onYes(text.trim()); onClose() } }, dismissButton = { SoftButton("Cancel") { onClose() } })
}

// Library

@Composable
fun LibraryScreen() {
    var query by remember { mutableStateOf("") }
    var filter by remember { mutableStateOf<CaptureMode?>(null) }
    val pick = rememberLauncherForActivityResult(ActivityResultContracts.GetContent()) { uri -> if (uri != null) AppModel.importAudio(uri, filter ?: Settings.captureMode) }
    val notes = Library.notes.filter { n ->
        (filter == null || n.mode == filter) && (query.isBlank() || n.title.contains(query, true) || n.headline.contains(query, true) || n.markdown.contains(query, true))
    }
    Column(Modifier.fillMaxSize().statusBarsPadding()) {
        Row(Modifier.fillMaxWidth().padding(start = 18.dp, end = 12.dp, top = 8.dp), verticalAlignment = Alignment.CenterVertically) {
            T("Library", 26, bold = true, modifier = Modifier.weight(1f))
            SoftButton("Add a recording") { pick.launch("audio/*") }
        }
        Column(Modifier.padding(horizontal = 18.dp, vertical = 8.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
            Field(query, { query = it }, "Search your minutes and notes")
            Segmented(listOf<Pair<CaptureMode?, String>>(null to "All", CaptureMode.meeting to "Meetings", CaptureMode.notes to "Notes"), filter) { filter = it }
        }
        LazyColumn(Modifier.fillMaxSize().padding(horizontal = 18.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
            if (Library.jobs.isNotEmpty()) {
                item { SectionLabel("Unfinished") }
                items(Library.jobs, key = { "job" + it.id }) { JobRow(it) }
            }
            if (notes.isEmpty()) item {
                T(if (Library.notes.isEmpty()) "Nothing here yet. Record a meeting and its minutes show up here." else "Nothing matches.", 14, color = C.muted,
                    modifier = Modifier.padding(top = 30.dp))
            }
            items(notes, key = { it.id }) { n ->
                Card(padding = 13.dp, onClick = { AppModel.openNote = n }) {
                    Row(verticalAlignment = Alignment.CenterVertically) {
                        T(n.title, 15, bold = true, modifier = Modifier.weight(1f), maxLines = 1)
                        T(n.mode.title, 11, color = C.muted)
                    }
                    T(n.date.format(dateLine) + (LibrarySync.from(n)?.let { " · $it" } ?: ""), 12, color = C.muted)
                    AppModel.status[n.id]?.let { T(it, 13, color = C.accent) }
                    if (n.headline.isNotEmpty()) T(n.headline, 13, color = C.ink2, maxLines = 2, modifier = Modifier.padding(top = 3.dp))
                }
            }
            item { Spacer(Modifier.height(16.dp)) }
        }
    }
}

private fun shareText(context: Context, note: Note) {
    val i = Intent(Intent.ACTION_SEND).setType("text/plain").putExtra(Intent.EXTRA_SUBJECT, note.title).putExtra(Intent.EXTRA_TEXT, note.markdown)
    context.startActivity(Intent.createChooser(i, "Share"))
}

private fun shareFile(context: Context, file: File, type: String) {
    val uri = FileProvider.getUriForFile(context, context.packageName + ".files", file)
    val i = Intent(Intent.ACTION_SEND).setType(type).putExtra(Intent.EXTRA_STREAM, uri).addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
    context.startActivity(Intent.createChooser(i, "Share"))
}

/** The summary as an A4 PDF, plain and readable. */
private fun pdf(context: Context, note: Note): File {
    val doc = PdfDocument()
    val w = 595; val h = 842; val margin = 48
    val text = note.markdown.lines().joinToString("\n") { l ->
        l.replace("**", "").replace(Regex("^#{1,4} "), "").replace(Regex("""^(\s*)[-*] \[ ]"""), "$1☐").replace(Regex("""^(\s*)[-*] \[[xX]]"""), "$1☑").replace(Regex("""^(\s*)[-*] """), "$1• ")
    }
    val paint = TextPaint().apply { textSize = 11f; color = android.graphics.Color.BLACK; isAntiAlias = true }
    val layout = StaticLayout.Builder.obtain(text, 0, text.length, paint, w - margin * 2).setLineSpacing(3f, 1f).build()
    var line = 0
    var page = 1
    while (line < layout.lineCount) {
        val p = doc.startPage(PdfDocument.PageInfo.Builder(w, h, page++).create())
        val top = layout.getLineTop(line)
        var end = line
        while (end < layout.lineCount && layout.getLineBottom(end) - top <= h - margin * 2) end++
        if (end == line) end++
        p.canvas.save()
        p.canvas.translate(margin.toFloat(), (margin - top).toFloat())
        p.canvas.clipRect(0, top, w - margin * 2, layout.getLineBottom(end - 1))
        layout.draw(p.canvas)
        p.canvas.restore()
        doc.finishPage(p)
        line = end
    }
    val out = File(Paths.ensure(File(context.cacheDir, "share")), "${note.stem}.pdf")
    out.outputStream().use { doc.writeTo(it) }
    doc.close()
    return out
}

@Composable
fun NoteScreen(initial: Note) {
    val context = LocalContext.current
    val scope = rememberCoroutineScope()
    var note by remember { mutableStateOf(initial) }
    var version by remember { mutableIntStateOf(0) }
    val md = remember(note.id, version) { note.markdown }
    var showTranscript by remember { mutableStateOf(false) }
    var menu by remember { mutableStateOf(false) }
    var dialog by remember { mutableStateOf("") }
    var busy by remember { mutableStateOf<String?>(null) }
    var message by remember { mutableStateOf<String?>(null) }
    val working = AppModel.status[note.id] ?: busy
    val askCalendar = rememberLauncherForActivityResult(ActivityResultContracts.RequestMultiplePermissions()) {}

    fun run(label: String, block: suspend () -> Unit) {
        scope.launch {
            busy = label; message = null
            try { block() } catch (e: Throwable) { message = e.userMessage() }
            busy = null; version++
        }
    }

    Column(Modifier.fillMaxSize().systemBarsPadding()) {
        Row(Modifier.fillMaxWidth().padding(start = 4.dp, end = 4.dp, top = 8.dp), verticalAlignment = Alignment.CenterVertically) {
            IconButton({ AppModel.openNote = null }) { Icon(Icons.AutoMirrored.Outlined.ArrowBack, "Back", tint = C.ink) }
            Column(Modifier.weight(1f)) {
                T(note.title, 18, bold = true, maxLines = 1)
                T("${note.mode.title} · ${note.date.format(dateLine)}" + (LibrarySync.from(note)?.let { " · $it" } ?: ""), 12, color = C.muted)
            }
            SoftButton("Edit", enabled = working == null) { dialog = "edit" }
            Box {
                IconButton({ menu = true }) { Icon(Icons.Outlined.MoreVert, "More", tint = C.ink) }
                DropdownMenu(menu, { menu = false }, containerColor = C.card) {
                    @Composable fun Item(label: String, enabled: Boolean = true, action: () -> Unit) =
                        DropdownMenuItem({ T(label, 15, color = if (enabled) C.ink else C.faint) }, { menu = false; action() }, enabled = enabled)
                    Item("Rename") { dialog = "rename" }
                    if (Account.signedIn) Item("Share to a project…") { dialog = "project" }
                    Item("Share as text") { shareText(context, note) }
                    Item("Share as Markdown file") { shareFile(context, note.file, "text/markdown") }
                    Item("Share as PDF") { runCatching { shareFile(context, pdf(context, note), "application/pdf") } }
                    if (note.hasAudio) Item("Share the audio") { shareFile(context, note.audioFile, "audio/mp4") }
                    Item("Copy everything") { copy(context, md) }
                    Item("Write it again", note.hasTranscript && working == null) {
                        run("Rewriting…") { AppModel.regenerate(note)?.let { note = it } }
                    }
                    Item("Write it again as…", note.hasTranscript && working == null) { dialog = "template" }
                    Item("Undo the last edit", NoteEdit.canUndo(note)) { runCatching { NoteEdit.undo(note) }; Library.reload(); version++ }
                    Item("Delete") { dialog = "delete" }
                }
            }
        }
        Column(Modifier.fillMaxSize().verticalScroll(rememberScrollState()).padding(horizontal = 18.dp).padding(bottom = 30.dp), verticalArrangement = Arrangement.spacedBy(10.dp)) {
            if (working != null) {
                Card(padding = 12.dp) {
                    T(working, 14, bold = true, color = C.accent)
                    LinearProgressIndicator(Modifier.fillMaxWidth().padding(top = 8.dp).height(4.dp).clip(CircleShape), color = C.accent, trackColor = C.paper2)
                }
            }
            message?.let { m -> Card(padding = 12.dp, onClick = { message = null }) { T(m, 14, color = C.ink2) } }
            if (note.hasAudio) AudioPlayer(note.audioFile)
            if (note.hasTranscript) Segmented(listOf(false to "Summary", true to "Transcript"), showTranscript, Modifier.fillMaxWidth()) { showTranscript = it }
            if (showTranscript) {
                val text = remember(note.id, version) { runCatching { note.transcriptFile.readText() }.getOrDefault("") }
                SelectionContainer { T(text, 14, color = C.ink2) }
            } else {
                Markdown(md, onToggle = { line, done ->
                    val task = line.split(" — ").first().replace("**", "").trim()
                    Tasks.toggle(md, task, done)?.let { note.file.writeText(it); Library.reload(); version++ }
                })
                val follow = remember(md) { note.followUps.filter { it.whenAt != null } }
                val mine = remember(md) { note.actionItems.filter { !it.done } }
                if (follow.isNotEmpty() || mine.isNotEmpty()) {
                    SectionLabel("Do something with it")
                    Card(padding = 12.dp) {
                        for (f in follow) {
                            SettingRow(f.title, f.whenAt!!.format(dateLine) + " · ${f.minutes} min") {
                                SoftButton("Add to calendar") {
                                    if (!Today.calendarWrite) askCalendar.launch(arrayOf(Manifest.permission.READ_CALENDAR, Manifest.permission.WRITE_CALENDAR))
                                    else message = runCatching { "Added to ${Today.addEvent(f, note.title)}." }.getOrElse { it.userMessage() }
                                }
                            }
                        }
                        if (mine.isNotEmpty()) {
                            SettingRow("${mine.size} open action item${if (mine.size == 1) "" else "s"}", "Keep them as reminders, due on their dates") {
                                SoftButton("Add as reminders") {
                                    val have = Today.reminders.map { it.title }.toSet()
                                    val added = mine.filter { it.task !in have }.onEach { Today.addReminder(it.task, it.dueDate?.atTime(9, 0)) }
                                    message = if (added.isEmpty()) "They're already in your reminders." else "Added ${added.size} to your reminders (Today tab)."
                                }
                            }
                        }
                    }
                }
            }
        }
    }

    when (dialog) {
        "rename" -> Ask("Rename", note.title, "A short name", "Rename", onYes = { name ->
            runCatching { Library.rename(note, name) }.onSuccess { it?.let { n -> note = n; AppModel.openNote = n } }.onFailure { message = it.userMessage() }
        }, onClose = { dialog = "" })
        "delete" -> Confirm("Delete this ${if (note.mode == CaptureMode.meeting) "meeting" else "note"}?", "The summary, its transcript and the audio are removed from this phone.", "Delete",
            { Library.delete(note); AppModel.openNote = null }, { dialog = "" })
        "edit" -> Ask("Edit in a sentence", "", "e.g. Speaker 2 is Rahul. Make the summary shorter.", "Apply", lines = 3, onYes = { instruction ->
            run("Editing…") { message = NoteEdit.apply(instruction, note); Library.reload() }
        }, onClose = { dialog = "" })
        "template" -> AlertDialog(onDismissRequest = { dialog = "" }, containerColor = C.card, title = { T("Write it again as…", 18, bold = true) },
            text = {
                Column {
                    for ((slug, name) in remember { SummaryTemplates.available() }) {
                        T(name, 15, modifier = Modifier.fillMaxWidth().clip(RoundedCornerShape(8.dp)).clickable {
                            dialog = ""
                            run("Rewriting as $name…") { AppModel.regenerate(note, slug)?.let { note = it } }
                        }.padding(vertical = 11.dp, horizontal = 4.dp))
                    }
                }
            }, confirmButton = {}, dismissButton = { SoftButton("Cancel") { dialog = "" } })
        "project" -> ShareToProject(note, onDone = { result -> dialog = ""; result?.let { message = it } })
    }
}

/** Picks one of the user's dashboard projects and sends this note's minutes there (never the transcript). */
@Composable
private fun ShareToProject(note: Note, onDone: (String?) -> Unit) {
    val scope = rememberCoroutineScope()
    var projects by remember { mutableStateOf<List<Account.Project>?>(null) }
    var error by remember { mutableStateOf<String?>(null) }
    var sending by remember { mutableStateOf<String?>(null) }
    LaunchedEffect(Unit) { runCatching { Account.projects() }.onSuccess { projects = it }.onFailure { error = it.userMessage() } }
    AlertDialog(onDismissRequest = { onDone(null) }, containerColor = C.card,
        title = { T("Share to a project", 18, bold = true) },
        text = {
            Column(verticalArrangement = Arrangement.spacedBy(4.dp)) {
                T("The minutes go to everyone on the project in ${Settings.orgName.ifEmpty { "your organization" }}. The transcript and audio stay on this phone.", 13, color = C.ink2)
                val list = projects
                // A failed send keeps the list under the message, so another tap tries again.
                error?.let { T(it, 14, color = C.red) }
                when {
                    sending != null -> T("Sending to $sending…", 14, bold = true, color = C.accent)
                    list == null -> if (error == null) T("Getting your projects…", 14, color = C.muted)
                    list.isEmpty() -> T("You're not on any project yet. Ask your admin to add you, or make one in Nikxel on your computer.", 14, color = C.muted)
                    else -> for (p in list) {
                        T(p.name, 15, modifier = Modifier.fillMaxWidth().clip(RoundedCornerShape(8.dp)).clickable {
                            sending = p.name; error = null
                            scope.launch {
                                val err = Account.share(note, p)
                                sending = null
                                if (err == null) onDone("Shared to ${p.name}.") else error = err
                            }
                        }.padding(vertical = 11.dp, horizontal = 4.dp))
                    }
                }
            }
        }, confirmButton = {}, dismissButton = { SoftButton("Cancel") { onDone(null) } })
}

@Composable
private fun AudioPlayer(file: File) {
    val player = remember(file.path) { runCatching { MediaPlayer().apply { setDataSource(file.path); prepare() } }.getOrNull() }
    var playing by remember { mutableStateOf(false) }
    var position by remember { mutableFloatStateOf(0f) }
    DisposableEffect(player) { onDispose { player?.release() } }
    if (player == null) return
    val total = player.duration.coerceAtLeast(1)
    LaunchedEffect(playing) {
        while (playing) {
            position = player.currentPosition.toFloat() / total
            if (!player.isPlaying) { playing = false; if (position > 0.98f) { player.seekTo(0); position = 0f } }
            delay(250)
        }
    }
    Card(padding = 8.dp) {
        Row(verticalAlignment = Alignment.CenterVertically) {
            IconButton({ if (playing) player.pause() else player.start(); playing = !playing }) {
                Icon(if (playing) Icons.Outlined.Pause else Icons.Outlined.PlayArrow, if (playing) "Pause" else "Play", tint = C.ink)
            }
            Slider(position, { position = it; player.seekTo((it * total).toInt()) }, Modifier.weight(1f),
                colors = SliderDefaults.colors(thumbColor = C.ink, activeTrackColor = C.ink, inactiveTrackColor = C.line2))
            T(Transcriber.clock(total / 1000.0), 12, color = C.muted, modifier = Modifier.padding(horizontal = 8.dp))
        }
    }
}

// Chat

/**
 * The chat. In the app it's a tab; tapping the floating avatar opens the same chat
 * as a popup over whatever app is on screen (ChatPopupActivity), like the chat
 * bubble a click on the Mac avatar opens. The popup passes [onClose] and [onOpenApp].
 */
@Composable
fun ChatScreen(modifier: Modifier = Modifier.fillMaxSize().statusBarsPadding().imePadding(), onClose: (() -> Unit)? = null, onOpenApp: (() -> Unit)? = null) {
    var input by remember { mutableStateOf("") }
    val turns = ChatModel.turns
    val streaming = ChatModel.streaming
    val list = rememberLazyListState()
    val popup = onClose != null
    LaunchedEffect(turns.size, streaming) { list.scrollToItem((turns.size + 2).coerceAtLeast(0)) }
    Column(modifier) {
        Row(Modifier.fillMaxWidth().padding(start = if (popup) 14.dp else 18.dp, end = if (popup) 4.dp else 12.dp, top = 8.dp), verticalAlignment = Alignment.CenterVertically) {
            AnimatedSprite(if (ChatModel.isStreaming) AvatarPose.thinking else AvatarPose.idle, Modifier.size(if (popup) 34.dp else 40.dp))
            T("Chat", if (popup) 20 else 26, bold = true, modifier = Modifier.weight(1f).padding(start = 8.dp))
            if (turns.isNotEmpty()) SoftButton("New chat") { ChatModel.clear() }
            if (onOpenApp != null) IconButton(onOpenApp) { Icon(Icons.AutoMirrored.Outlined.OpenInNew, "Open Nikxel", tint = C.muted) }
            if (onClose != null) IconButton(onClose) { Icon(Icons.Outlined.Close, "Close", tint = C.muted) }
        }
        LazyColumn(Modifier.weight(1f).fillMaxWidth().padding(horizontal = 14.dp), state = list, verticalArrangement = Arrangement.spacedBy(8.dp)) {
            if (turns.isEmpty() && streaming == null) item {
                Column(Modifier.padding(top = 24.dp, start = 4.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
                    T("Ask me about your meetings, tasks and day. I look things up myself.", 15, color = C.ink2)
                    for (s in listOf("What's on my calendar today?", "What are my open tasks?", "Sum up my last meeting", "Remind me to call the client tomorrow at 10")) {
                        Card(padding = 11.dp, onClick = { ChatModel.send(s) }) { T(s, 14) }
                    }
                    LLM.notReadyReason?.let { T(it, 13, color = C.red) }
                }
            }
            items(turns.size) { i -> Turn(turns[i].isUser, turns[i].text) }
            if (streaming != null) item {
                if (streaming.isNotEmpty()) Turn(false, streaming)
                T(ChatModel.toolStatus ?: if (streaming.isEmpty()) "Thinking…" else "", 13, color = C.accent, modifier = Modifier.padding(start = 6.dp))
            }
            ChatModel.error?.let { e -> item { Card(padding = 12.dp) { T(e, 14, color = C.red) } } }
            item { Spacer(Modifier.height(6.dp)) }
        }
        Row(Modifier.fillMaxWidth().padding(horizontal = 12.dp, vertical = 8.dp), verticalAlignment = Alignment.Bottom) {
            Field(input, { input = it }, "Ask Nikxel…", Modifier.weight(1f), singleLine = false)
            Spacer(Modifier.width(6.dp))
            if (ChatModel.isStreaming) IconButton({ ChatModel.stop() }) { Icon(Icons.Outlined.Stop, "Stop", tint = C.red) }
            else IconButton({ ChatModel.send(input); input = "" }, enabled = input.isNotBlank()) {
                Icon(Icons.AutoMirrored.Outlined.Send, "Send", tint = if (input.isNotBlank()) C.accent else C.faint)
            }
        }
    }
}

@Composable
private fun Turn(user: Boolean, text: String) {
    Row(Modifier.fillMaxWidth(), horizontalArrangement = if (user) Arrangement.End else Arrangement.Start) {
        Box(Modifier.widthIn(max = 330.dp).clip(RoundedCornerShape(16.dp)).background(if (user) C.cloud else C.card).padding(horizontal = 13.dp, vertical = 9.dp)) {
            if (user) T(text, 15) else Markdown(text)
        }
    }
}

// Today

@Composable
fun TodayScreen() {
    val context = LocalContext.current
    val scope = rememberCoroutineScope()
    var tick by remember { mutableIntStateOf(0) }
    val askCalendar = rememberLauncherForActivityResult(ActivityResultContracts.RequestMultiplePermissions()) { tick++; scope.launch { Today.refresh() } }
    LifecycleResumeEffect(Unit) { scope.launch { Today.refresh() }; onPauseOrDispose {} }
    var mineOnly by remember { mutableStateOf(false) }
    var newReminder by remember { mutableStateOf("") }
    var writing by remember { mutableStateOf(false) }
    var reviewError by remember { mutableStateOf<String?>(null) }
    var past by remember { mutableStateOf<Pair<LocalDate, File>?>(null) }
    var showPast by remember { mutableStateOf(false) }
    var reviewVersion by remember { mutableIntStateOf(0) }
    var sendDay by remember { mutableStateOf<Pair<String, String>?>(null) }
    val today = LocalDate.now()
    val tf = DateTimeFormatter.ofPattern("HH:mm")

    Page("Today") {
        T(today.format(DateTimeFormatter.ofPattern("EEEE, d MMMM", Locale.US)), 14, color = C.muted)

        SectionLabel("Calendar")
        if (tick >= 0 && !Today.calendarAccess) {
            Card {
                T("See your meetings here", 15, bold = true)
                T("Nikxel reads the calendars already on this phone (Google and any other account). Nothing is uploaded.", 13, color = C.ink2)
                SoftButton("Allow the calendar", Modifier.padding(top = 8.dp)) { askCalendar.launch(arrayOf(Manifest.permission.READ_CALENDAR, Manifest.permission.WRITE_CALENDAR)) }
            }
        } else if (Today.events.isEmpty()) {
            T("Nothing on the calendar today or tomorrow.", 14, color = C.muted)
        } else {
            for (day in listOf(today, today.plusDays(1))) {
                val list = Today.events.filter { it.start.toLocalDate() == day }
                if (list.isEmpty()) continue
                if (day != today) T("Tomorrow", 13, bold = true, color = C.muted)
                Card(padding = 12.dp) {
                    for (e in list) {
                        SettingRow(e.title, (if (e.allDay) "All day" else "${e.start.format(tf)} – ${e.end.format(tf)}") + (e.location?.takeIf { !it.startsWith("http") }?.let { " · $it" } ?: "")) {
                            e.link?.let { link -> SoftButton("Join") { runCatching { context.startActivity(Intent(Intent.ACTION_VIEW, Uri.parse(link))) } } }
                        }
                    }
                }
            }
        }

        SectionLabel("Reminders")
        Card(padding = 12.dp) {
            for (r in Today.openReminders) {
                Row(Modifier.fillMaxWidth().clip(RoundedCornerShape(8.dp)).clickable { Today.delete(r) }.padding(vertical = 7.dp), verticalAlignment = Alignment.CenterVertically) {
                    Icon(Icons.Outlined.CheckBoxOutlineBlank, "Done", Modifier.size(20.dp), tint = C.muted)
                    Column(Modifier.padding(start = 10.dp)) {
                        T(r.title, 15)
                        r.due?.let { T(it.format(dateLine), 12, color = if (it.isBefore(LocalDateTime.now())) C.red else C.muted) }
                    }
                }
            }
            Row(verticalAlignment = Alignment.CenterVertically) {
                Field(newReminder, { newReminder = it }, "Add a reminder", Modifier.weight(1f))
                SoftButton("Add", Modifier.padding(start = 8.dp), enabled = newReminder.isNotBlank()) { Today.addReminder(newReminder, null); newReminder = "" }
            }
            T("Or tell me in Chat: \"remind me to send the invoice on Friday at 4\".", 12, color = C.muted, modifier = Modifier.padding(top = 6.dp))
        }

        val tasks = remember(Library.notes, mineOnly) { Tasks.all().filter { !mineOnly || it.isMine } }
        SectionLabel("Tasks from your meetings")
        Segmented(listOf(false to "Everyone's", true to "Mine"), mineOnly, Modifier.fillMaxWidth()) { mineOnly = it }
        if (tasks.isEmpty()) T(if (mineOnly) "No tasks with your name on them. Set your name in Settings so I know which are yours." else "Action items from your meetings show up here.", 14, color = C.muted)
        else Card(padding = 12.dp) {
            for (t in tasks.take(40)) {
                Row(Modifier.fillMaxWidth().padding(vertical = 6.dp)) {
                    Icon(if (t.item.done) Icons.Outlined.CheckBox else Icons.Outlined.CheckBoxOutlineBlank, "Done",
                        Modifier.size(22.dp).clip(RoundedCornerShape(6.dp)).clickable { Tasks.setDone(t, !t.item.done) }, tint = if (t.item.done) C.green else C.muted)
                    Column(Modifier.padding(start = 10.dp).clickable { AppModel.openNote = t.note }) {
                        T(t.item.task, 15, color = if (t.item.done) C.muted else C.ink)
                        T(listOfNotNull(t.item.owner, t.item.due?.let { "due $it" }, t.note.title).joinToString(" · "), 12, color = C.muted)
                    }
                }
            }
        }

        SectionLabel("Day in review")
        val review = remember(reviewVersion, writing, DayReview.version) { DayReview.existing(today) }
        Card {
            if (review != null) Markdown(review) else T("In the evening I sum up your day: meetings, what got done, and what's open for tomorrow.", 14, color = C.ink2)
            reviewError?.let { T(it, 13, color = C.red, modifier = Modifier.padding(top = 6.dp)) }
            @OptIn(androidx.compose.foundation.layout.ExperimentalLayoutApi::class)
            androidx.compose.foundation.layout.FlowRow(Modifier.padding(top = 10.dp), horizontalArrangement = Arrangement.spacedBy(8.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
                SoftButton(if (writing) "Writing…" else if (review != null) "Write it again" else "Sum up my day", enabled = !writing) {
                    scope.launch {
                        writing = true; reviewError = null
                        runCatching { DayReview.write(today) }.onFailure { reviewError = it.userMessage() }
                        writing = false; reviewVersion++
                    }
                }
                if (review != null && Account.signedIn) SoftButton(if (DaySend.sent(today.toString()) != null) "Send again" else "Send my day") { sendDay = today.toString() to review }
                if (DayReview.all().isNotEmpty()) SoftButton("Past days") { showPast = true }
            }
        }
    }
    if (showPast) AlertDialog(onDismissRequest = { showPast = false }, containerColor = C.card, title = { T("Past days", 18, bold = true) }, text = {
        Column(Modifier.verticalScroll(rememberScrollState())) {
            for (d in remember { DayReview.all() }) {
                T(d.first.format(DateTimeFormatter.ofPattern("EEEE d MMMM yyyy", Locale.US)), 15,
                    modifier = Modifier.fillMaxWidth().clickable { past = d; showPast = false }.padding(vertical = 11.dp))
            }
        }
    }, confirmButton = { SoftButton("Close") { showPast = false } })
    sendDay?.let { (date, md) -> SendDayDialog(date, md) { sendDay = null; reviewVersion++ } }
    past?.let { d ->
        AlertDialog(onDismissRequest = { past = null }, containerColor = C.card, text = {
            Column(Modifier.verticalScroll(rememberScrollState())) { Markdown(remember(d) { runCatching { d.second.readText() }.getOrDefault("") }) }
        }, confirmButton = { SoftButton("Close") { past = null } }, dismissButton = {
            if (Account.signedIn) SoftButton("Send this day") { sendDay = d.first.toString() to runCatching { d.second.readText() }.getOrDefault(""); past = null }
        })
    }
}

// Settings

/** Pairing with the Mac, or the paired Mac's state. */
@Composable
fun MacPairPanel() {
    val scope = rememberCoroutineScope()
    var code by remember { mutableStateOf("") }
    var address by remember { mutableStateOf("") }
    var picked by remember { mutableStateOf<String?>(null) }
    var pairing by remember { mutableStateOf(false) }
    var reachable by remember { mutableStateOf<Boolean?>(null) }
    val paired = Settings.macToken.isNotEmpty() && Settings.macName.isNotEmpty()
    DisposableEffect(paired) {
        if (!paired) MacBridge.search()
        onDispose { MacBridge.stopSearching() }
    }
    LaunchedEffect(paired) { if (paired) reachable = MacBridge.reachable() }
    if (paired) {
        T("Paired with ${Settings.macName}", 14, bold = true)
        T(when (reachable) {
            null -> "Checking…"
            true -> "It's on this Wi-Fi and ready."
            false -> "Can't reach it right now. Recordings wait and are written up when the Mac is awake, on this Wi-Fi, with Nikxel open."
        }, 13, color = if (reachable == false) C.red else C.muted)
        Row(Modifier.padding(top = 8.dp), horizontalArrangement = Arrangement.spacedBy(8.dp)) {
            SoftButton("Check again") { scope.launch { reachable = null; reachable = MacBridge.reachable(); if (reachable == true) AppModel.retryWaiting() } }
            SoftButton("Forget this Mac", color = C.red) { MacBridge.forget() }
        }
        return
    }
    T("On the Mac: menu bar › Nikxel › Pair iPhone… shows a 6-digit code. Both need to be on the same Wi-Fi.", 13, color = C.ink2)
    Spacer(Modifier.height(8.dp))
    val macs = MacBridge.macs
    if (macs.isEmpty()) T("Looking for your Mac…", 13, color = C.muted)
    for (m in macs) {
        val on = (picked ?: macs.first()) == m
        T((if (on) "● " else "○ ") + m, 15, bold = on, modifier = Modifier.fillMaxWidth().clickable { picked = m }.padding(vertical = 6.dp))
    }
    Spacer(Modifier.height(6.dp))
    Field(code, { code = it.filter { c -> c.isDigit() }.take(6) }, "The 6-digit code")
    Spacer(Modifier.height(6.dp))
    Field(address, { address = it.trim() }, "Mac's address, only if it isn't found (e.g. 192.168.1.20)")
    MacBridge.lastError?.let { T(it, 13, color = C.red, modifier = Modifier.padding(top = 6.dp)) }
    val target = address.ifEmpty { picked ?: macs.firstOrNull() ?: "" }
    PrimaryButton(if (pairing) "Pairing…" else "Pair", Modifier.padding(top = 8.dp), enabled = !pairing && code.length == 6 && target.isNotEmpty()) {
        scope.launch {
            pairing = true
            if (MacBridge.pair(target, code)) { Settings.engine = Engine.mac; AppModel.retryWaiting() }
            pairing = false
        }
    }
}

private fun clockText(minutes: Int) = "%02d:%02d".format(minutes / 60, minutes % 60)
private fun parseClock(s: String): Int? = Regex("""^(\d{1,2}):(\d{2})$""").find(s.trim())?.let { m ->
    val h = m.groupValues[1].toInt(); val min = m.groupValues[2].toInt()
    if (h in 0..23 && min in 0..59) h * 60 + min else null
}

@Composable
fun SettingsScreen() {
    val context = LocalContext.current
    var page by remember { mutableStateOf("") }
    var tick by remember { mutableIntStateOf(0) }
    LifecycleResumeEffect(Unit) { tick++; FloatingAvatar.sync(context); onPauseOrDispose {} }
    BackHandler(page.isNotEmpty()) { page = if (page.startsWith("template:")) "templates" else "" }
    when {
        page == "templates" -> { TemplatesPage({ page = "" }) { page = "template:$it" }; return }
        page.startsWith("template:") -> { TemplateEditor(page.removePrefix("template:")) { page = "templates" }; return }
        page == "fixes" -> { FixesPage { page = "" }; return }
        page == "automations" -> { AutomationsPage { page = "" }; return }
        page == "whatsnew" -> {
            Page("What's new", { page = "" }) { Markdown(remember { context.assets.open("whatsnew.md").bufferedReader().readText().substringAfter("-->").trim() }) }
            return
        }
        page == "speech" -> {
            Page("Transcription", { page = "" }) {
                T("Speech is turned into text on this phone by a model you download once. Nothing is uploaded.", 14, color = C.ink2)
                SpeechModels()
                SectionLabel("Spoken language")
                Card(padding = 12.dp) {
                    T("Tell me the language if I get it wrong; otherwise I work it out from the first half minute.", 13, color = C.muted)
                    Choice(Transcriber.languages, Settings.speechLanguage) { Settings.speechLanguage = it }
                }
            }
            return
        }
        page == "ai" -> { Page("Who writes the notes", { page = "" }) { AiChoice(); if (Settings.engine == Engine.claude) ClaudeModelCard() }; return }
    }
    val askCalendar = rememberLauncherForActivityResult(ActivityResultContracts.RequestMultiplePermissions()) { tick++ }
    Page("Settings") {
        SectionLabel("Nikxel account")
        AccountCard(showSignOut = true)
        if (Account.signedIn) Card(onClick = { AppModel.openOrg = true }, padding = 14.dp) {
            T("Open ${Settings.orgName.ifEmpty { "your organization" }}", 15, bold = true)
            T("Projects, what your teammates shared, and everything you shared.", 13, color = C.ink2)
        }
        SectionLabel("You")
        Card(padding = 14.dp) {
            Field(Settings.userName, { Settings.userName = it }, "Your name")
            Spacer(Modifier.height(8.dp))
            Field(Settings.userContext, { Settings.userContext = it }, "About me: your role, your team, what you work on. I keep it in mind.", singleLine = false, minLines = 2)
        }

        SectionLabel("Notes")
        Card(padding = 14.dp) {
            NavRow("Who writes the notes", if (LLM.ready) "" else (LLM.notReadyReason ?: ""), Settings.engine.title.substringBefore(" (")) { page = "ai" }
            Divider()
            NavRow("Transcription", if (tick >= 0 && Transcriber.usable == null) "The speech model isn't downloaded yet." else "",
                "${Transcriber.current.name} · ${Transcriber.languages.first { it.first == Settings.speechLanguage }.second}") { page = "speech" }
            Divider()
            NavRow("Summary template", "", SummaryTemplates.displayName(Settings.summaryTemplate)) { page = "templates" }
            Divider()
            T("Write the notes in", 15, modifier = Modifier.padding(top = 10.dp))
            Choice(listOf("auto" to "The language spoken", "English" to "English", "Hindi" to "Hinglish", "Gujarati" to "Gujarati"), Settings.language) { Settings.language = it }
            Divider()
            T("House style", 15, modifier = Modifier.padding(top = 10.dp, bottom = 6.dp))
            Field(Settings.summaryStyle, { Settings.summaryStyle = it }, "Anything every summary should follow, e.g. \"Keep it under 200 words.\"", singleLine = false, minLines = 2)
            Divider()
            NavRow("Word fixes", "Names and words the transcription keeps mishearing") { page = "fixes" }
            Divider()
            NavRow("Automations", "Things to do after every meeting, or every day", if (Automations.list.isEmpty()) "" else "${Automations.list.size}") { page = "automations" }
        }

        SectionLabel("Recording")
        Card(padding = 14.dp) {
            ToggleRow("Keep the audio", "Beside the summary, so you can listen back.", Settings.keepAudio) { Settings.keepAudio = it }
            Divider()
            ToggleRow("Also record this phone's sound", "A video, a podcast, or a call in an app that allows it, mixed with the mic. Android asks each time; calls in WhatsApp, Meet or the Phone app don't share their sound, so put those on speaker.",
                Settings.capturePhoneAudio) { Settings.capturePhoneAudio = it }
            Divider()
            ToggleRow("Offer to record calls", "A notification with Record when another app starts a call.", Settings.detectCalls) { Settings.detectCalls = it }
        }

        SectionLabel("Around the phone")
        Card(padding = 14.dp) {
            val overlay = tick >= 0 && FloatingAvatar.allowed
            ToggleRow("Floating avatar", if (overlay) "Over other apps: tap to chat, double-tap to record, hold to put it away." else "Needs \"Display over other apps\". Tap to allow.",
                Settings.floatingAvatar && overlay) { on ->
                if (on && !overlay) context.startActivity(Intent(SystemSettings.ACTION_MANAGE_OVERLAY_PERMISSION, Uri.parse("package:${context.packageName}")))
                Settings.floatingAvatar = on
                FloatingAvatar.sync(context)
            }
            if (Settings.floatingAvatar && !overlay) RestrictedSettingsHint(Modifier.padding(bottom = 10.dp))
            if (Settings.floatingAvatar && overlay) {
                Divider()
                ToggleRow("Only while the mic is busy", "Comes out by itself when a call starts or Nikxel records, and goes away after.",
                    Settings.floatOnlyWhenMicBusy) { Settings.floatOnlyWhenMicBusy = it; FloatingAvatar.sync(context) }
            }
            Divider()
            val cal = tick >= 0 && Today.calendarAccess
            ToggleRow("Calendar", if (cal) "Today's meetings, a reminder before each, follow-ups added for you." else "Tap to allow the phone's calendars.", Settings.useCalendar && cal) { on ->
                if (on && !cal) askCalendar.launch(arrayOf(Manifest.permission.READ_CALENDAR, Manifest.permission.WRITE_CALENDAR))
                Settings.useCalendar = on
            }
            Divider()
            T("Remind me before a meeting", 15, modifier = Modifier.padding(top = 10.dp))
            Choice(listOf(0 to "Off", 2 to "2 min", 5 to "5 min", 10 to "10 min"), Settings.reminderLead) { Settings.reminderLead = it; AppModel.scope.launch { Today.refresh() } }
            Divider()
            var review by remember { mutableStateOf(if (Settings.dayReviewAt < 0) "" else clockText(Settings.dayReviewAt)) }
            SettingRow("Day in review at", "24-hour time, e.g. 21:30. Empty turns it off.") {
                Field(review, { review = it; if (it.isBlank()) Settings.dayReviewAt = -1 else parseClock(it)?.let { m -> Settings.dayReviewAt = m }; AppModel.scope.launch { Today.refresh() } },
                    "21:30", Modifier.width(96.dp))
            }
            Divider()
            val usage = tick >= 0 && Today.usageAccess
            SettingRow("App usage in the day review", if (usage) "On: which apps the phone was used for." else "Lets the day review say where the time went. Tap to allow Usage access.",
                onClick = { context.startActivity(Intent(SystemSettings.ACTION_USAGE_ACCESS_SETTINGS)) }) { T(if (usage) "On" else "Off", 13, color = if (usage) C.green else C.muted) }
            Divider()
            val notif = tick >= 0 && NotifLog.enabled
            var askedNotif by remember { mutableStateOf(false) }
            SettingRow("Messages in the day review", if (notif) "On: who wrote on WhatsApp, Slack and others, kept on this phone for a week." else "Lets me see message notifications (WhatsApp, Slack…) so the day review and chat know who's waiting. Tap to allow Notification access.",
                onClick = { askedNotif = true; context.startActivity(Intent(SystemSettings.ACTION_NOTIFICATION_LISTENER_SETTINGS)) }) { T(if (notif) "On" else "Off", 13, color = if (notif) C.green else C.muted) }
            if (askedNotif && !notif) RestrictedSettingsHint(Modifier.padding(bottom = 10.dp))
            if (Build_T && tick >= 0 && !Notify.allowed) {
                Divider()
                SettingRow("Notifications are off", "Tap to turn them on in the phone's Settings.", onClick = {
                    context.startActivity(Intent(SystemSettings.ACTION_APP_NOTIFICATION_SETTINGS).putExtra(SystemSettings.EXTRA_APP_PACKAGE, context.packageName))
                })
            }
        }

        SectionLabel("Nikxel")
        Card(padding = 14.dp) {
            NavRow("What's new") { page = "whatsnew" }
            Divider()
            NavRow("Run setup again") { Settings.onboarded = false }
            Divider()
            SettingRow("Version", "${BuildConfig.VERSION_NAME} (${BuildConfig.VERSION_CODE})")
        }
    }
}

private val Build_T = android.os.Build.VERSION.SDK_INT >= 33

/**
 * Android 13 and later block "Display over other apps" and Notification access for
 * apps installed from a file rather than the Play Store, with an "App was denied
 * access" or "Restricted setting" box. Testers were turning off Play Protect to get
 * past it; this says the safe way: App info › ⋮ › Allow restricted settings.
 */
@Composable
fun RestrictedSettingsHint(modifier: Modifier = Modifier) {
    if (!Build_T) return
    val context = LocalContext.current
    Column(modifier.fillMaxWidth().clip(RoundedCornerShape(12.dp)).background(C.paper2).padding(12.dp), verticalArrangement = Arrangement.spacedBy(6.dp)) {
        T("Android says \"App was denied access\"?", 14, bold = true)
        T("That's Android's block on apps installed from a file. Open App info, tap ⋮ at the top right, choose \"Allow restricted settings\", then come back and try again. There's no need to turn off Play Protect.",
            13, color = C.ink2)
        SoftButton("Open App info") {
            context.startActivity(Intent(SystemSettings.ACTION_APPLICATION_DETAILS_SETTINGS, Uri.parse("package:${context.packageName}")))
        }
    }
}

@Composable
private fun <V> Choice(options: List<Pair<V, String>>, selected: V, onSelect: (V) -> Unit) {
    @OptIn(androidx.compose.foundation.layout.ExperimentalLayoutApi::class)
    androidx.compose.foundation.layout.FlowRow(Modifier.padding(vertical = 8.dp), horizontalArrangement = Arrangement.spacedBy(6.dp), verticalArrangement = Arrangement.spacedBy(6.dp)) {
        for ((value, label) in options) {
            val on = value == selected
            Box(Modifier.clip(RoundedCornerShape(10.dp)).background(if (on) C.ink else C.paper2).clickable { onSelect(value) }.padding(horizontal = 12.dp, vertical = 7.dp)) {
                T(label, 13, bold = on, color = if (on) C.paper else C.ink2)
            }
        }
    }
}

@Composable
private fun ClaudeModelCard() {
    SectionLabel("Claude model")
    Card(padding = 12.dp) { Choice(Settings.claudeModels, Settings.claudeModel) { Settings.claudeModel = it } }
}

@Composable
private fun TemplatesPage(onBack: () -> Unit, open: (String) -> Unit) {
    var version by remember { mutableIntStateOf(0) }
    var adding by remember { mutableStateOf(false) }
    val list = remember(version) { SummaryTemplates.available() }
    Page("Summary template", onBack) {
        T("How your minutes are written. Pick one, or write your own as plain instructions.", 14, color = C.ink2)
        Card(padding = 12.dp) {
            for ((slug, name) in list) {
                val on = Settings.summaryTemplate == slug
                Row(Modifier.fillMaxWidth().padding(vertical = 4.dp), verticalAlignment = Alignment.CenterVertically) {
                    T((if (on) "● " else "○ ") + name, 15, bold = on, modifier = Modifier.weight(1f).clickable { Settings.summaryTemplate = slug }.padding(vertical = 8.dp))
                    SoftButton("Edit") { open(slug) }
                }
            }
        }
        SoftButton("New template") { adding = true }
    }
    if (adding) Ask("New template", "", "Its name, e.g. Sales Calls", "Create", onYes = { name ->
        SummaryTemplates.create(name, Settings.summaryTemplate.takeIf { it != "default" })?.let { open(it) }
        version++
    }, onClose = { adding = false })
}

@Composable
private fun TemplateEditor(slug: String, onBack: () -> Unit) {
    var body by remember { mutableStateOf(SummaryTemplates.raw(slug)) }
    Page(SummaryTemplates.displayName(slug), { SummaryTemplates.save(slug, body); onBack() }) {
        T("Plain instructions, one per line. Lines starting with # are ignored.", 13, color = C.muted)
        Field(body, { body = it; SummaryTemplates.save(slug, it) }, singleLine = false, minLines = 14, mono = true)
        Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
            if (SummaryTemplates.isShipped(slug)) SoftButton("Reset to the original") { SummaryTemplates.reset(slug); body = SummaryTemplates.raw(slug) }
            else SoftButton("Delete", color = C.red) { SummaryTemplates.delete(slug); onBack() }
        }
    }
}

@Composable
private fun FixesPage(onBack: () -> Unit) {
    var list by remember { mutableStateOf(Corrections.load()) }
    var wrong by remember { mutableStateOf("") }
    var right by remember { mutableStateOf("") }
    Page("Word fixes", onBack) {
        T("Names and words the transcription keeps getting wrong. Every summary uses the right spelling, and the speech model is nudged towards it.", 14, color = C.ink2)
        Card(padding = 12.dp) {
            if (list.isEmpty()) T("None yet.", 14, color = C.muted)
            for (f in list) {
                SettingRow("${f.wrong}  →  ${f.right}") {
                    Icon(Icons.Outlined.Close, "Remove", Modifier.size(20.dp).clip(CircleShape).clickable { list = list - f; Corrections.save(list) }, tint = C.muted)
                }
            }
        }
        Field(wrong, { wrong = it }, "What it writes (e.g. Pryia)")
        Field(right, { right = it }, "What it should be (e.g. Priya)")
        SoftButton("Add", enabled = wrong.isNotBlank() && right.isNotBlank()) { Corrections.add(wrong, right); list = Corrections.load(); wrong = ""; right = "" }
    }
}

@Composable
private fun AutomationsPage(onBack: () -> Unit) {
    val scope = rememberCoroutineScope()
    var editing by remember { mutableStateOf<Automation?>(null) }
    editing?.let { a ->
        var name by remember(a.id) { mutableStateOf(a.name) }
        var trigger by remember(a.id) { mutableStateOf(a.trigger) }
        var at by remember(a.id) { mutableStateOf(clockText(a.at)) }
        var instruction by remember(a.id) { mutableStateOf(a.instruction) }
        BackHandler { editing = null }
        Page("Automation", { editing = null }) {
            Field(name, { name = it }, "Name")
            Choice(Automation.Trigger.entries.map { it to it.title }, trigger) { trigger = it }
            if (trigger == Automation.Trigger.daily) Field(at, { at = it }, "Time, e.g. 08:30")
            Field(instruction, { instruction = it }, "What should I do? In plain words.", singleLine = false, minLines = 4)
            T("I do it with the same tools as Chat: your notes, tasks, calendar and reminders. I never send anything to anyone.", 12, color = C.muted)
            Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                PrimaryButton("Save", enabled = name.isNotBlank() && instruction.isNotBlank() && (trigger != Automation.Trigger.daily || parseClock(at) != null)) {
                    Automations.save(a.copy(name = name.trim(), trigger = trigger, at = parseClock(at) ?: a.at, instruction = instruction.trim()))
                    editing = null
                }
                if (Automations.list.any { it.id == a.id }) SoftButton("Delete", color = C.red) { Automations.delete(a); editing = null }
            }
        }
        return
    }
    Page("Automations", onBack) {
        T("After every meeting or notes, or every day at a time, I carry out an instruction for you.", 14, color = C.ink2)
        for (a in Automations.list) {
            Card(padding = 12.dp) {
                ToggleRow(a.name, a.whenText, a.enabled) { Automations.save(a.copy(enabled = it)) }
                T(a.instruction, 13, color = C.ink2, maxLines = 3)
                Row(Modifier.padding(top = 8.dp), horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                    SoftButton("Edit") { editing = a }
                    SoftButton(if (Automations.running == a.id) "Running…" else "Run now", enabled = Automations.running == null) { scope.launch { Automations.run(a, null) } }
                }
            }
        }
        SoftButton("New automation") { editing = Automation(name = "", trigger = Automation.Trigger.meeting, instruction = "") }
        val ideas = Automation.ideas.filter { i -> Automations.list.none { it.name == i.name } }
        if (ideas.isNotEmpty()) {
            SectionLabel("Ideas")
            for (i in ideas) Card(padding = 12.dp, onClick = { Automations.save(i) }) {
                T(i.name, 15, bold = true)
                T("${i.whenText}: ${i.instruction}", 13, color = C.ink2)
                T("Tap to add", 12, color = C.accent)
            }
        }
        if (Automations.runs.isNotEmpty()) {
            SectionLabel("Recent runs")
            for (r in Automations.runs.take(10)) Card(padding = 12.dp) {
                T("${r.automation} · ${r.date.format(dateLine)}", 13, bold = true, color = if (r.failed) C.red else C.ink)
                T(r.result, 13, color = C.ink2)
            }
        }
    }
}
