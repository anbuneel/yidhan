package com.yidhan.app.library

import androidx.activity.compose.BackHandler
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.interaction.MutableInteractionSource
import androidx.compose.foundation.interaction.collectIsFocusedAsState
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.WindowInsets
import androidx.compose.foundation.layout.WindowInsetsSides
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.only
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.safeDrawing
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.layout.windowInsetsPadding
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.text.BasicText
import androidx.compose.foundation.text.BasicTextField
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.foundation.text.input.TextFieldDecorator
import androidx.compose.foundation.text.input.TextFieldLineLimits
import androidx.compose.foundation.text.input.TextFieldState
import androidx.compose.foundation.text.input.clearText
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.produceState
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberUpdatedState
import androidx.compose.runtime.snapshotFlow
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.focus.FocusRequester
import androidx.compose.ui.focus.focusRequester
import androidx.compose.ui.graphics.SolidColor
import androidx.compose.ui.platform.LocalSoftwareKeyboardController
import androidx.compose.ui.semantics.LiveRegionMode
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.hideFromAccessibility
import androidx.compose.ui.semantics.liveRegion
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.AnnotatedString
import androidx.compose.ui.text.SpanStyle
import androidx.compose.ui.text.buildAnnotatedString
import androidx.compose.ui.text.input.ImeAction
import androidx.compose.ui.text.input.KeyboardCapitalization
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.text.withStyle
import androidx.compose.ui.unit.dp
import com.yidhan.app.R
import com.yidhan.app.theme.Theme
import com.yidhan.core.crypto.LowercaseUuid
import com.yidhan.core.library.LibraryNote
import com.yidhan.core.library.LibraryState
import com.yidhan.core.library.NotePreview
import com.yidhan.core.library.TagCopy
import com.yidhan.core.search.SearchCopy
import com.yidhan.core.search.SearchMatch
import com.yidhan.core.search.SearchOutcome
import com.yidhan.core.search.SearchState
import com.yidhan.core.search.SearchTextRun
import kotlin.time.Duration.Companion.milliseconds
import kotlinx.coroutines.delay

/**
 * The notes with the search field below them (`SearchableLibrary.swift`; the contract puts search
 * at the bottom). [list] draws the notes a search leaves, with a match for each when they are
 * ranked. "No matching notes" is for a search and for the tag filter: a library with no notes never
 * gets here.
 */
@Composable
internal fun SearchableNotes(
    library: LibraryState.Loaded,
    search: SearchState,
    onQuery: (String) -> Unit,
    onAllTags: () -> Unit,
    onLoad: () -> Unit,
    /** What stands between the list and the field. */
    above: @Composable () -> Unit = {},
    list: @Composable (List<LibraryNote>, Map<LowercaseUuid, SearchMatch>?) -> Unit,
) {
    // Not rememberTextFieldState: that puts what is typed in the activity's saved state, which
    // leaves the app. The library keeps the query while the phone turns or a note is open.
    val field = remember { TextFieldState(search.query) }
    val focus = remember { FocusRequester() }
    val send by rememberUpdatedState(onQuery)
    LaunchedEffect(field) { snapshotFlow { field.text.toString() }.collect { send(it) } }
    BackHandler(enabled = field.text.isNotEmpty()) { field.clearText() }
    val clear: () -> Unit = {
        field.clearText()
        focus.requestFocus()
    }

    Column {
        Box(Modifier.weight(1f)) {
            val outcome = search.outcome
            val found = when (outcome) {
                SearchOutcome.All, SearchOutcome.Pending -> null
                is SearchOutcome.Filtered -> outcome.notes
                is SearchOutcome.Ranked -> outcome.notes
            }
            PullToRefresh(onLoad) {
                when {
                    outcome == SearchOutcome.Pending -> Message { Hint(SearchCopy.SEARCHING) }
                    found?.isEmpty() == true -> Message {
                        MessageTitle(SearchCopy.NO_MATCHES)
                        if (library.filter.isNotEmpty()) Hint(TagCopy.nothingIn(library.filter, search.query), Modifier.padding(bottom = 8.dp))
                        TextButton(SearchCopy.CLEAR, clear)
                        if (library.filter.isNotEmpty()) TextButton(TagCopy.SEARCH_ALL, onAllTags)
                    }
                    found == null && library.visible.isEmpty() -> Message {
                        MessageTitle(SearchCopy.NO_MATCHES)
                        TextButton(TagCopy.ALL_NOTES, onAllTags)
                    }
                    else -> list(found ?: library.visible, (outcome as? SearchOutcome.Ranked)?.matches)
                }
            }
            Announcement(found?.size)
        }
        above()
        SearchField(field, focus, clear)
    }
}

/** Says how many notes match, once typing stops. Nothing to see. */
@Composable
private fun Announcement(count: Int?) {
    val words by produceState("", count) {
        value = ""
        if (count != null) {
            delay(900.milliseconds)
            value = SearchCopy.announcement(count)
        }
    }
    Box(
        Modifier.size(1.dp).semantics {
            liveRegion = LiveRegionMode.Polite
            contentDescription = words
        },
    )
}

/** Above the keyboard when it is open. The round shape is the web's (`Header.tsx`). */
@Composable
private fun SearchField(field: TextFieldState, focus: FocusRequester, onClear: () -> Unit) {
    val colors = Theme.colors
    val keyboard = LocalSoftwareKeyboardController.current
    val touches = remember { MutableInteractionSource() }
    val isFocused by touches.collectIsFocusedAsState()
    val style = sans(16, 22, colors.textPrimary)
    Column(Modifier.background(colors.bgPrimary)) {
        Box(Modifier.fillMaxWidth().height(1.dp).background(colors.glassBorder))
        BasicTextField(
            field,
            Modifier.align(Alignment.CenterHorizontally)
                .windowInsetsPadding(WindowInsets.safeDrawing.only(WindowInsetsSides.Bottom))
                .padding(horizontal = 16.dp, vertical = 8.dp).widthIn(max = 640.dp).fillMaxWidth()
                .focusRequester(focus).semantics { contentDescription = SearchCopy.PROMPT },
            textStyle = style,
            cursorBrush = SolidColor(colors.accent),
            keyboardOptions = KeyboardOptions(KeyboardCapitalization.None, autoCorrectEnabled = false, imeAction = ImeAction.Search),
            // The results are there already.
            onKeyboardAction = { keyboard?.hide() },
            lineLimits = TextFieldLineLimits.SingleLine,
            interactionSource = touches,
            decorator = TextFieldDecorator { input ->
                Row(
                    Modifier.background(colors.bgSecondary, CircleShape)
                        .border(1.dp, if (isFocused) colors.accent else colors.inputBorder, CircleShape).heightIn(min = 48.dp).padding(start = 16.dp),
                    verticalAlignment = Alignment.CenterVertically,
                ) {
                    Icon(R.drawable.ic_search, null, if (isFocused) colors.accent else colors.textTertiary, Modifier.size(18.dp))
                    Box(Modifier.weight(1f).padding(horizontal = 12.dp, vertical = 11.dp)) {
                        if (field.text.isEmpty()) {
                            // The field carries the same words.
                            BasicText(
                                SearchCopy.PROMPT, Modifier.semantics { hideFromAccessibility() },
                                style = style.copy(color = colors.textPlaceholder), maxLines = 1, overflow = TextOverflow.Ellipsis,
                            )
                        }
                        input()
                    }
                    if (field.text.isNotEmpty()) IconButton(R.drawable.ic_close, SearchCopy.CLEAR, onClear)
                }
            },
        )
    }
}

/** What a card shows: the note's title and text, or a result's title marked and the text around the matches. */
@Composable
internal fun searched(preview: NotePreview, match: SearchMatch?): Pair<AnnotatedString, AnnotatedString> {
    val mark = SpanStyle(color = Theme.colors.textPrimary, background = Theme.colors.accentGlow)
    return remember(preview, match, mark) {
        fun marked(runs: List<SearchTextRun>) = buildAnnotatedString { for (run in runs) if (run.isMatch) withStyle(mark) { append(run.text) } else append(run.text) }
        val title = match?.highlight(preview.title)?.let(::marked)
        // The words are only in the title: the usual text.
        val text = match?.snippet()?.let(::marked)
        (title ?: AnnotatedString(preview.title)) to (text ?: AnnotatedString(preview.text))
    }
}
