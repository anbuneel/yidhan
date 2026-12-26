package com.yidhan.app.editor

import android.text.Editable
import android.text.SpanWatcher
import android.text.Spannable
import android.text.SpannableStringBuilder
import android.text.TextWatcher

/**
 * Text whose layout is not told that an edit moved a span along, or made it longer or shorter.
 *
 * Every edit shifts the spans after it, and Android's layout measures the paragraph of each
 * shifted text-size or typeface span again, twice, though nothing in it changed. One letter
 * near the top of a long note then costs as much as laying out the note. The layout already
 * hears about the edit itself, which is all it needs. EmojiCompat (androidx.emoji2,
 * SpannableBuilder) wraps the same watcher for the same reason.
 *
 * After a paste over several paragraphs Android can also say that a paragraph's span ended before it
 * started. The layout then lost a line of the note, often the first, until something laid it out anew.
 *
 * It finds the watcher by the name of a private Android class. If that name changes, typing in
 * a long note gets slow again, and such a paste can hide a line again. Nothing else changes.
 */
internal class QuietEditable(source: CharSequence) : SpannableStringBuilder(source) {
    private var replacing = 0
    /** A span the editor moves itself, inside a change or not, is news to the layout. */
    private var setting = 0

    object Factory : Editable.Factory() {
        override fun newEditable(source: CharSequence) = QuietEditable(source)
    }

    override fun replace(start: Int, end: Int, tb: CharSequence, tbstart: Int, tbend: Int): SpannableStringBuilder {
        replacing++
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
        if (kind == null || kind.name != LAYOUT_WATCHER) return super.getSpans(start, end, kind)
        val found = super.getSpans(start, end, Wrapper::class.java)
        val out = java.lang.reflect.Array.newInstance(kind, found.size) as Array<T>
        found.forEachIndexed { i, wrapper -> out[i] = wrapper.target as T }
        return out
    }

    private fun stored(what: Any?) = if (what != null && isLayoutWatcher(what)) wrapperOf(what) ?: what else what

    private fun wrapperOf(what: Any) =
        super.getSpans(0, length, Wrapper::class.java).firstOrNull { it.target === what }

    private inner class Wrapper(val target: Any) : TextWatcher, SpanWatcher {
        override fun beforeTextChanged(s: CharSequence?, start: Int, count: Int, after: Int) =
            (target as TextWatcher).beforeTextChanged(s, start, count, after)

        override fun onTextChanged(s: CharSequence?, start: Int, before: Int, count: Int) =
            (target as TextWatcher).onTextChanged(s, start, before, count)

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

    private companion object {
        const val LAYOUT_WATCHER = "android.text.DynamicLayout\$ChangeWatcher"
        fun isLayoutWatcher(what: Any) = what.javaClass.name == LAYOUT_WATCHER
    }
}
