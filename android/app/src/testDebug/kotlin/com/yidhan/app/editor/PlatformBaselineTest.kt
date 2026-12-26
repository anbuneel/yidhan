package com.yidhan.app.editor

import android.graphics.Typeface
import android.text.SpanWatcher
import android.text.Spannable
import android.text.SpannableStringBuilder
import android.text.Spanned
import android.text.style.BulletSpan
import android.text.style.StyleSpan
import android.widget.EditText
import kotlin.test.Test
import kotlin.test.assertEquals
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config
import org.robolectric.annotation.GraphicsMode

/**
 * What a plain EditText does, with no rules of ours. These are the reasons for each
 * workaround: if one of these tests fails on a newer Android, that workaround may go.
 */
@RunWith(RobolectricTestRunner::class)
@Config(sdk = [28, 35], qualifiers = "w400dp-h1300dp-mdpi")
@GraphicsMode(GraphicsMode.Mode.NATIVE)
class PlatformBaselineTest {
    private fun plain(text: String, boldFrom: Int, boldTo: Int) = showEditor { EditText(it) }.apply {
        setText(text)
        this.text.setSpan(StyleSpan(Typeface.BOLD), boldFrom, boldTo, Spanned.SPAN_EXCLUSIVE_EXCLUSIVE)
    }

    private fun EditText.bold() = text.getSpans(0, text.length, StyleSpan::class.java)
        .filter { text.getSpanFlags(it) and Spanned.SPAN_COMPOSING == 0 }
        .map { text.substring(text.getSpanStart(it), text.getSpanEnd(it)) }

    @Test
    fun `composing over a word that is half bold drops the bold`() {
        val view = plain("hello", 2, 5)
        val keyboard = Keyboard(view)
        keyboard.adopt(0, 5)
        keyboard.compose("s")
        assertEquals("hellos", view.text.toString())
        assertEquals(emptyList(), view.bold())
    }

    @Test
    fun `composing over a word that is all bold keeps it`() {
        val view = plain("hello", 0, 5)
        val keyboard = Keyboard(view)
        keyboard.adopt(0, 5)
        keyboard.compose("s")
        assertEquals(listOf("hellos"), view.bold())
    }

    @Test
    fun `undo brings a deleted bold word back without its bold`() {
        val view = plain("one two", 4, 7)
        view.setSelection(4, 7)
        Keyboard(view).connection.commitText("", 1)
        settleLooper()
        assertEquals("one ", view.text.toString())
        view.onTextContextMenuItem(android.R.id.undo)
        assertEquals("one two", view.text.toString())
        assertEquals(emptyList(), view.bold())
    }

    @Test
    fun `a line separator does not break the line`() {
        assertEquals(1, showEditor { EditText(it) }.apply { setText("one\u2028two"); layoutIn(600) }.lineCount)
        assertEquals(2, showEditor { EditText(it) }.apply { setText("one\ntwo"); layoutIn(600) }.lineCount)
    }

    @Test
    fun `an empty last item has no indent`() {
        val view = showEditor { EditText(it) }
        view.setText("one\n")
        view.text.setSpan(BulletSpan(20), 0, 4, Spanned.SPAN_INCLUSIVE_INCLUSIVE)
        view.text.setSpan(BulletSpan(20), 4, 4, Spanned.SPAN_INCLUSIVE_INCLUSIVE)
        view.layoutIn(600)
        assert(view.layout.getParagraphLeft(0) > 0)
        assertEquals(0, view.layout.getParagraphLeft(1))
    }

    @Test
    fun `one letter tells the layout about every styled span after it`() {
        val text = SpannableStringBuilder("a\n".repeat(100))
        for (i in 0 until 100) text.setSpan(StyleSpan(Typeface.BOLD), i * 2, i * 2 + 1, Spanned.SPAN_EXCLUSIVE_EXCLUSIVE)
        var told = 0
        text.setSpan(object : SpanWatcher {
            override fun onSpanAdded(text: Spannable?, what: Any?, start: Int, end: Int) = Unit
            override fun onSpanRemoved(text: Spannable?, what: Any?, start: Int, end: Int) = Unit
            override fun onSpanChanged(text: Spannable?, what: Any?, from: Int, to: Int, newFrom: Int, newTo: Int) {
                if (what is StyleSpan) told++
            }
        }, 0, text.length, Spanned.SPAN_INCLUSIVE_INCLUSIVE)
        text.insert(1, "b")
        assertEquals(99, told)
    }
}
