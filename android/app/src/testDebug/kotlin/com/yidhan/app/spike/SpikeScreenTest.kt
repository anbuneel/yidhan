package com.yidhan.app.spike

import android.view.View
import android.view.ViewGroup
import androidx.activity.ComponentActivity
import androidx.activity.compose.setContent
import com.yidhan.app.gallery.GalleryActivity
import com.yidhan.app.theme.YidhanTheme
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertNotNull
import org.junit.runner.RunWith
import org.robolectric.Robolectric
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config
import org.robolectric.annotation.GraphicsMode

@RunWith(RobolectricTestRunner::class)
@Config(sdk = [28, 35], qualifiers = "w400dp-h800dp-mdpi")
@GraphicsMode(GraphicsMode.Mode.NATIVE)
class SpikeScreenTest {
    private fun View.editor(): SpikeEditText? = this as? SpikeEditText
        ?: (this as? ViewGroup)?.let { group -> (0 until group.childCount).firstNotNullOfOrNull { group.getChildAt(it).editor() } }

    @Test
    fun `the gallery opens`() {
        Robolectric.buildActivity(GalleryActivity::class.java).setup()
        settleLooper()
    }

    @Test
    fun `the checklist opens on its first case with the editor laid out`() {
        val activity = Robolectric.buildActivity(ComponentActivity::class.java).setup().get()
        activity.setContent { YidhanTheme { EditorSpikeScreen() } }
        settleLooper()
        val editor = assertNotNull(activity.window.decorView.editor())
        assertEquals(SpikeDocument.of(*spikeCases[0].start), editor.document)
        assert(editor.height > 100)
    }

    @Test
    fun `every case loads as written`() {
        for (case in spikeCases) assertEquals(SpikeDocument.of(*case.start), editorWith(*case.start).document, case.name)
    }
}
