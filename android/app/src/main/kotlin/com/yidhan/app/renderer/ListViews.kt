package com.yidhan.app.renderer

import androidx.compose.foundation.Canvas
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.requiredSize
import androidx.compose.foundation.text.BasicText
import androidx.compose.runtime.Composable
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.ReadOnlyComposable
import androidx.compose.runtime.compositionLocalOf
import androidx.compose.runtime.remember
import androidx.compose.ui.Modifier
import androidx.compose.ui.geometry.CornerRadius
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.Path
import androidx.compose.ui.graphics.StrokeCap
import androidx.compose.ui.graphics.StrokeJoin
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.layout.AlignmentLine
import androidx.compose.ui.layout.FirstBaseline
import androidx.compose.ui.layout.Layout
import androidx.compose.ui.layout.layout
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.semantics.clearAndSetSemantics
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.stateDescription
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.rememberTextMeasurer
import androidx.compose.ui.unit.Constraints
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.coerceAtLeast
import androidx.compose.ui.unit.coerceAtMost
import androidx.compose.ui.unit.dp
import com.yidhan.app.R
import com.yidhan.app.theme.Theme
import com.yidhan.core.notehtml.CodeBlock
import com.yidhan.core.notehtml.HorizontalRule
import com.yidhan.core.notehtml.ListItem
import com.yidhan.core.notehtml.NoteBlock
import com.yidhan.core.notehtml.TaskList

// Lists, read-only, styled after src/index.css ("Lists" and "Task Lists").

/**
 * True inside a task list, where a nested task list takes smaller margins and an indent. It
 * holds through other lists and quotes, as the web's descendant rule does.
 */
internal val LocalInsideTaskList = compositionLocalOf { false }

/** List spacing, in em of note text (1em is 19.2px on the web). */
private object ListMetrics {
    /** `padding-left: 1.25rem` on `ul` and `ol`; also the indent of a nested task list. */
    const val INDENT = 20 / 19.2f

    /** Between a marker and its text. */
    const val MARKER_GAP = 5 / 19.2f
    const val CHECKBOX_GAP = 8 / 19.2f

    /** `li { margin: 0.25rem 0 }`, and 0.35rem in a task list. */
    const val ITEM_GAP = 4 / 19.2f
    const val TASK_ITEM_GAP = 5.6f / 19.2f

    /** `1.1rem`. */
    const val CHECKBOX = 17.6f / 19.2f

    /** How far the box's centre sits above the baseline: the middle of the letters. */
    const val CHECKBOX_CENTRE = 0.3f

    /** The iPhone's disc (`AppFonts.bulletDiameter`, `bulletCentre`): Piazzolla's own is too small to show its colour. */
    const val BULLET = 0.248f * 19 / 17
    const val BULLET_CENTRE = 0.218f * 19 / 17

    // Indents grow with the system font size up to the iPhone's caps, so deep lists keep some width.
    val maxIndent = 28.dp
    val maxMarkerGap = 8.dp
    val maxCheckboxGap = 10.dp

    /** An item's text stays this wide, or as wide as there is room for, however deep the list. */
    val minContent = 96.dp
}

/** One line of the text around a marker: how tall it is and where its letters stand. */
private class MarkerLine(val height: Int, val baseline: Int, val width: Int)

@Composable
private fun markerLine(text: String, style: TextStyle): MarkerLine {
    val measurer = rememberTextMeasurer(cacheSize = 1)
    val density = LocalDensity.current
    return remember(measurer, density, text, style) {
        val line = measurer.measure(text, style, softWrap = false)
        MarkerLine(line.size.height, line.firstBaseline.toInt(), line.size.width)
    }
}

/**
 * `<ul>` and `<ol>`. Every level is a disc or a decimal, as the web's CSS sets them, in the
 * accent colour. Numbers count from 1: the web sanitizer drops `start`.
 */
@Composable
internal fun MarkedListView(items: List<ListItem>, numbered: Boolean, modifier: Modifier) {
    val em = noteEm
    // Digits of one width, so "10." and "11." line up.
    val style = noteTextStyle.copy(color = Theme.colors.accent, fontFeatureSettings = "tnum")
    // The column fits the widest number, so "1000." never runs into its text.
    val line = markerLine(if (numbered) "${items.size}." else "1.", style)
    val gap = (em * ListMetrics.MARKER_GAP).coerceAtMost(ListMetrics.maxMarkerGap)
    val indent = (em * ListMetrics.INDENT).coerceAtMost(ListMetrics.maxIndent)
    val column = if (numbered) with(LocalDensity.current) { line.width.toDp() + gap }.coerceAtLeast(indent) else indent
    Column(modifier.fillMaxWidth()) {
        items.forEachIndexed { index, item ->
            MarkedItem(
                blocks = item.blocks,
                line = line,
                column = column,
                gap = gap,
                marker = { if (numbered) BasicText("${index + 1}.", style = style, softWrap = false) else Bullet(style) },
                modifier = Modifier.padding(top = itemGap(items.getOrNull(index - 1)?.blocks, item.blocks, ListMetrics.ITEM_GAP)),
            )
        }
    }
}

/**
 * `<ul data-type="taskList">`. The box shows the stored state and nothing changes it. A checked
 * item's content is struck through at 60% opacity, as on the web.
 */
@Composable
internal fun TaskListView(list: TaskList, modifier: Modifier) {
    val em = noteEm
    val style = noteTextStyle
    val line = markerLine("1.", style)
    val gap = (em * ListMetrics.CHECKBOX_GAP).coerceAtMost(ListMetrics.maxCheckboxGap)
    val box = with(LocalDensity.current) { style.fontSize.toDp() } * ListMetrics.CHECKBOX
    val nested = if (LocalInsideTaskList.current) (em * ListMetrics.INDENT).coerceAtMost(ListMetrics.maxIndent) else 0.dp
    val struck = LocalNoteTextStruck.current
    CompositionLocalProvider(LocalInsideTaskList provides true) {
        Column(modifier.fillMaxWidth()) {
            list.items.forEachIndexed { index, item ->
                CompositionLocalProvider(LocalNoteTextStruck provides (struck || item.isChecked)) {
                    MarkedItem(
                        blocks = item.blocks,
                        line = line,
                        column = nested + box + gap,
                        gap = gap,
                        marker = { TaskCheckbox(item.isChecked, box, style) },
                        modifier = Modifier.padding(top = itemGap(list.items.getOrNull(index - 1)?.blocks, item.blocks, ListMetrics.TASK_ITEM_GAP)),
                        contentAlpha = if (item.isChecked) 0.6f else 1f,
                    )
                }
            }
        }
    }
}

/** The space above an item: its own margin, or a larger one of the blocks that meet there. */
@Composable
@ReadOnlyComposable
private fun itemGap(previous: List<NoteBlock>?, next: List<NoteBlock>, own: Float): Dp {
    if (previous == null) return 0.dp
    val inTaskList = LocalInsideTaskList.current
    return noteEm * maxOf(
        own,
        previous.lastOrNull()?.let { BlockMargins.bottom(it, inTaskList) } ?: 0f,
        next.firstOrNull()?.let { BlockMargins.top(it, inTaskList) } ?: 0f,
    )
}

/**
 * A marker in a column of its own, and the item's blocks beside it. The marker stands on the
 * first line's baseline and adds no height. Beside a code block, a rule or nothing it takes one
 * line of the text around it, at the top.
 */
@Composable
private fun MarkedItem(
    blocks: List<NoteBlock>,
    line: MarkerLine,
    column: Dp,
    gap: Dp,
    marker: @Composable () -> Unit,
    modifier: Modifier,
    contentAlpha: Float = 1f,
) {
    val opensWithText = blocks.isNotEmpty() && blocks.first() !is CodeBlock && blocks.first() !is HorizontalRule
    Layout(
        contents = listOf(
            marker,
            { NestedBlocks(blocks, if (contentAlpha < 1f) Modifier.graphicsLayer(alpha = contentAlpha) else Modifier) },
        ),
        modifier = modifier.fillMaxWidth(),
    ) { (markers, contents), constraints ->
        val width = constraints.maxWidth
        val contentWidth = (width - column.roundToPx()).coerceAtLeast(minOf(width, ListMetrics.minContent.roundToPx()))
        val content = contents.single().measure(Constraints.fixedWidth(contentWidth))
        val mark = markers.single().measure(Constraints())
        val first = content[FirstBaseline]
        val onText = opensWithText && first != AlignmentLine.Unspecified
        val baseline = if (onText) first else line.baseline
        layout(width, if (onText) content.height else maxOf(content.height, line.height), mapOf(FirstBaseline to baseline)) {
            // Absolute: the web's lists are on the left whatever the phone's language.
            val x = width - contentWidth
            mark.place(x - gap.roundToPx() - mark.width, baseline - mark[FirstBaseline])
            content.place(x, 0)
        }
    }
}

/** Gives a drawn marker a baseline this far below its centre. */
private fun Modifier.standing(below: Dp): Modifier = layout { measurable, constraints ->
    val mark = measurable.measure(constraints)
    layout(mark.width, mark.height, mapOf(FirstBaseline to mark.height / 2 + below.roundToPx())) { mark.place(0, 0) }
}

/** A disc. TalkBack reads the item's words alone, as VoiceOver does. */
@Composable
private fun Bullet(style: TextStyle) {
    val size = with(LocalDensity.current) { style.fontSize.toDp() }
    Canvas(Modifier.standing(size * ListMetrics.BULLET_CENTRE).requiredSize(size * ListMetrics.BULLET).clearAndSetSemantics {}) {
        drawCircle(style.color)
    }
}

/**
 * The task box: an outline in the tertiary text colour, or an accent square with a check. It
 * is read as "Task, checked" and has no action, because the reader changes nothing.
 */
@Composable
private fun TaskCheckbox(checked: Boolean, size: Dp, style: TextStyle) {
    val name = stringResource(R.string.task)
    val state = stringResource(if (checked) R.string.task_checked else R.string.task_not_checked)
    val centre = with(LocalDensity.current) { style.fontSize.toDp() } * ListMetrics.CHECKBOX_CENTRE
    CheckboxDrawing(
        checked,
        Modifier.standing(centre).requiredSize(size).clearAndSetSemantics {
            contentDescription = name
            stateDescription = state
        },
    )
}

/** The box alone, which says nothing to TalkBack. */
@Composable
internal fun CheckboxDrawing(checked: Boolean, modifier: Modifier) {
    val colors = Theme.colors
    Canvas(modifier) {
        // The web's box, drawn in shares of its 17.6px.
        val px = this.size.width / 17.6f
        val radius = CornerRadius(4 * px)
        if (checked) {
            drawRoundRect(colors.accent, cornerRadius = radius)
            val check = Path().apply {
                moveTo(4.4f * px, 9.2f * px)
                lineTo(7.6f * px, 12.4f * px)
                lineTo(13.4f * px, 5.4f * px)
            }
            drawPath(check, colors.onAccent, style = Stroke(2.5f * px, cap = StrokeCap.Round, join = StrokeJoin.Round))
        } else {
            drawRoundRect(
                colors.textTertiary,
                topLeft = Offset(px, px),
                size = Size(this.size.width - 2 * px, this.size.height - 2 * px),
                cornerRadius = CornerRadius(3 * px),
                style = Stroke(2 * px),
            )
        }
    }
}
