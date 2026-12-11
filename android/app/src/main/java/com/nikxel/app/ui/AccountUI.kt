package com.nikxel.app.ui

import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.unit.dp
import com.nikxel.app.Account
import com.nikxel.app.GoogleLogin
import com.nikxel.app.Settings
import com.nikxel.app.userMessage
import kotlinx.coroutines.Job
import kotlinx.coroutines.launch

/**
 * Sign in to the Nikxel account, the same one as the desktop app: Google, or a pairing
 * code from the dashboard. When the Google account isn't in an organization yet, it offers
 * to start one or join with an invite link. Used by the setup wizard and Settings.
 */
@Composable
fun AccountCard(showSignOut: Boolean) {
    val context = LocalContext.current
    val scope = rememberCoroutineScope()
    var busy by remember { mutableStateOf<String?>(null) }
    var error by remember { mutableStateOf<String?>(null) }
    var job by remember { mutableStateOf<Job?>(null) }
    /** Google's ID token, kept while the user picks start/join after "not in an organization". */
    var pendingId by remember { mutableStateOf<String?>(null) }
    var usingCode by remember { mutableStateOf(false) }
    var code by remember { mutableStateOf("") }
    var orgName by remember { mutableStateOf("") }
    var invite by remember { mutableStateOf("") }

    fun go(label: String, block: suspend () -> String?) {
        job = scope.launch {
            busy = label; error = null
            error = try { block() } catch (e: kotlinx.coroutines.CancellationException) { null } catch (e: Throwable) { e.userMessage() }
            busy = null; job = null
        }
    }
    fun finish(id: String, extra: Map<String, String>) = go("Signing in…") {
        val err = Account.signIn(id, extra)
        pendingId = if (err == Account.NOT_IN_ORG || (err != null && extra.isNotEmpty())) id else null
        err
    }

    Card(padding = 14.dp) {
        if (Account.signedIn) {
            T("Signed in" + (Settings.orgName.ifEmpty { null }?.let { " to $it" } ?: ""), 15, bold = true)
            T(Settings.accountEmail.ifEmpty { "With a pairing code" }, 13, color = C.ink2, modifier = Modifier.padding(top = 2.dp))
            T("Same account as Nikxel on your computer. Share a meeting to a project from its ⋮ menu.", 13, color = C.muted, modifier = Modifier.padding(top = 6.dp))
            if (showSignOut) SoftButton("Sign out", Modifier.padding(top = 10.dp), color = C.red) { pendingId = null; scope.launch { Account.logOut() } }
            return@Card
        }
        Column(verticalArrangement = Arrangement.spacedBy(10.dp)) {
            T("Use Nikxel with the same account as on your computer. No new account.", 14, color = C.ink2)
            val waiting = busy
            fun google() = go("Waiting for Google… pick your account in the browser") {
                val id = GoogleLogin.idToken(context)
                busy = "Signing in…"
                val err = Account.signIn(id)
                if (err == Account.NOT_IN_ORG) pendingId = id
                err
            }
            if (waiting != null) {
                Row(verticalAlignment = Alignment.CenterVertically) {
                    T(waiting, 14, bold = true, color = C.accent, modifier = Modifier.weight(1f))
                    SoftButton("Cancel") { job?.cancel(); busy = null }
                }
            } else if (pendingId != null) {
                // A Google account that isn't in any organization: most often not the one used on the
                // computer. Say so plainly; starting a new organization is the last, smallest choice.
                T("This Google account isn't in your team yet", 14, bold = true)
                T("Pick the Google account you use in Nikxel on your computer, or a code from Nikxel on your computer.", 13, color = C.ink2)
                PrimaryButton("Use a code from my computer", Modifier.fillMaxWidth()) { pendingId = null; usingCode = true; error = null }
                SoftButton("Try another Google account", Modifier.fillMaxWidth()) { pendingId = null; google() }
                var more by remember { mutableStateOf(false) }
                SoftButton(if (more) "New to Nikxel, or invited by someone? ▴" else "New to Nikxel, or invited by someone? ▾", Modifier.fillMaxWidth()) { more = !more }
                if (more) {
                    Field(invite, { invite = it }, "Paste the invite link from your admin")
                    SoftButton("Join", enabled = invite.isNotBlank()) { finish(pendingId!!, mapOf("invite" to Account.inviteCode(invite))) }
                    Field(orgName, { orgName = it }, "Or start an organization: its name")
                    SoftButton("Start it", enabled = orgName.isNotBlank()) { finish(pendingId!!, mapOf("org_name" to orgName.trim())) }
                }
            } else if (usingCode) {
                T("On your computer: Nikxel › Organization › Connect your phone › Show a code.", 13, color = C.muted)
                Field(code, { code = it }, "6-digit code from Nikxel on your computer")
                Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                    PrimaryButton("Connect", enabled = code.isNotBlank()) { go("Connecting…") {
                        // The Mac's code pairs over the Wi-Fi and signs in; Windows' is a server code.
                        val e = Account.pair(code) ?: return@go null
                        val m = com.nikxel.app.MacBridge.pairAny(code)
                        if (Account.signedIn) null else (m ?: e)
                    } }
                    SoftButton("Back") { usingCode = false; error = null }
                }
            } else {
                PrimaryButton("Sign in with Google", Modifier.fillMaxWidth()) { google() }
                T("Pick the same Google account you use in Nikxel on your computer.", 13, color = C.muted)
                SoftButton("Use a code from my computer", Modifier.fillMaxWidth()) { usingCode = true; error = null }
            }
            error?.takeIf { it != Account.NOT_IN_ORG }?.let { T(it, 13, color = C.red) }
        }
    }
}
