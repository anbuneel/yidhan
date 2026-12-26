package com.yidhan.app.session

import androidx.compose.foundation.ExperimentalFoundationApi
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ColumnScope
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.safeDrawingPadding
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.BasicSecureTextField
import androidx.compose.foundation.text.BasicText
import androidx.compose.foundation.text.BasicTextField
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.foundation.text.input.TextFieldDecorator
import androidx.compose.foundation.text.input.TextFieldLineLimits
import androidx.compose.foundation.text.input.TextFieldState
import androidx.compose.foundation.text.input.clearText
import androidx.compose.foundation.verticalScroll
import androidx.compose.runtime.Composable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.autofill.ContentType
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.SolidColor
import androidx.compose.ui.semantics.LiveRegionMode
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.contentType
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.hideFromAccessibility
import androidx.compose.ui.semantics.liveRegion
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.ImeAction
import androidx.compose.ui.text.input.KeyboardType
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.yidhan.app.renderer.ReadingFonts
import com.yidhan.app.theme.AppFonts
import com.yidhan.app.theme.Theme

// The shared look of the sign-in and vault screens (`SessionScreenStyle.swift`): the page
// colour with no panel, and one filled button a screen. Sizes are the iPhone's, in sp.

internal val corner = RoundedCornerShape(8.dp)

internal fun sans(size: Int, line: Int, color: Color, semibold: Boolean = false, align: TextAlign = TextAlign.Unspecified) = TextStyle(
    color = color,
    fontFamily = AppFonts.sans,
    fontSize = size.sp,
    lineHeight = line.sp,
    fontWeight = if (semibold) FontWeight.SemiBold else null,
    textAlign = align,
)

/** A full screen: the content on the page colour, 24dp from the edges, in a column of at most 440dp. */
@Composable
internal fun SessionSheet(content: @Composable ColumnScope.() -> Unit) {
    Box(
        Modifier.fillMaxSize().background(Theme.colors.bgPrimary).safeDrawingPadding().verticalScroll(rememberScrollState()),
        contentAlignment = Alignment.TopCenter,
    ) {
        Column(
            Modifier.widthIn(max = 440.dp).fillMaxWidth().padding(start = 24.dp, top = 56.dp, end = 24.dp, bottom = 32.dp),
            content = content,
        )
    }
}

@Composable
internal fun SessionTitle(text: String, modifier: Modifier = Modifier) = BasicText(
    text,
    modifier.semantics { heading() },
    style = TextStyle(Theme.colors.textPrimary, fontFamily = ReadingFonts.serif, fontSize = 30.sp, lineHeight = 34.sp),
)

@Composable
internal fun SessionBody(text: String, modifier: Modifier = Modifier) =
    BasicText(text, modifier, style = sans(16, 24, Theme.colors.textSecondary))

/** An error under a form, read out when it appears. */
@Composable
internal fun SessionNotice(text: String, modifier: Modifier = Modifier) =
    BasicText(text, modifier.semantics { liveRegion = LiveRegionMode.Polite }, style = sans(14, 20, Theme.colors.destructive))

/**
 * A labelled one-line input. A [isSecret] one hides its text and offers no copy. A
 * [isRecoveryKey] one shows it, in a fixed-width font.
 */
@Composable
internal fun SessionField(
    label: String,
    state: TextFieldState,
    contentType: ContentType?,
    modifier: Modifier = Modifier,
    placeholder: String = "",
    isSecret: Boolean = false,
    isRecoveryKey: Boolean = false,
    imeAction: ImeAction = ImeAction.Go,
    onImeAction: () -> Unit,
) {
    val colors = Theme.colors
    val input = modifier.fillMaxWidth().semantics {
        contentDescription = label
        if (contentType != null) this.contentType = contentType
    }
    val style = sans(17, 22, colors.textPrimary).let { if (isRecoveryKey) it.copy(fontFamily = FontFamily.Monospace) else it }
    val cursor = SolidColor(colors.accent)
    val frame = TextFieldDecorator { field ->
        Box(
            Modifier.background(colors.bgPrimary, corner).border(1.dp, colors.inputBorder, corner).heightIn(min = 48.dp)
                .padding(horizontal = 12.dp, vertical = 11.dp),
            contentAlignment = Alignment.CenterStart,
        ) {
            if (state.text.isEmpty()) {
                BasicText(placeholder, Modifier.semantics { hideFromAccessibility() }, style = sans(17, 22, colors.textPlaceholder))
            }
            field()
        }
    }
    Column {
        BasicText(
            label,
            // The field carries the same words.
            Modifier.padding(bottom = 6.dp).semantics { hideFromAccessibility() },
            style = sans(14, 18, colors.textSecondary),
        )
        if (isSecret) {
            BasicSecureTextField(
                state, input, textStyle = style, cursorBrush = cursor, decorator = frame,
                keyboardOptions = KeyboardOptions(autoCorrectEnabled = false, keyboardType = KeyboardType.Password, imeAction = imeAction),
                onKeyboardAction = { onImeAction() },
            )
        } else {
            // A password keyboard neither suggests nor learns what is typed. It does not hide it.
            val keyboard = if (isRecoveryKey) KeyboardType.Password else KeyboardType.Email
            BasicTextField(
                state, input, textStyle = style, cursorBrush = cursor, decorator = frame, lineLimits = TextFieldLineLimits.SingleLine,
                keyboardOptions = KeyboardOptions(autoCorrectEnabled = false, keyboardType = keyboard, imeAction = imeAction),
                onKeyboardAction = { onImeAction() },
            )
        }
    }
}

/** The one filled button on a screen. Off reads as off: the tinted surface and tertiary text. */
@Composable
internal fun SessionPrimaryButton(title: String, onClick: () -> Unit, modifier: Modifier = Modifier, isEnabled: Boolean = true, isBusy: Boolean = false) {
    val filled = isEnabled || isBusy
    Box(
        modifier.fillMaxWidth().clip(corner).background(if (filled) Theme.colors.ctaBg else Theme.colors.bgTertiary)
            .clickable(enabled = isEnabled && !isBusy, role = Role.Button, onClick = onClick)
            .heightIn(min = 48.dp).padding(horizontal = 16.dp, vertical = 11.dp),
        contentAlignment = Alignment.Center,
    ) {
        val color = if (filled) Theme.colors.ctaText else Theme.colors.textTertiary
        BasicText(title, style = sans(17, 22, color, semibold = true, align = TextAlign.Center))
    }
}

/** A plain text action under the main one, such as Sign out. */
@Composable
internal fun SessionQuietButton(title: String, onClick: () -> Unit, modifier: Modifier = Modifier, isEnabled: Boolean = true) = Box(
    modifier.fillMaxWidth().clip(corner).clickable(enabled = isEnabled, role = Role.Button, onClick = onClick)
        .heightIn(min = 48.dp).padding(vertical = 11.dp),
    contentAlignment = Alignment.Center,
) {
    BasicText(title, style = sans(14, 18, if (isEnabled) Theme.colors.textSecondary else Theme.colors.textTertiary, semibold = true, align = TextAlign.Center))
}

/**
 * Takes the text out of the field: a copy the caller can zero, with the field left empty. The
 * field's own text is a `String` inside Compose, which nothing can zero.
 */
internal fun TextFieldState.take(): CharArray {
    val typed = text
    return CharArray(typed.length) { typed[it] }.also { forget() }
}

/** Empties the field and its undo history, which would bring the text back at Ctrl+Z. */
@OptIn(ExperimentalFoundationApi::class)
internal fun TextFieldState.forget() {
    clearText()
    undoState.clearHistory()
}
