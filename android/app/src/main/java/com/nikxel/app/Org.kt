package com.nikxel.app

import android.net.Uri
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import kotlinx.coroutines.async
import kotlinx.coroutines.coroutineScope
import kotlinx.coroutines.withTimeoutOrNull
import org.json.JSONArray
import org.json.JSONObject
import java.io.File
import java.security.MessageDigest
import java.time.LocalDate

/**
 * The shared side of Nikxel, as on the desktop's Organization pages (DashboardPage.swift's org-* views):
 * the organization, your projects and the minutes your teammates shared to them day by day, and
 * everything you shared (with Unshare). Also the project feed and team days the desktop chat reads
 * (CloudSync.projectFeed / teams, ChatContext.projectBlocks / teamBlock).
 * Everything here comes from the server with this phone's device token; nothing is sent but what the user picks.
 */
object Org {
    data class Person(val id: String, val name: String)
    data class Project(val id: String, val name: String, val members: List<Person>, val lastActivity: String?)
    data class Meeting(val id: String, val title: String, val body: String, val userId: String, val name: String?)
    data class Line(val what: String, val name: String?)
    data class Day(val date: String, val meetings: List<Meeting>, val items: List<Line>)
    data class Page(val project: Project, val description: String, val canManage: Boolean, val days: List<Day>)
    data class MyMeeting(val projectId: String, val projectName: String, val meetingId: String, val title: String, val date: String)
    data class State(
        val orgName: String, val myId: String, val role: String, val roleName: String, val perms: List<String>,
        val people: Int, val projects: List<Project>, val sharedMeetings: List<MyMeeting>, val sharedDays: List<String>,
    ) {
        fun can(perm: String) = role == "owner" || perm in perms
        val mine get() = projects.filter { p -> p.members.any { it.id == myId } }
    }

    var state by mutableStateOf<State?>(null)
    var error by mutableStateOf<String?>(null)
    var loading by mutableStateOf(false)
    /** "Saving…", then what happened, like the desktop's note line. */
    var note by mutableStateOf<String?>(null)

    private fun err(r: Account.Reply?): String = when {
        r == null -> "Couldn't reach your organization. Check your internet, then try again."
        r.status == 401 -> { Account.signOut(); "This phone isn't connected to your organization any more. Sign in again in Settings." }
        r.status == 403 -> "Your role can't do that."
        else -> r.obj?.optString("error")?.takeIf { it.isNotEmpty() } ?: "The server said ${r.status}."
    }

    private fun JSONArray?.objects(): List<JSONObject> = if (this == null) emptyList() else (0 until length()).mapNotNull { optJSONObject(it) }
    private fun JSONObject.str(k: String): String? = if (isNull(k)) null else optString(k).takeIf { it.isNotEmpty() }
    private fun people(a: JSONArray?) = a.objects().map { Person(it.optString("user_id"), it.str("name") ?: it.str("email") ?: "Someone") }

    /** GET /api/org, then members, projects, shared and roles, like the desktop's orgLoad + orgFetch. */
    suspend fun load() {
        if (!Account.signedIn || loading) return
        loading = true; error = null
        try {
            val o = Account.call("GET", "/api/org")
            if (o?.ok != true) { error = err(o); return }
            val org = o.obj?.optJSONObject("org")
            if (org == null) { error = "Your account isn't in an organization yet. Ask an admin for an invite."; return }
            org.str("name")?.let { Settings.orgName = it }
            org.str("id")?.let { Settings.orgId = it }
            val me = o.obj?.optJSONObject("me") ?: JSONObject()
            coroutineScope {
                val members = async { Account.call("GET", "/api/members") }
                val projects = async { Account.call("GET", "/api/projects") }
                val shared = async { Account.call("GET", "/api/shared/mine") }
                val roles = async { Account.call("GET", "/api/roles") }
                val role = me.optString("role")
                val roleName = (roles.await()?.body as? JSONArray).objects().firstOrNull { it.optString("key") == role }?.str("name")
                    ?: role.replaceFirstChar { it.uppercase() }.ifEmpty { "Member" }
                val sh = shared.await()?.obj
                state = State(
                    orgName = org.optString("name"), myId = me.optString("user_id"), role = role, roleName = roleName,
                    perms = me.optJSONArray("perms").let { a -> if (a == null) emptyList() else (0 until a.length()).map { a.optString(it) } },
                    people = (members.await()?.body as? JSONArray)?.length() ?: 0,
                    projects = (projects.await()?.body as? JSONArray).objects().map {
                        Project(it.optString("id"), it.optString("name"), people(it.optJSONArray("members")), it.str("last_activity"))
                    }.sortedBy { it.name.lowercase() },
                    sharedMeetings = sh?.optJSONArray("meetings").objects().map {
                        MyMeeting(it.optString("project_id"), it.optString("project_name"), it.optString("meeting_id"), it.optString("title"), it.optString("date"))
                    },
                    sharedDays = sh?.optJSONArray("days").objects().map { it.optString("date") },
                )
            }
        } finally { loading = false }
    }

    /** One project's page: its people and what was shared to it, newest day first. */
    suspend fun page(id: String): Result<Page> {
        val r = Account.call("GET", "/api/projects/${Uri.encode(id)}")
        if (r?.ok != true) return Result.failure(AppError(err(r)))
        val p = r.obj?.optJSONObject("project") ?: return Result.failure(AppError(err(r)))
        val days = r.obj?.optJSONArray("days").objects().map { d ->
            Day(d.optString("date"),
                d.optJSONArray("meetings").objects().map { Meeting(it.optString("id"), it.optString("title"), it.optString("body"), it.optString("user_id"), it.str("name")) },
                d.optJSONArray("items").objects().map { Line(it.optString("what"), it.str("name")) })
        }.filter { it.meetings.isNotEmpty() || it.items.isNotEmpty() }
        return Result.success(Page(Project(p.optString("id"), p.optString("name"), people(p.optJSONArray("members")), null),
            p.optString("description"), p.optBoolean("can_manage"), days))
    }

    /** Takes a set of minutes off a project (yours, or anyone's for a role that sees every project). */
    suspend fun unshare(projectId: String, meetingId: String) = change(
        Account.call("DELETE", "/api/projects/${Uri.encode(projectId)}/meetings/${Uri.encode(meetingId)}"), "Unshared.")

    /** Deletes a day you sent from the server. */
    suspend fun deleteDay(date: String): Boolean {
        val ok = change(Account.call("DELETE", "/api/summaries/mine/${Uri.encode(date)}"), "Deleted.")
        if (ok) DaySend.forget(date)
        return ok
    }

    private suspend fun change(r: Account.Reply?, done: String): Boolean {
        note = if (r?.ok == true) done else err(r)
        load()
        return r?.ok == true
    }

    // Chat context, as the desktop chat reads it.

    private var feed: JSONArray? = null
    private var team: JSONObject? = null

    /** Fetches the project feed and (for roles that read teammates' days) the team, quickly; the last ones on a slow network. */
    suspend fun refreshForChat() {
        if (!Account.signedIn) { feed = null; team = null; return }
        withTimeoutOrNull(4_000) {
            coroutineScope {
                val f = async { Account.call("GET", "/api/device/projects/feed?days=14") }
                val t = async { Account.call("GET", "/api/device/team?days=14") }
                (f.await()?.body as? JSONArray)?.let { feed = it; runCatching { cache("feed").writeText(it.toString()) } }
                val tr = t.await()
                when {
                    tr?.ok == true -> (tr.body as? JSONObject)?.let { team = it; runCatching { cache("team").writeText(it.toString()) } }
                    tr?.status == 403 -> { team = null; cache("team").delete() }
                }
            }
        }
        if (feed == null) feed = runCatching { JSONArray(cache("feed").readText()) }.getOrNull()
        if (team == null) team = runCatching { JSONObject(cache("team").readText()) }.getOrNull()
    }

    private fun cache(kind: String) = File(Paths.ensure(File(Paths.root, ".cache")), "org-$kind.json")

    private fun hm(m: Int) = if (m >= 60) "${m / 60}h" + (if (m % 60 > 0) " ${m % 60}m" else "") else "${m}m"

    /** The project feed and the team for the chat's briefing, cut to `budget` characters; empty when signed out. */
    fun chatBlock(budget: Int): String {
        if (!Account.signedIn) return ""
        val out = StringBuilder()
        team?.let { t ->
            out.append("### team: ${t.optString("org")} (everyone in this organization, with the days they sent from Nikxel, last ${t.optInt("days", 14)} days. " +
                "A day reaches you only when its owner sends it: no days means no data, not no work. Productivity: use the measured time and what they did; never guess)\n")
            for (p in t.optJSONArray("people").objects()) {
                val email = p.optString("email"); val name = p.str("name") ?: email
                val projects = p.optJSONArray("projects").let { a -> if (a == null) emptyList() else (0 until a.length()).map { a.optString(it) } }
                val days = p.optJSONArray("days").objects()
                val head = "**$name** ($email, ${p.str("role") ?: "member"}) · projects: ${if (projects.isEmpty()) "none" else projects.joinToString(", ")}"
                if (days.isEmpty()) { out.append(head + " · sent no day in this window" + (p.str("last_sent")?.let { " (last sent $it)" } ?: " (never sent one)") + "\n"); continue }
                out.append("$head · sent ${days.size} day${if (days.size == 1) "" else "s"}\n")
                for (d in days) {
                    out.append("- ${d.optString("date")}${d.str("headline")?.let { ": $it" } ?: ""}\n")
                    for (i in d.optJSONArray("items").objects()) {
                        val min = i.optInt("minutes").takeIf { it > 0 }?.let { " (${hm(it)})" } ?: ""
                        out.append("  - ${i.str("project")?.let { "[$it] " } ?: ""}${i.optString("what")}$min\n")
                    }
                }
            }
            out.append("\n")
        }
        for (p in feed.objects()) {
            for (d in p.optJSONArray("days").objects()) {
                val lines = mutableListOf<String>()
                for (m in d.optJSONArray("meetings").objects()) lines += "Meeting: ${m.optString("title")}${m.str("name")?.let { " ($it)" } ?: ""}\n${m.optString("body")}"
                for (i in d.optJSONArray("items").objects()) lines += "- ${i.optString("what")}${i.str("name")?.let { " ($it)" } ?: ""}"
                if (lines.isNotEmpty()) out.append("### project: ${p.optString("name")}, ${d.optString("date")} (shared by teammates)\n${lines.joinToString("\n")}\n\n")
            }
        }
        if (out.isEmpty()) return ""
        return "Your organization (${Settings.orgName.ifEmpty { "team dashboard" }}): what your teammates shared, from the Nikxel server.\n\n" + out.toString().take(budget)
    }
}

/**
 * Send my day: the day page's work and meetings go to the organization as kind "day", after the user
 * unticks anything they'd rather keep. Port of CloudSync.dayItems / itemID / pushDay and PageShare's
 * sent record (daily/<day>.sent.json). Never chats or open tasks.
 */
object DaySend {
    data class Item(val id: String, val section: String, val what: String, val type: String, val minutes: Int, val details: List<String>, val project: String)

    /** The sections that are sent, and the type an untagged bullet in each gets. The phone's "Done" is its "What you worked on". */
    private val sectionTypes = mapOf("what you worked on" to "other", "done" to "other", "meetings" to "meeting", "browsing & reading" to "research", "erp tasks" to "planning")
    private val types = setOf("coding", "shipped", "meeting", "research", "learning", "writing", "review", "planning", "comms", "other")

    /** First 12 hex of SHA-256(section + "\n" + what.lowercased()), without a trailing "— open/done/unclear". Same ids as the desktop. */
    fun itemId(section: String, what: String): String {
        val w = what.replace(Regex("""\s+[—–-]\s*\**(done|open|unclear)\**\.?\s*$""", RegexOption.IGNORE_CASE), "")
        return MessageDigest.getInstance("SHA-256").digest((section + "\n" + w.lowercase()).toByteArray()).joinToString("") { "%02x".format(it) }.take(12)
    }

    private const val DUR = """(?:(\d+)\s*h(?:ours?|rs?)?(?:\s*(\d+)\s*m(?:in(?:ute)?s?)?)?|(\d+)\s*m(?:in(?:ute)?s?)?)"""
    private val dur = Regex("""\b$DUR\b""", RegexOption.IGNORE_CASE)
    private val est = Regex("""\(\s*~?\s*$DUR\s*\)(?=\s*(?:[—–-].*)?\.?\s*$)""", RegexOption.IGNORE_CASE)

    /** The headline (the Summary's first paragraph) and the items that would be sent. */
    fun items(md: String): Pair<String, List<Item>> {
        var section = ""; var headline = ""; var headlineDone = false; var open = false
        val out = mutableListOf<Item>()
        for (line in md.lines()) {
            if (line.startsWith("## ")) { section = line.drop(3).lowercase().trim(); open = false; continue }
            if (section == "summary") {
                val t = line.trim()
                if (t.isEmpty()) { if (headline.isNotEmpty()) headlineDone = true } else if (!headlineDone) headline += (if (headline.isEmpty()) "" else " ") + t
                continue
            }
            val base = sectionTypes[section] ?: continue
            if (line.startsWith("- ") || line.startsWith("* ")) {
                open = false
                var text = line.drop(2).replace("**", "")
                text = text.replace(Regex("""[ \t]*\{@[^}]*\}"""), "")
                var type = base
                Regex("""^\[([a-z]+)\]\s*""").find(text)?.let { m -> if (m.groupValues[1] in types) type = m.groupValues[1]; text = text.removeRange(m.range) }
                var project = ""
                Regex("""^\[\[([^\]]+?)\]\]\s*""").find(text)?.let { m -> project = m.groupValues[1].trim(); text = text.removeRange(m.range) }
                var minutes = 0
                if (section != "erp tasks") (est.find(text) ?: dur.find(text))?.let { m ->
                    fun g(i: Int) = m.groupValues[i].toIntOrNull() ?: 0
                    minutes = g(1) * 60 + g(2) + g(3)
                    text = text.removeRange(m.range)
                }
                val what = text.replace("~", "").replace("()", "").replace(Regex("""\s+"""), " ").replace(Regex(""" \.$"""), ".").trim(' ', '—', '-', '–', ':', ',', ';')
                val low = what.lowercase()
                if (what.length < 3 || low == "none" || low == "none." || low.startsWith("none —") || low.startsWith("none -") || low.startsWith("none today") || low.startsWith("nothing") || low.startsWith("no calls") || low.startsWith("no tasks")) continue
                out += Item(itemId(section, what), section, what, type, minutes, emptyList(), project)
                open = true
            } else if (open && (line.startsWith(" ") || line.startsWith("\t"))) {
                var d = line.trim()
                if (!(d.startsWith("- ") || d.startsWith("* "))) continue
                d = d.drop(2).replace("**", "")
                val last = out.removeAt(out.lastIndex)
                out += last.copy(details = last.details + d)
            }
        }
        return headline.replace("**", "").trim() to out
    }

    data class Sent(val skip: Set<String>, val sentAt: Long)

    private fun file(date: String) = File(DayReview.dir, "$date.sent.json")

    /** What was sent for this day to this organization (skip set and when), or null. */
    fun sent(date: String): Sent? = runCatching {
        val o = JSONObject(file(date).readText())
        if (o.optString("org") != Settings.orgId) return null
        val a = o.optJSONArray("skip") ?: JSONArray()
        Sent((0 until a.length()).map { a.optString(it) }.toSet(), (o.optDouble("sentAt") * 1000).toLong())
    }.getOrNull()

    fun forget(date: String) { file(date).delete() }

    /** Sends the day minus `skip` ("headline" drops the headline). null when sent, else what to tell the user. */
    suspend fun send(date: String, md: String, skip: Set<String>): String? {
        if (!Account.signedIn) return "Sign in to your Nikxel account in Settings first."
        val (headline, all) = items(md)
        val resend = sent(date) != null
        val items = all.filter { it.id !in skip }
        if (items.isEmpty() && !resend) return "Nothing left to send."
        val body = JSONObject().put("kind", "day").put("date", date).put("headline", if ("headline" in skip) "" else headline)
            .put("items", JSONArray(items.map {
                JSONObject().put("id", it.id).put("section", it.section).put("what", it.what).put("type", it.type)
                    .put("minutes", it.minutes).put("details", JSONArray(it.details)).put("project", it.project)
            }))
        // Measured tiles the desktop sends; the phone only knows how many meetings are ticked.
        items.count { it.section == "meetings" }.takeIf { it > 0 }?.let { body.put("stats", JSONObject().put("meetings", it)) }
        val r = Account.call("POST", "/api/summaries", body)
        if (r?.status == 401) { Account.signOut(); return "This phone was disconnected from your organization. Sign in again in Settings." }
        if (r?.ok != true) return if (r == null) "Couldn't reach the dashboard. Try again." else "It didn't send (error ${r.status}). Try again."
        runCatching {
            file(date).writeText(JSONObject().put("org", Settings.orgId).put("skip", JSONArray(skip.toList())).put("sentAt", System.currentTimeMillis() / 1000.0).toString())
        }
        return null
    }

    fun today(): String = LocalDate.now().toString()
}
