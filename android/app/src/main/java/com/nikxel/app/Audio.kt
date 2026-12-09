package com.nikxel.app

import android.annotation.SuppressLint
import android.media.AudioAttributes
import android.media.AudioFormat
import android.media.AudioPlaybackCaptureConfiguration
import android.media.AudioRecord
import android.media.MediaCodec
import android.media.MediaCodecInfo
import android.media.MediaExtractor
import android.media.MediaFormat
import android.media.MediaMuxer
import android.media.MediaRecorder
import android.media.projection.MediaProjection
import android.os.Handler
import android.os.Looper
import androidx.annotation.Keep
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableFloatStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.currentCoroutineContext
import kotlinx.coroutines.ensureActive
import kotlinx.coroutines.withContext
import java.io.BufferedOutputStream
import java.io.File
import java.io.RandomAccessFile
import java.net.HttpURLConnection
import java.net.URL
import java.nio.ByteBuffer
import java.nio.ByteOrder
import kotlin.math.max
import kotlin.math.min
import kotlin.math.sqrt

/**
 * Records the microphone to an AAC file (16 kHz mono, which is what the speech
 * model reads). Mute keeps the recording going with a silent mic (the Mac's Mute
 * Mic). With a MediaProjection it also records what the phone itself is playing
 * (a video, a podcast, a call on speaker in apps that allow it) and mixes the two,
 * which the iPhone can't do.
 */
class Recorder {
    var isRecording by mutableStateOf(false)
        private set
    var startedAt by mutableStateOf(0L)
        private set
    /** 0...1, smoothed, for the avatar's pulse. */
    var level by mutableFloatStateOf(0f)
        private set
    var isMuted by mutableStateOf(false)
    /** The phone's own audio is being recorded too. */
    var withPhoneAudio by mutableStateOf(false)
        private set

    @Volatile private var running = false
    private var thread: Thread? = null
    private val main = Handler(Looper.getMainLooper())

    companion object {
        const val RATE = 16_000
    }

    @SuppressLint("MissingPermission")
    fun start(file: File, projection: MediaProjection? = null) {
        if (isRecording) return
        val minBuf = AudioRecord.getMinBufferSize(RATE, AudioFormat.CHANNEL_IN_MONO, AudioFormat.ENCODING_PCM_16BIT)
        if (minBuf <= 0) throw AppError("No microphone is available.")
        val format = AudioFormat.Builder().setSampleRate(RATE).setChannelMask(AudioFormat.CHANNEL_IN_MONO)
            .setEncoding(AudioFormat.ENCODING_PCM_16BIT).build()
        val mic = AudioRecord.Builder().setAudioSource(MediaRecorder.AudioSource.MIC).setAudioFormat(format)
            .setBufferSizeInBytes(max(minBuf, 16_384)).build()
        if (mic.state != AudioRecord.STATE_INITIALIZED) { mic.release(); throw AppError("The microphone is busy or not allowed.") }
        val phone = projection?.let { p ->
            runCatching {
                val config = AudioPlaybackCaptureConfiguration.Builder(p)
                    .addMatchingUsage(AudioAttributes.USAGE_MEDIA).addMatchingUsage(AudioAttributes.USAGE_GAME)
                    .addMatchingUsage(AudioAttributes.USAGE_UNKNOWN).build()
                AudioRecord.Builder().setAudioPlaybackCaptureConfig(config).setAudioFormat(format)
                    .setBufferSizeInBytes(max(minBuf, 32_768)).build().takeIf { it.state == AudioRecord.STATE_INITIALIZED }
            }.getOrNull()
        }

        val codec = MediaCodec.createEncoderByType(MediaFormat.MIMETYPE_AUDIO_AAC)
        codec.configure(MediaFormat.createAudioFormat(MediaFormat.MIMETYPE_AUDIO_AAC, RATE, 1).apply {
            setInteger(MediaFormat.KEY_AAC_PROFILE, MediaCodecInfo.CodecProfileLevel.AACObjectLC)
            setInteger(MediaFormat.KEY_BIT_RATE, 48_000)
            setInteger(MediaFormat.KEY_MAX_INPUT_SIZE, 16_384)
        }, null, null, MediaCodec.CONFIGURE_FLAG_ENCODE)
        val muxer = MediaMuxer(file.path, MediaMuxer.OutputFormat.MUXER_OUTPUT_MPEG_4)

        mic.startRecording()
        if (mic.recordingState != AudioRecord.RECORDSTATE_RECORDING) {
            mic.release(); phone?.release(); codec.release(); muxer.release()
            throw AppError("The microphone is busy. Close the app using it and try again.")
        }
        phone?.startRecording()
        codec.start()
        running = true
        isRecording = true
        isMuted = false
        withPhoneAudio = phone != null
        startedAt = System.currentTimeMillis()
        thread = Thread({ loop(mic, phone, codec, muxer) }, "nikxel-recorder").apply { start() }
    }

    private fun loop(mic: AudioRecord, phone: AudioRecord?, codec: MediaCodec, muxer: MediaMuxer) {
        val buf = ShortArray(1024)
        val other = ShortArray(1024)
        val info = MediaCodec.BufferInfo()
        var track = -1
        var samples = 0L
        var smooth = 0f

        fun drain(end: Boolean) {
            while (true) {
                val i = codec.dequeueOutputBuffer(info, if (end) 10_000 else 0)
                when {
                    i == MediaCodec.INFO_OUTPUT_FORMAT_CHANGED -> { track = muxer.addTrack(codec.outputFormat); muxer.start() }
                    i >= 0 -> {
                        val out = codec.getOutputBuffer(i)
                        if (out != null && info.size > 0 && info.flags and MediaCodec.BUFFER_FLAG_CODEC_CONFIG == 0 && track >= 0) {
                            muxer.writeSampleData(track, out, info)
                        }
                        codec.releaseOutputBuffer(i, false)
                        if (info.flags and MediaCodec.BUFFER_FLAG_END_OF_STREAM != 0) return
                    }
                    else -> if (!end) return
                }
            }
        }

        fun feed(n: Int, end: Boolean) {
            var i = codec.dequeueInputBuffer(10_000)
            while (i < 0) { drain(false); i = codec.dequeueInputBuffer(10_000) }
            val input = codec.getInputBuffer(i)!!
            input.clear()
            input.order(ByteOrder.LITTLE_ENDIAN).asShortBuffer().put(buf, 0, n)
            codec.queueInputBuffer(i, 0, n * 2, samples * 1_000_000L / RATE, if (end) MediaCodec.BUFFER_FLAG_END_OF_STREAM else 0)
            samples += n
        }

        try {
            while (running) {
                val n = mic.read(buf, 0, buf.size)
                if (n <= 0) { if (n < 0) break else continue }
                val muted = isMuted
                if (muted) buf.fill(0, 0, n)
                if (phone != null) {
                    val m = phone.read(other, 0, n, AudioRecord.READ_NON_BLOCKING)
                    for (k in 0 until m) buf[k] = (buf[k] + other[k]).coerceIn(-32768, 32767).toShort()
                }
                var sum = 0.0
                for (k in 0 until n step 4) { val v = buf[k] / 32768f; sum += v * v }
                val rms = sqrt(sum / (n / 4 + 1)).toFloat()
                smooth = smooth * 0.6f + min(1f, rms * 12f) * 0.4f
                val shown = smooth
                main.post { level = shown }
                feed(n, false)
                drain(false)
            }
            feed(0, true)
            drain(true)
        } catch (e: Exception) {
            android.util.Log.e("Nikxel", "recorder", e)
        } finally {
            runCatching { mic.stop() }; mic.release()
            phone?.let { runCatching { it.stop() }; it.release() }
            runCatching { codec.stop() }; codec.release()
            runCatching { if (track >= 0) muxer.stop() }; runCatching { muxer.release() }
        }
    }

    /** Stops and closes the file. Returns how many seconds it ran. */
    fun stop(): Double {
        if (!isRecording) return 0.0
        running = false
        runCatching { thread?.join(4_000) }
        thread = null
        val seconds = (System.currentTimeMillis() - startedAt) / 1000.0
        isRecording = false
        isMuted = false
        withPhoneAudio = false
        level = 0f
        return seconds
    }
}

/** whisper.cpp, built into the app (src/main/cpp). */
object Whisper {
    @Keep
    fun interface Listener { fun onProgress(percent: Int) }

    init { System.loadLibrary("nikxel_whisper") }

    external fun init(modelPath: String): Long
    external fun free(context: Long)
    /** One "t0_ms\tt1_ms\ttext" line per segment; null when it failed. */
    external fun run(context: Long, samples: FloatArray, threads: Int, language: String, prompt: String, listener: Listener?): String?
}

/**
 * Turns a recording into text on the phone with whisper.cpp: no upload. The model
 * is downloaded once (Settings › Transcription). Meeting mode keeps timestamps
 * ("[12:04] ..."), so the summary can follow the turns of the conversation, as the
 * Mac's transcripts do.
 */
object Transcriber {
    data class Model(val id: String, val name: String, val file: String, val megabytes: Int, val blurb: String)

    val models = listOf(
        Model("tiny", "Fast", "ggml-tiny-q5_1.bin", 32, "Quickest. Fine for clear English."),
        Model("base", "Balanced", "ggml-base-q5_1.bin", 60, "A good default for most meetings."),
        Model("small", "Best", "ggml-small-q5_1.bin", 190, "Slower. Better with accents, Hindi and mixed languages."),
    )

    /** Whisper's language codes worth offering; empty means detect it. */
    val languages = listOf(
        "" to "Detect it", "en" to "English", "hi" to "Hindi", "gu" to "Gujarati", "mr" to "Marathi", "pa" to "Punjabi",
        "bn" to "Bengali", "ta" to "Tamil", "te" to "Telugu", "kn" to "Kannada", "ml" to "Malayalam", "ur" to "Urdu",
        "es" to "Spanish", "fr" to "French", "de" to "German", "pt" to "Portuguese", "it" to "Italian", "nl" to "Dutch",
        "ar" to "Arabic", "tr" to "Turkish", "ru" to "Russian", "ja" to "Japanese", "ko" to "Korean", "zh" to "Chinese",
        "id" to "Indonesian", "vi" to "Vietnamese", "th" to "Thai",
    )

    /** Model id to "Downloading… 40%", while one is coming down. */
    var downloading by mutableStateOf(mapOf<String, Int>())
        private set
    /** Bumped when a model arrives or is deleted, so screens that list them redraw. */
    var changes by mutableStateOf(0)
        private set

    fun model(id: String) = models.firstOrNull { it.id == id } ?: models[1]
    fun file(m: Model) = File(Paths.models, m.file)
    fun isDownloaded(m: Model) = file(m).exists()
    val current: Model get() = model(Settings.speechModel)
    /** The chosen model when it's here; otherwise any that is. */
    val usable: Model? get() = current.takeIf { isDownloaded(it) } ?: models.lastOrNull { isDownloaded(it) }

    fun delete(m: Model) { file(m).delete(); changes++ }

    suspend fun download(m: Model) = withContext(Dispatchers.IO) {
        if (isDownloaded(m) || downloading.containsKey(m.id)) return@withContext
        val part = File(Paths.models, m.file + ".part")
        setProgress(m.id, 0)
        try {
            val c = URL("https://huggingface.co/ggerganov/whisper.cpp/resolve/main/${m.file}").openConnection() as HttpURLConnection
            c.connectTimeout = 20_000
            c.readTimeout = 60_000
            val have = if (part.exists()) part.length() else 0L
            if (have > 0) c.setRequestProperty("Range", "bytes=$have-")
            val resumed = c.responseCode == 206
            if (c.responseCode != 200 && !resumed) throw AppError("The speech model couldn't be downloaded (${c.responseCode}). Try again.")
            val total = c.contentLengthLong + if (resumed) have else 0L
            RandomAccessFile(part, "rw").use { out ->
                if (resumed) out.seek(have) else out.setLength(0)
                var done = if (resumed) have else 0L
                c.inputStream.use { input ->
                    val buf = ByteArray(1 shl 16)
                    while (true) {
                        currentCoroutineContext().ensureActive()
                        val n = input.read(buf)
                        if (n < 0) break
                        out.write(buf, 0, n)
                        done += n
                        if (total > 0) setProgress(m.id, (done * 100 / total).toInt())
                    }
                }
            }
            if (part.length() < 1_000_000) throw AppError("The speech model download was cut short. Try again.")
            part.renameTo(file(m))
        } catch (e: java.io.IOException) {
            throw AppError("The speech model couldn't be downloaded. Check the internet connection and try again.")
        } finally {
            withContext(Dispatchers.Main) { downloading = downloading - m.id; changes++ }
        }
    }

    private suspend fun setProgress(id: String, p: Int) {
        if (downloading[id] == p) return
        withContext(Dispatchers.Main) { downloading = downloading + (id to p) }
    }

    /** Seconds of sound in a file; 0 when it can't be read. */
    fun duration(file: File): Double = runCatching {
        val ex = MediaExtractor()
        try {
            ex.setDataSource(file.path)
            (0 until ex.trackCount).map { ex.getTrackFormat(it) }
                .firstOrNull { it.getString(MediaFormat.KEY_MIME)?.startsWith("audio/") == true }
                ?.getLong(MediaFormat.KEY_DURATION)?.div(1_000_000.0) ?: 0.0
        } finally { ex.release() }
    }.getOrDefault(0.0)

    /** Decodes any audio file to 16 kHz mono 16-bit PCM in `out`. Returns the number of samples. */
    private suspend fun decode(file: File, out: File): Long = withContext(Dispatchers.IO) {
        val ex = MediaExtractor()
        ex.setDataSource(file.path)
        val track = (0 until ex.trackCount).firstOrNull { ex.getTrackFormat(it).getString(MediaFormat.KEY_MIME)?.startsWith("audio/") == true }
            ?: throw AppError("There's no sound in this file.")
        ex.selectTrack(track)
        val inFormat = ex.getTrackFormat(track)
        val codec = MediaCodec.createDecoderByType(inFormat.getString(MediaFormat.KEY_MIME)!!)
        codec.configure(inFormat, null, null, 0)
        codec.start()
        var rate = inFormat.getInteger(MediaFormat.KEY_SAMPLE_RATE)
        var channels = inFormat.getInteger(MediaFormat.KEY_CHANNEL_COUNT)
        val info = MediaCodec.BufferInfo()
        var written = 0L
        var pos = 0.0          // where the next output sample falls, in input frames since `carry`
        var carry = 0f         // the last input frame of the previous buffer, for interpolation
        var inputDone = false
        try {
            BufferedOutputStream(out.outputStream(), 1 shl 16).use { sink ->
                val two = ByteArray(2)
                while (true) {
                    currentCoroutineContext().ensureActive()
                    if (!inputDone) {
                        val i = codec.dequeueInputBuffer(10_000)
                        if (i >= 0) {
                            val n = ex.readSampleData(codec.getInputBuffer(i)!!, 0)
                            if (n < 0) { codec.queueInputBuffer(i, 0, 0, 0, MediaCodec.BUFFER_FLAG_END_OF_STREAM); inputDone = true }
                            else { codec.queueInputBuffer(i, 0, n, ex.sampleTime, 0); ex.advance() }
                        }
                    }
                    val o = codec.dequeueOutputBuffer(info, 10_000)
                    if (o == MediaCodec.INFO_OUTPUT_FORMAT_CHANGED) {
                        rate = codec.outputFormat.getInteger(MediaFormat.KEY_SAMPLE_RATE)
                        channels = codec.outputFormat.getInteger(MediaFormat.KEY_CHANNEL_COUNT)
                    } else if (o >= 0) {
                        val shorts = codec.getOutputBuffer(o)!!.order(ByteOrder.LITTLE_ENDIAN).asShortBuffer()
                        val frames = info.size / 2 / channels
                        val step = rate.toDouble() / Recorder.RATE
                        fun frame(f: Int): Float {
                            if (f < 0) return carry
                            var s = 0
                            for (c in 0 until channels) s += shorts.get(f * channels + c)
                            return s.toFloat() / channels
                        }
                        // Linear interpolation between input frames; frame -1 is the carry.
                        while (pos < frames) {
                            val base = Math.floor(pos).toInt()
                            val a = frame(base - 1)
                            val b = frame(base)
                            val v = (a + (b - a) * (pos - base).toFloat()).toInt().coerceIn(-32768, 32767)
                            two[0] = v.toByte(); two[1] = (v shr 8).toByte()
                            sink.write(two)
                            written++
                            pos += step
                        }
                        if (frames > 0) carry = frame(frames - 1)
                        pos -= frames
                        codec.releaseOutputBuffer(o, false)
                        if (info.flags and MediaCodec.BUFFER_FLAG_END_OF_STREAM != 0) break
                    }
                }
            }
        } finally {
            runCatching { codec.stop() }; codec.release(); ex.release()
        }
        written
    }

    data class Segment(val start: Double, val end: Double, val text: String)

    /**
     * Whisper reads the recording five minutes at a time (cut at the quietest
     * moment near each boundary), so an hour-long meeting never has to sit in
     * memory at once.
     */
    suspend fun transcribe(audio: File, timestamps: Boolean, progress: (Double) -> Unit): String {
        val model = usable ?: throw AppError("The speech model isn't downloaded yet. Open Settings › Transcription and download one.")
        val pcm = File(Paths.app.cacheDir, "decode-${audio.nameWithoutExtension}.pcm")
        try {
            progress(0.01)
            val total = decode(audio, pcm)
            if (total < Recorder.RATE / 2) throw AppError("This recording is empty.")
            val segments = withContext(Dispatchers.Default) {
                val ctx = Whisper.init(file(model).path)
                if (ctx == 0L) throw AppError("The speech model couldn't be opened. Delete it in Settings › Transcription and download it again.")
                try {
                    val out = mutableListOf<Segment>()
                    val window = Recorder.RATE * 300
                    // Two threads, never more. At four (about half of an 8-core phone's CPU) ColorOS
                    // phones killed Nikxel ("Cpu too high") every time the user was in another app,
                    // foreground service, battery exemption or not, and phones ran hot. Two was never
                    // killed and is only a little slower (75 s of audio: ~45 s instead of ~40 s).
                    val threads = 2
                    val hint = Corrections.load().joinToString(", ") { it.right }.take(200)
                    RandomAccessFile(pcm, "r").use { raf ->
                        var at = 0L
                        while (at < total) {
                            currentCoroutineContext().ensureActive()
                            var n = min(window.toLong(), total - at).toInt()
                            val bytes = ByteArray(n * 2)
                            raf.seek(at * 2)
                            raf.readFully(bytes)
                            val shorts = ByteBuffer.wrap(bytes).order(ByteOrder.LITTLE_ENDIAN).asShortBuffer()
                            if (at + n < total) n = quietCut(shorts, n)
                            val floats = FloatArray(n) { shorts.get(it) / 32768f }
                            // Silence makes whisper invent sentences, so a stretch with nothing in it is skipped.
                            var energy = 0.0
                            for (v in floats) energy += v * v
                            if (kotlin.math.sqrt(energy / n) < 0.0015) { at += n; continue }
                            val base = at.toDouble() / total
                            val share = n.toDouble() / total
                            android.util.Log.i("Nikxel", "whisper: ${n / Recorder.RATE}s on $threads threads")
                            val lines = Whisper.run(ctx, floats, threads, Settings.speechLanguage, hint) { p ->
                                progress(min(0.99, base + share * p / 100.0))
                            } ?: throw AppError("The speech model couldn't read this recording.")
                            val offset = at.toDouble() / Recorder.RATE
                            for (line in lines.lineSequence()) {
                                val f = line.split("\t", limit = 3)
                                if (f.size < 3) continue
                                val text = f[2].trim()
                                if (text.isEmpty() || isNoise(text)) continue
                                out += Segment(offset + f[0].toLong() / 1000.0, offset + f[1].toLong() / 1000.0, text)
                            }
                            at += n
                        }
                    }
                    withoutLoops(out)
                } finally { Whisper.free(ctx) }
            }
            progress(1.0)
            return if (timestamps) segments.joinToString("\n") { "[${clock(it.start)}] ${it.text}" }
            else segments.joinToString(" ") { it.text }
        } finally { pcm.delete() }
    }

    /** The same line three or more times in a row is whisper looping on noise, not someone talking. */
    private fun withoutLoops(all: List<Segment>): List<Segment> {
        val out = mutableListOf<Segment>()
        var i = 0
        while (i < all.size) {
            var j = i
            while (j + 1 < all.size && all[j + 1].text.equals(all[i].text, true)) j++
            if (j - i + 1 < 3) out += all.subList(i, j + 1)
            i = j + 1
        }
        return out
    }

    /** What whisper writes for silence and music: "[BLANK_AUDIO]", "(music)", "*sighs*". */
    private fun isNoise(t: String) =
        (t.startsWith("[") && t.endsWith("]")) || (t.startsWith("(") && t.endsWith(")")) || (t.startsWith("*") && t.endsWith("*"))

    /** The start of the quietest half second in the last 20 seconds of the window. */
    private fun quietCut(shorts: java.nio.ShortBuffer, n: Int): Int {
        val half = Recorder.RATE / 2
        val from = max(half, n - Recorder.RATE * 20)
        var best = n
        var bestEnergy = Double.MAX_VALUE
        var at = from
        while (at + half <= n) {
            var e = 0.0
            for (k in at until at + half step 8) { val v = shorts.get(k).toDouble(); e += v * v }
            if (e < bestEnergy) { bestEnergy = e; best = at + half / 2 }
            at += half / 2
        }
        return best
    }

    fun clock(t: Double): String {
        val s = t.toInt()
        return if (s >= 3600) "%d:%02d:%02d".format(s / 3600, s / 60 % 60, s % 60) else "%02d:%02d".format(s / 60, s % 60)
    }
}
