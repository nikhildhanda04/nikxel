package com.nikxel.app.ui

import androidx.activity.compose.BackHandler
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.outlined.CheckBox
import androidx.compose.material.icons.outlined.CheckBoxOutlineBlank
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.Icon
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.unit.dp
import com.nikxel.app.Account
import com.nikxel.app.AppModel
import com.nikxel.app.Bubble
import com.nikxel.app.DaySend
import com.nikxel.app.Org
import com.nikxel.app.Settings
import kotlinx.coroutines.launch
import java.time.LocalDate
import java.time.format.DateTimeFormatter
import java.util.Locale

/** "Today", "Yesterday", or "Mon 8 Dec" for a yyyy-MM-dd date, like the desktop's day(). */
fun dayLabel(date: String): String {
    val d = runCatching { LocalDate.parse(date.take(10)) }.getOrNull() ?: return date
    val today = LocalDate.now()
    return when (d) {
        today -> "Today"
        today.minusDays(1) -> "Yesterday"
        else -> d.format(DateTimeFormatter.ofPattern(if (d.year == today.year) "EEE d MMM" else "EEE d MMM yyyy", Locale.US))
    }
}

private enum class OrgTab(val title: String) { home("Overview"), projects("Projects"), shared("Shared by me") }

/**
 * The desktop's Organization pages on the phone: Overview, Projects (and a project's shared
 * minutes, day by day), Shared by me. Roles, the org chart and org settings stay on the desktop
 * and the dashboard.
 */
@Composable
fun OrgScreen(onBack: () -> Unit) {
    val scope = rememberCoroutineScope()
    var tab by remember { mutableStateOf(OrgTab.home) }
    var open by remember { mutableStateOf<String?>(null) }
    BackHandler { if (open != null) open = null else onBack() }
    LaunchedEffect(Account.signedIn) { if (Account.signedIn) { Org.note = null; Org.load() } }
    val s = Org.state
    Page(if (open == null) (s?.orgName?.ifEmpty { null } ?: "Organization") else "Project", onBack = { if (open != null) open = null else onBack() }) {
        when {
            !Account.signedIn -> {
                T("Connect this phone to your team's organization to share meeting minutes into projects and send your day. Nothing is shared until you choose to.", 14, color = C.ink2)
                AccountCard(showSignOut = false)
            }
            s == null && Org.error == null -> T("Reading your organization…", 14, color = C.muted)
            s == null -> Card {
                T(Org.error ?: "", 14, color = C.red)
                SoftButton("Try again", Modifier.padding(top = 8.dp)) { scope.launch { Org.load() } }
            }
            open != null -> ProjectPage(open!!, s)
            else -> {
                Segmented(OrgTab.entries.map { it to it.title }, tab, Modifier.fillMaxWidth()) { tab = it }
                Org.note?.let { T(it, 13, color = C.ink2) }
                when (tab) {
                    OrgTab.home -> OrgHome(s) { open = it }
                    OrgTab.projects -> {
                        T(if (s.can("all_projects")) "Every project in ${s.orgName}. Open one to see what's been shared into it."
                          else "The projects you're on. Open one to see what your teammates shared.", 14, color = C.ink2)
                        if (s.projects.isEmpty()) Card { T("No projects yet. Make one in Nikxel on your computer or on the dashboard.", 14, color = C.muted) }
                        for (p in s.projects) ProjectTile(p) { open = p.id }
                    }
                    OrgTab.shared -> SharedByMe(s)
                }
                if (Org.loading) T("Refreshing…", 12, color = C.muted)
            }
        }
    }
}

@Composable
private fun OrgHome(s: Org.State, open: (String) -> Unit) {
    val a = if (s.role == "owner") "the owner" else (if (s.roleName.first().lowercaseChar() in "aeiou") "an " else "a ") + s.roleName.lowercase()
    T("You're $a here. This side of Nikxel is shared: what you see comes from your team, and what you send here leaves your phone.", 14, color = C.ink2)
    Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.spacedBy(8.dp)) {
        for ((n, label) in listOf(s.people to "people", s.mine.size to "your projects", (s.sharedMeetings.size + s.sharedDays.size) to "things you've shared")) {
            Card(Modifier.weight(1f), padding = 12.dp) { T("$n", 22, bold = true); T(label, 12, color = C.muted) }
        }
    }
    SectionLabel("What can leave your phone")
    Card {
        for (rule in listOf(
            "A meeting's minutes, without the client summary, to one project, when you tap Share to a project.",
            "Your day's work summary, after you untick anything you'd rather keep.",
            "Never your recordings, transcripts, messages or what you do on this phone.",
            "Anything you sent can be unshared from Shared by me.",
        )) T("• $rule", 14, color = C.ink2, modifier = Modifier.padding(vertical = 3.dp))
    }
    SectionLabel("Your projects")
    if (s.mine.isEmpty()) Card { T("You're not on a project yet.", 14, color = C.muted) }
    for (p in s.mine) ProjectTile(p) { open(p.id) }
}

@Composable
private fun ProjectTile(p: Org.Project, onClick: () -> Unit) {
    val n = p.members.size
    Card(onClick = onClick, padding = 14.dp) {
        T(p.name, 16, bold = true)
        T("$n ${if (n == 1) "person" else "people"} · ${p.lastActivity?.let { "last shared " + dayLabel(it) } ?: "nothing shared yet"}", 12, color = C.muted)
        if (n > 0) T(p.members.take(5).joinToString(", ") { it.name } + if (n > 5) " +${n - 5}" else "", 13, color = C.ink2, maxLines = 1)
    }
}

@Composable
private fun ProjectPage(id: String, s: Org.State) {
    val scope = rememberCoroutineScope()
    var page by remember(id) { mutableStateOf<Org.Page?>(null) }
    var error by remember(id) { mutableStateOf<String?>(null) }
    var version by remember { mutableStateOf(0) }
    var reading by remember { mutableStateOf<Org.Meeting?>(null) }
    var unshare by remember { mutableStateOf<Org.Meeting?>(null) }
    LaunchedEffect(id, version) { Org.page(id).onSuccess { page = it; error = null }.onFailure { error = it.message } }
    val p = page
    if (p == null) { T(error ?: "Opening the project…", 14, color = if (error != null) C.red else C.muted); return }
    T(p.project.name, 24, bold = true)
    if (p.description.isNotBlank()) T(p.description, 14, color = C.ink2)
    val n = p.project.members.size
    T("Visible to the $n ${if (n == 1) "person" else "people"} on it, and roles that see every project", 12, color = C.muted)
    SectionLabel("People")
    Card { T(p.project.members.joinToString(", ") { if (it.id == s.myId) "${it.name} (you)" else it.name }.ifEmpty { "Nobody yet" }, 14) }
    Org.note?.let { T(it, 13, color = C.ink2) }
    SectionLabel("Shared minutes")
    if (p.days.isEmpty()) Card { T("Nothing shared yet. After a meeting, send its minutes here from the note's ⋮ menu.", 14, color = C.muted) }
    for (d in p.days) {
        T(dayLabel(d.date), 13, bold = true, color = C.muted, modifier = Modifier.padding(top = 4.dp))
        Card(padding = 12.dp) {
            for (m in d.meetings) {
                val mine = m.userId == s.myId
                Row(Modifier.fillMaxWidth().padding(vertical = 4.dp), verticalAlignment = Alignment.CenterVertically) {
                    Column(Modifier.weight(1f).clickable { reading = m }) {
                        T(m.title, 15, bold = true)
                        T("${m.name ?: if (mine) "You" else "Someone"} · tap to read", 12, color = C.muted)
                    }
                    if (mine || s.can("all_projects")) SoftButton("Unshare") { unshare = m }
                }
            }
            for (i in d.items) T("• ${i.what}${i.name?.let { " ($it)" } ?: ""}", 14, color = C.ink2, modifier = Modifier.padding(vertical = 2.dp))
        }
    }
    reading?.let { m ->
        AlertDialog(onDismissRequest = { reading = null }, containerColor = C.card, title = { if (!m.body.trimStart().startsWith("# ")) T(m.title, 18, bold = true) }, text = {
            Column(Modifier.verticalScroll(rememberScrollState())) { Markdown(m.body) }
        }, confirmButton = { SoftButton("Close") { reading = null } })
    }
    unshare?.let { m ->
        Confirm("Unshare ${m.title}?", "It's deleted from the server for everyone on ${p.project.name}. The note stays on the phone it came from.", "Unshare",
            onYes = { scope.launch { Org.note = "Saving…"; Org.unshare(p.project.id, m.id); version++ } }, onClose = { unshare = null })
    }
}

@Composable
private fun SharedByMe(s: Org.State) {
    val scope = rememberCoroutineScope()
    var ask by remember { mutableStateOf<Pair<String, () -> Unit>?>(null) }
    T("Everything this account has sent to ${s.orgName}. Unshare anything and it's deleted from the server.", 14, color = C.ink2)
    SectionLabel("Meeting minutes")
    Card(padding = 12.dp) {
        if (s.sharedMeetings.isEmpty()) T("No minutes shared.", 14, color = C.muted)
        for (m in s.sharedMeetings) Row(Modifier.fillMaxWidth().padding(vertical = 4.dp), verticalAlignment = Alignment.CenterVertically) {
            Column(Modifier.weight(1f)) { T(m.title, 15, bold = true); T("to ${m.projectName} · ${dayLabel(m.date)}", 12, color = C.muted) }
            SoftButton("Unshare") { ask = "Unshare ${m.title}? It's deleted from ${m.projectName} for everyone." to { scope.launch { Org.note = "Saving…"; Org.unshare(m.projectId, m.meetingId) } } }
        }
    }
    SectionLabel("Day summaries")
    Card(padding = 12.dp) {
        if (s.sharedDays.isEmpty()) T("No days sent.", 14, color = C.muted)
        for (d in s.sharedDays) Row(Modifier.fillMaxWidth().padding(vertical = 4.dp), verticalAlignment = Alignment.CenterVertically) {
            Column(Modifier.weight(1f)) { T(dayLabel(d), 15, bold = true); T("seen by roles that can read teammates' days", 12, color = C.muted) }
            SoftButton("Delete") { ask = "Delete your day for ${dayLabel(d)} from the server?" to { scope.launch { Org.note = "Saving…"; Org.deleteDay(d) } } }
        }
    }
    ask?.let { (text, yes) -> Confirm("Are you sure?", text, "Yes", onYes = yes, onClose = { ask = null }) }
}

/**
 * Send my day, like the desktop day page's Send bar: every item that would go is listed ticked;
 * untick what you'd rather keep, then send. Sending again replaces what was sent for that day.
 */
@Composable
fun SendDayDialog(date: String, md: String, onClose: () -> Unit) {
    val scope = rememberCoroutineScope()
    val (headline, items) = remember(md) { DaySend.items(md) }
    val before = remember(date) { DaySend.sent(date) }
    var skip by remember(date) { mutableStateOf(before?.skip ?: emptySet()) }
    var sending by remember { mutableStateOf(false) }
    var error by remember { mutableStateOf<String?>(null) }
    val clock = DateTimeFormatter.ofPattern("HH:mm", Locale.US)
    AlertDialog(onDismissRequest = { if (!sending) onClose() }, containerColor = C.card,
        title = { T("Send my day", 18, bold = true) },
        text = {
            Column(Modifier.verticalScroll(rememberScrollState()), verticalArrangement = Arrangement.spacedBy(4.dp)) {
                T("Untick anything you don't want to share, then send. It goes to ${Settings.orgName.ifEmpty { "your organization" }}, where roles that read teammates' days see it. Open tasks never go.", 13, color = C.ink2)
                before?.let { T("Sent at ${java.time.Instant.ofEpochMilli(it.sentAt).atZone(java.time.ZoneId.systemDefault()).format(clock)}. Sending again replaces it.", 13, color = C.green) }
                if (items.isEmpty() && headline.isEmpty()) T("This day has no work or meetings to send yet.", 14, color = C.muted)
                @Composable fun Tick(id: String, text: String, sub: String) {
                    val on = id !in skip
                    Row(Modifier.fillMaxWidth().clip(RoundedCornerShape(8.dp)).clickable { skip = if (on) skip + id else skip - id }.padding(vertical = 7.dp)) {
                        Icon(if (on) Icons.Outlined.CheckBox else Icons.Outlined.CheckBoxOutlineBlank, null, Modifier.size(22.dp), tint = if (on) C.green else C.muted)
                        Column(Modifier.padding(start = 10.dp)) { T(text, 14, color = if (on) C.ink else C.muted); if (sub.isNotEmpty()) T(sub, 11, color = C.muted) }
                    }
                }
                if (headline.isNotEmpty()) Tick("headline", headline, "Headline")
                for (i in items) Tick(i.id, i.what, listOfNotNull(i.section.replaceFirstChar { it.uppercase() }, i.project.ifEmpty { null }, i.minutes.takeIf { it > 0 }?.let { "${it}m" }).joinToString(" · "))
                error?.let { T(it, 14, color = C.red) }
            }
        },
        confirmButton = {
            PrimaryButton(if (sending) "Sending…" else if (before != null) "Send again" else "Send to dashboard", enabled = !sending && (items.isNotEmpty() || before != null)) {
                sending = true; error = null
                scope.launch {
                    val err = DaySend.send(date, md, skip)
                    sending = false
                    if (err != null) error = err
                    else { AppModel.say(Bubble(Bubble.Kind.ready, "Day sent", "Your day is on ${Settings.orgName.ifEmpty { "the dashboard" }}.")); onClose() }
                }
            }
        },
        dismissButton = { SoftButton("Cancel", enabled = !sending) { onClose() } })
}
