package com.yidhan.app.renderer

import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.absolutePadding
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.BasicText
import androidx.compose.runtime.Composable
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.ReadOnlyComposable
import androidx.compose.runtime.compositionLocalOf
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.drawBehind
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.semantics.clearAndSetSemantics
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.font.FontStyle
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.LineHeightStyle
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextDirection
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.em
import androidx.compose.ui.unit.sp
import com.yidhan.app.theme.Theme
import com.yidhan.core.notehtml.Blockquote
import com.yidhan.core.notehtml.BulletList
import com.yidhan.core.notehtml.CodeBlock
import com.yidhan.core.notehtml.Container
import com.yidhan.core.notehtml.Heading
import com.yidhan.core.notehtml.HorizontalRule
import com.yidhan.core.notehtml.InlineRun
import com.yidhan.core.notehtml.LooseInline
import com.yidhan.core.notehtml.NoteBlock
import com.yidhan.core.notehtml.NoteDocument
import com.yidhan.core.notehtml.NoteInline
import com.yidhan.core.notehtml.NoteTextAlign
import com.yidhan.core.notehtml.OrderedList
import com.yidhan.core.notehtml.Paragraph
import com.yidhan.core.notehtml.TaskList

/**
 * A note body, read-only, drawn natively from the parsed stored HTML.
 *
 * The top level is lazy, so a note of thousands of blocks builds only the blocks on screen.
 * This view scrolls; do not put it inside another vertical scroll. The caller paints the
 * page colour. [header] scrolls away with the text: the reader's title goes there.
 *
 * Margins and line heights follow src/index.css. Unlike the iPhone, each line keeps its full
 * line height, so margins between blocks add up as they do on the web.
 */
@Composable
fun NoteDocumentView(
    document: NoteDocument,
    modifier: Modifier = Modifier,
    contentPadding: PaddingValues = PaddingValues(horizontal = 20.dp, vertical = 24.dp),
    header: (@Composable () -> Unit)? = null,
) {
    val blocks = document.blocks
    LazyColumn(modifier.fillMaxWidth(), contentPadding = contentPadding) {
        if (header != null) item { Box(Modifier.padding(bottom = 20.dp)) { header() } }
        items(blocks.size) { index ->
            // Top-level blocks are at least 1em apart (`.ProseMirror > * + *`).
            NoteBlockView(blocks[index], Modifier.padding(top = gapAbove(blocks, index, atLeast = 1f)))
        }
    }
}

/**
 * The blocks inside a blockquote, a list item or a container. Only the blocks' own margins
 * apply here, so quoted paragraphs sit together, as on the web.
 */
@Composable
internal fun NestedBlocks(blocks: List<NoteBlock>, modifier: Modifier = Modifier) {
    val depth = LocalDepth.current + 1
    val shown = if (depth < MAX_DEPTH) blocks else blocks.flatMap(::withoutNesting)
    CompositionLocalProvider(LocalDepth provides depth) {
        Column(modifier.fillMaxWidth()) {
            shown.forEachIndexed { index, block ->
                NoteBlockView(block, Modifier.padding(top = gapAbove(shown, index, atLeast = 0f)))
            }
        }
    }
}

/**
 * How deep blocks nest on screen. Past it their text shows at the last level: the page has no
 * width left there, and hundreds of nested layouts overflow the stack.
 */
private const val MAX_DEPTH = 12

private val LocalDepth = compositionLocalOf { 0 }

private fun withoutNesting(block: NoteBlock): List<NoteBlock> = when (block) {
    is Blockquote -> block.blocks.flatMap(::withoutNesting)
    is Container -> block.blocks.flatMap(::withoutNesting)
    is BulletList -> block.items.flatMap { it.blocks }.flatMap(::withoutNesting)
    is OrderedList -> block.items.flatMap { it.blocks }.flatMap(::withoutNesting)
    is TaskList -> block.items.flatMap { it.blocks }.flatMap(::withoutNesting)
    is Paragraph, is LooseInline, is Heading, is CodeBlock, is HorizontalRule -> listOf(block)
}

/** The margins of two neighbours collapse into the larger one, as in CSS. */
@Composable
@ReadOnlyComposable
private fun gapAbove(blocks: List<NoteBlock>, index: Int, atLeast: Float): Dp {
    if (index == 0) return 0.dp
    val em = maxOf(atLeast, BlockMargins.bottom(blocks[index - 1]), BlockMargins.top(blocks[index]))
    return with(LocalDensity.current) { ReadingFonts.bodySize.toDp() } * em
}

/** Block margins from src/index.css, in em of note text (1em is 19.2px there). */
internal object BlockMargins {
    fun top(block: NoteBlock): Float = when (block) {
        is Heading -> when (block.level) {
            1 -> 32 / 19.2f
            2 -> 28 / 19.2f
            3 -> 24 / 19.2f
            else -> 0f // 4 to 6 read as paragraphs, as the web editor loads them
        }
        else -> vertical(block)
    }

    fun bottom(block: NoteBlock): Float = when (block) {
        is Heading -> if (block.level <= 3) 8 / 19.2f else 0f
        else -> vertical(block)
    }

    private fun vertical(block: NoteBlock): Float = when (block) {
        is Blockquote -> 28 / 19.2f
        is CodeBlock -> 20 / 19.2f
        is HorizontalRule -> 40 / 19.2f
        is BulletList, is OrderedList, is TaskList -> 12 / 19.2f
        is Heading, is Paragraph, is LooseInline, is Container -> 0f
    }
}

@Composable
private fun NoteBlockView(block: NoteBlock, modifier: Modifier) {
    when (block) {
        is Paragraph -> InlineText(block.content, noteTextStyle, block.textAlign, modifier)
        is LooseInline -> InlineText(block.content, noteTextStyle, null, modifier)
        is Heading ->
            if (block.level <= 3) {
                InlineText(block.content, NoteStyles.heading(block.level), block.textAlign, modifier.semantics { heading() })
            } else {
                // The web editor has levels 1 to 3 and loads h4 to h6 as paragraphs.
                InlineText(block.content, noteTextStyle, null, modifier)
            }
        is Blockquote -> BlockquoteView(block, modifier)
        is CodeBlock -> CodeBlockView(block, modifier)
        is HorizontalRule -> HorizontalRuleView(modifier)
        is Container -> NestedBlocks(block.blocks, modifier)
        // K3-4 adds bullets, numbers and task boxes. Until then the words show without them.
        is BulletList -> NestedBlocks(block.items.flatMap { it.blocks }, modifier)
        is OrderedList -> NestedBlocks(block.items.flatMap { it.blocks }, modifier)
        is TaskList -> NestedBlocks(block.items.flatMap { it.blocks }, modifier)
    }
}

private val LocalNoteTextStyle = compositionLocalOf<TextStyle?> { null }

/** The style plain blocks take here: the note's, or the quote's inside a blockquote, as through CSS on the web. */
private val noteTextStyle: TextStyle
    @Composable @ReadOnlyComposable
    get() = LocalNoteTextStyle.current ?: NoteStyles.body

/**
 * The styles of note text. Line heights are the iPhone's, as a share of the size: its line
 * (19/17 for the serif) plus the space it adds between lines.
 */
internal object NoteStyles {
    // Every line gets its full height, first and last included, as in CSS.
    private val base = TextStyle(
        fontFamily = ReadingFonts.serif,
        lineHeightStyle = LineHeightStyle(LineHeightStyle.Alignment.Center, LineHeightStyle.Trim.None),
    )

    // A heading's line is shorter than the face's own (1.42 em). Compose pads the first and
    // last line back out to that unless they are trimmed in Tight mode.
    private val shortLines =
        LineHeightStyle(LineHeightStyle.Alignment.Center, LineHeightStyle.Trim.Both, LineHeightStyle.Mode.Tight)

    val body: TextStyle
        @Composable @ReadOnlyComposable
        get() = base.copy(color = Theme.colors.textNote, fontSize = ReadingFonts.bodySize, lineHeight = 1.65.em)

    val blockquote: TextStyle
        @Composable @ReadOnlyComposable
        get() = base.copy(
            color = Theme.colors.textSecondary,
            fontSize = 19.sp,
            fontStyle = FontStyle.Italic,
            lineHeight = 1.54.em,
        )

    val codeBlock: TextStyle
        @Composable @ReadOnlyComposable
        get() = base.copy(
            color = Theme.colors.textNote,
            fontFamily = ReadingFonts.mono,
            fontSize = 15.sp,
            lineHeight = 1.66.em,
            textDirection = TextDirection.Ltr,
        )

    @Composable
    @ReadOnlyComposable
    fun heading(level: Int): TextStyle {
        val (size, line) = when (level) {
            1 -> 32.sp to 1.21.em
            2 -> 25.sp to 1.24.em
            else -> 19.sp to 1.33.em
        }
        return base.copy(
            color = Theme.colors.textPrimary,
            fontSize = size,
            fontWeight = FontWeight.SemiBold,
            lineHeight = line,
            lineHeightStyle = shortLines,
        )
    }
}

/** A paragraph-like block's text. Marks and links are K3-4's; until then their words show plain. */
@Composable
private fun InlineText(content: List<NoteInline>, style: TextStyle, align: NoteTextAlign?, modifier: Modifier) {
    val text = InlineRun.plainText(content)
    if (text.isEmpty()) {
        // An empty paragraph is a blank line, as on the web, and nothing to read aloud.
        BasicText(" ", modifier.fillMaxWidth().clearAndSetSemantics {}, style)
    } else {
        BasicText(text, modifier.fillMaxWidth(), style.copy(textAlign = align.toCompose()))
    }
}

/** The web's text starts on the left whatever the phone's language. */
private fun NoteTextAlign?.toCompose(): TextAlign = when (this) {
    null, NoteTextAlign.LEFT -> TextAlign.Left
    NoteTextAlign.RIGHT -> TextAlign.Right
    NoteTextAlign.CENTER -> TextAlign.Center
    NoteTextAlign.JUSTIFY -> TextAlign.Justify
}

/** `<blockquote>`: a 2dp accent rule at 40% on the left, italic text in the secondary colour. */
@Composable
private fun BlockquoteView(quote: Blockquote, modifier: Modifier) {
    val rule = Theme.colors.accent.copy(alpha = 0.4f)
    CompositionLocalProvider(LocalNoteTextStyle provides NoteStyles.blockquote) {
        NestedBlocks(
            quote.blocks,
            modifier
                .drawBehind { drawRect(rule, size = Size(2.dp.toPx(), size.height)) }
                .absolutePadding(left = 24.dp),
        )
    }
}

/** `<pre><code>`: the text exactly as stored, never wrapped; long lines scroll sideways, as on the web. */
@Composable
private fun CodeBlockView(code: CodeBlock, modifier: Modifier) {
    val shape = RoundedCornerShape(8.dp)
    Box(
        modifier
            .fillMaxWidth()
            .background(Theme.colors.bgSecondary, shape)
            .border(1.dp, Theme.colors.glassBorder, shape)
            .horizontalScroll(rememberScrollState())
            .padding(horizontal = 20.dp, vertical = 16.dp),
    ) {
        BasicText(expandTabs(code.text).ifEmpty { " " }, style = NoteStyles.codeBlock, softWrap = false)
    }
}

/** Tabs as spaces to the next stop, 8 columns apart as on the web. Android's own tab is 20 pixels, about one letter. */
internal fun expandTabs(code: String): String {
    if ('\t' !in code) return code
    return code.lineSequence().joinToString("\n") { line ->
        buildString {
            for (char in line) if (char == '\t') repeat(8 - length % 8) { append(' ') } else append(char)
        }
    }
}

/** `<hr>`: a short centred hairline, no ornament (DESIGN.md, Texture). */
@Composable
private fun HorizontalRuleView(modifier: Modifier) {
    Box(modifier.fillMaxWidth(), contentAlignment = Alignment.Center) {
        Box(Modifier.width(96.dp).height(1.dp).background(Theme.colors.glassBorder))
    }
}
