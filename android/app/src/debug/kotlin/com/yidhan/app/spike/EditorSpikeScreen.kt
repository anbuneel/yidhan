package com.yidhan.app.spike

import android.content.ClipData
import android.content.ClipboardManager
import android.content.Context
import android.graphics.Typeface
import android.os.Build
import android.provider.Settings
import android.util.TypedValue
import android.view.Gravity
import android.view.ViewGroup
import android.widget.ScrollView
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.text.BasicText
import androidx.compose.foundation.verticalScroll
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateMapOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.toArgb
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.compose.ui.viewinterop.AndroidView
import com.yidhan.app.theme.Theme

/** The K4-1 checklist: a case, the editor, and the HTML the editor holds. */
@Composable
internal fun EditorSpikeScreen() {
    val context = LocalContext.current
    val ink = Theme.colors.textNote.toArgb()
    val editor = remember {
        SpikeEditText(context).apply {
            setTextColor(ink)
            setTextSize(TypedValue.COMPLEX_UNIT_SP, 18f)
            typeface = Typeface.SERIF
            gravity = Gravity.TOP or Gravity.START
            val edge = (16 * resources.displayMetrics.density).toInt()
            setPadding(edge, edge, edge, edge)
        }
    }
    var index by remember { mutableIntStateOf(0) }
    var html by remember { mutableStateOf("") }
    val results = remember { mutableStateMapOf<Int, String>() }
    val logs = remember { mutableStateMapOf<Int, String>() }

    fun show(next: Int) {
        logs[index] = editor.report()
        index = next.coerceIn(spikeCases.indices)
        editor.load(SpikeDocument.of(*spikeCases[index].start))
        editor.keyboardLog.clear()
    }

    val case = spikeCases[index]
    Column(Modifier.fillMaxWidth()) {
        Row(Modifier.horizontalScroll(rememberScrollState())) {
            Button("< Back") { show(index - 1) }
            Button("Next >") { show(index + 1) }
            Button("Pass") { results[index] = "pass"; show(index + 1) }
            Button("Fail") { results[index] = "FAIL"; show(index + 1) }
            Button("Reset") { show(index) }
            Button("Copy") {
                logs[index] = editor.report()
                context.copyReport(results, logs)
            }
        }
        Label("${case.name}   ${results[index] ?: ""}", Theme.colors.accentText)
        Label(case.steps, Theme.colors.textPrimary)
        Label("Expect: ${case.expect}", Theme.colors.textSecondary)

        // The EditText is as tall as its text and the ScrollView moves it. An EditText that
        // scrolls itself has no fling.
        AndroidView(
            factory = {
                (editor.parent as? ViewGroup)?.removeView(editor)
                editor.onChanged = { html = if (editor.isComposing) "(composing)" else editor.document.html().take(600) }
                editor.load(SpikeDocument.of(*spikeCases[index].start))
                ScrollView(it).apply {
                    isFillViewport = true
                    addView(editor)
                }
            },
            modifier = Modifier.fillMaxWidth().weight(1f).background(Theme.colors.cardBg),
        )

        Row(Modifier.horizontalScroll(rememberScrollState())) {
            Button("B") { editor.toggle(Mark.BOLD) }
            Button("I") { editor.toggle(Mark.ITALIC) }
            Button("H") { editor.toggle(Block.HEADING) }
            Button("•") { editor.toggle(Block.BULLET) }
            Button("1.") { editor.toggle(Block.ORDERED) }
            Button("Break") { editor.insertBreak() }
            Button("Undo") { editor.undo() }
            Button("Redo") { editor.redo() }
        }
        Column(Modifier.heightIn(max = 64.dp).verticalScroll(rememberScrollState())) {
            Label(html, Theme.colors.textTertiary)
        }
    }
}

private fun SpikeEditText.report() =
    "HTML: ${document.html().take(600)}\nKeyboard:\n${keyboardLog.joinToString("\n")}"

/** What the owner pastes back: the phone, the keyboard, each result, and what a failure sent. */
private fun Context.copyReport(results: Map<Int, String>, logs: Map<Int, String>) {
    val keyboard = Settings.Secure.getString(contentResolver, Settings.Secure.DEFAULT_INPUT_METHOD)
    val report = buildString {
        appendLine("K4-1 on ${Build.MANUFACTURER} ${Build.MODEL}, Android ${Build.VERSION.RELEASE}, $keyboard")
        spikeCases.forEachIndexed { i, case -> appendLine("${results[i] ?: "not run"}: ${case.name}") }
        spikeCases.forEachIndexed { i, case ->
            if (results[i] == "FAIL") appendLine("\n== ${case.name}\n${logs[i]}")
        }
    }
    getSystemService(ClipboardManager::class.java).setPrimaryClip(ClipData.newPlainText("K4-1", report))
}

@Composable
private fun Label(text: String, color: Color) =
    BasicText(text, Modifier.padding(horizontal = 12.dp, vertical = 2.dp), style = TextStyle(color = color, fontSize = 14.sp))

@Composable
private fun Button(text: String, onClick: () -> Unit) = BasicText(
    text,
    Modifier.clickable(onClick = onClick).padding(horizontal = 11.dp, vertical = 12.dp),
    style = TextStyle(color = Theme.colors.accentText, fontSize = 16.sp),
)
