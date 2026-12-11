package com.nikxel.app

import android.Manifest
import android.app.AlarmManager
import android.app.PendingIntent
import android.app.usage.UsageStatsManager
import android.content.BroadcastReceiver
import android.content.ContentUris
import android.content.ContentValues
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.net.Uri
import android.provider.CalendarContract
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import androidx.core.content.ContextCompat
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import org.json.JSONArray
import org.json.JSONObject
import java.io.File
import java.time.Instant
import java.time.LocalDate
import java.time.LocalDateTime
import java.time.LocalTime
import java.time.ZoneId
import java.time.ZoneOffset
import java.time.format.DateTimeFormatter
import java.util.TimeZone
import java.util.UUID

/**
 * The day: the phone's calendars (every account synced to this phone, Google
 * included, with no sign-in of Nikxel's own) and Nikxel's reminders.
 */
object Today {
    data class Event(
        val id: Long, val title: String, val start: LocalDateTime, val end: LocalDateTime, val allDay: Boolean,
        val location: String?, val link: String?, val calendar: String,
    )

    data class Reminder(val id: String, val title: String, val due: LocalDateTime?, val done: Boolean = false) {
        fun json() = JSONObject().put("id", id).put("title", title).put("due", due?.format(Paths.minute) ?: JSONObject.NULL).put("done", done)
    }

    /** Today's and tomorrow's events. */
    var events by mutableStateOf(listOf<Event>())
        private set
    var reminders by mutableStateOf(listOf<Reminder>())
        private set

    private val zone get() = ZoneId.systemDefault()
    private val remindersFile get() = File(Paths.support, "reminders.json")

    val calendarAccess: Boolean
        get() = ContextCompat.checkSelfPermission(Paths.app, Manifest.permission.READ_CALENDAR) == PackageManager.PERMISSION_GRANTED
    val calendarWrite: Boolean
        get() = ContextCompat.checkSelfPermission(Paths.app, Manifest.permission.WRITE_CALENDAR) == PackageManager.PERMISSION_GRANTED

    fun init() {
        reminders = runCatching {
            val a = JSONArray(remindersFile.readText())
            (0 until a.length()).map { a.getJSONObject(it) }.map {
                Reminder(it.getString("id"), it.getString("title"), if (it.isNull("due")) null else Paths.parseMinute(it.getString("due")), it.optBoolean("done"))
            }
        }.getOrDefault(emptyList())
    }

    suspend fun refresh() {
        events = if (Settings.useCalendar && calendarAccess) {
            withContext(Dispatchers.IO) { runCatching { query(LocalDate.now(), 2) }.getOrDefault(emptyList()) }
        } else emptyList()
        Alarms.scheduleAll()
        NikxelWidget.refresh()
    }

    /** Events from `from` for `days` days, in order, the same event on two calendars only once. */
    fun query(from: LocalDate, days: Int): List<Event> {
        if (!calendarAccess) return emptyList()
        val begin = from.atStartOfDay(zone).toInstant().toEpochMilli()
        val end = from.plusDays(days.toLong()).atStartOfDay(zone).toInstant().toEpochMilli()
        val uri = CalendarContract.Instances.CONTENT_URI.buildUpon().let { ContentUris.appendId(it, begin); ContentUris.appendId(it, end); it.build() }
        val cols = arrayOf(
            CalendarContract.Instances.EVENT_ID, CalendarContract.Instances.TITLE, CalendarContract.Instances.BEGIN,
            CalendarContract.Instances.END, CalendarContract.Instances.ALL_DAY, CalendarContract.Instances.EVENT_LOCATION,
            CalendarContract.Instances.DESCRIPTION, CalendarContract.Instances.CALENDAR_DISPLAY_NAME,
            CalendarContract.Instances.SELF_ATTENDEE_STATUS,
        )
        val out = mutableListOf<Event>()
        Paths.app.contentResolver.query(uri, cols, "${CalendarContract.Instances.VISIBLE} = 1", null, "${CalendarContract.Instances.BEGIN} ASC")?.use { c ->
            while (c.moveToNext()) {
                if (c.getInt(8) == CalendarContract.Attendees.ATTENDEE_STATUS_DECLINED) continue
                val allDay = c.getInt(4) == 1
                // All-day events are stored at UTC midnight; read them as local dates.
                val z = if (allDay) ZoneOffset.UTC else zone
                val location = c.getString(5)?.takeIf { it.isNotBlank() }
                out += Event(c.getLong(0), c.getString(1)?.takeIf { it.isNotBlank() } ?: "(No title)",
                    LocalDateTime.ofInstant(Instant.ofEpochMilli(c.getLong(2)), z), LocalDateTime.ofInstant(Instant.ofEpochMilli(c.getLong(3)), z),
                    allDay, location, videoLink(listOf(location, c.getString(6))), c.getString(7) ?: "")
            }
        }
        return out.distinctBy { it.title + "|" + it.start }.filter { !it.allDay || !it.start.toLocalDate().isBefore(from) }
    }

    private val video = Regex("""https?://[^\s<>"']*(meet\.google\.com|zoom\.us|teams\.microsoft\.com|teams\.live\.com|webex\.com|whereby\.com|meet\.jit\.si)[^\s<>"']*""")
    fun videoLink(fields: List<String?>): String? = fields.firstNotNullOfOrNull { f -> f?.let { video.find(it)?.value } }

    /** Puts a follow-up meeting on the phone's main calendar. Returns that calendar's name. */
    fun addEvent(f: FollowUp, source: String): String {
        if (!calendarWrite) throw AppError("Nikxel isn't allowed to add to the calendar. Turn on Calendar in Settings.")
        val start = f.whenAt ?: throw AppError("That meeting has no date and time yet.")
        val cal = Paths.app.contentResolver.query(CalendarContract.Calendars.CONTENT_URI,
            arrayOf(CalendarContract.Calendars._ID, CalendarContract.Calendars.CALENDAR_DISPLAY_NAME),
            "${CalendarContract.Calendars.CALENDAR_ACCESS_LEVEL} >= ${CalendarContract.Calendars.CAL_ACCESS_CONTRIBUTOR} AND ${CalendarContract.Calendars.VISIBLE} = 1",
            null, "${CalendarContract.Calendars.IS_PRIMARY} DESC")?.use { c -> if (c.moveToFirst()) c.getLong(0) to (c.getString(1) ?: "your calendar") else null }
            ?: localCalendar()
        val begin = start.atZone(zone).toInstant().toEpochMilli()
        val values = ContentValues().apply {
            put(CalendarContract.Events.CALENDAR_ID, cal.first)
            put(CalendarContract.Events.TITLE, f.title)
            put(CalendarContract.Events.DTSTART, begin)
            put(CalendarContract.Events.DTEND, begin + f.minutes.coerceAtLeast(5) * 60_000L)
            put(CalendarContract.Events.EVENT_TIMEZONE, TimeZone.getDefault().id)
            put(CalendarContract.Events.DESCRIPTION, listOf(if (f.with.isEmpty()) "" else "With: ${f.with}", "From Nikxel: $source").filter { it.isNotEmpty() }.joinToString("\n"))
        }
        Paths.app.contentResolver.insert(CalendarContract.Events.CONTENT_URI, values) ?: throw AppError("The calendar didn't take it.")
        return cal.second
    }

    /** A phone with no account has no calendar at all: make one that lives on the phone. */
    private fun localCalendar(): Pair<Long, String> {
        val name = "Nikxel"
        val uri = CalendarContract.Calendars.CONTENT_URI.buildUpon()
            .appendQueryParameter(CalendarContract.CALLER_IS_SYNCADAPTER, "true")
            .appendQueryParameter(CalendarContract.Calendars.ACCOUNT_NAME, name)
            .appendQueryParameter(CalendarContract.Calendars.ACCOUNT_TYPE, CalendarContract.ACCOUNT_TYPE_LOCAL).build()
        val values = ContentValues().apply {
            put(CalendarContract.Calendars.ACCOUNT_NAME, name)
            put(CalendarContract.Calendars.ACCOUNT_TYPE, CalendarContract.ACCOUNT_TYPE_LOCAL)
            put(CalendarContract.Calendars.NAME, name)
            put(CalendarContract.Calendars.CALENDAR_DISPLAY_NAME, name)
            put(CalendarContract.Calendars.CALENDAR_COLOR, 0xFFC2410C.toInt())
            put(CalendarContract.Calendars.CALENDAR_ACCESS_LEVEL, CalendarContract.Calendars.CAL_ACCESS_OWNER)
            put(CalendarContract.Calendars.OWNER_ACCOUNT, name)
            put(CalendarContract.Calendars.VISIBLE, 1)
            put(CalendarContract.Calendars.SYNC_EVENTS, 1)
            put(CalendarContract.Calendars.CALENDAR_TIME_ZONE, TimeZone.getDefault().id)
        }
        val id = Paths.app.contentResolver.insert(uri, values)?.lastPathSegment?.toLongOrNull()
            ?: throw AppError("There's no calendar on this phone to add to. Add an account in the phone's Settings.")
        return id to "a Nikxel calendar on this phone"
    }

    // Reminders (Nikxel's own: Android has no shared reminders list)

    private fun saveReminders(list: List<Reminder>) {
        reminders = list
        remindersFile.writeText(JSONArray(list.map { it.json() }).toString())
        Alarms.scheduleAll()
        LibrarySync.changed()
    }

    /** A to-do from another device (LibrarySync): added, or replaced under the same id. */
    fun put(r: Reminder) = saveReminders(reminders.filter { it.id != r.id } + r)
    fun remove(id: String) { if (reminders.any { it.id == id }) saveReminders(reminders.filter { it.id != id }) }

    val openReminders: List<Reminder> get() = reminders.filter { !it.done }.sortedBy { it.due ?: LocalDateTime.MAX }

    fun addReminder(title: String, due: LocalDateTime?): Reminder {
        val r = Reminder(UUID.randomUUID().toString(), title.trim(), due)
        saveReminders(reminders + r)
        return r
    }

    fun delete(r: Reminder) = saveReminders(reminders.filter { it.id != r.id })

    // What the phone was used for (the Mac's day summary reads app usage too)

    val usageAccess: Boolean
        get() {
            val ops = Paths.app.getSystemService(Context.APP_OPS_SERVICE) as android.app.AppOpsManager
            return ops.unsafeCheckOpNoThrow(android.app.AppOpsManager.OPSTR_GET_USAGE_STATS, android.os.Process.myUid(), Paths.app.packageName) ==
                android.app.AppOpsManager.MODE_ALLOWED
        }

    /** "- WhatsApp: 1h 12m" lines for the apps used most on `day`; empty without Usage access. */
    fun appUsage(day: LocalDate): String {
        if (!Settings.useAppUsage || !usageAccess) return ""
        val usm = Paths.app.getSystemService(Context.USAGE_STATS_SERVICE) as UsageStatsManager
        val begin = day.atStartOfDay(zone).toInstant().toEpochMilli()
        val end = minOf(System.currentTimeMillis(), day.plusDays(1).atStartOfDay(zone).toInstant().toEpochMilli())
        val pm = Paths.app.packageManager
        // Events, not the daily buckets: the buckets don't line up with local midnight.
        val totals = mutableMapOf<String, Long>()
        val started = mutableMapOf<String, Long>()
        val events = usm.queryEvents(begin, end)
        val e = android.app.usage.UsageEvents.Event()
        while (events.hasNextEvent()) {
            events.getNextEvent(e)
            when (e.eventType) {
                android.app.usage.UsageEvents.Event.ACTIVITY_RESUMED -> started[e.packageName] = e.timeStamp
                android.app.usage.UsageEvents.Event.ACTIVITY_PAUSED, android.app.usage.UsageEvents.Event.ACTIVITY_STOPPED ->
                    started.remove(e.packageName)?.let { totals[e.packageName] = (totals[e.packageName] ?: 0) + (e.timeStamp - it) }
            }
        }
        return totals.filter { it.value >= 3 * 60_000 && it.key != Paths.app.packageName }.entries.sortedByDescending { it.value }.take(12)
            .mapNotNull { (pkg, ms) ->
                val label = runCatching { pm.getApplicationLabel(pm.getApplicationInfo(pkg, 0)).toString() }.getOrNull() ?: return@mapNotNull null
                if (pm.getLaunchIntentForPackage(pkg) == null) return@mapNotNull null
                "- $label: ${Summarizer.durationText(ms / 1000.0)}"
            }.joinToString("\n")
    }
}

/**
 * Everything that fires at a time: a notification a couple of minutes before each
 * meeting (with Record), Nikxel's reminders, the evening day review, and the daily
 * automations. Android lets these run by themselves, so unlike the iPhone a daily
 * automation needs no tap.
 */
object Alarms {
    private const val EVENT = "event"
    private const val REMINDER = "reminder"
    const val DAY_REVIEW = "dayreview"
    const val AUTOMATION = "automation"
    private val scheduled = mutableSetOf<String>()

    private val am get() = Paths.app.getSystemService(AlarmManager::class.java)

    private fun intent(kind: String, key: String, extras: Intent.() -> Unit = {}): PendingIntent {
        val i = Intent(Paths.app, AlarmReceiver::class.java).setAction("com.nikxel.app.ALARM")
            .setData(Uri.parse("nikxel://alarm/$kind/$key")).putExtra("kind", kind).putExtra("key", key).apply(extras)
        return PendingIntent.getBroadcast(Paths.app, 0, i, PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE)
    }

    private fun set(kind: String, key: String, at: LocalDateTime, extras: Intent.() -> Unit = {}) {
        val millis = at.atZone(ZoneId.systemDefault()).toInstant().toEpochMilli()
        if (millis <= System.currentTimeMillis()) return
        val pi = intent(kind, key, extras)
        runCatching {
            if (android.os.Build.VERSION.SDK_INT < 31 || am.canScheduleExactAlarms()) {
                am.setExactAndAllowWhileIdle(AlarmManager.RTC_WAKEUP, millis, pi)
            } else am.setAndAllowWhileIdle(AlarmManager.RTC_WAKEUP, millis, pi)
        }
        scheduled += "$kind/$key"
    }

    private fun nextAt(minutes: Int): LocalDateTime {
        val t = LocalDate.now().atTime(LocalTime.of(minutes / 60 % 24, minutes % 60))
        return if (t.isAfter(LocalDateTime.now().plusSeconds(5))) t else t.plusDays(1)
    }

    fun scheduleAll() {
        val old = scheduled.toSet()
        scheduled.clear()
        val now = LocalDateTime.now()
        val lead = Settings.reminderLead
        if (lead > 0) for (e in Today.events) {
            if (e.allDay || !e.start.isAfter(now)) continue
            set(EVENT, "${e.id}-${e.start}", e.start.minusMinutes(lead.toLong())) {
                putExtra("title", e.title); putExtra("link", e.link); putExtra("time", e.start.format(DateTimeFormatter.ofPattern("HH:mm")))
            }
        }
        for (r in Today.openReminders) r.due?.let { set(REMINDER, r.id, it) { putExtra("title", r.title) } }
        if (Settings.dayReviewAt >= 0) set(DAY_REVIEW, "daily", nextAt(Settings.dayReviewAt))
        for (a in Automations.list) if (a.enabled && a.trigger == Automation.Trigger.daily) set(AUTOMATION, a.id, nextAt(a.at))
        for (gone in old - scheduled) {
            val (kind, key) = gone.split("/", limit = 2)
            am.cancel(intent(kind, key))
        }
    }
}

class AlarmReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
        if (intent.action == Intent.ACTION_BOOT_COMPLETED || intent.action == Intent.ACTION_MY_PACKAGE_REPLACED) {
            AppModel.scope.launch { Today.refresh() }
            return
        }
        val title = intent.getStringExtra("title") ?: ""
        when (intent.getStringExtra("kind")) {
            "event" -> Notify.post(Notify.REMINDERS, title, "Starts at ${intent.getStringExtra("time")}. Tap Record and I'll take the minutes.",
                id = title.hashCode()) {
                addAction(0, "Record this meeting", Notify.open { action = MainActivity.RECORD; putExtra("mode", CaptureMode.meeting.name) })
                intent.getStringExtra("link")?.let { link ->
                    addAction(0, "Join", PendingIntent.getActivity(context, link.hashCode(),
                        Intent(Intent.ACTION_VIEW, Uri.parse(link)).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK), PendingIntent.FLAG_IMMUTABLE))
                }
            }
            "reminder" -> {
                val key = intent.getStringExtra("key") ?: ""
                Notify.post(Notify.REMINDERS, title, "A reminder you asked Nikxel for.", Notify.open { putExtra("tab", "today") }, id = key.hashCode())
            }
            Alarms.DAY_REVIEW -> {
                AppModel.scope.launch {
                    // Written by itself when the AI is ready; otherwise a nudge that writes it on a tap.
                    val day = LocalDate.now()
                    val wrote = LLM.ready && runCatching {
                        AppModel.setStatus("dayreview", "Summing up the day…")
                        try { DayReview.write(day) } finally { AppModel.setStatus("dayreview", null) }
                    }.isSuccess
                    if (wrote) {
                        Notify.post(Notify.READY, "Your day in review", Note.headline(DayReview.existing(day) ?: "").ifEmpty { "Tap to read how today went." },
                            Notify.open { putExtra("tab", "today"); putExtra("dayReview", true) }, id = 77)
                    } else {
                        Notify.post(Notify.READY, "How did today go?", "Tap and I'll sum up your day: meetings, what got done, and what's open for tomorrow.",
                            Notify.open { putExtra("tab", "today"); putExtra("writeDayReview", true) }, id = 77)
                    }
                    Alarms.scheduleAll()
                }
            }
            Alarms.AUTOMATION -> {
                val id = intent.getStringExtra("key") ?: return
                AppModel.scope.launch { Automations.run(id); Alarms.scheduleAll() }
            }
        }
    }
}
