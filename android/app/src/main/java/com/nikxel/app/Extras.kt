package com.nikxel.app

import android.Manifest
import android.annotation.SuppressLint
import android.app.Notification
import android.app.PendingIntent
import android.app.Service
import android.appwidget.AppWidgetManager
import android.appwidget.AppWidgetProvider
import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.content.pm.ServiceInfo
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.graphics.Canvas
import android.graphics.Paint
import android.graphics.PixelFormat
import android.graphics.RectF
import android.graphics.drawable.GradientDrawable
import android.media.AudioManager
import android.media.AudioRecordingConfiguration
import android.media.MediaRecorder
import android.media.projection.MediaProjectionManager
import android.os.Build
import android.os.Bundle
import android.os.Handler
import android.os.IBinder
import android.os.Looper
import android.os.SystemClock
import android.provider.Settings as SystemSettings
import android.service.quicksettings.Tile
import android.service.quicksettings.TileService
import android.util.TypedValue
import android.view.Gravity
import android.view.MotionEvent
import android.view.View
import android.view.ViewConfiguration
import android.view.WindowManager
import android.widget.LinearLayout
import android.widget.RemoteViews
import android.widget.TextView
import androidx.activity.ComponentActivity
import androidx.activity.result.contract.ActivityResultContracts
import androidx.core.app.NotificationCompat
import androidx.core.content.ContextCompat
import java.time.LocalDateTime
import java.time.format.DateTimeFormatter
import java.io.File
import kotlin.math.abs

/**
 * The rows of sprites.png: 4 columns of 64x64 frames, 10 rows, one per pose.
 * Same sheet and same row order as the Mac avatar (NikxelView.stateRow).
 */
enum class AvatarPose(val fps: Double, val frameCount: Int = 4) {
    idle(3.0), typing(8.0), thinking(2.5), done(6.0), dragging(1.0, 1), pounce(8.0), petted(3.0), alert(6.0), recording(4.0), momReady(6.0);

    val row: Int get() = ordinal
}

/** Crops frames out of the sheet once and keeps them. */
object SpriteSheet {
    private const val SIZE = 64
    /** The user's own avatar from the desktop (library sync), when there is one. */
    private val custom get() = File(Paths.support, "sprites-custom.png")
    private var loaded: Bitmap? = null
    private val sheet: Bitmap get() = loaded ?: run {
        val opts = BitmapFactory.Options().apply { inScaled = false }
        (custom.takeIf { it.isFile }?.let { BitmapFactory.decodeFile(it.path, opts) }
            ?.takeIf { it.width >= SIZE * 4 && it.height >= SIZE * 10 }
            ?: BitmapFactory.decodeResource(Paths.app.resources, R.drawable.sprites, opts)).also { loaded = it }
    }
    private val cache = HashMap<Int, Bitmap>()

    /** Saves (base64 PNG) or clears the desktop's avatar; every avatar on screen redraws with it. */
    @Synchronized
    fun setCustom(base64: String?) {
        if (base64 == null) custom.delete()
        else runCatching { custom.writeBytes(android.util.Base64.decode(base64, android.util.Base64.DEFAULT)) }
        loaded = null; cache.clear()
        FloatingAvatar.refresh()
    }

    @Synchronized
    fun frame(pose: AvatarPose, index: Int): Bitmap {
        val col = Math.floorMod(index, pose.frameCount)
        return cache.getOrPut(pose.row * 10 + col) { Bitmap.createBitmap(sheet, col * SIZE, pose.row * SIZE, SIZE, SIZE) }
    }

    /** The frame a pose shows at this instant, so every avatar on screen steps together. */
    fun frameNow(pose: AvatarPose): Bitmap = frame(pose, (System.currentTimeMillis() / 1000.0 * pose.fps).toInt())
}

/**
 * The bob, shake and squash the Mac avatar adds on top of the frames
 * (NikxelView.tick), so the phone's avatar moves the same way. Offsets are in
 * the Mac's points for a 156-point avatar: scale them by size / 156. Bounce is
 * upwards, wiggle sideways.
 */
object AvatarMotion {
    data class Motion(val bounce: Float, val wiggle: Float, val scale: Float)

    fun at(pose: AvatarPose, t: Double): Motion = when (pose) {
        AvatarPose.idle -> Motion((Math.sin(t * 3) * 2).toFloat(), 0f, 1f)
        AvatarPose.typing -> Motion((Math.sin(t * 6) * 1.5).toFloat(), (Math.sin(t * 25) * 2.5).toFloat(), 1f)
        AvatarPose.thinking -> Motion(Math.sin(t * 1.5).toFloat(), 0f, 1f)
        AvatarPose.done -> {
            val p = t % 0.5
            Motion((if (p < 0.25) p * 4 * 40 else (0.5 - p) * 4 * 40).toFloat(), 0f, 1.1f)
        }
        AvatarPose.dragging -> Motion(0f, 0f, 1.2f)
        AvatarPose.pounce -> {
            val phase = (t % 0.7) / 0.7
            when {
                phase < 0.3 -> Motion(0f, 0f, 1f)
                phase < 0.5 -> Motion(((phase - 0.3) * 80).toFloat(), 0f, 1.15f)
                phase < 0.8 -> Motion(((0.8 - phase) * 40).toFloat(), 0f, 1.05f)
                else -> Motion(0f, 0f, 1f)
            }
        }
        AvatarPose.petted -> Motion((Math.sin(t * 2.5) * 1.5).toFloat(), 0f, 1f)
        AvatarPose.alert -> Motion((abs(Math.sin(t * 8)) * 4).toFloat(), (Math.sin(t * 12) * 1.5).toFloat(), 1f)
        AvatarPose.recording -> Motion((Math.sin(t * 2) * 1.2).toFloat(), 0f, 1f)
        AvatarPose.momReady -> {
            val p = t % 0.6
            Motion((if (p < 0.3) p * 4 * 30 else (0.6 - p) * 4 * 30).toFloat(), 0f, 1.08f)
        }
    }

    /** The Mac's spring-back after a drop: from 1.2 down to 1 with a few bounces. */
    fun springScale(progress: Double): Float = (1.2 + easeOutBounce(progress) * (1.0 - 1.2)).toFloat()

    private fun easeOutBounce(x: Double): Double {
        val t = x.coerceIn(0.0, 1.0)
        val n1 = 7.5625; val d1 = 2.75
        return when {
            t < 1 / d1 -> n1 * t * t
            t < 2 / d1 -> { val t2 = t - 1.5 / d1; n1 * t2 * t2 + 0.75 }
            t < 2.5 / d1 -> { val t2 = t - 2.25 / d1; n1 * t2 * t2 + 0.9375 }
            else -> { val t2 = t - 2.625 / d1; n1 * t2 * t2 + 0.984375 }
        }
    }
}

/**
 * Every way of starting a recording comes through here (the app's button, the
 * floating avatar, the tile, the widget, a notification): a see-through screen that
 * asks for the microphone if needed, asks to capture the phone's sound when that's
 * on, starts the recording service, and gets out of the way. Android only lets the
 * microphone start from something on screen, which is why this isn't a plain service call.
 */
class RecordActivity : ComponentActivity() {
    companion object {
        fun intent(context: Context, mode: CaptureMode? = null): Intent =
            Intent(context, RecordActivity::class.java).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_NO_ANIMATION)
                .putExtra("mode", mode?.name)

        fun pending(context: Context, mode: CaptureMode? = null): PendingIntent =
            PendingIntent.getActivity(context, 40 + (mode?.ordinal ?: 2), intent(context, mode), PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE)
    }

    private val mode: CaptureMode get() = intent.getStringExtra("mode")?.let { CaptureMode.of(it) } ?: Settings.captureMode

    private val askMic = registerForActivityResult(ActivityResultContracts.RequestPermission()) { granted ->
        if (granted) afterMic() else {
            AppModel.say(Bubble(Bubble.Kind.failure, "Nikxel can't hear you", "Allow the microphone for Nikxel in the phone's Settings, then try again.",
                Bubble.Action.OpenSettings, null))
            finish()
        }
    }

    private val askProjection = registerForActivityResult(ActivityResultContracts.StartActivityForResult()) { r ->
        // Declined: record the microphone alone rather than nothing.
        RecordService.start(this, mode, r.resultCode, if (r.resultCode == RESULT_OK) r.data else null)
        finish()
    }

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        if (savedInstanceState != null) return
        if (AppModel.isRecording) { finish(); return }
        if (ContextCompat.checkSelfPermission(this, Manifest.permission.RECORD_AUDIO) == PackageManager.PERMISSION_GRANTED) afterMic()
        else askMic.launch(Manifest.permission.RECORD_AUDIO)
    }

    private fun afterMic() {
        if (Settings.capturePhoneAudio) {
            askProjection.launch(getSystemService(MediaProjectionManager::class.java).createScreenCaptureIntent())
        } else {
            RecordService.start(this, mode)
            finish()
        }
    }
}

/**
 * The avatar floating over other apps, which Android allows (Display over other
 * apps): drag it anywhere, tap to chat right there, double-tap to start or stop
 * recording, hold to put it away. It shows what Nikxel is doing while you're elsewhere,
 * and moves like the Mac avatar does.
 */
class FloatingAvatar : Service() {
    companion object {
        private var live: FloatingAvatar? = null

        /**
         * Nikxel's own screens that are up and would sit under the avatar: the app and
         * the chat popup. The see-through record screen isn't one, so a double-tap
         * doesn't make the avatar blink out and back.
         */
        private val covering = HashSet<String>()

        val allowed: Boolean get() = SystemSettings.canDrawOverlays(Paths.app)

        /** Starts or stops the service to match the setting. Call while the app is on screen. */
        fun sync(context: Context) {
            val want = Settings.floatingAvatar && allowed &&
                (!Settings.floatOnlyWhenMicBusy || CallWatcher.onCall || AppModel.isRecording)
            if (want && live == null) {
                runCatching { ContextCompat.startForegroundService(context, Intent(context, FloatingAvatar::class.java)) }
            } else if (!want && live != null) {
                context.stopService(Intent(context, FloatingAvatar::class.java))
            }
        }

        fun refresh() { live?.let { s -> s.handler.post { s.update() } } }

        /** A Nikxel screen came up or went away. Opening the app also brings back an avatar a hold put away. */
        fun covered(screen: String, on: Boolean) {
            if (on) covering += screen else covering -= screen
            if (on && screen == "app") live?.hidden = false
            refresh()
        }
    }

    private val wm get() = getSystemService(WindowManager::class.java)
    private var root: LinearLayout? = null
    private var label: TextView? = null
    private var sprite: SpriteView? = null
    private var params: WindowManager.LayoutParams? = null
    private var hidden = false
    private val handler = Handler(Looper.getMainLooper())
    /** Keeps the label in step with the card and the jobs. Only this is ever cancelled, never a pending tap. */
    private val poll = Runnable { update() }

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onCreate() {
        super.onCreate()
        live = this
        val n = NotificationCompat.Builder(this, Notify.RECORDING).setSmallIcon(R.drawable.ic_stat_nikxel)
            .setContentTitle("Nikxel is floating").setContentText("Tap the avatar to chat, double-tap to record. Hold it to put it away.")
            .setContentIntent(Notify.open()).setOngoing(true).build()
        val ok = runCatching {
            if (Build.VERSION.SDK_INT >= 34) startForeground(2, n, ServiceInfo.FOREGROUND_SERVICE_TYPE_SPECIAL_USE) else startForeground(2, n)
        }.isSuccess
        if (!ok) { stopSelf(); return }
        update()
    }

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int = START_STICKY

    override fun onDestroy() {
        live = null
        handler.removeCallbacksAndMessages(null)
        remove()
        super.onDestroy()
    }

    private fun dp(v: Float) = TypedValue.applyDimension(TypedValue.COMPLEX_UNIT_DIP, v, resources.displayMetrics).toInt()

    private fun remove() {
        handler.removeCallbacks(poll)
        root?.let { runCatching { wm.removeView(it) } }
        root = null; label = null; sprite = null
    }

    /** On screen only while no Nikxel screen is, and not after a hold put it away. The pose itself is read every frame. */
    fun update() {
        val show = allowed && covering.isEmpty() && !hidden
        if (!show) { remove(); return }
        if (root == null) add()
        val text = when {
            AppModel.isRecording -> if (AppModel.recorder.isMuted) "Muted" else "Recording"
            AppModel.isBusy -> AppModel.status.values.first()
            AppModel.bubble != null -> AppModel.bubble!!.title
            else -> null
        }
        label?.apply {
            val vis = if (text == null) View.GONE else View.VISIBLE
            if (visibility != vis) visibility = vis
            if (text != null && this.text.toString() != text) this.text = text
        }
        sprite?.invalidate() // restarts the frames if the screen was off
        handler.removeCallbacks(poll)
        handler.postDelayed(poll, 500)
    }

    @SuppressLint("ClickableViewAccessibility")
    private fun add() {
        val night = resources.configuration.uiMode and android.content.res.Configuration.UI_MODE_NIGHT_MASK == android.content.res.Configuration.UI_MODE_NIGHT_YES
        val text = TextView(this).apply {
            setTextColor(if (night) 0xFFF2EFE7.toInt() else 0xFF0A0A0A.toInt())
            textSize = 12f
            maxWidth = dp(180f)
            maxLines = 2
            visibility = View.GONE
            setPadding(dp(10f), dp(5f), dp(10f), dp(5f))
            background = GradientDrawable().apply {
                cornerRadius = dp(12f).toFloat()
                setColor(if (night) 0xFF211F1A.toInt() else 0xFFFDFCF8.toInt())
                setStroke(dp(1f), if (night) 0xFF3C3830.toInt() else 0xFFD3CDBD.toInt())
            }
        }
        val view = SpriteView(this)
        val box = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            gravity = Gravity.CENTER_HORIZONTAL
            addView(text, LinearLayout.LayoutParams(LinearLayout.LayoutParams.WRAP_CONTENT, LinearLayout.LayoutParams.WRAP_CONTENT))
            // Taller and wider than the avatar: room to bounce and squash without being cut off.
            addView(view, LinearLayout.LayoutParams(dp(SpriteView.WIDTH_DP), dp(SpriteView.HEIGHT_DP)).apply { topMargin = -dp(20f) })
        }
        val p = WindowManager.LayoutParams(WindowManager.LayoutParams.WRAP_CONTENT, WindowManager.LayoutParams.WRAP_CONTENT,
            WindowManager.LayoutParams.TYPE_APPLICATION_OVERLAY,
            WindowManager.LayoutParams.FLAG_NOT_FOCUSABLE or WindowManager.LayoutParams.FLAG_LAYOUT_NO_LIMITS, PixelFormat.TRANSLUCENT)
        p.gravity = Gravity.TOP or Gravity.START
        val prefs = getSharedPreferences("floating", MODE_PRIVATE)
        val metrics = resources.displayMetrics
        // Placed by the avatar's centre, not the window's left edge: the window widens when
        // a long label shows, and this keeps the avatar still and the label on screen.
        var centerX = prefs.getInt("cx", metrics.widthPixels - dp(SpriteView.WIDTH_DP / 2 + 8f))
        p.y = prefs.getInt("y", metrics.heightPixels * 2 / 3)
        fun place(width: Int) {
            val w = if (width > 0) width else dp(SpriteView.WIDTH_DP)
            p.x = (centerX - w / 2).coerceIn(0, (resources.displayMetrics.widthPixels - w).coerceAtLeast(0))
        }
        place(0)
        box.addOnLayoutChangeListener { v, l, t, r, b, ol, ot, or, ob ->
            val grewTaller = (b - t) - (ob - ot)
            if (r - l == or - ol && grewTaller == 0) return@addOnLayoutChangeListener
            place(v.width)
            // The label sits above the avatar: when it comes or goes, move the window up or
            // down by as much, so the avatar's feet stay where they were. The first layout
            // puts the feet where they were saved.
            val feet = prefs.getInt("feet", -1)
            if (ob - ot > 0) p.y -= grewTaller else if (feet >= 0) p.y = feet - (b - t)
            root?.let { runCatching { wm.updateViewLayout(it, p) } }
        }

        val slop = ViewConfiguration.get(this).scaledTouchSlop
        var downX = 0f; var downY = 0f; var lastX = 0f; var lastY = 0f; var startX = 0; var startY = 0
        var moved = false
        var lastTap = 0L
        val single = Runnable { startActivity(ChatPopupActivity.intent(this)) }
        val hold = Runnable { moved = true; hidden = true; update() }
        box.setOnTouchListener { _, e ->
            when (e.actionMasked) {
                MotionEvent.ACTION_DOWN -> {
                    downX = e.rawX; downY = e.rawY; lastX = e.rawX; lastY = e.rawY; startX = centerX; startY = p.y; moved = false
                    handler.postDelayed(hold, 900)
                }
                MotionEvent.ACTION_MOVE -> {
                    if (moved || abs(e.rawX - downX) > slop || abs(e.rawY - downY) > slop) {
                        if (!moved) { handler.removeCallbacks(hold); handler.removeCallbacks(single); lastTap = 0; view.dragging = true }
                        moved = true
                        view.dragged(e.rawX - lastX, e.rawY - lastY)
                        lastX = e.rawX; lastY = e.rawY
                        centerX = (startX + (e.rawX - downX).toInt()).coerceIn(0, resources.displayMetrics.widthPixels)
                        place(box.width)
                        p.y = startY + (e.rawY - downY).toInt()
                        root?.let { runCatching { wm.updateViewLayout(it, p) } }
                    }
                }
                MotionEvent.ACTION_UP, MotionEvent.ACTION_CANCEL -> {
                    handler.removeCallbacks(hold)
                    if (moved) {
                        prefs.edit().putInt("cx", centerX).putInt("y", p.y).putInt("feet", p.y + box.height).apply()
                        view.dragging = false
                    } else if (e.actionMasked == MotionEvent.ACTION_UP) {
                        val now = System.currentTimeMillis()
                        if (now - lastTap < 350) {
                            lastTap = 0
                            handler.removeCallbacks(single)
                            if (AppModel.isRecording) AppModel.stopRecording() else startActivity(RecordActivity.intent(this))
                        } else {
                            lastTap = now
                            handler.postDelayed(single, 360)
                        }
                    }
                }
            }
            true
        }
        runCatching { wm.addView(box, p) }.onFailure { return }
        root = box; label = text; sprite = view; params = p
    }

    /**
     * Draws what Nikxel is doing right now, read fresh every frame (so it can never
     * be left showing an old pose), with the Mac's bob and squash, a shadow, a lag
     * behind the finger while dragged and a spring-back when dropped.
     */
    class SpriteView(context: Context) : View(context) {
        companion object {
            const val WIDTH_DP = 116f
            const val HEIGHT_DP = 120f
            private const val CHAR_DP = 80f
        }

        var dragging = false
            set(v) {
                if (field && !v) springStart = SystemClock.uptimeMillis()
                field = v
                if (!v) { lagX = 0f; lagY = 0f }
                invalidate()
            }
        private var lagX = 0f
        private var lagY = 0f
        private var springStart = 0L
        private val paint = Paint().apply { isFilterBitmap = false; isAntiAlias = false }
        private val shadow = Paint().apply { isAntiAlias = true; color = 0xFF000000.toInt() }
        private val dst = RectF()
        private val oval = RectF()
        private val next = Runnable { invalidate() }

        private val charPx: Float get() = width * CHAR_DP / WIDTH_DP

        /** The finger moved this many pixels: the avatar trails behind it, as on the Mac. */
        fun dragged(dx: Float, dy: Float) {
            val unit = (charPx / 156f).coerceAtLeast(0.01f)
            lagX = (lagX * 0.6f - dx / unit * 0.5f).coerceIn(-18f, 18f)
            lagY = (lagY * 0.6f + dy / unit * 0.5f).coerceIn(-12f, 12f)
        }

        override fun onDraw(canvas: Canvas) {
            val pose = if (dragging) AvatarPose.dragging else AppModel.pose
            val char = charPx
            val unit = char / 156f
            var m = AvatarMotion.at(pose, System.currentTimeMillis() / 1000.0)
            if (dragging) {
                m = m.copy(bounce = lagY, wiggle = lagX)
                lagX *= 0.85f; lagY *= 0.85f
            }
            var scale = m.scale
            val sinceDrop = (SystemClock.uptimeMillis() - springStart) / 400.0
            if (!dragging && springStart > 0 && sinceDrop < 1) scale = AvatarMotion.springScale(sinceDrop)
            if (pose == AvatarPose.recording) scale *= 1f + AppModel.recorder.level * 0.08f

            val cx = width / 2f
            val bottom = height - char * 0.08f
            if (!dragging) {
                val alpha = (0.12f - if (m.bounce > 0) m.bounce / 400f else 0f).coerceAtLeast(0f)
                shadow.alpha = (alpha * 255).toInt()
                oval.set(cx - char * 0.27f, bottom - 8 * unit, cx + char * 0.27f, bottom + 4 * unit)
                canvas.drawOval(oval, shadow)
            }
            canvas.save()
            canvas.translate(cx + m.wiggle * unit, bottom - char / 2 - m.bounce * unit)
            canvas.scale(scale, scale)
            dst.set(-char / 2, -char / 2, char / 2, char / 2)
            canvas.drawBitmap(SpriteSheet.frameNow(pose), null, dst, paint)
            canvas.restore()
            // About 30 frames a second; one pending redraw at a time.
            removeCallbacks(next)
            postDelayed(next, 33)
        }

        override fun onDetachedFromWindow() {
            removeCallbacks(next)
            super.onDetachedFromWindow()
        }
    }
}

/** Quick Settings tile: one tap starts a recording from anywhere, another stops it. */
class RecordTile : TileService() {
    companion object {
        fun refresh() = runCatching { requestListeningState(Paths.app, ComponentName(Paths.app, RecordTile::class.java)) }
    }

    override fun onStartListening() {
        qsTile?.apply {
            state = if (AppModel.isRecording) Tile.STATE_ACTIVE else Tile.STATE_INACTIVE
            label = if (AppModel.isRecording) "Stop Nikxel" else "Nikxel record"
            updateTile()
        }
    }

    @SuppressLint("StartActivityAndCollapseDeprecated")
    override fun onClick() {
        if (AppModel.isRecording) { AppModel.stopRecording(); onStartListening(); return }
        if (Build.VERSION.SDK_INT >= 34) startActivityAndCollapse(RecordActivity.pending(this))
        else @Suppress("DEPRECATION") startActivityAndCollapse(RecordActivity.intent(this))
    }
}

/** Home screen widget: the next meeting, the latest note, and a Record button. */
class NikxelWidget : AppWidgetProvider() {
    companion object {
        const val STOP = "com.nikxel.app.WIDGET_STOP"

        fun refresh() {
            val ctx = runCatching { Paths.app }.getOrNull() ?: return
            val mgr = AppWidgetManager.getInstance(ctx)
            val ids = mgr.getAppWidgetIds(ComponentName(ctx, NikxelWidget::class.java))
            if (ids.isNotEmpty()) mgr.updateAppWidget(ids, views(ctx))
        }

        private fun views(ctx: Context): RemoteViews {
            val v = RemoteViews(ctx.packageName, R.layout.widget)
            val now = LocalDateTime.now()
            val next = Today.events.firstOrNull { !it.allDay && it.end.isAfter(now) }
            val tf = DateTimeFormatter.ofPattern("HH:mm")
            v.setTextViewText(R.id.widget_next, when {
                AppModel.isRecording -> "Recording ${AppModel.currentMode.title.lowercase()}…"
                next != null -> "${next.start.format(tf)}  ${next.title}"
                else -> "No more meetings today"
            })
            val note = Library.notes.firstOrNull()
            v.setTextViewText(R.id.widget_note, note?.let { "${it.title}: ${it.headline}" } ?: "Your notes will show up here.")
            v.setTextViewText(R.id.widget_record, if (AppModel.isRecording) "Stop" else "Record")
            v.setImageViewBitmap(R.id.widget_avatar, SpriteSheet.frame(if (AppModel.isRecording) AvatarPose.recording else AvatarPose.idle, 0))
            v.setOnClickPendingIntent(R.id.widget_record, if (AppModel.isRecording) {
                PendingIntent.getBroadcast(ctx, 60, Intent(ctx, NikxelWidget::class.java).setAction(STOP), PendingIntent.FLAG_IMMUTABLE)
            } else RecordActivity.pending(ctx))
            v.setOnClickPendingIntent(R.id.widget_root, Notify.open())
            return v
        }
    }

    override fun onUpdate(context: Context, manager: AppWidgetManager, ids: IntArray) = manager.updateAppWidget(ids, views(context))

    override fun onReceive(context: Context, intent: Intent) {
        super.onReceive(context, intent)
        if (intent.action == STOP) AppModel.stopRecording()
    }
}

/**
 * Notices when another app starts a call on this phone (it opens the microphone
 * for voice) and offers to record it: as close as a phone gets to the Mac
 * starting by itself when a meeting begins.
 */
object CallWatcher {
    /** Another app has the mic for a call right now. */
    var onCall = false
        private set

    fun start(context: Context) {
        val am = context.getSystemService(AudioManager::class.java)
        am.registerAudioRecordingCallback(object : AudioManager.AudioRecordingCallback() {
            override fun onRecordingConfigChanged(configs: MutableList<AudioRecordingConfiguration>) {
                val call = configs.any { it.clientAudioSource == MediaRecorder.AudioSource.VOICE_COMMUNICATION } ||
                    am.mode == AudioManager.MODE_IN_COMMUNICATION
                if (call && !onCall && Settings.detectCalls && !AppModel.isRecording) {
                    Notify.post(Notify.REMINDERS, "On a call?", "Tap Record and I'll take the minutes.", RecordActivity.pending(context, CaptureMode.meeting), id = 88) {
                        addAction(0, "Record", RecordActivity.pending(context, CaptureMode.meeting))
                        setTimeoutAfter(120_000)
                    }
                }
                if (call != onCall) { onCall = call; FloatingAvatar.sync(context) }
            }
        }, Handler(Looper.getMainLooper()))
    }
}
