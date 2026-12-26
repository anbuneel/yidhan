package com.yidhan.app.library

import androidx.annotation.DrawableRes
import androidx.compose.foundation.Image
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.combinedClickable
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.IntrinsicSize
import androidx.compose.foundation.layout.WindowInsets
import androidx.compose.foundation.layout.WindowInsetsSides
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.only
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.safeDrawing
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.layout.windowInsetsPadding
import androidx.compose.foundation.selection.selectable
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.BasicText
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.ColorFilter
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.compose.ui.window.Popup
import androidx.compose.ui.window.PopupProperties
import com.yidhan.app.renderer.ReadingFonts
import com.yidhan.app.theme.AppFonts
import com.yidhan.app.theme.Theme
import com.yidhan.core.library.NoteActionCopy

// The shared look of the library and the reader (`LibraryFonts` in LibraryScreen.swift). The
// writer's words and headings are the serif; dates, tags and hints the sans. Sizes are the
// iPhone's, in sp.

internal fun serif(size: Int, line: Int, color: Color, semibold: Boolean = false) =
    TextStyle(color, size.sp, if (semibold) FontWeight.SemiBold else null, fontFamily = ReadingFonts.serif, lineHeight = line.sp)

internal fun sans(size: Int, line: Int, color: Color, semibold: Boolean = false) =
    TextStyle(color, size.sp, if (semibold) FontWeight.SemiBold else null, fontFamily = AppFonts.sans, lineHeight = line.sp)

/** The bar at the top, below the status bar: a title in the middle, and one action at each end. */
@Composable
internal fun TopBar(title: String?, start: @Composable () -> Unit = {}, end: @Composable () -> Unit = {}) = Box(
    Modifier.windowInsetsPadding(WindowInsets.safeDrawing.only(WindowInsetsSides.Top + WindowInsetsSides.Horizontal))
        .fillMaxWidth().height(56.dp).padding(horizontal = 4.dp),
) {
    Box(Modifier.align(Alignment.CenterStart)) { start() }
    if (title != null) {
        BasicText(title, Modifier.align(Alignment.Center).semantics { heading() }, style = serif(18, 24, Theme.colors.textPrimary, semibold = true), maxLines = 1)
    }
    Box(Modifier.align(Alignment.CenterEnd)) { end() }
}

@Composable
internal fun IconButton(@DrawableRes icon: Int, label: String, onClick: () -> Unit) = Box(
    Modifier.size(48.dp).clip(CircleShape).clickable(role = Role.Button, onClick = onClick),
    contentAlignment = Alignment.Center,
) {
    Icon(icon, label, Theme.colors.textSecondary, Modifier.size(24.dp))
}

/** One line of a [MenuButton]'s menu. */
internal class MenuItem(
    val label: String,
    /** Null when it is an action, not a choice. */
    val isChosen: Boolean? = null,
    val isDestructive: Boolean = false,
    val action: () -> Unit,
)

/** An icon that opens a menu under itself, on the side of the bar it stands on. [heading] is about [items], and not about [first]. */
@Composable
internal fun MenuButton(@DrawableRes icon: Int, label: String, items: List<MenuItem>, alignment: Alignment = Alignment.TopEnd, heading: String? = null, first: MenuItem? = null) {
    var isOpen by remember { mutableStateOf(false) }
    Box {
        IconButton(icon, label) { isOpen = true }
        if (isOpen) Menu(items, alignment, heading, first) { isOpen = false }
    }
}

/** A menu over the box it is in. Its own window, which takes FLAG_SECURE from the activity's. */
@Composable
internal fun Menu(items: List<MenuItem>, alignment: Alignment = Alignment.TopEnd, heading: String? = null, first: MenuItem? = null, onClose: () -> Unit) =
    Popup(alignment, onDismissRequest = onClose, properties = PopupProperties(focusable = true)) {
        val shape = RoundedCornerShape(8.dp)
        Column(
            Modifier.padding(4.dp).width(IntrinsicSize.Max).widthIn(min = 180.dp).clip(shape)
                .background(Theme.colors.cardBg).border(1.dp, Theme.colors.glassBorder, shape),
        ) {
            if (first != null) MenuRow(first, onClose)
            if (heading != null) {
                BasicText(heading, Modifier.padding(start = 20.dp, top = 14.dp, end = 20.dp, bottom = 4.dp), style = sans(13, 18, Theme.colors.textSecondary))
            }
            for (item in items) MenuRow(item, onClose)
        }
    }

@Composable
private fun MenuRow(item: MenuItem, onClose: () -> Unit) {
    val choose = {
        onClose()
        item.action()
    }
    val row = if (item.isChosen == null) Modifier.clickable(role = Role.Button, onClick = choose)
    else Modifier.selectable(item.isChosen, role = Role.RadioButton, onClick = choose)
    val isChosen = item.isChosen == true
    val color = if (item.isDestructive) Theme.colors.destructive else if (isChosen) Theme.colors.accentText else Theme.colors.textPrimary
    BasicText(
        item.label,
        Modifier.fillMaxWidth().then(row).heightIn(min = 48.dp).padding(horizontal = 20.dp, vertical = 13.dp),
        style = sans(16, 22, color, semibold = isChosen),
    )
}

/** A note on the list: a tap opens it, and a long press its menu, when it has one. */
@Composable
internal fun Modifier.opens(onOpen: () -> Unit, onMenu: (() -> Unit)?): Modifier =
    combinedClickable(role = Role.Button, onLongClickLabel = onMenu?.let { NoteActionCopy.MENU }, onLongClick = onMenu, onClick = onOpen)

/** Words to tap, with no fill or border. */
@Composable
internal fun TextButton(text: String, onClick: () -> Unit, modifier: Modifier = Modifier, color: Color = Theme.colors.accentText) = Box(
    modifier.clip(CircleShape).clickable(role = Role.Button, onClick = onClick).heightIn(min = 48.dp).padding(horizontal = 12.dp),
    contentAlignment = Alignment.Center,
) { BasicText(text, style = sans(15, 22, color, semibold = true)) }

@Composable
internal fun Icon(@DrawableRes icon: Int, label: String?, color: Color, modifier: Modifier = Modifier) =
    Image(painterResource(icon), label, modifier, colorFilter = ColorFilter.tint(color))
