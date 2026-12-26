package com.yidhan.app.library

import androidx.activity.compose.BackHandler
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.IntrinsicSize
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.WindowInsets
import androidx.compose.foundation.layout.WindowInsetsSides
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.only
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.safeDrawing
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.layout.windowInsetsPadding
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.LazyListState
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.lazy.rememberLazyListState
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.BasicText
import androidx.compose.foundation.verticalScroll
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.produceState
import androidx.compose.runtime.remember
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.semantics.LiveRegionMode
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.liveRegion
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.dp
import androidx.compose.ui.window.Popup
import androidx.compose.ui.window.PopupProperties
import com.yidhan.app.LogoMark
import com.yidhan.app.R
import com.yidhan.app.session.SessionPrimaryButton
import com.yidhan.app.theme.Theme
import com.yidhan.core.biometric.BiometricCopy
import com.yidhan.core.crypto.LowercaseUuid
import com.yidhan.core.library.Library
import com.yidhan.core.library.LibraryChapter
import com.yidhan.core.library.LibraryCopy
import com.yidhan.core.library.LibraryNote
import com.yidhan.core.library.LibraryState
import com.yidhan.core.search.SearchMatch
import com.yidhan.core.search.SearchOutcome
import com.yidhan.core.search.SearchState
import com.yidhan.core.session.BiometricSetting
import com.yidhan.core.session.DeletionCopy
import com.yidhan.core.session.SignInCopy
import java.time.Instant
import kotlin.time.Duration.Companion.minutes
import kotlinx.coroutines.delay

/** The library and its reader, bound to [library]. */
@Composable
fun LibraryRoot(
    library: Library,
    onLock: () -> Unit,
    onSignOut: () -> Unit,
    onLetGo: () -> Unit,
    biometrics: BiometricSetting? = null,
    onBiometrics: (Boolean) -> Unit = {},
) {
    val state by library.state.collectAsState()
    val search by library.search.state.collectAsState()
    LaunchedEffect(library) { library.start() }
    // "2 minutes ago" moves on while the screen is open.
    val now by produceState(Instant.now(), state) {
        while (true) {
            value = Instant.now()
            delay(1.minutes)
        }
    }
    LibraryScreen(
        state, now, onOpen = library::open, onClose = library::close, onLoad = { library.load() }, onLock, onSignOut, onLetGo,
        search, library.search::setQuery, biometrics, onBiometrics,
    )
}

/** Takes plain values and functions, so the debug gallery can show any state without a server. */
@Composable
fun LibraryScreen(
    state: LibraryState,
    now: Instant,
    onOpen: (LowercaseUuid) -> Unit,
    onClose: () -> Unit,
    onLoad: () -> Unit,
    onLock: () -> Unit,
    onSignOut: () -> Unit,
    onLetGo: () -> Unit,
    search: SearchState = SearchState(),
    onQuery: (String) -> Unit = {},
    biometrics: BiometricSetting? = null,
    onBiometrics: (Boolean) -> Unit = {},
) {
    // Above the reader, so the list is where it was when the note closes.
    val scroll = rememberLazyListState()
    // Each query's results start at the top.
    val resultScroll = rememberSaveable(search.answered, saver = LazyListState.Saver) { LazyListState() }
    val open = (state as? LibraryState.Loaded)?.open
    BackHandler(enabled = open != null, onBack = onClose)
    if (open != null) return ReaderScreen(open, onClose)

    Column(Modifier.fillMaxSize().background(Theme.colors.bgPrimary)) {
        TopBar(LibraryCopy.TITLE, end = { LibraryMenu(onLoad, biometrics, onBiometrics, onLock, onSignOut, onLetGo) })
        Box(Modifier.fillMaxSize().windowInsetsPadding(WindowInsets.safeDrawing.only(WindowInsetsSides.Horizontal))) {
            when (state) {
                LibraryState.Idle, LibraryState.Loading -> Message { Hint(LibraryCopy.LOADING) }
                is LibraryState.Failed -> Failure(state, onLoad)
                is LibraryState.Loaded -> {
                    val failure = state.refreshFailure
                    when {
                        state.notes.isNotEmpty() -> Column {
                            // Not a list item: a list keeps its place when one is added above it, so the words would be out of sight.
                            val status = if (state.isRefreshing) LibraryCopy.REFRESHING else failure?.let(LibraryCopy::refreshFailed)
                            if (status != null) Hint(status, Modifier.fillMaxWidth().padding(start = 16.dp, end = 16.dp, bottom = 8.dp))
                            SearchableNotes(state.notes, search, onQuery, onLoad) { notes, matches ->
                                NoteList(notes, matches, now, if (search.outcome == SearchOutcome.All) scroll else resultScroll, onOpen, onLoad)
                            }
                        }
                        // Not "Your notes await": the reader may have notes by now.
                        failure != null && !state.isRefreshing -> Failure(LibraryState.Failed(failure), onLoad)
                        else -> PullToRefresh(onLoad) {
                            Message {
                                LogoMark(Modifier.padding(bottom = 24.dp).size(56.dp))
                                MessageTitle(LibraryCopy.EMPTY_TITLE)
                                Hint(if (state.isRefreshing) LibraryCopy.REFRESHING else LibraryCopy.EMPTY_BODY)
                            }
                        }
                    }
                }
            }
        }
    }
}

@Composable
private fun NoteList(
    notes: List<LibraryNote>,
    /** Set for ranked results, which keep their order and have no chapters. */
    matches: Map<LowercaseUuid, SearchMatch>?,
    now: Instant,
    scroll: LazyListState,
    onOpen: (LowercaseUuid) -> Unit,
    onLoad: () -> Unit,
) {
    val chapters = remember(notes, now, matches) { if (matches == null) LibraryChapter.group(notes, now) else mapOf(null to notes) }
    LazyColumn(
        Modifier.fillMaxSize(),
        scroll,
        PaddingValues(start = 16.dp, end = 16.dp, bottom = 24.dp),
        verticalArrangement = Arrangement.spacedBy(16.dp),
        horizontalAlignment = Alignment.CenterHorizontally,
    ) {
        for ((chapter, inside) in chapters) {
            if (chapter != null) item(chapter.name) {
                BasicText(
                    chapter.label,
                    Modifier.widthIn(max = 640.dp).fillMaxWidth().padding(top = 8.dp).semantics { heading() },
                    style = serif(14, 20, Theme.colors.textSecondary, semibold = true),
                )
            }
            items(inside, key = { it.id.value }) { note ->
                Box(Modifier.widthIn(max = 640.dp)) { NoteCard(note, now, onOpen = { onOpen(note.id) }, onRetry = onLoad, matches?.get(note.id)) }
            }
        }
    }
}

/** Refresh, fingerprint unlock when the phone has it, Lock now, Sign out, and Let go of Yidhan until settings (K7-4) hold it. */
@Composable
private fun LibraryMenu(
    onLoad: () -> Unit,
    biometrics: BiometricSetting?,
    onBiometrics: (Boolean) -> Unit,
    onLock: () -> Unit,
    onSignOut: () -> Unit,
    onLetGo: () -> Unit,
) {
    var isOpen by remember { mutableStateOf(false) }
    val shape = RoundedCornerShape(8.dp)
    val actions = buildList {
        add(LibraryCopy.REFRESH to onLoad)
        if (biometrics != null) {
            val label = if (biometrics.isOn) BiometricCopy.turnOff(biometrics.kind) else BiometricCopy.turnOn(biometrics.kind)
            add(label to { onBiometrics(!biometrics.isOn) })
        }
        add(LibraryCopy.LOCK_NOW to onLock)
        add(SignInCopy.SIGN_OUT to onSignOut)
        add(DeletionCopy.LET_GO_LINK to onLetGo)
    }
    Box {
        IconButton(R.drawable.ic_more, LibraryCopy.MENU) { isOpen = true }
        // Its own window, which takes FLAG_SECURE from the activity's.
        if (isOpen) Popup(Alignment.TopEnd, onDismissRequest = { isOpen = false }, properties = PopupProperties(focusable = true)) {
            Column(
                Modifier.padding(4.dp).width(IntrinsicSize.Max).widthIn(min = 180.dp).clip(shape)
                    .background(Theme.colors.cardBg).border(1.dp, Theme.colors.glassBorder, shape),
            ) {
                for ((label, action) in actions) {
                    BasicText(
                        label,
                        Modifier.fillMaxWidth().clickable(role = Role.Button) {
                            isOpen = false
                            action()
                        }.heightIn(min = 48.dp).padding(horizontal = 20.dp, vertical = 13.dp),
                        style = sans(16, 22, Theme.colors.textPrimary),
                    )
                }
            }
        }
    }
}

@Composable
private fun Failure(state: LibraryState.Failed, onLoad: () -> Unit) = Message {
    MessageTitle(LibraryCopy.failureTitle(state.failure))
    Hint(LibraryCopy.failureBody(state.failure))
    SessionPrimaryButton(LibraryCopy.RETRY, onLoad, Modifier.padding(top = 24.dp).widthIn(max = 260.dp))
}

/** A few words in the middle of the page, which scrolls when they do not fit. */
@Composable
internal fun Message(content: @Composable () -> Unit) = BoxWithConstraints(Modifier.fillMaxSize()) {
    Column(
        Modifier.verticalScroll(rememberScrollState()).fillMaxWidth().heightIn(min = maxHeight).padding(32.dp),
        Arrangement.Center,
        Alignment.CenterHorizontally,
    ) { content() }
}

@Composable
internal fun MessageTitle(text: String) = BasicText(
    text,
    Modifier.padding(bottom = 12.dp).semantics { heading() },
    style = serif(30, 34, Theme.colors.textPrimary).copy(textAlign = TextAlign.Center),
)

/** What the app says, read out when it changes. */
@Composable
internal fun Hint(text: String, modifier: Modifier = Modifier) = BasicText(
    text,
    modifier.semantics { liveRegion = LiveRegionMode.Polite },
    style = sans(15, 22, Theme.colors.textSecondary).copy(textAlign = TextAlign.Center),
)
