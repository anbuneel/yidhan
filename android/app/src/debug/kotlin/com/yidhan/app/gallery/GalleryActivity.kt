package com.yidhan.app.gallery

import android.os.Bundle
import androidx.activity.ComponentActivity
import androidx.activity.compose.BackHandler
import androidx.activity.compose.setContent
import androidx.activity.enableEdgeToEdge
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.safeDrawingPadding
import androidx.compose.foundation.text.BasicText
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.yidhan.app.spike.EditorSpikeScreen
import com.yidhan.app.theme.Theme
import com.yidhan.app.theme.YidhanTheme

/** Debug builds only. Add a screen to [entries] to reach it from the "Yidhan gallery" icon. */
class GalleryActivity : ComponentActivity() {
    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        enableEdgeToEdge()
        setContent { YidhanTheme { Gallery() } }
    }
}

private val entries: List<Pair<String, @Composable () -> Unit>> =
    listOf<Pair<String, @Composable () -> Unit>>("Editor spike (K4-1)" to { EditorSpikeScreen() }) +
        rendererSamples.map { sample -> "Renderer: ${sample.name}" to { RendererSampleScreen(sample) } }

@Composable
private fun Gallery() {
    var open by remember { mutableStateOf<(@Composable () -> Unit)?>(null) }
    BackHandler(enabled = open != null) { open = null }
    // safeDrawing includes the keyboard, so a screen ends where the keyboard starts.
    Column(Modifier.fillMaxSize().background(Theme.colors.bgPrimary).safeDrawingPadding()) {
        open?.invoke() ?: entries.forEach { (name, screen) ->
            BasicText(
                name,
                Modifier.fillMaxWidth().clickable { open = screen }.padding(20.dp),
                style = TextStyle(color = Theme.colors.textPrimary, fontSize = 18.sp),
            )
        }
    }
}
