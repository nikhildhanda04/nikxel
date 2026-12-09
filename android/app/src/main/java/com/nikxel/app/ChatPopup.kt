package com.nikxel.app

import android.content.Context
import android.content.Intent
import android.os.Bundle
import androidx.activity.ComponentActivity
import androidx.activity.compose.setContent
import androidx.activity.enableEdgeToEdge
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.interaction.MutableInteractionSource
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.fillMaxHeight
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.imePadding
import androidx.compose.foundation.layout.navigationBarsPadding
import androidx.compose.foundation.layout.statusBarsPadding
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.runtime.remember
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.unit.dp
import com.nikxel.app.ui.C
import com.nikxel.app.ui.ChatScreen
import com.nikxel.app.ui.NikxelTheme

/**
 * The chat that pops up over whatever app is on screen when the floating avatar is
 * tapped, like the chat bubble a click on the Mac avatar opens. Its own see-through
 * task, so closing it leaves you where you were. Tap outside or Back to close; the
 * arrow opens the full app on the Chat tab. Same conversation as the Chat tab.
 */
class ChatPopupActivity : ComponentActivity() {
    companion object {
        fun intent(context: Context): Intent =
            Intent(context, ChatPopupActivity::class.java).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
    }

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        enableEdgeToEdge()
        setContent {
            NikxelTheme {
                val none = remember { MutableInteractionSource() }
                Box(Modifier.fillMaxSize().background(Color.Black.copy(alpha = 0.35f))
                    .clickable(none, null) { finish() }.statusBarsPadding().imePadding(), contentAlignment = Alignment.BottomCenter) {
                    ChatScreen(
                        Modifier.fillMaxWidth().fillMaxHeight(0.72f)
                            .clip(RoundedCornerShape(topStart = 22.dp, topEnd = 22.dp)).background(C.paper)
                            .clickable(remember { MutableInteractionSource() }, null) {}
                            .navigationBarsPadding(),
                        onClose = { finish() },
                        onOpenApp = {
                            startActivity(Intent(this@ChatPopupActivity, MainActivity::class.java).putExtra("tab", AppTab.chat.name)
                                .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_SINGLE_TOP))
                            finish()
                        },
                    )
                }
            }
        }
    }

    override fun onStart() {
        super.onStart()
        FloatingAvatar.covered("chat", true)
    }

    override fun onStop() {
        FloatingAvatar.covered("chat", false)
        super.onStop()
        // Gone from view (Home, another app): close, so the next tap opens it fresh over that app.
        if (!isChangingConfigurations) finish()
    }
}
