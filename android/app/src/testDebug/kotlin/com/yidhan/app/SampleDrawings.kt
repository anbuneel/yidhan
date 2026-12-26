package com.yidhan.app

import android.graphics.Bitmap
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.key
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import androidx.compose.ui.graphics.asAndroidBitmap
import androidx.compose.ui.test.captureToImage
import androidx.compose.ui.test.junit4.ComposeContentTestRule
import androidx.compose.ui.test.onRoot
import com.yidhan.app.theme.YidhanTheme
import java.io.File
import kotlin.test.assertTrue

/** One PNG per gallery sample and theme, in `app/build/outputs/[folder]/`. Fails for one that draws nothing. */
fun ComposeContentTestRule.drawSamples(samples: List<Pair<String, @Composable () -> Unit>>, folder: String) {
    val directory = File("build/outputs/$folder").apply { mkdirs() }
    var sample by mutableStateOf(samples.first())
    var dark by mutableStateOf(false)
    // Keyed, so a sample does not start with what the last one remembered.
    setContent { YidhanTheme(dark) { key(sample.first) { sample.second() } } }
    for (next in samples) for (theme in listOf(false, true)) {
        sample = next
        dark = theme
        waitForIdle()
        val image = onRoot().captureToImage().asAndroidBitmap()
        val pixels = IntArray(image.width * image.height).also { image.getPixels(it, 0, image.width, 0, 0, image.width, image.height) }
        assertTrue(pixels.toSet().size > 10, "${next.first} drew nothing")
        File(directory, "${next.first.replace(", ", "-").replace(' ', '-')}-${if (theme) "dark" else "light"}.png").outputStream()
            .use { image.compress(Bitmap.CompressFormat.PNG, 100, it) }
    }
}
