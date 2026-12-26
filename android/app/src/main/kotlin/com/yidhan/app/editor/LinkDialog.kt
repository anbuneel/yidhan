package com.yidhan.app.editor

import android.view.WindowManager
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.input.rememberTextFieldState
import androidx.compose.foundation.verticalScroll
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.SideEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.focus.FocusRequester
import androidx.compose.ui.focus.focusRequester
import androidx.compose.ui.platform.LocalUriHandler
import androidx.compose.ui.platform.LocalView
import androidx.compose.ui.text.input.ImeAction
import androidx.compose.ui.text.input.KeyboardType
import androidx.compose.ui.unit.dp
import androidx.compose.ui.window.Dialog
import androidx.compose.ui.window.DialogWindowProvider
import com.yidhan.app.session.SessionField
import com.yidhan.app.session.SessionNotice
import com.yidhan.app.session.SessionPrimaryButton
import com.yidhan.app.session.SessionQuietButton
import com.yidhan.app.session.SessionTitle
import com.yidhan.app.theme.Theme
import com.yidhan.core.editor.EditorCommandCopy
import com.yidhan.core.editor.EditorLinkTarget
import com.yidhan.core.editor.LinkAddress
import com.yidhan.core.notehtml.LinkPolicy

/**
 * The web's link popover (`LinkSheet.swift`): an address and Save, and on a link also Open and
 * Remove. [LinkAddress] checks the address and says the web's words when it refuses one. [onSave] gets
 * the address to store, or null to remove the link. The app has no web view: Open leaves the app, and
 * only a target [LinkPolicy] allows has the button.
 */
@Composable
internal fun LinkDialog(target: EditorLinkTarget, onSave: (String?) -> Unit, onClose: () -> Unit) = Dialog(onClose) {
    // Above the keyboard: by default it covers the lower buttons.
    val window = (LocalView.current.parent as? DialogWindowProvider)?.window
    @Suppress("DEPRECATION") // The new way needs a dialog that draws behind the system bars.
    SideEffect { window?.setSoftInputMode(WindowManager.LayoutParams.SOFT_INPUT_ADJUST_RESIZE) }

    val field = rememberTextFieldState(target.href.orEmpty())
    val focus = remember { FocusRequester() }
    LaunchedEffect(focus) { focus.requestFocus() }
    // The address that was refused. Its error goes with the first change to it.
    var refused by remember { mutableStateOf<String?>(null) }
    fun save() {
        val typed = field.text.toString()
        val address = LinkAddress.parse(typed)
        if (address == null) {
            refused = typed
            return
        }
        onSave(address)
        onClose()
    }
    val shape = RoundedCornerShape(12.dp)
    Column(
        Modifier.widthIn(max = 400.dp).clip(shape).background(Theme.colors.bgPrimary).border(1.dp, Theme.colors.glassBorder, shape)
            .verticalScroll(rememberScrollState()).padding(24.dp),
    ) {
        SessionTitle(if (target.href == null) EditorCommandCopy.ADD_LINK else EditorCommandCopy.EDIT_LINK, Modifier.padding(bottom = 16.dp))
        SessionField(
            EditorCommandCopy.LINK_ADDRESS, field, contentType = null, Modifier.focusRequester(focus),
            placeholder = EditorCommandCopy.LINK_PLACEHOLDER, keyboard = KeyboardType.Uri, imeAction = ImeAction.Done, onImeAction = ::save,
        )
        if (refused == field.text.toString()) SessionNotice(LinkAddress.REFUSAL, Modifier.padding(top = 8.dp))
        SessionPrimaryButton(EditorCommandCopy.SAVE_LINK, ::save, Modifier.padding(top = 16.dp, bottom = 8.dp))
        if (target.href != null) {
            val system = LocalUriHandler.current
            LinkPolicy.openable(target.href)?.let { address ->
                SessionQuietButton(EditorCommandCopy.OPEN_LINK, {
                    try {
                        system.openUri(address)
                    } catch (_: IllegalArgumentException) {
                        // No app on this phone opens it: a mail link without a mail app, for example.
                    }
                })
            }
            SessionQuietButton(EditorCommandCopy.REMOVE_LINK, {
                onSave(null)
                onClose()
            })
        }
        SessionQuietButton(EditorCommandCopy.CANCEL, onClose)
    }
}
