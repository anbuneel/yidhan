package com.yidhan.app.editor

import android.os.SystemClock
import android.util.Log
import com.yidhan.core.editor.PasteMarks
import com.yidhan.core.editor.PasteSlice
import kotlin.test.Test
import kotlin.test.assertFalse

/** A long paste on Android's own regular expressions, which copy the text for each new matcher. */
class PasteDeviceTest {
    @Test
    fun veryLongPastesAreRead() {
        for ((name, text) in listOf(
            "words in italic" to "word *it* ".repeat(20_000),
            "a list" to (1..20_000).joinToString("\n") { "- item $it" },
        )) {
            val start = SystemClock.elapsedRealtime()
            assertFalse(PasteSlice.of(html = null, text, PasteMarks()).isEmpty)
            Log.i("PASTE-TIMING", "$name: ${SystemClock.elapsedRealtime() - start} ms")
        }
    }
}
