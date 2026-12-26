package com.yidhan.core.editor

/**
 * The live text the rules work on. The app's is the text view's `Editable`, with spans; the
 * tests' is a string. The rules set marks and blocks here and nowhere else.
 */
interface EditorBuffer {
    val text: CharSequence

    /** The addresses of the links in it. */
    val links: LinkTable

    /** True while a keyboard is still changing a word it has not committed. */
    val isComposing: Boolean

    /** The mask of each character from [from] until [to]. */
    fun marks(from: Int, to: Int): IntArray

    /** Gives the characters from [from] exactly these masks, and touches no others. */
    fun setMarks(from: Int, marks: IntArray)

    /** The block of the paragraph that starts at [start]. */
    fun block(start: Int): EditorBlock

    /** Makes the paragraph from [start] until [end], its `\n` included, exactly this block. */
    fun setBlock(start: Int, end: Int, block: EditorBlock)

    /** Changes characters only. A selection outside the range stays on the same characters. */
    fun replace(from: Int, to: Int, with: String)

    /** Replaces everything, as opening a note does. [content] has this buffer's [links]. */
    fun show(content: EditorText)
}

/** Where the caret or the selection is. [start] is never after [end]. */
data class TextSelection(val start: Int, val end: Int = start) {
    init {
        require(start in 0..end)
    }

    val isCaret: Boolean get() = start == end
}

fun EditorBuffer.endsParagraph(i: Int): Boolean = text[i] == '\n' && marks(i, i + 1)[0] and MarkBits.BREAK == 0

/** Where paragraphs end from [from] until [to]. The marks are read once: asking for each line end is slow in a long code block. */
private fun EditorBuffer.paragraphEnds(from: Int, to: Int): List<Int> {
    val text = text
    val lines = (from until to).filter { text[it] == '\n' }
    if (lines.isEmpty()) return lines
    val marks = marks(lines.first(), lines.last() + 1)
    return lines.filter { marks[it - lines.first()] and MarkBits.BREAK == 0 }
}

/** How much text is looked at first for a paragraph's edge. Each further look is twice as long. */
private const val NEAR = 200

fun EditorBuffer.paragraphStart(at: Int): Int {
    var to = at
    var length = NEAR
    while (to > 0) {
        val from = maxOf(0, to - length)
        paragraphEnds(from, to).lastOrNull()?.let { return it + 1 }
        to = from
        length *= 2
    }
    return 0
}

/** The end of the text of the paragraph holding [at]: its `\n`, or the end of the note. */
fun EditorBuffer.contentEnd(at: Int): Int {
    var from = at
    var length = NEAR
    while (from < text.length) {
        val to = minOf(text.length, from + length)
        paragraphEnds(from, to).firstOrNull()?.let { return it }
        from = to
        length *= 2
    }
    return text.length
}

/** The end of the paragraph holding [at], past its `\n`. */
fun EditorBuffer.paragraphEnd(at: Int): Int = minOf(contentEnd(at) + 1, text.length)

/** The start of the paragraph after the one holding [at], or null for the last one. */
internal fun EditorBuffer.nextParagraph(at: Int): Int? = contentEnd(at).let { if (it < text.length) it + 1 else null }

/** The start of the paragraph before the one that starts at [start], or null for the first one. */
internal fun EditorBuffer.previousParagraph(start: Int): Int? = if (start == 0) null else paragraphStart(start - 1)

/** The starts of the paragraphs that [from] until [to] touches. [from] must be one. */
internal fun EditorBuffer.paragraphStarts(from: Int, to: Int): List<Int> =
    listOf(from) + paragraphEnds(from, to).map { it + 1 }

/** The text, marks and blocks from [from] until [to], which must be a paragraph's start and a paragraph's [contentEnd]. */
internal fun EditorBuffer.slice(from: Int, to: Int) =
    EditorText(text.substring(from, to), marks(from, to), paragraphStarts(from, to).map(::block), links)
