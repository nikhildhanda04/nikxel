package com.nikxel.app.ui

import android.content.ClipData
import android.content.ClipboardManager
import android.content.Context
import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.Image
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.isSystemInDarkTheme
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ColumnScope
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.RowScope
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.aspectRatio
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.selection.SelectionContainer
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.outlined.CheckBox
import androidx.compose.material.icons.outlined.CheckBoxOutlineBlank
import androidx.compose.material.icons.outlined.ChevronRight
import androidx.compose.material.icons.outlined.ContentCopy
import androidx.compose.material3.Button
import androidx.compose.material3.ButtonDefaults
import androidx.compose.material3.Icon
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.OutlinedTextFieldDefaults
import androidx.compose.material3.Switch
import androidx.compose.material3.SwitchDefaults
import androidx.compose.material3.Text
import androidx.compose.material3.darkColorScheme
import androidx.compose.material3.lightColorScheme
import androidx.compose.runtime.Composable
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.derivedStateOf
import androidx.compose.runtime.mutableLongStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.runtime.staticCompositionLocalOf
import androidx.compose.runtime.withFrameMillis
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.FilterQuality
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.graphics.painter.BitmapPainter
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.AnnotatedString
import androidx.compose.ui.text.SpanStyle
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.buildAnnotatedString
import androidx.compose.ui.text.font.Font
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontStyle
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.text.withStyle
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.nikxel.app.AvatarMotion
import com.nikxel.app.AvatarPose
import com.nikxel.app.R
import com.nikxel.app.SpriteSheet

/**
 * The Nikxel window's palette (DashboardPage.swift): warm paper, near-black ink,
 * one blue accent. Light and dark both, like the desktop.
 */
data class Palette(
    val paper: Color, val paper2: Color, val card: Color, val cloud: Color, val ink: Color, val ink2: Color,
    val muted: Color, val faint: Color, val line: Color, val line2: Color, val accent: Color, val red: Color, val green: Color,
)

private val Light = Palette(
    Color(0xFFF6F4EE), Color(0xFFEFEBE1), Color(0xFFFDFCF8), Color(0xFFDCD6C6), Color(0xFF0A0A0A), Color(0xFF45423B),
    Color(0xFF73706A), Color(0xFFA3A097), Color(0xFFE3E0D6), Color(0xFFD3CDBD), Color(0xFF255FA8), Color(0xFFC2410C), Color(0xFF3F7D3A),
)
private val Dark = Palette(
    Color(0xFF151411), Color(0xFF1D1B17), Color(0xFF211F1A), Color(0xFF2B2822), Color(0xFFF2EFE7), Color(0xFFCDC8BB),
    Color(0xFF9B968A), Color(0xFF6B675E), Color(0xFF2D2A24), Color(0xFF3C3830), Color(0xFF6FA3E8), Color(0xFFF97352), Color(0xFF86C27C),
)

val LocalPalette = staticCompositionLocalOf { Light }
val C: Palette @Composable get() = LocalPalette.current

val DMSans = FontFamily(Font(R.font.dmsans_medium, FontWeight.Medium), Font(R.font.dmsans_medium, FontWeight.Normal), Font(R.font.dmsans_bold, FontWeight.Bold))

fun font(size: Int, bold: Boolean = false) =
    TextStyle(fontFamily = DMSans, fontSize = size.sp, fontWeight = if (bold) FontWeight.Bold else FontWeight.Medium, lineHeight = (size * 1.35).sp)

@Composable
fun NikxelTheme(content: @Composable () -> Unit) {
    val dark = isSystemInDarkTheme()
    val p = if (dark) Dark else Light
    val scheme = (if (dark) darkColorScheme() else lightColorScheme()).copy(
        primary = p.accent, onPrimary = if (dark) Color(0xFF0A0A0A) else Color.White, background = p.paper, onBackground = p.ink,
        surface = p.paper, onSurface = p.ink, surfaceVariant = p.paper2, onSurfaceVariant = p.muted, outline = p.line2,
        surfaceContainer = p.card, surfaceContainerHigh = p.card, surfaceContainerHighest = p.paper2, surfaceContainerLow = p.card,
        error = p.red, secondaryContainer = p.cloud, onSecondaryContainer = p.ink, outlineVariant = p.line,
    )
    CompositionLocalProvider(LocalPalette provides p) {
        MaterialTheme(colorScheme = scheme, typography = MaterialTheme.typography.let { t ->
            t.copy(bodyLarge = font(16), bodyMedium = font(14), bodySmall = font(12), titleLarge = font(22, true), titleMedium = font(17, true),
                labelLarge = font(14, true), labelMedium = font(12), labelSmall = font(11), headlineSmall = font(24, true))
        }, content = content)
    }
}

/** A rounded card on paper, hairline border: the desktop's `.card`. */
@Composable
fun Card(modifier: Modifier = Modifier, padding: Dp = 16.dp, onClick: (() -> Unit)? = null, content: @Composable ColumnScope.() -> Unit) {
    val shape = RoundedCornerShape(18.dp)
    Column(
        modifier.fillMaxWidth().clip(shape).background(C.card).border(1.dp, C.line, shape)
            .let { if (onClick != null) it.clickable(onClick = onClick) else it }.padding(padding),
        content = content,
    )
}

/** Small section label, like the desktop's muted headings. */
@Composable
fun SectionLabel(text: String, modifier: Modifier = Modifier) {
    Text(text, modifier.fillMaxWidth().padding(top = 8.dp, start = 4.dp), style = font(13, true), color = C.muted)
}

@Composable
fun T(text: String, size: Int = 15, bold: Boolean = false, color: Color = C.ink, modifier: Modifier = Modifier, maxLines: Int = Int.MAX_VALUE) {
    Text(text, modifier, style = font(size, bold), color = color, maxLines = maxLines, overflow = TextOverflow.Ellipsis)
}

@Composable
fun PrimaryButton(text: String, modifier: Modifier = Modifier, enabled: Boolean = true, color: Color = C.ink, onClick: () -> Unit) {
    Button(onClick, modifier, enabled = enabled, shape = RoundedCornerShape(14.dp), contentPadding = PaddingValues(horizontal = 18.dp, vertical = 12.dp),
        colors = ButtonDefaults.buttonColors(containerColor = color, contentColor = C.paper)) { Text(text, style = font(15, true)) }
}

@Composable
fun SoftButton(text: String, modifier: Modifier = Modifier, enabled: Boolean = true, color: Color = C.ink, onClick: () -> Unit) {
    OutlinedButton(onClick, modifier, enabled = enabled, shape = RoundedCornerShape(14.dp), border = BorderStroke(1.dp, C.line2),
        contentPadding = PaddingValues(horizontal = 14.dp, vertical = 10.dp)) { Text(text, style = font(14, true), color = if (enabled) color else C.faint) }
}

@Composable
fun Field(value: String, onChange: (String) -> Unit, placeholder: String = "", modifier: Modifier = Modifier, singleLine: Boolean = true,
          minLines: Int = 1, secret: Boolean = false, mono: Boolean = false) {
    OutlinedTextField(value, onChange, modifier.fillMaxWidth(), singleLine = singleLine, minLines = minLines,
        placeholder = { Text(placeholder, style = font(15), color = C.faint) },
        textStyle = if (mono) font(13).copy(fontFamily = FontFamily.Monospace) else font(15), shape = RoundedCornerShape(12.dp),
        visualTransformation = if (secret) androidx.compose.ui.text.input.PasswordVisualTransformation() else androidx.compose.ui.text.input.VisualTransformation.None,
        colors = OutlinedTextFieldDefaults.colors(unfocusedBorderColor = C.line2, focusedBorderColor = C.accent,
            unfocusedContainerColor = C.card, focusedContainerColor = C.card))
}

/** A settings row: title, a line under it, and something on the right. */
@Composable
fun SettingRow(title: String, subtitle: String = "", onClick: (() -> Unit)? = null, trailing: @Composable RowScope.() -> Unit = {}) {
    Row(Modifier.fillMaxWidth().let { if (onClick != null) it.clickable(onClick = onClick) else it }.padding(vertical = 10.dp),
        verticalAlignment = Alignment.CenterVertically) {
        Column(Modifier.weight(1f)) {
            T(title, 15)
            if (subtitle.isNotEmpty()) T(subtitle, 12, color = C.muted)
        }
        Spacer(Modifier.width(10.dp))
        trailing()
    }
}

@Composable
fun ToggleRow(title: String, subtitle: String = "", checked: Boolean, onChange: (Boolean) -> Unit) {
    SettingRow(title, subtitle, onClick = { onChange(!checked) }) {
        Switch(checked, onChange, colors = SwitchDefaults.colors(checkedTrackColor = C.accent, uncheckedTrackColor = C.paper2, uncheckedBorderColor = C.line2))
    }
}

@Composable
fun NavRow(title: String, subtitle: String = "", value: String = "", onClick: () -> Unit) {
    SettingRow(title, subtitle, onClick) {
        if (value.isNotEmpty()) T(value, 13, color = C.muted, maxLines = 1)
        Icon(Icons.Outlined.ChevronRight, null, tint = C.faint)
    }
}

@Composable
fun Divider() = Box(Modifier.fillMaxWidth().height(1.dp).background(C.line))

/** A row of choices where one is picked, like the Mac's segmented control. */
@Composable
fun <V> Segmented(options: List<Pair<V, String>>, selected: V, modifier: Modifier = Modifier, onSelect: (V) -> Unit) {
    Row(modifier.clip(RoundedCornerShape(12.dp)).background(C.paper2).padding(3.dp)) {
        for ((value, label) in options) {
            val on = value == selected
            Box(Modifier.weight(1f).clip(RoundedCornerShape(10.dp)).background(if (on) C.card else Color.Transparent)
                .clickable { onSelect(value) }.padding(vertical = 8.dp), contentAlignment = Alignment.Center) {
                T(label, 14, bold = on, color = if (on) C.ink else C.muted)
            }
        }
    }
}

/**
 * The pose, animated at its own frame rate, with hard pixel edges, plus the Mac
 * avatar's bob, shake and squash (AvatarMotion). The motion is applied in the draw
 * layer, so only the frame changes cause a recomposition.
 */
@Composable
fun AnimatedSprite(pose: AvatarPose, modifier: Modifier = Modifier) {
    var clock by remember { mutableLongStateOf(System.currentTimeMillis()) }
    LaunchedEffect(Unit) { while (true) withFrameMillis { clock = System.currentTimeMillis() } }
    val frame by remember(pose) { derivedStateOf { SpriteSheet.frame(pose, (clock / 1000.0 * pose.fps).toInt()) } }
    Image(BitmapPainter(frame.asImageBitmap(), filterQuality = FilterQuality.None), null,
        modifier.aspectRatio(1f).graphicsLayer {
            val m = AvatarMotion.at(pose, clock / 1000.0)
            val unit = size.width / 156f
            translationX = m.wiggle * unit
            translationY = -m.bounce * unit
            scaleX = m.scale
            scaleY = m.scale
        })
}

fun copy(context: Context, text: String) {
    context.getSystemService(ClipboardManager::class.java).setPrimaryClip(ClipData.newPlainText("Nikxel", text))
}

// Markdown, as the summaries use it: headings, bullets, checkboxes, bold, code blocks.

private fun inline(text: String, code: Color): AnnotatedString = buildAnnotatedString {
    var i = 0
    while (i < text.length) {
        when {
            text.startsWith("**", i) -> {
                val end = text.indexOf("**", i + 2)
                if (end < 0) { append(text.substring(i)); return@buildAnnotatedString }
                withStyle(SpanStyle(fontWeight = FontWeight.Bold)) { append(inline(text.substring(i + 2, end), code)) }
                i = end + 2
            }
            text[i] == '`' -> {
                val end = text.indexOf('`', i + 1)
                if (end < 0) { append(text.substring(i)); return@buildAnnotatedString }
                withStyle(SpanStyle(fontFamily = FontFamily.Monospace, background = code, fontSize = 13.sp)) { append(text.substring(i + 1, end)) }
                i = end + 1
            }
            text[i] == '*' && i + 1 < text.length && !text[i + 1].isWhitespace() -> {
                val end = text.indexOf('*', i + 1)
                if (end < 0) { append(text.substring(i)); return@buildAnnotatedString }
                withStyle(SpanStyle(fontStyle = FontStyle.Italic)) { append(text.substring(i + 1, end)) }
                i = end + 1
            }
            else -> { append(text[i]); i++ }
        }
    }
}

private val checkbox = Regex("""^[-*]\s*\[( |x|X)]\s*(.*)$""")
private val numbered = Regex("""^(\d+)[.)]\s+(.*)$""")

/**
 * Renders a summary. `onToggle` makes the Action Items checkboxes tappable: it gets
 * the line's text and the new state.
 */
@Composable
fun Markdown(md: String, modifier: Modifier = Modifier, onToggle: ((String, Boolean) -> Unit)? = null) {
    val context = LocalContext.current
    val codeBg = C.paper2
    SelectionContainer(modifier) {
        Column(verticalArrangement = Arrangement.spacedBy(6.dp)) {
            val lines = md.lines()
            var i = 0
            while (i < lines.size) {
                val raw = lines[i]
                val line = raw.trim()
                val indent = (raw.length - raw.trimStart().length) / 2
                when {
                    line.startsWith("```") -> {
                        val body = StringBuilder()
                        i++
                        while (i < lines.size && !lines[i].trim().startsWith("```")) { body.appendLine(lines[i]); i++ }
                        val code = body.toString().trimEnd()
                        Column(Modifier.fillMaxWidth().clip(RoundedCornerShape(12.dp)).background(codeBg).border(1.dp, C.line, RoundedCornerShape(12.dp)).padding(12.dp)) {
                            Text(code, style = font(13).copy(fontFamily = FontFamily.Monospace), color = C.ink2)
                            Row(Modifier.padding(top = 8.dp).clip(RoundedCornerShape(8.dp)).clickable { copy(context, code) }.padding(4.dp),
                                verticalAlignment = Alignment.CenterVertically) {
                                Icon(Icons.Outlined.ContentCopy, null, Modifier.size(14.dp), tint = C.accent)
                                T(" Copy", 13, bold = true, color = C.accent)
                            }
                        }
                    }
                    line.startsWith("# ") -> Text(inline(line.drop(2), codeBg), style = font(22, true), color = C.ink, modifier = Modifier.padding(bottom = 2.dp))
                    line.startsWith("## ") -> Text(inline(line.drop(3), codeBg), style = font(17, true), color = C.ink, modifier = Modifier.padding(top = 12.dp))
                    line.startsWith("### ") -> Text(inline(line.drop(4), codeBg), style = font(15, true), color = C.ink2, modifier = Modifier.padding(top = 6.dp))
                    line.startsWith("#### ") -> Text(inline(line.drop(5), codeBg), style = font(14, true), color = C.ink2)
                    checkbox.matches(line) -> {
                        val m = checkbox.find(line)!!
                        val done = m.groupValues[1] != " "
                        Row(Modifier.padding(start = (indent * 12).dp).let { if (onToggle != null) it.clip(RoundedCornerShape(8.dp)).clickable { onToggle(m.groupValues[2], !done) } else it }) {
                            Icon(if (done) Icons.Outlined.CheckBox else Icons.Outlined.CheckBoxOutlineBlank, null, Modifier.padding(top = 1.dp).size(20.dp),
                                tint = if (done) C.green else C.muted)
                            Spacer(Modifier.width(8.dp))
                            Text(inline(m.groupValues[2], codeBg), style = font(15), color = if (done) C.muted else C.ink)
                        }
                    }
                    line.startsWith("- ") || line.startsWith("* ") || line.startsWith("• ") -> Row(Modifier.padding(start = (indent * 12).dp)) {
                        Box(Modifier.padding(top = 8.dp, start = 4.dp, end = 10.dp).size(5.dp).clip(CircleShape).background(C.muted))
                        Text(inline(line.drop(2), codeBg), style = font(15), color = C.ink)
                    }
                    numbered.matches(line) -> {
                        val m = numbered.find(line)!!
                        Row(Modifier.padding(start = (indent * 12).dp)) {
                            T("${m.groupValues[1]}.", 15, color = C.muted, modifier = Modifier.width(26.dp))
                            Text(inline(m.groupValues[2], codeBg), style = font(15), color = C.ink)
                        }
                    }
                    line.startsWith("|") -> Text(line, Modifier.horizontalScroll(rememberScrollState()), style = font(13).copy(fontFamily = FontFamily.Monospace), color = C.ink2, softWrap = false)
                    line == "---" || line == "***" -> Divider()
                    line.isEmpty() -> {}
                    else -> Text(inline(line, codeBg), style = font(15), color = C.ink)
                }
                i++
            }
        }
    }
}
