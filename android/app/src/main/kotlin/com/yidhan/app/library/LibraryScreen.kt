package com.yidhan.app.library

import androidx.activity.compose.BackHandler
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.WindowInsets
import androidx.compose.foundation.layout.WindowInsetsSides
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.only
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.safeDrawing
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.layout.windowInsetsPadding
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.LazyListState
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.lazy.rememberLazyListState
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.text.BasicText
import androidx.compose.foundation.verticalScroll
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.produceState
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.saveable.rememberSaveableStateHolder
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.rotate
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.semantics.LiveRegionMode
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.clearAndSetSemantics
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.liveRegion
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.semantics.stateDescription
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.window.Dialog
import com.yidhan.app.LogoMark
import com.yidhan.app.R
import com.yidhan.app.session.RecoveryControls
import com.yidhan.app.session.RecoveryReminderLine
import com.yidhan.app.session.SessionCard
import com.yidhan.app.session.SessionPrimaryButton
import com.yidhan.app.settings.SettingsRoot
import com.yidhan.app.share.NoteShareMenu
import com.yidhan.app.share.SharedWords
import com.yidhan.app.theme.Theme
import com.yidhan.core.crypto.LowercaseUuid
import com.yidhan.core.export.ExportFile
import com.yidhan.core.library.Library
import com.yidhan.core.library.LibraryChapter
import com.yidhan.core.library.LibraryCopy
import com.yidhan.core.library.LibraryFailure
import com.yidhan.core.library.LibraryNote
import com.yidhan.core.library.LibraryState
import com.yidhan.core.library.LibraryTag
import com.yidhan.core.library.NoteActionCopy
import com.yidhan.core.search.SearchMatch
import com.yidhan.core.search.SearchOutcome
import com.yidhan.core.search.SearchState
import com.yidhan.core.session.BiometricSetting
import com.yidhan.core.session.SignInCopy
import com.yidhan.core.settings.LibraryViewChoice
import com.yidhan.core.settings.SettingsCopy
import com.yidhan.core.session.RecoveryReminder
import com.yidhan.core.sync.SyncLine
import java.time.Instant
import kotlin.time.Duration.Companion.minutes
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch

/** The library, its reader and the settings, bound to [library]. */
@Composable
fun LibraryRoot(
    library: Library,
    user: LowercaseUuid,
    tools: LibraryTools,
    isSettingsOpen: Boolean,
    onSettings: (isOpen: Boolean) -> Unit,
    onSaveFile: (ExportFile) -> Unit,
    onPickBackup: () -> Unit,
    onLock: () -> Unit,
    onSignOut: () -> Unit,
    onLetGo: () -> Unit,
    biometrics: BiometricSetting?,
    onBiometrics: (Boolean) -> Unit,
    recovery: RecoveryControls? = null,
) {
    val state by library.state.collectAsState()
    val search by library.search.state.collectAsState()
    LaunchedEffect(library) { library.start() }
    var view by remember(user) { mutableStateOf(tools.settings.libraryView(user)) }
    // Keeps the list where it was while settings or the trash is open.
    val kept = rememberSaveableStateHolder()
    val notes = tools.notes?.takeIf { it.holds(user) }
    var isFadedOpen by rememberSaveable { mutableStateOf(false) }
    if (isSettingsOpen) {
        return SettingsRoot(
            user, tools.settings, biometrics, onBiometrics, tools.exports, onSaveFile, tools.restorer, onPickBackup, onLetGo,
            onDone = {
                tools.exports.stop()
                recovery?.onSettingsClosed?.invoke()
                onSettings(false)
            },
            recovery,
        )
    }
    // "2 minutes ago" moves on while the screen is open.
    val now by produceState(Instant.now(), state) {
        while (true) {
            value = Instant.now()
            delay(1.minutes)
        }
    }
    val scope = rememberCoroutineScope()
    val isLoaded = state is LibraryState.Loaded
    // Words that were not stored when the vault locked, or a note in conflict: the app opens there.
    if (notes != null) LaunchedEffect(notes, isLoaded) {
        val id = (if (isLoaded) notes.noteToOpen() else null) ?: return@LaunchedEffect
        if ((library.state.value as? LibraryState.Loaded)?.open == null) library.openAny(id)
    }
    if (notes?.hasLostWords == true) Dialog(notes::dismissLostWords) {
        SessionCard(LibraryCopy.LOST_TITLE, LibraryCopy.LOST_BODY) { SessionPrimaryButton(LibraryCopy.LOST_DISMISS, notes::dismissLostWords) }
    }
    val actions = notes?.actions
    // A conflict can open while the trash is on screen, over it.
    if (actions != null && isFadedOpen && (state as? LibraryState.Loaded)?.open == null) {
        DisposableEffect(actions) {
            actions.openFaded()
            onDispose(actions::closeFaded)
        }
        return FadedNotesScreen(
            actions.faded, now, onRestore = { actions.restore(it) }, onDelete = { actions.deletePermanently(it) },
            onDeleteAll = { actions.deletePermanently(it) }, onRefresh = { scope.launch { notes.refresh() } }, onDone = { isFadedOpen = false },
        ) { ActionNotice(actions) }
    }
    var isReminderDismissed by remember(user) { mutableStateOf(tools.settings.isRecoveryReminderDismissed(user)) }
    val reminds = recovery != null &&
        RecoveryReminder.isDue(recovery.state, (state as? LibraryState.Loaded)?.notes?.size ?: 0, recovery.isOutdated, isReminderDismissed)
    var editing by remember { mutableStateOf<EditedTag?>(null) }
    if (actions != null) editing?.let { TagEditor(it.tag, note = null, actions) { editing = null } }
    kept.SaveableStateProvider("library") {
        LibraryScreen(
            state, now, onOpen = library::open, onClose = library::close, onLoad = {
                if (notes == null) library.load() else scope.launch { notes.refresh() }
            },
            onLock, onSignOut, search, library.search::setQuery,
            onSettings = { onSettings(true) },
            view = view,
            onView = {
                view = it
                tools.settings.setLibraryView(it, user)
            },
            share = { words -> NoteShareMenu(words, tools.sharer, onLetter = notes?.takeIf { it.offersLetter }?.let { it::shareAsLetter }) },
            onNew = notes?.let { { it.newNote()?.let(library::openNew) } },
            editor = notes?.let {
                { note, share ->
                    // The version not chosen is a note of its own now, so the whole list is read again.
                    SyncedNote(note, (state as? LibraryState.Loaded)?.tags.orEmpty(), it, library::close, onSettled = { it.conflictSettled(); library.load() }, share)
                }
            },
            onTag = { library.toggleFilter(it.id) },
            onAllTags = library::clearFilter,
            actions = actions?.let {
                LibraryActions(
                    onPin = { note -> it.setPinned(note.id, !note.pinned) },
                    onDelete = { note -> it.moveToTrash(note.id) },
                    onNewTag = { editing = EditedTag(null) },
                    onEditTag = { tag -> editing = EditedTag(tag) },
                    onFaded = { isFadedOpen = true },
                )
            },
            notice = { if (actions != null) ActionNotice(actions) },
            syncLine = {
                Column(Modifier.fillMaxWidth()) {
                    if (notes != null) {
                        notes.clientOutdated?.let { outdated ->
                            ClientUpdateBanner(
                                current = outdated.clientVersion,
                                minimum = outdated.minVersion,
                                isChecking = notes.isCheckingClientVersion,
                                onCheckAgain = notes::checkClientVersionAndResume,
                            )
                        }
                        if (!(notes.syncLine == SyncLine.Offline && state.saysOffline)) {
                            SyncLineView(notes.syncLine, notes::retryBlocked)
                        }
                    }
                    if (reminds) RecoveryReminderLine(onMake = { recovery?.onMake?.invoke(false) }, onNotNow = {
                        tools.settings.dismissRecoveryReminder(user)
                        isReminderDismissed = true
                    })
                }
            },
        )
    }
}

/** The library says so itself, in more words. */
private val LibraryState.saysOffline
    get() = this == LibraryState.Failed(LibraryFailure.OFFLINE) || (this as? LibraryState.Loaded)?.run { refreshFailure == LibraryFailure.OFFLINE && !isRefreshing } == true

/** The tag whose name is being written. Null for a new one. */
private class EditedTag(val tag: LibraryTag?)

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
    search: SearchState = SearchState(),
    onQuery: (String) -> Unit = {},
    onSettings: () -> Unit = {},
    view: LibraryViewChoice = LibraryViewChoice.CARDS,
    onView: (LibraryViewChoice) -> Unit = {},
    /** The open note's share menu. */
    share: @Composable (words: () -> SharedWords) -> Unit = {},
    /** Null when the account may not edit here. */
    onNew: (() -> Unit)? = null,
    /** The open note, for an account that may edit. Every other one gets the reader. */
    editor: (@Composable (note: LibraryNote, share: @Composable (words: () -> SharedWords) -> Unit) -> Unit)? = null,
    onTag: (LibraryTag) -> Unit = {},
    onAllTags: () -> Unit = {},
    /** Null when the account may not edit here. It then gets the tag filter, and nothing that writes. */
    actions: LibraryActions? = null,
    /** The line after an action, over the tags. */
    notice: @Composable () -> Unit = {},
    /** Changes that do not get through, whatever else is on the screen. */
    syncLine: @Composable () -> Unit = {},
) {
    // Above the reader, so the list is where it was when the note closes.
    val scroll = rememberLazyListState()
    // Each query's results start at the top.
    val resultScroll = rememberSaveable(search.answered, saver = LazyListState.Saver) { LazyListState() }
    // The chapters the reader opened or folded, by key. The rest are as `startsOpen` has them.
    var chapterChoices by rememberSaveable { mutableStateOf(emptyMap<String, Boolean>()) }
    val open = (state as? LibraryState.Loaded)?.open
    BackHandler(enabled = open != null, onBack = onClose)
    if (open != null) return if (editor != null) editor(open, share) else ReaderScreen(open, onClose, share)

    Column(Modifier.fillMaxSize().background(Theme.colors.bgPrimary)) {
        TopBar(
            LibraryCopy.TITLE,
            start = { ViewMenu(view, onView) },
            end = {
                Row {
                    if (onNew != null && state is LibraryState.Loaded) IconButton(R.drawable.ic_add, LibraryCopy.NEW_NOTE, onNew)
                    LibraryMenu(onLoad, actions?.onFaded, onSettings, onLock, onSignOut)
                }
            },
        )
        Box(Modifier.windowInsetsPadding(WindowInsets.safeDrawing.only(WindowInsetsSides.Horizontal))) { syncLine() }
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
                            SearchableNotes(
                                state, search, onQuery, onAllTags, onLoad,
                                above = {
                                    notice()
                                    if (state.tags.isNotEmpty() || actions != null) TagFilterRow(state.tags, state.filter, onAllTags, onTag, actions?.onNewTag, actions?.onEditTag)
                                },
                            ) { notes, matches ->
                                NoteList(
                                    notes, matches, view, now, if (search.outcome == SearchOutcome.All) scroll else resultScroll, onOpen, onLoad, actions,
                                    // A search by operator opens every chapter, so each match shows.
                                    chapterChoices.takeIf { search.outcome == SearchOutcome.All },
                                ) { chapter, isOpen -> chapterChoices = chapterChoices + (chapter.key to isOpen) }
                            }
                        }
                        // Not "Your notes await": the reader may have notes by now.
                        failure != null && !state.isRefreshing -> Failure(LibraryState.Failed(failure), onLoad)
                        else -> PullToRefresh(onLoad) {
                            Message {
                                LogoMark(Modifier.padding(bottom = 24.dp).size(56.dp))
                                MessageTitle(LibraryCopy.EMPTY_TITLE)
                                Hint(if (state.isRefreshing) LibraryCopy.REFRESHING else if (onNew != null) LibraryCopy.EMPTY_BODY_EDITING else LibraryCopy.EMPTY_BODY)
                            }
                        }
                    }
                }
            }
            // Undo is there too when the last note has gone.
            if ((state as? LibraryState.Loaded)?.notes.isNullOrEmpty()) {
                Box(Modifier.align(Alignment.BottomCenter).windowInsetsPadding(WindowInsets.safeDrawing.only(WindowInsetsSides.Bottom))) { notice() }
            }
        }
    }
}

@Composable
private fun NoteList(
    notes: List<LibraryNote>,
    /** Set for ranked results, which keep their order and have no chapters. */
    matches: Map<LowercaseUuid, SearchMatch>?,
    view: LibraryViewChoice,
    now: Instant,
    scroll: LazyListState,
    onOpen: (LowercaseUuid) -> Unit,
    onLoad: () -> Unit,
    actions: LibraryActions?,
    /** Null to open every chapter, with nothing to fold. */
    chapterChoices: Map<String, Boolean>?,
    onChapter: (LibraryChapter, isOpen: Boolean) -> Unit,
) {
    val chapters = remember(notes, now, matches) { if (matches == null) LibraryChapter.group(notes, now) else mapOf(null to notes) }
    // Under each item but a folded month, which sits right over the next one, as lines of one list.
    val gap = if (view == LibraryViewChoice.LIST) 0.dp else 16.dp
    LazyColumn(
        Modifier.fillMaxSize(),
        scroll,
        PaddingValues(start = 16.dp, end = 16.dp, bottom = 24.dp),
        horizontalAlignment = Alignment.CenterHorizontally,
    ) {
        for ((chapter, inside) in chapters) {
            val canFold = chapter != null && chapter.isOlder && chapterChoices != null
            val isOpen = !canFold || (chapterChoices[chapter.key] ?: LibraryChapter.startsOpen(chapter, chapters.keys.first(), notes.size))
            if (chapter != null) item(chapter.key) {
                Column(Modifier.padding(bottom = if (isOpen) gap else 0.dp), horizontalAlignment = Alignment.CenterHorizontally) {
                    ChapterHeading(chapter, inside, isOpen, isFirst = chapter == chapters.keys.first(), onToggle = if (canFold) ({ onChapter(chapter, !isOpen) }) else null)
                }
            }
            if (isOpen) items(inside, key = { it.id.value }) { note ->
                Box(Modifier.widthIn(max = 640.dp).padding(bottom = gap)) {
                    val match = matches?.get(note.id)
                    var isMenuOpen by remember { mutableStateOf(false) }
                    val onMenu = if (actions == null) null else ({ isMenuOpen = true })
                    if (view == LibraryViewChoice.LIST) NoteRow(note, now, isLast = note === inside.last(), onOpen = { onOpen(note.id) }, onRetry = onLoad, match, onMenu)
                    else NoteCard(note, now, onOpen = { onOpen(note.id) }, onRetry = onLoad, match, onMenu)
                    if (actions != null && isMenuOpen) Menu(noteMenu(note.pinned, { actions.onPin(note) }, { actions.onDelete(note) })) { isMenuOpen = false }
                }
            }
        }
    }
}

/**
 * A chapter's name and count. A month or a year is a button, one line: its first three titles
 * show while it is folded, and the notes open in place under it.
 */
@Composable
private fun ChapterHeading(chapter: LibraryChapter, notes: List<LibraryNote>, isOpen: Boolean, isFirst: Boolean, onToggle: (() -> Unit)?) {
    val color = Theme.colors.textSecondary
    val name = LibraryCopy.chapter(chapter.label, notes.size)
    val line = Modifier.widthIn(max = 640.dp).fillMaxWidth()
    if (onToggle != null && !isFirst) Box(line.height(1.dp).background(Theme.colors.glassBorder))
    Row(
        if (onToggle == null) line.padding(top = 8.dp).clearAndSetSemantics {
            heading()
            contentDescription = name
        } else line.clickable(role = Role.Button, onClick = onToggle).heightIn(min = 48.dp).semantics {
            heading()
            contentDescription = name
            stateDescription = if (isOpen) LibraryCopy.CHAPTER_OPEN else LibraryCopy.CHAPTER_FOLDED
        },
        Arrangement.spacedBy(12.dp),
        Alignment.CenterVertically,
    ) {
        val quiet = if (onToggle == null) Modifier else Modifier.clearAndSetSemantics {}
        BasicText(chapter.label, quiet, style = serif(14, 20, color, semibold = true), maxLines = 1)
        // At the largest text sizes there is no room for the titles.
        if (!isOpen && LocalDensity.current.fontScale < 1.5f) {
            val titles = remember(notes) { notes.mapNotNull { it.opened?.preview?.title }.take(3).joinToString() }
            BasicText(titles, quiet.weight(1f), style = serif(14, 20, color), maxLines = 1, overflow = TextOverflow.Ellipsis)
        } else Spacer(Modifier.weight(1f))
        BasicText("${notes.size}", quiet, style = sans(13, 18, color), maxLines = 1)
        if (onToggle != null) Icon(R.drawable.ic_expand, null, color, Modifier.size(16.dp).rotate(if (isOpen) 180f else 0f))
    }
}

/** Cards or List. */
@Composable
private fun ViewMenu(view: LibraryViewChoice, onView: (LibraryViewChoice) -> Unit) = MenuButton(
    if (view == LibraryViewChoice.LIST) R.drawable.ic_list else R.drawable.ic_cards,
    SettingsCopy.viewLabel(view),
    LibraryViewChoice.entries.map { MenuItem(it.label, isChosen = it == view) { onView(it) } },
    Alignment.TopStart,
)

@Composable
private fun LibraryMenu(onLoad: () -> Unit, onFaded: (() -> Unit)?, onSettings: () -> Unit, onLock: () -> Unit, onSignOut: () -> Unit) = MenuButton(
    R.drawable.ic_more,
    LibraryCopy.MENU,
    listOfNotNull(
        MenuItem(LibraryCopy.REFRESH, action = onLoad),
        onFaded?.let { MenuItem(NoteActionCopy.FADED, action = it) },
        MenuItem(SettingsCopy.TITLE, action = onSettings),
        MenuItem(LibraryCopy.LOCK_NOW, action = onLock),
        MenuItem(SignInCopy.SIGN_OUT, action = onSignOut),
    ),
)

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
