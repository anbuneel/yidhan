package com.yidhan.app.renderer

import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.text.BasicText
import androidx.compose.runtime.Composable
import androidx.compose.runtime.compositionLocalOf
import androidx.compose.runtime.remember
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.semantics.clearAndSetSemantics
import androidx.compose.ui.text.AnnotatedString
import androidx.compose.ui.text.LinkAnnotation
import androidx.compose.ui.text.SpanStyle
import androidx.compose.ui.text.TextLinkStyles
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.buildAnnotatedString
import androidx.compose.ui.text.font.FontStyle
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextDecoration
import androidx.compose.ui.text.withLink
import androidx.compose.ui.text.withStyle
import androidx.compose.ui.unit.TextUnit
import androidx.compose.ui.unit.em
import com.yidhan.app.theme.Theme
import com.yidhan.app.theme.ThemeColors
import com.yidhan.core.notehtml.InlineRun
import com.yidhan.core.notehtml.InlineStyle
import com.yidhan.core.notehtml.NoteInline
import com.yidhan.core.notehtml.NoteTextAlign
import com.yidhan.core.notehtml.style

/**
 * True inside a checked task item: the web strikes through everything in it, nested lists
 * included, since a descendant cannot undo a text decoration.
 */
internal val LocalNoteTextStruck = compositionLocalOf { false }

/** A paragraph-like block's text, with its marks and links. */
@Composable
internal fun InlineText(content: List<NoteInline>, style: TextStyle, align: NoteTextAlign?, modifier: Modifier) {
    val colors = Theme.colors
    val struck = LocalNoteTextStruck.current
    val text = remember(content, style, colors, struck) { annotated(InlineRun.runs(content), style, colors, struck) }
    if (text.isEmpty()) {
        // An empty paragraph is a blank line, as on the web, and nothing to read aloud.
        BasicText(" ", modifier.fillMaxWidth().clearAndSetSemantics {}, style)
    } else {
        BasicText(text, modifier.fillMaxWidth(), style.copy(textAlign = align.toCompose()))
    }
}

/**
 * The runs as styled text. Marks follow src/index.css: bold is semibold, underline and links
 * are underlined, strike is struck through at 70% opacity, highlight paints the accent glow
 * and inline code is Courier Prime on the secondary background. Only [InlineStyle.link],
 * which `LinkPolicy` has passed, becomes a link.
 */
private fun annotated(runs: List<InlineRun>, block: TextStyle, colors: ThemeColors, struck: Boolean): AnnotatedString =
    buildAnnotatedString {
        val pressed = SpanStyle(background = colors.accentGlow)
        val linkStyles = TextLinkStyles(focusedStyle = pressed, pressedStyle = pressed)
        var index = 0
        while (index < runs.size) {
            // Neighbouring runs with one target are one link, however their marks differ, so
            // TalkBack reads it once.
            val link = runs[index].style.link
            val end = (index..<runs.size).firstOrNull { runs[it].style.link != link } ?: runs.size
            val appendRuns = { runs.subList(index, end).forEach { withStyle(it.style.toSpan(block, colors, struck)) { append(it.text) } } }
            if (link == null) appendRuns() else withLink(LinkAnnotation.Url(link, linkStyles)) { appendRuns() }
            index = end
        }
    }

private fun InlineStyle.toSpan(block: TextStyle, colors: ThemeColors, struck: Boolean): SpanStyle {
    val color = if (link != null) colors.accentText else block.color
    val lines = listOfNotNull(
        TextDecoration.Underline.takeIf { isUnderlined || link != null },
        TextDecoration.LineThrough.takeIf { isStruck || struck },
    )
    return SpanStyle(
        color = if (isStruck) color.copy(alpha = color.alpha * 0.7f) else color,
        fontWeight = if (isBold) FontWeight.SemiBold else null,
        fontStyle = if (isItalic) FontStyle.Italic else null,
        textDecoration = if (lines.isEmpty()) null else TextDecoration.combine(lines),
        fontFamily = if (isCode) ReadingFonts.mono else null,
        fontSize = if (isCode) 0.9.em else TextUnit.Unspecified,
        background = when (background) {
            InlineStyle.Background.HIGHLIGHT -> colors.accentGlow
            InlineStyle.Background.CODE -> colors.bgSecondary
            null -> Color.Unspecified
        },
    )
}

/** The web's text starts on the left whatever the phone's language. */
private fun NoteTextAlign?.toCompose(): TextAlign = when (this) {
    null, NoteTextAlign.LEFT -> TextAlign.Left
    NoteTextAlign.RIGHT -> TextAlign.Right
    NoteTextAlign.CENTER -> TextAlign.Center
    NoteTextAlign.JUSTIFY -> TextAlign.Justify
}
