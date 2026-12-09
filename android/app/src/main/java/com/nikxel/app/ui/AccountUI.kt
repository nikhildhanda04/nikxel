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
            T("Already use Nikxel on your computer? Sign in with the same account and your organization and projects come with you.", 14, color = C.ink2)
            val waiting = busy
            if (waiting != null) {
                Row(verticalAlignment = Alignment.CenterVertically) {
                    T(waiting, 14, bold = true, color = C.accent, modifier = Modifier.weight(1f))
                    SoftButton("Cancel") { job?.cancel(); busy = null }
                }
            } else if (pendingId != null) {
                T("Start an organization", 14, bold = true)
                Field(orgName, { orgName = it }, "Its name, e.g. your company")
                PrimaryButton("Start it", enabled = orgName.isNotBlank()) { finish(pendingId!!, mapOf("org_name" to orgName.trim())) }
                T("Or join one", 14, bold = true, modifier = Modifier.padding(top = 6.dp))
                Field(invite, { invite = it }, "Paste the invite link from your admin")
                PrimaryButton("Join", enabled = invite.isNotBlank()) { finish(pendingId!!, mapOf("invite" to Account.inviteCode(invite))) }
            } else if (usingCode) {
                Field(code, { code = it }, "Pairing code from the dashboard")
                Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                    PrimaryButton("Connect", enabled = code.isNotBlank()) { go("Connecting…") { Account.pair(code) } }
                    SoftButton("Back") { usingCode = false; error = null }
                }
            } else {
                PrimaryButton("Sign in with Google", Modifier.fillMaxWidth()) {
                    go("Waiting for Google… pick your account in the browser") {
                        val id = GoogleLogin.idToken(context)
                        busy = "Signing in…"
                        val err = Account.signIn(id)
                        if (err == Account.NOT_IN_ORG) pendingId = id
                        err
                    }
                }
                SoftButton("Use a pairing code instead", Modifier.fillMaxWidth()) { usingCode = true; error = null }
            }
            error?.let { T(it, 13, color = C.red) }
        }
    }
}
