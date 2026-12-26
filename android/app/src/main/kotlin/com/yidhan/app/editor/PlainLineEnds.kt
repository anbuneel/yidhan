package com.yidhan.app.editor

import android.text.InputFilter
import android.text.Spanned
import com.yidhan.core.editor.withPlainLineEnds

/** A keyboard's clipboard button and a drop send Windows line ends as typing. They become `\n`, whichever way they come. */
internal object PlainLineEnds : InputFilter {
    override fun filter(source: CharSequence, start: Int, end: Int, dest: Spanned, dstart: Int, dend: Int): CharSequence? =
        if ((start until end).any { source[it] == '\r' }) source.substring(start, end).withPlainLineEnds() else null
}
