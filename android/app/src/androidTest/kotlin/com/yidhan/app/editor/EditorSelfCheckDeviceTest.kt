package com.yidhan.app.editor

import android.content.Intent
import android.util.Log
import android.widget.FrameLayout
import androidx.test.platform.app.InstrumentationRegistry
import com.yidhan.app.gallery.GalleryActivity
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.delay
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.withTimeout

/** The editor's self-check on a real text field, which `EditorSelfCheckTest` runs on Robolectric. */
class EditorSelfCheckDeviceTest {
    private val instrumentation = InstrumentationRegistry.getInstrumentation()

    @Test
    fun everyCheckPasses() {
        val gallery = Intent(instrumentation.targetContext, GalleryActivity::class.java).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
        val activity = instrumentation.startActivitySync(gallery)
        val lines = mutableListOf<String>()
        val failed = runBlocking(Dispatchers.Main) {
            withTimeout(300_000) {
                val window = FrameLayout(activity).also(activity::setContentView)
                while (window.height == 0) delay(50)
                // The wait is the gallery's own.
                EditorSelfCheck(window, settle = { delay(700) }, log = { Log.i("EditorSelfCheck", it); lines += it }).run()
            }
        }
        instrumentation.runOnMainSync(activity::finish)
        // The failures first: CI's log shows only the start of this.
        assertEquals(0, failed, lines.sortedBy { " FAIL " !in it }.joinToString("\n"))
    }
}
