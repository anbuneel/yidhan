package com.yidhan.app.editor

import android.text.Editable
import android.text.NoCopySpan
import android.text.SpanWatcher
import android.text.Spannable
import android.text.SpannableStringBuilder
import android.text.Spanned
import android.text.TextWatcher
import android.text.style.WrapTogetherSpan

/**
 * Text whose layout is not told that an edit moved a span along, or made it longer or shorter.
 *
 * Every edit shifts the spans after it, and Android's layout measures the paragraph of each
 * shifted text-size or typeface span again, twice, though nothing in it changed. One letter
 * near the top of a long note then costs as much as laying out the note. The layout already
 * hears about the edit itself, which is all it needs. EmojiCompat (androidx.emoji2,
 * SpannableBuilder) wraps the same watcher for the same reason.
 *
 * It also keeps the layout from losing a line of the note, often the first, which stayed off the screen until
 * something laid the text out anew. After a delete over several paragraphs, and until the editor has put them
 * right, a [BlockSpan] can start in the middle of a paragraph, or end before it starts. The layout lays out
 * whole paragraphs, but goes on to the start of a [WrapTogetherSpan], which each [BlockSpan] is, because it
 * sets the height of lines. So the next change in the same edit was laid out from the middle of a line, which
 * lost what was before that, and the one after took away the line above. A block needs no such care, as each
 * change to one is news to the layout anyway. So it does not hear that a block is a [WrapTogetherSpan].
 *
 * And it keeps Android's search for spans right. Text typed at the caret moves the caret's own spans past
 * the start of the paragraph's, and Android leaves its tree of spans out of order then, until the next span is
 * set. A search can miss a span meanwhile. A paragraph without its block would become a plain one, in the
 * saved note too. So [sortSpans] runs after each change, before anything reads a span.
 *
 * It finds the watcher by the name of a private Android class. If that name changes, typing in
 * a long note gets slow again. Nothing else changes.
 */
internal class QuietEditable(source: CharSequence) : SpannableStringBuilder(source) {
    private var replacing = 0
    /** A span the editor moves itself, inside a change or not, is news to the layout. */
    private var setting = 0

    object Factory : Editable.Factory() {
        override fun newEditable(source: CharSequence) = QuietEditable(source)
    }

    private var isSorted = true

    /** Puts Android's tree of spans in order after a change. Setting any span does that. */
    fun sortSpans() {
        if (isSorted) return
        isSorted = true
        super.setSpan(Order, 0, 0, Spanned.SPAN_INCLUSIVE_EXCLUSIVE)
    }

    override fun replace(start: Int, end: Int, tb: CharSequence, tbstart: Int, tbend: Int): SpannableStringBuilder {
        replacing++
        isSorted = false
        return try { super.replace(start, end, tb, tbstart, tbend) } finally { replacing-- }
    }

    override fun setSpan(what: Any, start: Int, end: Int, flags: Int) {
        setting++
        try {
            super.setSpan(if (isLayoutWatcher(what)) wrapperOf(what) ?: Wrapper(what) else what, start, end, flags)
        } finally {
            setting--
        }
    }

    override fun removeSpan(what: Any?) = super.removeSpan(stored(what))
    override fun getSpanStart(what: Any?) = super.getSpanStart(stored(what))
    override fun getSpanEnd(what: Any?) = super.getSpanEnd(stored(what))
    override fun getSpanFlags(what: Any?) = super.getSpanFlags(stored(what))

    /** The layout looks for its own watcher by class, so it gets the original back. */
    @Suppress("UNCHECKED_CAST")
    override fun <T : Any> getSpans(start: Int, end: Int, kind: Class<T>?): Array<T> {
        val found: List<Any> = when {
            kind == WrapTogetherSpan::class.java -> super.getSpans(start, end, kind).filter { it !is BlockSpan }
            kind?.name == LAYOUT_WATCHER -> super.getSpans(start, end, Wrapper::class.java).map { it.target }
            else -> return super.getSpans(start, end, kind)
        }
        val out = java.lang.reflect.Array.newInstance(kind, found.size) as Array<T>
        found.forEachIndexed { i, span -> out[i] = span as T }
        return out
    }

    private fun stored(what: Any?) = if (what != null && isLayoutWatcher(what)) wrapperOf(what) ?: what else what

    private fun wrapperOf(what: Any) =
        super.getSpans(0, length, Wrapper::class.java).firstOrNull { it.target === what }

    private inner class Wrapper(val target: Any) : TextWatcher, SpanWatcher {
        override fun beforeTextChanged(s: CharSequence?, start: Int, count: Int, after: Int) =
            (target as TextWatcher).beforeTextChanged(s, start, count, after)

        override fun onTextChanged(s: CharSequence?, start: Int, before: Int, count: Int) {
            sortSpans()
            (target as TextWatcher).onTextChanged(s, start, before, count)
        }

        override fun afterTextChanged(s: Editable?) = (target as TextWatcher).afterTextChanged(s)

        override fun onSpanAdded(text: Spannable?, what: Any?, start: Int, end: Int) =
            (target as SpanWatcher).onSpanAdded(text, what, start, end)

        override fun onSpanRemoved(text: Spannable?, what: Any?, start: Int, end: Int) =
            (target as SpanWatcher).onSpanRemoved(text, what, start, end)

        override fun onSpanChanged(text: Spannable?, what: Any?, from: Int, to: Int, newFrom: Int, newTo: Int) {
            if (replacing > 0 && setting == 0 && (what is MarkSpan || what is BlockSpan || what is TabSpan)) return
            (target as SpanWatcher).onSpanChanged(text, what, from, to, newFrom, newTo)
        }
    }

    /** Set at the start of the text, for [sortSpans] alone. */
    private object Order : NoCopySpan

    private companion object {
        const val LAYOUT_WATCHER = "android.text.DynamicLayout\$ChangeWatcher"
        fun isLayoutWatcher(what: Any) = what.javaClass.name == LAYOUT_WATCHER
    }
}
