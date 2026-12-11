package com.nikxel.app

import android.content.Context
import android.content.SharedPreferences
import android.security.keystore.KeyGenParameterSpec
import android.security.keystore.KeyProperties
import android.util.Base64
import androidx.compose.runtime.MutableState
import androidx.compose.runtime.mutableStateOf
import java.security.KeyStore
import javax.crypto.Cipher
import javax.crypto.KeyGenerator
import javax.crypto.SecretKey
import javax.crypto.spec.GCMParameterSpec
import kotlin.reflect.KProperty

/** Which model writes the notes and answers in chat. */
enum class Engine(val title: String) {
    /** Gemini Nano, on this phone: free and private, smaller. Only some phones have it. */
    gemini("Gemini Nano (on this phone)"),
    /** Claude, with the user's own API key. */
    claude("Claude (your API key)"),
    /** The user's own Mac, which runs Claude Code (no key): see MacBridge. */
    mac("My Mac (Claude Code, no key)");

    /** A big model: gets the full notes and transcripts, not the on-device cut-down. */
    val isBig: Boolean get() = this != gemini
}

/**
 * The user's settings: SharedPreferences for plain values, the Android Keystore for
 * the secrets. Mirrors the Mac's ~/.nikxel/settings.json fields that make sense on a phone.
 */
object Settings {
    private lateinit var p: SharedPreferences

    fun init(context: Context) { p = context.getSharedPreferences("settings", Context.MODE_PRIVATE) }

    class Pref<T>(private val key: String, private val default: T, private val secret: Boolean = false) {
        private var state: MutableState<T>? = null

        @Suppress("UNCHECKED_CAST")
        private fun load(): T = when (default) {
            is String -> if (secret) Secrets.decrypt(p.getString(key, null)) ?: default else p.getString(key, default) ?: default
            is Int -> p.getInt(key, default)
            is Boolean -> p.getBoolean(key, default)
            else -> default
        } as T

        operator fun getValue(thisRef: Any?, property: KProperty<*>): T =
            (state ?: mutableStateOf(load()).also { state = it }).value

        operator fun setValue(thisRef: Any?, property: KProperty<*>, value: T) {
            (state ?: mutableStateOf(value).also { state = it }).value = value
            p.edit().apply {
                when (value) {
                    is String -> putString(key, if (secret) Secrets.encrypt(value.trim()) else value)
                    is Int -> putInt(key, value)
                    is Boolean -> putBoolean(key, value)
                }
            }.apply()
        }
    }

    var userName by Pref("userName", "")
    /** "auto" matches the speaker's language; anything else forces it ("English", "Hindi"...). */
    var language by Pref("language", "auto")
    /** The spoken language for transcription, a whisper code ("en", "hi", "gu"). Empty: detect it. */
    var speechLanguage by Pref("speechLanguage", "")
    /** Which whisper model transcribes: "tiny", "base" or "small" (Transcriber.models). */
    var speechModel by Pref("speechModel", "base")
    private var engineRaw by Pref("engine", "")
    var claudeModel by Pref("claudeModel", "claude-opus-5-5")
    private var captureRaw by Pref("captureMode", "meeting")
    /** The Mac's "house style": overrides the section-by-section instructions. */
    var summaryStyle by Pref("summaryStyle", "")
    /** The summary template's slug (Templates.kt): "default", "developer", "hr"… */
    var summaryTemplate by Pref("summaryTemplate", "default")
    /** The end-of-day review, minutes after midnight; -1 turns it off. */
    var dayReviewAt by Pref("dayReviewAt", 21 * 60 + 30)
    /** About me: context the user gave Nikxel about themselves. */
    var userContext by Pref("userContext", "")
    /** Minutes before an event that the reminder notification fires. 0 turns them off. */
    var reminderLead by Pref("reminderLead", 2)
    var keepAudio by Pref("keepAudio", true)
    /** The avatar floats over other apps when you leave Nikxel. */
    var floatingAvatar by Pref("floatingAvatar", false)
    /** The avatar only comes out while the mic is busy (a call, or Nikxel recording) and goes when it ends. */
    var floatOnlyWhenMicBusy by Pref("floatOnlyWhenMicBusy", true)
    /** Also record what the phone itself is playing (a video, a call on speaker), mixed with the mic. */
    var capturePhoneAudio by Pref("capturePhoneAudio", false)
    /** Offer to record when another app starts using the microphone for a call. */
    var detectCalls by Pref("detectCalls", true)
    /** Put the day's app usage and message counts into the day review. */
    var useAppUsage by Pref("useAppUsage", true)
    var onboarded by Pref("onboarded", false)
    /** "Skip for now" on the AI step: the wizard doesn't block on it; Home keeps reminding. */
    var aiSkipped by Pref("aiSkipped", false)
    var useCalendar by Pref("useCalendar", true)
    var claudeKey by Pref("claudeKey", "", secret = true)
    var macToken by Pref("macToken", "", secret = true)
    var macName by Pref("macName", "")
    /** The paired Mac's address and port, as last seen on the Wi-Fi. */
    var macHost by Pref("macHost", "")
    var seenWhatsNew by Pref("seenWhatsNew", "")
    /** The Nikxel account (Account.kt): the device token from the server, kept encrypted. */
    var accountToken by Pref("accountToken", "", secret = true)
    var accountEmail by Pref("accountEmail", "")
    var orgId by Pref("orgId", "")
    var orgName by Pref("orgName", "")
    /** The last good project list, as JSON [{id,name}], for when the server can't be reached. */
    var accountProjects by Pref("accountProjects", "")
    /** Debug builds only: another server than the real one (a test server). Empty: the real one. */
    var accountServer by Pref("accountServer", "")

    var engine: Engine
        get() = Engine.entries.firstOrNull { it.name == engineRaw } ?: Engine.claude
        set(v) { engineRaw = v.name }
    /** No engine was ever picked: the wizard picks the best one this phone has. */
    val enginePicked: Boolean get() = engineRaw.isNotEmpty()

    var captureMode: CaptureMode
        get() = CaptureMode.of(captureRaw)
        set(v) { captureRaw = v.name }

    val claudeModels = listOf(
        "claude-opus-5-5" to "Claude Opus 5.5 (best)",
        "claude-sonnet-5-5" to "Claude Sonnet 5.5",
        "claude-haiku-5-5" to "Claude Haiku 5.5 (cheapest)",
    )

    /** The name used in prompts; "Me" when none was given (the Mac's rule: never invent one). */
    val promptName: String get() = userName.trim().ifEmpty { "Me" }

    /** NikxelSettings.languageInstruction, word for word. */
    val languageInstruction: String
        get() = if (language.lowercase() == "auto") {
            "The source content may be in English, Hindi, Hinglish (mixed), or any other language. Write your output in that SAME language — don't translate to English unless the source itself is already in English. For Hindi, always write it in Latin letters as Hinglish (e.g. \"kal meeting mein discuss karenge\") — never in Devanagari script. The transcript romanizes Hindi phonetically, so English and technical words may arrive misspelled (\"pheetchhar\", \"diployo\", \"shedyol\"); restore their normal English spelling (feature, deploy, schedule)."
        } else {
            "Always write your output in $language, regardless of what language the source content is in. Translate as needed. If that language is Hindi, write it in Latin letters as Hinglish — never in Devanagari script."
        }

    /** The house style and About me, as the Mac injects them into {{custom_instructions}}. */
    fun customInstructions(template: String? = null): String {
        val parts = mutableListOf<String>()
        val style = listOf(SummaryTemplates.instructions(template ?: summaryTemplate), summaryStyle.trim())
            .filter { it.isNotEmpty() }.joinToString("\n\n")
        if (style.isNotEmpty()) {
            parts += "HOUSE STYLE -- the person this summary is for has asked for the following. These override the section-by-section instructions below wherever the two disagree, including dropping a section entirely, renaming one, reordering them, or changing how long they are:\n$style"
        }
        val me = userContext.trim()
        if (me.isNotEmpty()) {
            parts += "About the user (context they gave Nikxel about themselves — keep it in mind and keep everything in line with it):\n$me"
        }
        return parts.joinToString("\n\n")
    }
}

/** AES-GCM with a key that never leaves the Android Keystore, for the API key and the Mac's token. */
object Secrets {
    private const val ALIAS = "nikxel-secrets"

    private fun key(): SecretKey {
        val ks = KeyStore.getInstance("AndroidKeyStore").apply { load(null) }
        (ks.getKey(ALIAS, null) as? SecretKey)?.let { return it }
        val gen = KeyGenerator.getInstance(KeyProperties.KEY_ALGORITHM_AES, "AndroidKeyStore")
        gen.init(KeyGenParameterSpec.Builder(ALIAS, KeyProperties.PURPOSE_ENCRYPT or KeyProperties.PURPOSE_DECRYPT)
            .setBlockModes(KeyProperties.BLOCK_MODE_GCM).setEncryptionPaddings(KeyProperties.ENCRYPTION_PADDING_NONE).build())
        return gen.generateKey()
    }

    fun encrypt(plain: String): String? {
        if (plain.isEmpty()) return null
        return runCatching {
            val c = Cipher.getInstance("AES/GCM/NoPadding").apply { init(Cipher.ENCRYPT_MODE, key()) }
            Base64.encodeToString(c.iv + c.doFinal(plain.toByteArray()), Base64.NO_WRAP)
        }.getOrNull()
    }

    fun decrypt(stored: String?): String? {
        if (stored.isNullOrEmpty()) return null
        return runCatching {
            val raw = Base64.decode(stored, Base64.NO_WRAP)
            val c = Cipher.getInstance("AES/GCM/NoPadding")
            c.init(Cipher.DECRYPT_MODE, key(), GCMParameterSpec(128, raw, 0, 12))
            String(c.doFinal(raw, 12, raw.size - 12))
        }.getOrNull()
    }
}
